defmodule SecioEx.InsiderTradingApi do
  require SecioEx.Search

  @moduledoc """
  Insider trading from Forms 3, 4, and 5.

  `POST https://api.sec-api.io/insider-trading`

  The issuer ticker field is `issuer.tradingSymbol`. `net_shares/1` sums
  Table I (non-derivative) acquisitions and dispositions for each reporting
  owner. Derivative rows are left out, and transaction code `F` (shares
  withheld for tax or an exercise price) is left out.
  """

  @doc """
  Search insider transactions.

  ## Examples

      SecioEx.InsiderTradingApi.search("issuer.tradingSymbol:TSLA", api_key: "your_api_key")
  """
  def search(query, opts \\ []) when is_binary(query) do
    SecioEx.Client.dataset("/insider-trading", query, opts,
      size: 50,
      sort: SecioEx.Client.filed_at_desc()
    )
  end

  @doc "Transactions in one issuer, by ticker."
  def by_ticker(ticker, opts \\ []) when is_binary(ticker) do
    search(SecioEx.Lucene.ticker("issuer.tradingSymbol", ticker), opts)
  end

  @doc """
  Sum non-derivative shares acquired and disposed, per reporting owner.

  Accepts one filing, a list of filings, or a search body whose
  `transactions` list holds filings. Only
  `nonDerivativeTable.transactions` is read. Derivative rows and Form 3
  holdings are left out. Transaction code `F` is left out. Every other
  code is counted from `amounts.acquiredDisposedCode`: `A` adds to
  `acquired` and `D` adds to `disposed`. `net` is `acquired` minus
  `disposed`.

  Owners are keyed by `reportingOwner.cik` with leading zeros removed.
  `320193` and `0000320193` are one owner. The name is the first name
  seen for that CIK. A filing with no CIK is keyed by the owner name.
  An owner with no counted transaction is omitted. A share count that
  is not a number is omitted.

  ## Examples

      {:ok, body} = SecioEx.InsiderTradingApi.by_ticker("AAPL")
      SecioEx.InsiderTradingApi.net_shares(body)
  """
  def net_shares(source) do
    {_order, owners} =
      source
      |> filings_of()
      |> Enum.reduce({0, %{}}, &accumulate_filing/2)

    owners
    |> Map.values()
    |> Enum.sort_by(& &1.order)
    |> Enum.map(fn row ->
      row
      |> Map.take([:cik, :name, :acquired, :disposed])
      |> Map.put(:net, row.acquired - row.disposed)
    end)
  end

  defp filings_of(filings) when is_list(filings), do: filings

  defp filings_of(%{} = body) do
    cond do
      Map.has_key?(body, "nonDerivativeTable") or Map.has_key?(body, "reportingOwner") or
          Map.has_key?(body, "documentType") ->
        [body]

      is_list(body["transactions"]) ->
        body["transactions"]

      true ->
        []
    end
  end

  defp filings_of(_source), do: []

  defp accumulate_filing(filing, acc) when is_map(filing) do
    owner = owner_of(filing)
    rows = get_in(filing, ["nonDerivativeTable", "transactions"]) || []

    if owner.key == nil or not is_list(rows) do
      acc
    else
      Enum.reduce(rows, acc, fn row, acc -> add_transaction(acc, owner, row) end)
    end
  end

  defp accumulate_filing(_filing, acc), do: acc

  defp add_transaction(acc, owner, row) when is_map(row) do
    code = row |> get_in(["coding", "code"]) |> code_of()
    side = row |> get_in(["amounts", "acquiredDisposedCode"]) |> code_of()
    shares = get_in(row, ["amounts", "shares"])

    if code == "F" or side not in ["A", "D"] or not is_number(shares) do
      acc
    else
      add_shares(acc, owner, side, shares)
    end
  end

  defp add_transaction(acc, _owner, _row), do: acc

  defp add_shares({order, owners}, owner, side, shares) do
    case Map.get(owners, owner.key) do
      nil ->
        row = %{
          cik: owner.cik,
          name: owner.name,
          acquired: 0,
          disposed: 0,
          order: order
        }

        {order + 1, Map.put(owners, owner.key, bump(row, side, shares))}

      row ->
        row =
          if row.name in [nil, ""] and owner.name not in [nil, ""],
            do: %{row | name: owner.name},
            else: row

        {order, Map.put(owners, owner.key, bump(row, side, shares))}
    end
  end

  defp bump(row, "A", shares), do: %{row | acquired: row.acquired + shares}
  defp bump(row, "D", shares), do: %{row | disposed: row.disposed + shares}

  defp owner_of(filing) do
    owner = filing["reportingOwner"] || %{}
    cik = normalize_cik(owner["cik"])
    name = owner_name(owner["name"])

    key =
      cond do
        is_binary(cik) -> {:cik, cik}
        is_binary(name) -> {:name, name}
        true -> nil
      end

    %{key: key, cik: cik, name: name}
  end

  defp owner_name(name) when is_binary(name) do
    case String.trim(name) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp owner_name(_name), do: nil

  defp normalize_cik(cik) when is_integer(cik) and cik >= 0, do: Integer.to_string(cik)

  defp normalize_cik(cik) when is_binary(cik) do
    case String.trim(cik) |> String.trim_leading("0") do
      "" -> "0"
      trimmed -> if String.match?(trimmed, ~r/^[0-9]+$/), do: trimmed, else: nil
    end
  end

  defp normalize_cik(_cik), do: nil

  defp code_of(value) when is_binary(value) do
    value |> String.trim() |> String.upcase()
  end

  defp code_of(_value), do: ""

  SecioEx.Search.pages()
end
