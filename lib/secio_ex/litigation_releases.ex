defmodule SecioEx.LitigationReleases do
  require SecioEx.Search

  @moduledoc """
  SEC litigation releases.

  `POST https://api.sec-api.io/sec-litigation-releases`

  The page size is at most 50. The default sort is `releasedAt` descending.
  A ticker query uses `entities.ticker`.
  """

  @doc """
  Search litigation releases.

  ## Examples

      SecioEx.LitigationReleases.search("entities.ticker:IEP", api_key: "your_api_key")
  """
  def search(query, opts \\ []) when is_binary(query) do
    SecioEx.Client.dataset("/sec-litigation-releases", query, opts,
      size: 50,
      sort: SecioEx.Client.released_at_desc()
    )
  end

  @doc "Releases that name a ticker."
  def by_ticker(ticker, opts \\ []) do
    search(SecioEx.Lucene.ticker("entities.ticker", ticker), opts)
  end

  SecioEx.Search.pages()
end
