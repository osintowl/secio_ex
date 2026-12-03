defmodule SecioEx.InsiderTradingTest do
  use ExUnit.Case, async: true

  test "net_shares sums non-derivative acquisitions and dispositions per owner" do
    cook = %{
      "documentType" => "4",
      "reportingOwner" => %{"cik" => "0000320193", "name" => "Cook Timothy D"},
      "nonDerivativeTable" => %{
        "transactions" => [
          txn("P", "A", 1_000),
          txn("S", "D", 250),
          txn("F", "D", 100),
          txn("P", "A", "10")
        ],
        "holdings" => [holding(99_999)]
      },
      "derivativeTable" => %{
        "transactions" => [txn("M", "A", 5_000), txn("F", "D", 80)]
      }
    }

    cook_later = %{
      "documentType" => "4",
      "reportingOwner" => %{"cik" => "320193", "name" => "Cook Timothy D"},
      "nonDerivativeTable" => %{"transactions" => [txn("P", "A", 10)]}
    }

    apollo = %{
      "documentType" => "4",
      "reportingOwner" => %{"cik" => "1449433", "name" => "Apollo Management Holdings GP, LLC"},
      "nonDerivativeTable" => %{
        "transactions" => [txn("A", "A", 500), txn("J", "D", 50)],
        "holdings" => [holding(40_000_000)]
      }
    }

    withheld = %{
      "documentType" => "4",
      "reportingOwner" => %{"cik" => "0000000000", "name" => "Withholding Only"},
      "nonDerivativeTable" => %{"transactions" => [txn("F", "D", 40)]}
    }

    assert SecioEx.InsiderTradingApi.net_shares(%{
             "transactions" => [cook, apollo, cook_later, withheld]
           }) == [
             %{cik: "320193", name: "Cook Timothy D", acquired: 1_010, disposed: 250, net: 760},
             %{
               cik: "1449433",
               name: "Apollo Management Holdings GP, LLC",
               acquired: 500,
               disposed: 50,
               net: 450
             }
           ]

    assert SecioEx.InsiderTradingApi.net_shares(cook) == [
             %{cik: "320193", name: "Cook Timothy D", acquired: 1_000, disposed: 250, net: 750}
           ]
  end

  test "holdings and a filing with no counted trades add no owner" do
    form3 = %{
      "documentType" => "3",
      "reportingOwner" => %{"cik" => "2063597", "name" => "Erwin John Thomas"},
      "nonDerivativeTable" => %{"holdings" => [holding(33_156)]}
    }

    assert SecioEx.InsiderTradingApi.net_shares(form3) == []
    assert SecioEx.InsiderTradingApi.net_shares([]) == []
    assert SecioEx.InsiderTradingApi.net_shares(%{}) == []
  end

  test "a filing with no CIK is keyed by the reporting owner name" do
    filing = %{
      "reportingOwner" => %{"name" => "  Ada Lovelace  "},
      "nonDerivativeTable" => %{"transactions" => [txn("G", "A", 2.5), txn("G", "D", 0.5)]}
    }

    assert SecioEx.InsiderTradingApi.net_shares([filing, filing]) == [
             %{cik: nil, name: "Ada Lovelace", acquired: 5.0, disposed: 1.0, net: 4.0}
           ]
  end

  defp txn(code, side, shares) do
    %{
      "coding" => %{"code" => code},
      "amounts" => %{"shares" => shares, "acquiredDisposedCode" => side}
    }
  end

  defp holding(shares) do
    %{"postTransactionAmounts" => %{"sharesOwnedFollowingTransaction" => shares}}
  end
end
