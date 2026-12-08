defmodule AshTigerBeetle.FreshLedgerTest do
  # fresh_ledger/0 of the test helper: a ledger that the replica has no Account on.
  use AshTigerBeetle.Test.DataCase, async: true

  test "a ledger with an Account is used; a fresh ledger is not" do
    ledger = fresh_ledger()
    assert unused_ledger?(ledger)

    account!(ledger)
    refute unused_ledger?(ledger)
  end

  test "a run never gives the same ledger twice" do
    ledgers = for _ <- 1..50, do: fresh_ledger()
    assert length(Enum.uniq(ledgers)) == 50
  end
end
