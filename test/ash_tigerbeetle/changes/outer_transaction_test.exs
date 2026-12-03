defmodule AshTigerBeetle.Changes.OuterTransactionTest do
  # A documented gap, held by a test so that the guide changes when the behaviour changes
  # (documentation/creating-events.md, "Patterns that are not all-or-nothing").
  #
  # Several creates inside one outer transaction share that database transaction. When a
  # later create fails, the database rolls back every row. TigerBeetle cannot undo an
  # event, so the Transfer of the earlier create stays, with no row.
  use AshTigerBeetle.Test.DataCase, async: true

  alias AshTigerBeetle.Error
  alias AshTigerBeetle.Test.Ledger.Wallet

  defp open(ledger, from) do
    Wallet
    |> Ash.Changeset.for_create(:open, %{ledger: ledger, deposit: 10, from_account_id: from})
    |> Ash.create()
  end

  test "a later create that fails rolls back every row; the earlier Transfer stays" do
    ledger = fresh_ledger()
    from = account!(ledger)
    missing = AshTigerBeetle.ID.generate()
    test = self()

    result =
      Ash.transaction(Wallet, fn ->
        {:ok, first} = open(ledger, from)
        send(test, {:first, first})

        # Ash rolls back the outer transaction itself: this call does not return.
        open(ledger, missing)
        send(test, :second_returned)
      end)

    assert {:error, %{errors: [%Error.CreateTransfer{status: :debit_account_not_found}]}} =
             result

    assert_received {:first, first}
    refute_received :second_returned

    # No row of the two creates is left.
    assert Ash.read!(Wallet) == []

    # The Transfer and the Account of the first create are stored.
    assert %TigerBeetlex.Transfer{amount: 10} = lookup(:transfer, first.id)
    assert %TigerBeetlex.Account{credits_posted: 10} = lookup(:account, first.account_id)
    assert lookup(:account, from).debits_posted == 10
  end
end
