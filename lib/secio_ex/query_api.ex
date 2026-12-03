defmodule SecioEx.QueryApi do
  require SecioEx.Search

  @queryapi_url "https://api.sec-api.io"

  @moduledoc """
  Filing search against `https://api.sec-api.io`.

  Pass a finished Lucene string to `search/2`, or build one with
  `SecioEx.Lucene`. The helpers quote form types, tickers, and date bounds.
  `size` defaults to 50 and cannot be higher. One query still stops at
  10,000 hits. Use `SecioEx.Pages.all_between/3` for a longer date range.
  """

  @max_size 50

  @doc """
  Search EDGAR filing metadata.

  `query` is Lucene. See `SecioEx.Lucene.validate_query!/1` for what is
  rejected before the request is sent.

  ## Options
    - `:from` — offset, default 0. An integer or a digit string.
      `from + size` cannot exceed 10,000.
    - `:size` — page size, default 50, maximum 50. An integer or a digit string.
    - `:sort` — default `filedAt` descending.
    - `:api_key` — overrides `SEC_API_KEY` and `~/Desktop/sec.txt`.

  ## Examples

      SecioEx.QueryApi.search("formType:\\"10-Q\\"", api_key: "your_api_key")
      SecioEx.QueryApi.search(SecioEx.Lucene.ticker("brk.b"))
  """
  def search(query, opts \\ []) when is_binary(query) do
    size = page_size!(Keyword.get(opts, :size, @max_size))
    {from, size} = SecioEx.Lucene.window!(Keyword.get(opts, :from, 0), size)
    opts = opts |> Keyword.put(:from, from) |> Keyword.put(:size, size)

    SecioEx.Client.dataset(@queryapi_url, query, opts,
      from: 0,
      size: @max_size,
      sort: [%{"filedAt" => %{"order" => "desc"}}]
    )
  end

  @doc """
  Filings of one form type. `8-K/A` is sent as `formType:"8-K/A"`.

  ## Examples
      iex> SecioEx.QueryApi.search_form_type("10-K", api_key: "your_api_key")
      {:ok, %{"total" => %{"value" => 10000, "relation" => "gte"}, "filings" => [...]}}
  """
  def search_form_type(form_type, opts \\ []) do
    search(SecioEx.Lucene.phrase("formType", form_type), opts)
  end

  @doc """
  Filings for one ticker. `BRK.B` is sent as `ticker:"BRK.B"`. `AAPL` stays bare.

  ## Examples
      iex> SecioEx.QueryApi.search_by_ticker("AAPL", api_key: "your_api_key")
      {:ok, %{"total" => %{"value" => 5000, "relation" => "eq"}, "filings" => [...]}}
  """
  def search_by_ticker(ticker, opts \\ []) do
    search(SecioEx.Lucene.ticker(ticker), opts)
  end

  @doc """
  Filings in an inclusive `filedAt` range. Bounds are `YYYY-MM-DD` or
  `YYYY-MM-DDTHH:MM:SS`. A time with no zone is US Eastern and is sent as
  written. A `DateTime`, a `Z` timestamp, or a numeric offset is converted
  to US Eastern and sent with that offset.

  ## Examples
      iex> SecioEx.QueryApi.search_by_date_range("2024-01-01", "2024-01-31", api_key: "your_api_key")
      {:ok, %{"total" => %{"value" => 3000, "relation" => "eq"}, "filings" => [...]}}
  """
  def search_by_date_range(start_date, end_date, opts \\ []) do
    search(SecioEx.Lucene.range("filedAt", start_date, end_date), opts)
  end

  defp page_size!(size) when is_integer(size), do: capped_size!(size)

  defp page_size!(size) when is_binary(size) do
    case Integer.parse(String.trim(size)) do
      {parsed, ""} -> capped_size!(parsed)
      _ -> raise ArgumentError, "size must be an integer"
    end
  end

  defp page_size!(_size), do: raise(ArgumentError, "size must be an integer")

  defp capped_size!(size) when size > @max_size do
    raise ArgumentError, "size cannot exceed #{@max_size}"
  end

  defp capped_size!(size), do: size

  SecioEx.Search.pages()
end
