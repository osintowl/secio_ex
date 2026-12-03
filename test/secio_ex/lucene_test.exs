defmodule SecioEx.LuceneTest do
  use ExUnit.Case, async: true

  alias SecioEx.Lucene

  test "plain words stay bare and operators are quoted" do
    assert Lucene.ticker("aapl") == "ticker:AAPL"
    assert Lucene.ticker("entities.ticker", "brk.b") == ~s(entities.ticker:"BRK.B")
    assert Lucene.ticker("issuer.tradingSymbol", "brk-b") == ~s(issuer.tradingSymbol:"BRK-B")
    assert Lucene.phrase("formType", "8-K/A") == ~s(formType:"8-K/A")
    assert Lucene.phrase("formType", "10-K") == ~s(formType:"10-K")
    assert Lucene.term("tags", "AND") == ~s(tags:"AND")
    assert Lucene.term("formTypes.4", "true") == "formTypes.4:true"
    assert Lucene.term("formTypes.10-K", "true") == "formTypes.10-K:true"

    assert SecioEx.Client.phrase("periodOfReport", ~D[2024-01-01]) ==
             ~s(periodOfReport:"2024-01-01")

    assert SecioEx.Client.phrase("shellCompany", true) == ~s(shellCompany:"true")
    assert Lucene.phrase("directors.name", "Ann Lee") == ~s(directors.name:"Ann Lee")
    assert Lucene.phrase("companyName", "Foo \"Bar\"") == ~s(companyName:"Foo \\"Bar\\"")
    assert Lucene.phrase("tags", "a\\b") == ~s(tags:"a\\\\b")
  end

  test "filing and insider CIKs drop leading zeros, and N-PORT keeps them" do
    assert Lucene.cik(320_193) == "cik:320193"
    assert Lucene.cik("0000320193") == "cik:320193"
    assert Lucene.cik(0) == "cik:0"
    assert Lucene.cik("0000000000") == "cik:0"
    assert Lucene.cik("issuer.cik", "0000320193") == "issuer.cik:320193"
    assert Lucene.cik("reportingOwner.cik", "0001449433") == "reportingOwner.cik:1449433"
    assert Lucene.cik("genInfo.regCik", "0000842790") == "genInfo.regCik:0000842790"
    assert Lucene.cik("genInfo.regCik", 842_790) == "genInfo.regCik:842790"
    assert Lucene.cik("series.cik", "0000123") == "series.cik:0000123"

    assert Lucene.cik("  320193  ") == "cik:320193"
    assert_raise ArgumentError, ~r/digits/, fn -> Lucene.cik("32 0193") end
    assert_raise ArgumentError, ~r/digits/, fn -> Lucene.cik("320193abc") end
    assert_raise ArgumentError, ~r/10 digits/, fn -> Lucene.cik("12345678901") end
    assert_raise ArgumentError, ~r/digits/, fn -> Lucene.cik(-1) end
  end

  test "ranges accept dates and reject an inverted window" do
    assert Lucene.range("filedAt", "2024-01-01", "2024-01-31") ==
             "filedAt:[2024-01-01 TO 2024-01-31]"

    assert Lucene.range("filedAt", ~D[2024-01-01], ~U[2024-01-01 15:04:05Z]) ==
             "filedAt:[2024-01-01 TO 2024-01-01T10:04:05-05:00]"

    assert Lucene.range("filedAt", ~D[2024-07-01], ~U[2024-07-01 15:00:00Z]) ==
             "filedAt:[2024-07-01 TO 2024-07-01T11:00:00-04:00]"

    assert Lucene.range("filedAt", "2024-01-31T15:00:00", "2024-01-31") ==
             "filedAt:[2024-01-31T15:00:00 TO 2024-01-31]"

    assert Lucene.bound!("2024-01-01T15:04:05Z") == "2024-01-01T10:04:05-05:00"
    assert Lucene.bound!("2022-12-05T16:00:20-05:00") == "2022-12-05T16:00:20-05:00"
    assert Lucene.bound!("2022-12-05T16:00:20-08:00") == "2022-12-05T19:00:20-05:00"
    assert Lucene.bound!(~N[2024-01-01 15:04:05]) == "2024-01-01T15:04:05"
    assert Lucene.bound!(~U[2024-03-10 06:59:59Z]) == "2024-03-10T01:59:59-05:00"
    assert Lucene.bound!(~U[2024-03-10 07:00:00Z]) == "2024-03-10T03:00:00-04:00"
    assert Lucene.bound!(~U[2024-11-03 05:59:59Z]) == "2024-11-03T01:59:59-04:00"
    assert Lucene.bound!(~U[2024-11-03 06:00:00Z]) == "2024-11-03T01:00:00-05:00"
    assert Lucene.bound!("2006-03-15T12:00:00Z") == "2006-03-15T07:00:00-05:00"
    assert Lucene.bound!("2006-07-15T12:00:00Z") == "2006-07-15T08:00:00-04:00"
    assert Lucene.bound!(~U[2024-01-01 15:04:05.000Z]) == "2024-01-01T10:04:05-05:00"

    assert Lucene.range("filedAt", ~U[2024-11-03 05:15:00Z], ~U[2024-11-03 06:45:00Z]) ==
             "filedAt:[2024-11-03T01:15:00-04:00 TO 2024-11-03T01:45:00-05:00]"

    assert Lucene.range("filedAt", ~U[2024-11-03 06:00:00Z], ~U[2024-11-03 07:00:00Z]) ==
             "filedAt:[2024-11-03T01:00:00-05:00 TO 2024-11-03T02:00:00-05:00]"

    assert Lucene.bound!(%DateTime{
             year: 2024,
             month: 1,
             day: 1,
             hour: 12,
             minute: 0,
             second: 0,
             microsecond: {0, 0},
             time_zone: "America/New_York",
             zone_abbr: "EST",
             utc_offset: -18_000,
             std_offset: 0
           }) == "2024-01-01T12:00:00-05:00"

    assert Lucene.iso_date!("2024-03-31") == "2024-03-31"

    assert_raise ArgumentError, ~r/start is after end/, fn ->
      Lucene.range("filedAt", "2024-02-01", "2024-01-01")
    end

    assert_raise ArgumentError, ~r/YYYY-MM-DD/, fn ->
      Lucene.range("filedAt", "Jan 1", "2024-01-31")
    end

    assert_raise ArgumentError, ~r/YYYY-MM-DD/, fn ->
      Lucene.range("filedAt", "2024-01-01] OR ticker:AAPL", "2024-01-31")
    end

    assert_raise ArgumentError, ~r/1987/, fn ->
      Lucene.bound!("1986-07-01T12:00:00Z")
    end

    assert Lucene.range("filedAt", ~U[2024-11-03 05:45:00Z], ~U[2024-11-03 06:15:00Z]) ==
             "filedAt:[2024-11-03T01:45:00-04:00 TO 2024-11-03T01:15:00-05:00]"

    assert_raise ArgumentError, ~r/start is after end/, fn ->
      Lucene.range("filedAt", ~U[2024-11-03 06:15:00Z], ~U[2024-11-03 05:45:00Z])
    end
  end

  test "clauses are joined without letting OR escape a later AND" do
    assert Lucene.all([
             Lucene.any([
               Lucene.phrase("formType", "10-K"),
               Lucene.phrase("formType", "10-Q")
             ]),
             Lucene.ticker("AAPL")
           ]) ==
             ~s|((formType:"10-K") OR (formType:"10-Q")) AND (ticker:AAPL)|

    assert Lucene.all(["ticker:AAPL OR(ticker:MSFT)", "cik:123"]) ==
             "(ticker:AAPL OR(ticker:MSFT)) AND (cik:123)"

    assert Lucene.prefix("gas") == "gas*"
    assert Lucene.prefix("oil-gas") == "oil\\-gas*"
    assert Lucene.quoted("substantial \"doubt\"") == ~s("substantial \\"doubt\\"")
  end

  test "finished queries and page windows are rejected before a request" do
    assert Lucene.validate_query!("  ticker:AAPL  ") == "ticker:AAPL"
    assert Lucene.validate_query!(~s(formType:"10-K" AND NOT formType:"10-K/A"))
    assert Lucene.validate_query!(~s("qualified opinion" OR "except for"))
    assert Lucene.validate_query!(~s(items:"Item 1.05"))
    assert Lucene.validate_query!("id:*")
    assert Lucene.validate_query!("filedAt:[2024-01-01 TO 2024-02-01}")
    assert Lucene.validate_query!("formType:[10-K TO 10-K/A]")
    assert Lucene.validate_query!(~s|companyName:["A] Corp" TO "Z Corp"]|)
    assert Lucene.validate_query!("companyName:/ACME[(].*/")
    assert Lucene.validate_query!("formTypes.10-K/A:true") == "formTypes.10-K/A:true"
    assert Lucene.validate_query!("and/or") == "and/or"
    assert Lucene.validate_query!("companyName:ACME\\ ") == "companyName:ACME\\ "
    assert Lucene.validate_query!(~S"companyName:MADE\ IN\ OR")
    assert Lucene.prefix("OR") == "OR*"
    assert Lucene.validate_query!(Lucene.prefix("OR"))

    assert_raise ArgumentError, ~r/empty/, fn -> Lucene.validate_query!("  ") end

    assert_raise ArgumentError, ~r/unmatched quote/, fn ->
      Lucene.validate_query!("ticker:\"AAPL")
    end

    assert_raise ArgumentError, ~r/unmatched bracket/, fn ->
      Lucene.validate_query!("ticker:(AAPL")
    end

    assert_raise ArgumentError, ~r/ends with/, fn ->
      Lucene.validate_query!("ticker:AAPL AND")
    end

    assert_raise ArgumentError, ~r/starts with/, fn ->
      Lucene.validate_query!("AND ticker:AAPL")
    end

    assert_raise ArgumentError, ~r/starts with/, fn ->
      Lucene.validate_query!("|| ticker:AAPL")
    end

    assert_raise ArgumentError, ~r/starts with/, fn ->
      Lucene.validate_query!("AND(ticker:AAPL)")
    end

    assert_raise ArgumentError, ~r/starts with/, fn ->
      Lucene.validate_query!(~s|OR"phrase"|)
    end

    assert_raise ArgumentError, ~r/ends with/, fn ->
      Lucene.validate_query!(~s|ticker:"AAPL"AND|)
    end

    assert_raise ArgumentError, ~r/ends with/, fn ->
      Lucene.validate_query!("filedAt:[2024-01-01 TO 2024-01-31]AND")
    end

    assert_raise ArgumentError, ~r/unmatched bracket/, fn ->
      Lucene.validate_query!("ticker:AAPL]")
    end

    assert_raise ArgumentError, ~r/unmatched bracket/, fn ->
      Lucene.validate_query!("filedAt:[2024-01-01 TO 2024-01-31]]")
    end

    assert_raise ArgumentError, ~r/control character/, fn ->
      Lucene.validate_query!("\fticker:AAPL")
    end

    assert_raise ArgumentError, ~r/control character/, fn ->
      Lucene.validate_query!("ticker:AAPL" <> <<0x85::utf8>>)
    end

    assert_raise ArgumentError, ~r/YYYY-MM-DD/, fn ->
      Lucene.range("filedAt", ~N[2024-01-01 12:00:00.900], ~N[2024-01-01 12:00:00.100])
    end

    assert_raise ArgumentError, ~r/one word/, fn ->
      Lucene.prefix("oil\u3000gas")
    end

    assert_raise ArgumentError, ~r/3500/, fn ->
      Lucene.validate_query!(String.duplicate("a", 3501))
    end

    assert Lucene.window!(0, 50) == {0, 50}
    assert Lucene.window!(0, 0) == {0, 0}
    assert Lucene.window!("0", "50") == {0, 50}
    assert Lucene.window!(9900, 100) == {9900, 100}

    assert_raise ArgumentError, ~r/integer/, fn -> Lucene.window!("0", "50x") end

    assert_raise ArgumentError, ~r/10000/, fn -> Lucene.window!(9951, 50) end
    assert_raise ArgumentError, ~r/non-negative/, fn -> Lucene.window!(-1, 50) end
    assert_raise ArgumentError, ~r/invalid Lucene field/, fn -> Lucene.field!("filedAt.") end
    assert_raise ArgumentError, ~r/empty/, fn -> Lucene.ticker("  ") end
    assert_raise ArgumentError, ~r/one word/, fn -> Lucene.prefix("gas price") end
  end
end
