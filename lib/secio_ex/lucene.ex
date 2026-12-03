defmodule SecioEx.Lucene do
  @moduledoc """
  Build a sec-api.io Lucene query string.

  A bare value is `ticker:AAPL`. Anything that Lucene would read as an
  operator is quoted, so `BRK.B` becomes `ticker:"BRK.B"` and `8-K/A`
  becomes `formType:"8-K/A"`. `\\\\` and `"` inside a quoted value are
  escaped. The words `AND`, `OR`, `NOT`, and `TO` are quoted too.

  `validate_query!/1` checks a finished string before it is sent. It
  rejects an empty query, a query longer than 3,500 characters, a control
  character, an unmatched quote or bracket, and a leading or trailing
  boolean operator. `window!/2` rejects a page whose `from + size` is
  greater than 10,000.
  """

  @max_length 3_500
  @max_window 10_000
  @field ~r/^[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z0-9][A-Za-z0-9_\-\/]*)*$/
  @bare ~r/^[A-Za-z0-9]+$/
  @reserved ~w(AND OR NOT TO)
  @reserved_char ~r/[+\-!(){}\[\]^"~*?:\\\/&|]/
  @date ~r/^(\d{4})-(\d{2})-(\d{2})$/
  @datetime ~r/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}$/
  @token_boundary "[[:space:]()\"\\]\\}/]"

  @doc """
  Check a finished Lucene query and return the trimmed string.

  Raises `ArgumentError` when the query is empty, longer than 3,500
  characters, contains a control character, has an unmatched quote or
  bracket, or starts or ends with a boolean operator. A leading `NOT` is
  allowed.
  """
  def validate_query!(query) when is_binary(query) do
    if control?(query), do: raise(ArgumentError, "query contains a control character")

    query = trim_query(query)

    cond do
      query == "" ->
        raise ArgumentError, "query is empty"

      String.length(query) > @max_length ->
        raise ArgumentError, "query is longer than #{@max_length} characters"

      true ->
        balance!(query)
        edges!(query)
        query
    end
  end

  def validate_query!(_query), do: raise(ArgumentError, "query must be a string")

  @doc false
  def trim_query(query) when is_binary(query) do
    query
    |> String.trim_leading()
    |> trim_trailing_unescaped()
  end

  @doc """
  Check a result window. `from` and `size` are at least 0, and
  `from + size` is at most 10,000. `size` may be 0 on a count-only request.
  Pagination still requires a size of at least 1. Either argument may be an
  integer or a digit string.
  """
  def window!(from, size) do
    from = nonnegative!(coerce_int!(from, "from"), "from")
    size = nonnegative!(coerce_int!(size, "size"), "size")

    if from + size > @max_window do
      raise ArgumentError, "from + size cannot exceed #{@max_window}"
    end

    {from, size}
  end

  @doc "A dotted field name, such as `filedAt` or `entities.ticker`."
  def field!(field) do
    field = field |> to_string() |> String.trim()

    unless String.match?(field, @field) do
      raise ArgumentError, "invalid Lucene field"
    end

    field
  end

  @doc """
  `field:value` for a plain word, or `field:"value"` when the value needs
  quotes.
  """
  def term(field, value) do
    field = field!(field)
    value = text!(value)
    if bare?(value), do: "#{field}:#{value}", else: phrase(field, value)
  end

  @doc """
  A ticker term. The value is trimmed and uppercased.

  `ticker("brk.b")` returns `ticker:"BRK.B"`. Pass a field name as the
  first argument for `entities.ticker` or `issuer.tradingSymbol`.
  """
  def ticker(field \\ "ticker", value) do
    term(field, value |> text!() |> String.upcase())
  end

  # These indexes store the CIK with leading zeros removed. N-PORT
  # `genInfo.regCik` is not in this list: that field often keeps them.
  @unpadded_cik_fields ["cik", "issuer.cik", "reportingOwner.cik"]

  @doc """
  A numeric CIK term.

  `cik`, `issuer.cik`, and `reportingOwner.cik` are stored without leading
  zeros, so `cik("0000320193")` returns `cik:320193`. A padded or unpadded
  value is accepted. `genInfo.regCik` keeps the digits you pass, including
  leading zeros. No field is padded. More than 10 digits is rejected.
  An all-zero CIK is `0`. An integer or a digit string is accepted.
  """
  def cik(field \\ "cik", value) do
    field = field!(field)
    digits = cik_digits!(value)
    digits = if field in @unpadded_cik_fields, do: strip_cik_zeros(digits), else: digits
    "#{field}:#{digits}"
  end

  @doc """
  `field:"value"`. `\\\\` and `"` inside the value are escaped.
  """
  def phrase(field, value) do
    "#{field!(field)}:#{quoted(value)}"
  end

  @doc "A quoted string with `\\\\` and `\"` escaped."
  def quoted(value) do
    ~s("#{escape_quoted(text!(value))}")
  end

  @doc """
  A one-word prefix, such as `gas*`.

  Reserved characters in the word are escaped. Whitespace raises
  `ArgumentError`.
  """
  def prefix(value) do
    value = text!(value)

    if String.match?(value, ~r/\s/u) do
      raise ArgumentError, "wildcard term must be one word"
    end

    escape_bare(value) <> "*"
  end

  @doc """
  An inclusive range. Bounds are `YYYY-MM-DD` or `YYYY-MM-DDTHH:MM:SS`,
  and a timestamp may end in `Z` or a numeric offset such as `-05:00`.

  A `Date`, a `NaiveDateTime`, or a timestamp with no zone is sent as
  written. sec-api.io reads that time as US Eastern. A `DateTime`, a `Z`
  timestamp, or a numeric offset is converted to Eastern wall time and
  sent with that offset, so the fall-back hour stays distinct. Conversion
  uses the US rules in force from 1987 onward. An earlier instant must be
  passed as Eastern wall time. Fractional seconds are rejected. A
  date-only end covers that whole day. The start must not be after the end.
  """
  def range(field, from, to) do
    field = field!(field)
    from = classified!(from, :lower)
    to = classified!(to, :upper)
    ordered!(from, to)
    "#{field}:[#{from.wire} TO #{to.wire}]"
  end

  @doc "A calendar date, returned as `YYYY-MM-DD`."
  def iso_date!(value) do
    case bound!(value) do
      <<_y::binary-size(4), "-", _m::binary-size(2), "-", _d::binary-size(2)>> = date ->
        date

      _other ->
        raise ArgumentError, "date must be YYYY-MM-DD"
    end
  end

  @doc "Normalize one range bound. See `range/3`."
  def bound!(%Date{} = date), do: Date.to_iso8601(date)

  def bound!(%NaiveDateTime{microsecond: {0, _}} = datetime) do
    datetime
    |> NaiveDateTime.truncate(:second)
    |> NaiveDateTime.to_iso8601()
  end

  def bound!(%NaiveDateTime{}) do
    raise ArgumentError, "date must be YYYY-MM-DD or YYYY-MM-DDTHH:MM:SS"
  end

  def bound!(%DateTime{microsecond: {micro, _}}) when micro != 0 do
    raise ArgumentError, "date must be YYYY-MM-DD or YYYY-MM-DDTHH:MM:SS"
  end

  def bound!(%DateTime{} = datetime) do
    utc = DateTime.shift_zone!(datetime, "Etc/UTC")
    wall = utc |> eastern_wall() |> NaiveDateTime.truncate(:second)
    NaiveDateTime.to_iso8601(wall) <> eastern_offset(utc)
  end

  def bound!(value) when is_binary(value) do
    value = String.trim(value)

    cond do
      Regex.match?(@date, value) ->
        case Date.from_iso8601(value) do
          {:ok, _} -> value
          _ -> raise ArgumentError, "date must be YYYY-MM-DD or YYYY-MM-DDTHH:MM:SS"
        end

      Regex.match?(@datetime, value) ->
        case NaiveDateTime.from_iso8601(value) do
          {:ok, _} -> value
          _ -> raise ArgumentError, "date must be YYYY-MM-DD or YYYY-MM-DDTHH:MM:SS"
        end

      true ->
        case DateTime.from_iso8601(value) do
          {:ok, datetime, _offset} -> bound!(datetime)
          _ -> raise ArgumentError, "date must be YYYY-MM-DD or YYYY-MM-DDTHH:MM:SS"
        end
    end
  end

  def bound!(_value) do
    raise ArgumentError, "date must be YYYY-MM-DD or YYYY-MM-DDTHH:MM:SS"
  end

  @doc """
  Join clauses with `AND`. One clause is returned as itself.

  Two or more clauses are parenthesized so an `OR` inside one clause
  stays inside that clause.
  """
  def all(clauses) when is_list(clauses), do: join(clauses, " AND ")

  @doc """
  Join clauses with `OR`. One clause is returned as itself.

  Two or more clauses are parenthesized. See `all/1`.
  """
  def any(clauses) when is_list(clauses), do: join(clauses, " OR ")

  defp join(clauses, operator) do
    case Enum.map(clauses, &clause!/1) do
      [] -> raise ArgumentError, "query is empty"
      [one] -> one
      many -> Enum.map_join(many, operator, &"(#{&1})")
    end
  end

  defp clause!(clause) when is_binary(clause), do: validate_query!(clause)
  defp clause!(_clause), do: raise(ArgumentError, "query must be a string")

  defp bare?(value) do
    String.match?(value, @bare) and value not in @reserved
  end

  defp text!(value) do
    value =
      cond do
        is_binary(value) -> value
        is_atom(value) and not is_nil(value) and not is_boolean(value) -> Atom.to_string(value)
        is_integer(value) -> Integer.to_string(value)
        true -> raise ArgumentError, "value must be text"
      end

    if control?(value), do: raise(ArgumentError, "value contains a control character")

    value = String.trim(value)
    if value == "", do: raise(ArgumentError, "value is empty")
    value
  end

  defp cik_digits!(value) when is_integer(value) and value >= 0 do
    digits = Integer.to_string(value)
    if String.length(digits) > 10, do: raise(ArgumentError, "CIK must be at most 10 digits")
    digits
  end

  defp cik_digits!(value) when is_integer(value) do
    raise ArgumentError, "CIK must be digits"
  end

  defp cik_digits!(value) when is_binary(value) do
    digits = String.trim(value)

    cond do
      digits == "" -> raise ArgumentError, "CIK must be digits"
      not String.match?(digits, ~r/^[0-9]+$/) -> raise ArgumentError, "CIK must be digits"
      String.length(digits) > 10 -> raise ArgumentError, "CIK must be at most 10 digits"
      true -> digits
    end
  end

  defp cik_digits!(_value), do: raise(ArgumentError, "CIK must be digits")

  defp strip_cik_zeros(digits) do
    case String.trim_leading(digits, "0") do
      "" -> "0"
      trimmed -> trimmed
    end
  end

  defp escape_quoted(value) do
    value
    |> String.replace("\\", "\\\\")
    |> String.replace("\"", "\\\"")
  end

  defp escape_bare(value) do
    String.replace(value, @reserved_char, fn char -> "\\" <> char end)
  end

  defp instant!(<<_date::binary-size(10)>> = date, edge) do
    {:ok, date} = Date.from_iso8601(date)
    time = if edge == :upper, do: ~T[23:59:59], else: ~T[00:00:00]
    NaiveDateTime.new!(date, time)
  end

  defp instant!(datetime, _edge) do
    {:ok, datetime} = NaiveDateTime.from_iso8601(datetime)
    datetime
  end

  defp classified!(value, edge) do
    wire = bound!(value)
    utc = utc_instant(value)

    wall =
      case utc do
        %DateTime{} = utc -> utc |> eastern_wall() |> NaiveDateTime.truncate(:second)
        _ -> instant!(wire, edge)
      end

    %{wire: wire, wall: wall, utc: utc}
  end

  defp utc_instant(%DateTime{} = datetime), do: DateTime.shift_zone!(datetime, "Etc/UTC")

  defp utc_instant(value) when is_binary(value) do
    case DateTime.from_iso8601(String.trim(value)) do
      {:ok, datetime, _offset} -> DateTime.shift_zone!(datetime, "Etc/UTC")
      _ -> nil
    end
  end

  defp utc_instant(_value), do: nil

  defp ordered!(%{utc: %DateTime{} = from_utc}, %{utc: %DateTime{} = to_utc}) do
    if DateTime.compare(from_utc, to_utc) == :gt do
      raise ArgumentError, "start is after end"
    end
  end

  defp ordered!(from, to) do
    if NaiveDateTime.compare(from.wall, to.wall) == :gt do
      raise ArgumentError, "start is after end"
    end
  end

  defp balance!(query), do: scan(query, :code, [], true)

  defp scan(<<>>, :quote, _stack, _boundary),
    do: raise(ArgumentError, "query has an unmatched quote")

  defp scan(<<>>, :range_quote, _stack, _boundary),
    do: raise(ArgumentError, "query has an unmatched quote")

  defp scan(<<>>, :regex, _stack, _boundary),
    do: raise(ArgumentError, "query has an unclosed pattern")

  defp scan(<<>>, :range, _stack, _boundary),
    do: raise(ArgumentError, "query has an unmatched bracket")

  defp scan(<<>>, :code, [], _boundary), do: :ok

  defp scan(<<>>, :code, _stack, _boundary),
    do: raise(ArgumentError, "query has an unmatched bracket")

  defp scan(<<"\\", rest::binary>>, mode, stack, _boundary) do
    case rest do
      <<_char::utf8, rest::binary>> -> scan(rest, mode, stack, false)
      <<>> -> raise ArgumentError, "query ends with an escape"
    end
  end

  defp scan(<<"\"", rest::binary>>, :code, stack, _boundary), do: scan(rest, :quote, stack, false)
  defp scan(<<"\"", rest::binary>>, :quote, stack, _boundary), do: scan(rest, :code, stack, true)

  defp scan(<<"\"", rest::binary>>, :range, stack, _boundary),
    do: scan(rest, :range_quote, stack, false)

  defp scan(<<"\"", rest::binary>>, :range_quote, stack, _boundary),
    do: scan(rest, :range, stack, false)

  # A slash starts a regex only at a term boundary, as in `name:/ACME.*/`.
  # A slash inside a token is literal, as in `formTypes.10-K/A`.
  defp scan(<<"/", rest::binary>>, :code, stack, true), do: scan(rest, :regex, stack, false)
  defp scan(<<"/", rest::binary>>, :code, stack, false), do: scan(rest, :code, stack, false)
  defp scan(<<"/", rest::binary>>, :regex, stack, _boundary), do: scan(rest, :code, stack, true)

  defp scan(<<_char::utf8, rest::binary>>, mode, stack, boundary)
       when mode in [:quote, :regex, :range_quote] do
    scan(rest, mode, stack, boundary)
  end

  defp scan(<<"(", rest::binary>>, :code, stack, _boundary),
    do: scan(rest, :code, ["(" | stack], true)

  defp scan(<<")", rest::binary>>, :code, stack, _boundary), do: close_paren(rest, stack)
  defp scan(<<"[", rest::binary>>, :code, stack, _boundary), do: scan(rest, :range, stack, true)
  defp scan(<<"{", rest::binary>>, :code, stack, _boundary), do: scan(rest, :range, stack, true)
  defp scan(<<"]", rest::binary>>, :range, stack, _boundary), do: scan(rest, :code, stack, true)
  defp scan(<<"}", rest::binary>>, :range, stack, _boundary), do: scan(rest, :code, stack, true)

  defp scan(<<"]", _rest::binary>>, :code, _stack, _boundary),
    do: raise(ArgumentError, "query has an unmatched bracket")

  defp scan(<<"}", _rest::binary>>, :code, _stack, _boundary),
    do: raise(ArgumentError, "query has an unmatched bracket")

  defp scan(<<":", rest::binary>>, :code, stack, _boundary), do: scan(rest, :code, stack, true)

  defp scan(<<char::utf8, rest::binary>>, :code, stack, _boundary)
       when char in [?\s, ?\t, ?\n, ?\r] do
    scan(rest, :code, stack, true)
  end

  defp scan(<<_char::utf8, rest::binary>>, :range, stack, _boundary),
    do: scan(rest, :range, stack, false)

  defp scan(<<_char::utf8, rest::binary>>, :code, stack, _boundary),
    do: scan(rest, :code, stack, false)

  defp close_paren(rest, ["(" | stack]), do: scan(rest, :code, stack, true)
  defp close_paren(_rest, _stack), do: raise(ArgumentError, "query has an unmatched bracket")

  defp edges!(query) do
    visible = neutralize(query)

    cond do
      String.match?(visible, ~r/(?:^|#{@token_boundary})(?:AND|OR|NOT)[[:space:]]*$/) or
          String.match?(visible, ~r/(?:^|#{@token_boundary})(?:&&|\|\|)[[:space:]]*$/) ->
        raise ArgumentError, "query ends with a boolean operator"

      String.match?(visible, ~r/^(?:AND|OR)(?:#{@token_boundary}|$)/) or
          String.match?(visible, ~r/^(?:&&|\|\|)/) ->
        raise ArgumentError, "query starts with a boolean operator"

      true ->
        :ok
    end
  end

  defp neutralize(query), do: neutralize(query, "")
  defp neutralize(<<>>, acc), do: acc

  defp neutralize(<<"\\", rest::binary>>, acc) do
    case rest do
      <<_char::utf8, rest::binary>> -> neutralize(rest, acc <> "x")
      <<>> -> acc
    end
  end

  defp neutralize(<<char::utf8, rest::binary>>, acc) do
    neutralize(rest, acc <> <<char::utf8>>)
  end

  defp eastern_wall(%DateTime{} = utc) do
    if utc.year < 1987 do
      raise ArgumentError, "a DateTime before 1987 must be passed as Eastern wall time"
    end

    naive = DateTime.to_naive(utc)
    seconds = if edt_utc?(naive), do: -4 * 3600, else: -5 * 3600
    NaiveDateTime.add(naive, seconds, :second)
  end

  defp eastern_offset(%DateTime{} = utc) do
    if edt_utc?(DateTime.to_naive(utc)), do: "-04:00", else: "-05:00"
  end

  defp edt_utc?(%NaiveDateTime{} = utc) do
    NaiveDateTime.compare(utc, dst_start_utc(utc.year)) != :lt and
      NaiveDateTime.compare(utc, dst_end_utc(utc.year)) == :lt
  end

  # Energy Policy Act boundaries began in 2007. From 1987 through 2006,
  # daylight time ran from the first Sunday in April to the last Sunday in October.
  defp dst_start_utc(year) when year >= 2007 do
    NaiveDateTime.new!(nth_sunday(year, 3, 2), ~T[07:00:00])
  end

  defp dst_start_utc(year) when year >= 1987 do
    NaiveDateTime.new!(nth_sunday(year, 4, 1), ~T[07:00:00])
  end

  defp dst_end_utc(year) when year >= 2007 do
    NaiveDateTime.new!(nth_sunday(year, 11, 1), ~T[06:00:00])
  end

  defp dst_end_utc(year) when year >= 1987 do
    NaiveDateTime.new!(last_sunday(year, 10), ~T[06:00:00])
  end

  defp nth_sunday(year, month, n) do
    first = Date.new!(year, month, 1)
    days_until_sunday = rem(7 - Date.day_of_week(first), 7)
    Date.add(first, days_until_sunday + (n - 1) * 7)
  end

  defp last_sunday(year, month) do
    last = year |> Date.new!(month, 1) |> Date.end_of_month()
    Date.add(last, -rem(Date.day_of_week(last), 7))
  end

  defp trim_trailing_unescaped(query) do
    case String.trim_trailing(query) do
      ^query ->
        query

      trimmed ->
        ws = binary_part(query, byte_size(trimmed), byte_size(query) - byte_size(trimmed))
        keep_escaped_space(trimmed, ws)
    end
  end

  defp keep_escaped_space(body, ws) do
    {first, _rest} = String.split_at(ws, 1)

    if escaped_tail?(body) do
      body <> first
    else
      trim_trailing_unescaped(body)
    end
  end

  defp escaped_tail?(body) do
    case Regex.run(~r/(\\*)$/u, body) do
      [_, slashes] -> rem(String.length(slashes), 2) == 1
      _ -> false
    end
  end

  defp coerce_int!(value, _name) when is_integer(value), do: value

  defp coerce_int!(value, name) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {parsed, ""} -> parsed
      _ -> raise ArgumentError, "#{name} must be an integer"
    end
  end

  defp coerce_int!(_value, name), do: raise(ArgumentError, "#{name} must be an integer")

  defp control?(value), do: String.match?(value, ~r/\p{Cc}/u)

  defp nonnegative!(value, _name) when is_integer(value) and value >= 0, do: value

  defp nonnegative!(_value, name),
    do: raise(ArgumentError, "#{name} must be a non-negative integer")
end
