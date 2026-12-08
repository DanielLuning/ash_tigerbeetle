defmodule AshTigerBeetle.Actions.GeneratedActionsTest do
  # The short forms of the eight generic actions on the Generated test resource, against
  # the replica: each sends its TigerBeetle operation, and a needed argument is required.
  use AshTigerBeetle.Test.DataCase, async: true

  import AshTigerBeetle.Test, only: [assert_tigerbeetle_calls: 2]

  alias AshTigerBeetle.{Account, AccountBalance, CreateAccountResult, CreateTransferResult}
  alias AshTigerBeetle.{ID, Transfer}
  alias AshTigerBeetle.Test.Ledger.Generated

  defp run(action, args),
    do: Generated |> Ash.ActionInput.for_action(action, args) |> Ash.run_action()

  test "the eight operations, each with one request" do
    ledger = fresh_ledger()
    [a, b] = for _ <- 1..2, do: ID.generate()
    t = ID.generate()

    assert {:ok, [%CreateAccountResult{id: ^a, status: :created}, %{id: ^b, status: :created}]} =
             assert_tigerbeetle_calls([create_accounts: 1], fn ->
               run(:create_accounts, %{
                 accounts: [
                   %{id: a, ledger: ledger, code: 1, flags: [:history]},
                   %{id: b, ledger: ledger, code: 1}
                 ]
               })
             end)

    assert {:ok, [%CreateTransferResult{id: ^t, status: :created}]} =
             assert_tigerbeetle_calls([create_transfers: 1], fn ->
               run(:create_transfers, %{
                 transfers: [
                   %{
                     id: t,
                     debit_account_id: a,
                     credit_account_id: b,
                     amount: 3,
                     ledger: ledger,
                     code: 1
                   }
                 ]
               })
             end)

    assert {:ok, [%Account{id: ^a}, %Account{id: ^b}]} =
             assert_tigerbeetle_calls([lookup_accounts: 1], fn ->
               run(:lookup_accounts, %{ids: [a, b]})
             end)

    assert {:ok, [%Transfer{id: ^t, amount: 3}]} =
             assert_tigerbeetle_calls([lookup_transfers: 1], fn ->
               run(:lookup_transfers, %{ids: [t]})
             end)

    assert {:ok, [%Transfer{id: ^t}]} =
             assert_tigerbeetle_calls([get_account_transfers: 1], fn ->
               run(:account_transfers, %{account_id: a, limit: 10, flags: [:debits]})
             end)

    assert {:ok, [%AccountBalance{debits_posted: 3}]} =
             assert_tigerbeetle_calls([get_account_balances: 1], fn ->
               run(:account_balances, %{account_id: a, limit: 10, flags: [:debits, :credits]})
             end)

    assert {:ok, [%Account{id: ^a}, %Account{id: ^b}]} =
             assert_tigerbeetle_calls([query_accounts: 1], fn ->
               run(:query_accounts, %{ledger: ledger, limit: 10})
             end)

    assert {:ok, [%Transfer{id: ^t}]} =
             assert_tigerbeetle_calls([query_transfers: 1], fn ->
               run(:query_transfers, %{ledger: ledger, limit: 10})
             end)
  end

  test "a needed argument is required, with no default" do
    for {action, args, missing} <- [
          {:create_transfers, %{}, :transfers},
          {:lookup_accounts, %{}, :ids},
          {:account_transfers, %{limit: 10, flags: [:debits]}, :account_id},
          {:account_transfers, %{account_id: ID.generate(), flags: [:debits]}, :limit},
          {:account_transfers, %{account_id: ID.generate(), limit: 10}, :flags},
          {:query_transfers, %{ledger: 1}, :limit}
        ] do
      assert {:error, %Ash.Error.Invalid{errors: errors}} =
               assert_tigerbeetle_calls([], fn -> run(action, args) end)

      assert Enum.any?(errors, &match?(%Ash.Error.Changes.Required{field: ^missing}, &1)),
             "#{action} without #{missing}: #{inspect(errors)}"
    end
  end

  test "check_empty: false sends no lookup for an empty balance history" do
    ledger = fresh_ledger()
    plain = account!(ledger)
    args = %{account_id: plain, limit: 10, flags: [:debits, :credits]}

    assert {:ok, []} =
             assert_tigerbeetle_calls([get_account_balances: 1], fn ->
               run(:balance_poll, args)
             end)

    assert {:error, _} =
             assert_tigerbeetle_calls([get_account_balances: 1, lookup_accounts: 1], fn ->
               run(:account_balances, args)
             end)
  end

  test "an app default from the do block replaces the generated argument" do
    ledger = fresh_ledger()
    [a, b] = for _ <- 1..2, do: account!(ledger)

    for _ <- 1..12 do
      {:ok, [%{status: :created}]} =
        run(:create_transfers, %{
          transfers: [
            %{
              id: ID.generate(),
              debit_account_id: a,
              credit_account_id: b,
              amount: 1,
              ledger: ledger,
              code: 1
            }
          ]
        })
    end

    assert {:ok, transfers} = run(:recent_transfers, %{account_id: a})
    assert length(transfers) == 10
  end
end
