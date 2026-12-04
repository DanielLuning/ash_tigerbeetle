defmodule AshTigerBeetle.Changes.ImportedTest do
  # Imported Accounts and Transfers: the flag and the timestamp pass through. Not async: an
  # imported timestamp must be later than the newest object of its kind on the cluster
  # (imported_event_timestamp_must_not_regress), and ExUnit runs sync modules alone, so
  # no other test creates a newer object in between.
  use AshTigerBeetle.Test.DataCase, async: false

  alias AshTigerBeetle.Error
  alias AshTigerBeetle.ID
  alias AshTigerBeetle.Test.Ledger.Wallet

  defp run(action, args),
    do: Wallet |> Ash.ActionInput.for_action(action, args) |> Ash.run_action()

  test "imported Accounts and Transfers keep their timestamps; a batch is all imported or none" do
    ledger = fresh_ledger()

    # The newest Account and Transfer on the cluster now: imported timestamps go after them.
    [x, y] = [account!(ledger), account!(ledger)]
    marker = ID.generate()

    {:ok, [%{timestamp: newest}]} =
      run(:create_transfers, %{
        transfers: [
          %{
            id: marker,
            debit_account_id: x,
            credit_account_id: y,
            amount: 1,
            ledger: ledger,
            code: 1
          }
        ]
      })

    [t1, t2, t3] = [newest + 1, newest + 2, newest + 3]
    [a, b, t] = [ID.generate(), ID.generate(), ID.generate()]

    assert {:ok, [%{timestamp: ^t1}, %{timestamp: ^t2}]} =
             run(:create_accounts, %{
               accounts: [
                 %{id: a, ledger: ledger, code: 1, flags: [:imported], timestamp: t1},
                 %{id: b, ledger: ledger, code: 1, flags: [:imported], timestamp: t2}
               ]
             })

    assert {:ok, [%{timestamp: ^t3}]} =
             run(:create_transfers, %{
               transfers: [
                 %{
                   id: t,
                   debit_account_id: a,
                   credit_account_id: b,
                   amount: 4,
                   ledger: ledger,
                   code: 1,
                   flags: [:imported],
                   timestamp: t3
                 }
               ]
             })

    assert lookup(:transfer, t).timestamp == t3

    assert {:ok, results} =
             run(:create_transfers, %{
               transfers: [
                 %{
                   id: ID.generate(),
                   debit_account_id: a,
                   credit_account_id: b,
                   amount: 1,
                   ledger: ledger,
                   code: 1
                 },
                 %{
                   id: ID.generate(),
                   debit_account_id: a,
                   credit_account_id: b,
                   amount: 1,
                   ledger: ledger,
                   code: 1,
                   flags: [:imported],
                   timestamp: t3 + 1
                 }
               ]
             })

    [error] = refusals(results)

    assert %Error.CreateTransfer{status: :imported_event_not_expected, index: 1, fields: [:flags]} =
             error
  end
end
