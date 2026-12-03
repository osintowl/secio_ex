defmodule SecioEx.FullTextSearch do
  @fulltext_url "https://api.sec-api.io/full-text-search"

  @moduledoc """
  Full-text search of SEC filings.

  `search/2` sends the query text as sec-api.io stores it. The helpers quote
  phrases, escape a one-word wildcard, and join alternatives with `OR`.
  Dates passed as `:start_date` and `:end_date` must be `YYYY-MM-DD`.
  """

  @doc """
  Performs a full-text search across SEC EDGAR filings.

  ## Parameters
    - query: String containing the search term or phrase
    - opts: Keyword list of options
      - form_types: List of form types to search (e.g., ["8-K", "10-K"])
      - start_date: Start date in "YYYY-MM-DD" format
      - end_date: End date in "YYYY-MM-DD" format
      - ciks: List of CIK numbers to search
      - page: Page number for pagination (default: 1)
      - api_key: Your SEC API key

  ## Examples
      iex> SecioEx.FullTextSearch.search("SpaceX", 
        form_types: ["8-K", "10-Q"],
        start_date: "2024-01-01",
        end_date: "2024-03-31",
        api_key: "your_api_key"
      )
      {:ok, %{total: %{value: 86, relation: "eq"}, filings: [...]}}

      # Search with exact phrase
      iex> SecioEx.FullTextSearch.search("\"substantial doubt\"",
        form_types: ["10-K"],
        api_key: "your_api_key"
      )
  """
  def search(query, opts \\ []) when is_binary(query) do
    query = SecioEx.Lucene.validate_query!(query)

    payload =
      %{
        "query" => query
      }
      |> maybe_add_form_types(Keyword.get(opts, :form_types))
      |> maybe_add_dates(
        Keyword.get(opts, :start_date),
        Keyword.get(opts, :end_date)
      )
      |> maybe_add_ciks(Keyword.get(opts, :ciks))
      |> maybe_add_page(Keyword.get(opts, :page))

    SecioEx.Client.post(@fulltext_url, payload, opts)
  end

  @doc """
  Search for one phrase. Quotes and backslashes inside the phrase are escaped.

  ## Examples
      iex> SecioEx.FullTextSearch.search_exact_phrase("substantial doubt",
        api_key: "your_api_key"
      )
  """
  def search_exact_phrase(phrase, opts \\ []) do
    search(SecioEx.Lucene.quoted(phrase), opts)
  end

  @doc """
  Search a one-word prefix. `gas` is sent as `gas*`. A hyphen in the word is escaped.

  ## Examples
      iex> SecioEx.FullTextSearch.search_wildcard("gas",
        api_key: "your_api_key"
      )
  """
  def search_wildcard(term, opts \\ []) do
    search(SecioEx.Lucene.prefix(term), opts)
  end

  @doc """
  Search for any of these phrases. Each phrase is quoted and joined with `OR`.

  ## Examples
      iex> SecioEx.FullTextSearch.search_any_of(["qualified opinion", "except for"],
        api_key: "your_api_key"
      )
  """
  def search_any_of(terms, opts \\ [])

  def search_any_of([], _opts), do: raise(ArgumentError, "query is empty")

  def search_any_of(terms, opts) when is_list(terms) do
    search(terms |> Enum.map(&SecioEx.Lucene.quoted/1) |> Enum.join(" OR "), opts)
  end

  @doc """
  Lazily walk full-text pages.

  Each page holds up to 100 filings. The walk stops after a short page, an
  exact total, or page 100. `:page_size` changes only that fullness check.
  A failed page raises `SecioEx.PageError`.
  """
  def stream(query, opts \\ []) when is_binary(query) do
    SecioEx.Pages.by_page(fn page_opts -> search(query, Keyword.merge(opts, page_opts)) end, opts)
  end

  @doc """
  Collect full-text pages. See `stream/2`.

  A failure after the first page returns
  `{:error, %{reason: reason, page: page, records: records}}`.
  """
  def all(query, opts \\ []) when is_binary(query) do
    SecioEx.Pages.all_by_page(
      fn page_opts -> search(query, Keyword.merge(opts, page_opts)) end,
      opts
    )
  end

  # Private Functions

  defp maybe_add_form_types(payload, nil), do: payload

  defp maybe_add_form_types(payload, form_types) when is_list(form_types) do
    Map.put(payload, "formTypes", form_types)
  end

  defp maybe_add_dates(payload, start_date, end_date) do
    start_date = iso_date(start_date)
    end_date = iso_date(end_date)

    if start_date && end_date && start_date > end_date do
      raise ArgumentError, "start is after end"
    end

    payload
    |> maybe_put("startDate", start_date)
    |> maybe_put("endDate", end_date)
  end

  defp iso_date(nil), do: nil
  defp iso_date(""), do: nil
  defp iso_date(value), do: SecioEx.Lucene.iso_date!(value)

  defp maybe_add_ciks(payload, nil), do: payload

  defp maybe_add_ciks(payload, ciks) when is_list(ciks) do
    Map.put(payload, "ciks", ciks)
  end

  defp maybe_add_page(payload, nil), do: payload

  defp maybe_add_page(payload, page) when is_integer(page) do
    Map.put(payload, "page", to_string(page))
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)
end
