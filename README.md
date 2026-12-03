# SecioEx

Elixir client for the [sec-api.io](https://sec-api.io) APIs. Version 0.2.1.

## Install

```elixir
def deps do
  [
    {:secio_ex, github: "osintowl/secio_ex", ref: "v0.2.1"}
  ]
end
```

The key is read from `:api_key`, `:api_key_file`, `SEC_API_KEY`, or `~/Desktop/sec.txt`. It is not logged.

## Watch filings from your app

`SecioEx.Watch` opens one live socket and runs every rule against each filing. The stream does not replay filings from before it connected.

`:on` is a function you write. Watch calls it with one filing map when that rule matches. The return value is ignored. The call runs in its own process, so a slow alert does not stall the socket.

```elixir
defmodule MyApp.Alerts do
  def cyber(filing) do
    company = filing["companyName"]
    url = filing["linkToFilingDetails"]
    MyApp.Mailer.send("Cyber 8-K: #{company} #{url}")
  end

  def form4(filing) do
    IO.inspect(filing["accessionNo"], label: "insider filing")
  end
end

children = [
  {SecioEx.Watch,
   rules: [
     [name: :cyber, items: ["1.05"], on: &MyApp.Alerts.cyber/1],
     [name: :insiders, form_types: ["4"], tickers: ["AAPL"], on: &MyApp.Alerts.form4/1]
   ]}
]
```

`:items` matches 8-K item numbers, and only on `8-K` or `8-K/A`. Several items match if any one of them is present. `:min` is a floor on the filing signal: `:low`, `:normal`, `:high`, or `:critical`. Critical means a cybersecurity 8-K (`1.05`), bankruptcy (`1.03`), restatement (`4.02`), delisting (`3.01`), change in control (`5.01`), a late `NT 10-K` / `NT 10-Q` / `NT 20-F`, or Form `25-NSE`. `:form_types`, `:tickers`, and `:ciks` use the same matching as the terminal. `8-K` also matches `8-K/A`.

Leave `:on` off and pass `:subscriber` to receive `{:secio_ex, {:alert, name, filing}}` instead. If the callback raises, that same process receives `{:secio_ex, {:callback_error, name, message}}`.

`SecioEx.Watch.matches?/2` checks a rule against one filing without opening a socket. `SecioEx.Watch.backfill/2` runs that rule through filing search for filings from before the socket connected. Pass `:from_date` and `:to_date` for a range longer than one 10,000-hit window. `:min` is applied to the rows that come back. A rule needs a form type, ticker, CIK, or item.

```elixir
{:ok, filings} =
  SecioEx.Watch.backfill([name: :cyber, items: ["1.05"], min: :critical],
    from_date: "2024-01-01",
    to_date: "2024-01-31"
  )
```

## Live terminal

```bash
mix deps.get
mix secio.monitor
mix secio.monitor --forms 8-K,4 --watch AAPL,MSFT
mix secio.monitor --plain --for 30
```

The key is read from `--api-key-file`, `SEC_API_KEY`, or `~/Desktop/sec.txt`.

Dashboard keys: `q` quit, `a` alerts, `p` pause, `w` watch-only, `j`/`k` scroll, `r` back to live. `--forms`, `--tickers`, and `--ciks` limit what is kept. `--watch` highlights names without hiding the rest.

## Paginate a search

`stream/2` walks a Lucene search until a short page, an exact total, or offset 10,000. `:limit` stops earlier. One query cannot return more than 10,000 hits. Split a longer range by date:

```elixir
{:ok, filings} =
  SecioEx.Pages.all_between(&SecioEx.QueryApi.search/2, "ticker:AAPL",
    from_date: "2024-01-01",
    to_date: "2024-03-31",
    window_days: 31
  )
```

Use `date_field: "releasedAt"` for enforcement actions, litigation releases, and administrative proceedings. Each window still stops at 10,000. Leave that date field out of the query. The library checks the query, then ANDs a range such as `filedAt:[2024-01-01 TO 2024-01-31]`.

`all/2` returns `{:ok, records}`. If a later page fails, it returns `{:error, %{reason: reason, records: records}}` and keeps the rows already fetched. `stream/2` raises `SecioEx.PageError`. The message is the HTTP status.

## Build a Lucene query

sec-api.io search endpoints take a Lucene query string of at most 3,500 characters. `SecioEx.Lucene` builds the string. The ticker, form-type, CIK, name, and date helpers on each API module call it.

```elixir
SecioEx.Lucene.ticker("brk.b")
# ticker:"BRK.B"

SecioEx.Lucene.ticker("ticker", "AAPL")
# ticker:AAPL

SecioEx.Lucene.phrase("formType", "8-K/A")
# formType:"8-K/A"

SecioEx.Lucene.cik("0000320193")
# cik:320193

SecioEx.Lucene.cik("genInfo.regCik", "0000842790")
# genInfo.regCik:0000842790

SecioEx.Lucene.range("filedAt", "2024-01-01", ~D[2024-03-31])
# filedAt:[2024-01-01 TO 2024-03-31]

SecioEx.Lucene.all([
  SecioEx.Lucene.phrase("formType", "10-K"),
  SecioEx.Lucene.ticker("AAPL"),
  SecioEx.Lucene.range("filedAt", "2024-01-01", "2024-03-31")
])
# (formType:"10-K") AND (ticker:AAPL) AND (filedAt:[2024-01-01 TO 2024-03-31])
```

A value made of letters and digits stays bare. A hyphen, dot, slash, space, or the words `AND`, `OR`, `NOT`, and `TO` are quoted. `\\` and `"` inside a quoted value are escaped. `cik`, `issuer.cik`, and `reportingOwner.cik` drop leading zeros, because those indexes store the number that way. `genInfo.regCik` keeps the zeros you pass. A CIK is not padded and cannot be longer than 10 digits. An all-zero CIK is `0`.

A `filedAt` time with no zone is US Eastern. `Lucene.range/3` sends a `Date`, a `NaiveDateTime`, or a timestamp with no zone as written. A `DateTime`, a `Z` timestamp, or a numeric offset such as `-05:00` is converted to Eastern wall time and sent with that offset. That conversion uses US daylight-saving rules from 1987 onward. Pass an earlier instant as Eastern wall time.

`search/2` does not rewrite a query you already wrote. It rejects an empty string, a string longer than 3,500 characters, a control character, an unmatched `"`, `(`, `[`, or `{`, a leading `AND` or `OR`, and a trailing `AND`, `OR`, or `NOT`. A leading `NOT` is kept. `from + size` cannot exceed 10,000. Filing search also rejects `size` above 50.

Full-text helpers quote and escape the same way. `search_exact_phrase/2` quotes the phrase. `search_wildcard/2` escapes one word and adds `*`. `search_any_of/2` quotes each term and joins them with `OR`. `:start_date` and `:end_date` must be `YYYY-MM-DD`.

```elixir
SecioEx.QueryApi.search_by_ticker("BRK.B")
SecioEx.QueryApi.search_form_type("10-K/A")
SecioEx.FullTextSearch.search_exact_phrase("substantial \"doubt\"")
SecioEx.Pages.all_between(&SecioEx.QueryApi.search/2, SecioEx.Lucene.ticker("BRK.B"),
  from_date: "2024-01-01",
  to_date: "2024-03-31"
)
```

Full-text search uses `:page` (100 filings per page, at most 100 pages). N-PORT pages are 10 filings. SRO pages are 100.

## Develop

This project is set up as a dev container (Elixir 1.18, OTP 27). Open the folder in the container. The host file `~/Desktop/sec.txt` is mounted read-only at `~/Desktop/sec.txt`.

This checkout supports Req 0.6.2–0.6.x and 0.7.x. Req 0.5 and 0.6.0 are excluded
because of upstream advisories for [archive decoding](https://github.com/wojtekmach/req/security/advisories/GHSA-655f-mp8p-96gv)
and [multipart header injection](https://github.com/wojtekmach/req/security/advisories/GHSA-px9f-whj3-246m).
The 0.6.2 minimum also allows current Finch releases. Both supported minor
versions use the supervised `SecioEx.Finch` pool.

```bash
mix deps.get
mix hex.outdated
mix hex.audit
mix format --check-formatted
mix test
```

Tests need no SEC API key or external API access. HTTP client tests use a local
loopback server to exercise the production Req/Finch adapter, including retries,
error redaction, authentication, and raw compressed file responses.

Dataset downloads remove HTTP gzip encoding in bounded chunks while preserving
the gzip archive itself. Invalid or truncated HTTP gzip and unsupported HTTP
encodings return an error and remove the partial file. Transfers use no retries
by default; an explicit `max_retries:` restarts an interrupted file from byte zero.

## HTTP APIs

Every call accepts `api_key:` or reads `SEC_API_KEY` / `~/Desktop/sec.txt`. Lucene searches also accept `:from`, `:size`, and `:sort`. `stream/2` and `all/2` page through one 10,000-hit window, as described above.

| Module | What it calls |
| --- | --- |
| `SecioEx.Lucene` | Build and check a Lucene query string |
| `SecioEx.QueryApi` | Filing search. `size` is at most 50 |
| `SecioEx.FullTextSearch` | Full-text search, paged by `:page` |
| `SecioEx.ExtractorApi` | One item from a 10-K, 10-Q, or 8-K. `:type` is `:text`, `:html`, `"text"`, or `"html"` |
| `SecioEx.DownloadApi` | Filing text from `edgar-mirror.sec-api.io`, and PDF. Accepts a path after `/data/` or a full EDGAR URL, including `/ix?doc=` |
| `SecioEx.MappingApi` | CIK, ticker, CUSIP, name |
| `SecioEx.XbrlToJson` | XBRL converted to JSON |
| `SecioEx.XbrlParser` | Read that JSON locally |
| `SecioEx.Form8K` | Structured 8-K search. Parsed objects include `item4_02` and `item5_02`. Item headings use `items:"Item 1.05"` |
| `SecioEx.Form144` | Form 144 proposed sales |
| `SecioEx.FormC` | Form C crowdfunding offerings |
| `SecioEx.Form13` | 13F holdings, 13F cover pages, 13D/13G. Each endpoint has its own `stream` and `all` |
| `SecioEx.FormD` | Form D offerings |
| `SecioEx.FormS1` | S-1 and 424B4 |
| `SecioEx.RegA` | Regulation A search, Form 1-A, 1-K, and 1-Z |
| `SecioEx.InsiderTradingApi` | Forms 3, 4, and 5. `net_shares/1` sums non-derivative acquisitions and dispositions per owner and skips tax withholding |
| `SecioEx.NportDataApi` | Form N-PORT, 10 filings per page |
| `SecioEx.NcenDataApi` | Form N-CEN, 50 filings per page |
| `SecioEx.NpxDataApi` | Form N-PX metadata, plus `voting_records/2` by accession number |
| `SecioEx.InvestmentAdviserAdvApi` | Form ADV firms, people, and schedules. Firm and individual search are paged |
| `SecioEx.ExecutiveCompensationApi` | Compensation by ticker or query |
| `SecioEx.DirectorsApi` | Directors and board members |
| `SecioEx.OutstandingSharesApi` | Public float |
| `SecioEx.SubsidiaryApi` | Exhibit 21 subsidiaries |
| `SecioEx.AaerDatabase` | Accounting and auditing enforcement releases |
| `SecioEx.EnforcementActions` | SEC enforcement actions, sorted by `releasedAt` |
| `SecioEx.LitigationReleases` | SEC litigation releases, sorted by `releasedAt` |
| `SecioEx.AdministrativeProceedings` | SEC administrative proceedings, sorted by `releasedAt` |
| `SecioEx.EdgarEntities` | EDGAR entities, sorted by `cikUpdatedAt` |
| `SecioEx.AuditFees` | Audit fees |
| `SecioEx.IngestionLog` | Daily EDGAR ingestion log, and the archive file index |
| `SecioEx.Datasets` | Bulk dataset index. `download/2` needs `:path` and streams files to disk |
| `SecioEx.SroFilings` | Exchange rule filings, 100 per page |
