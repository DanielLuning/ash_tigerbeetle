defmodule AshTigerBeetle.Actions.OtherDataLayersTest do
  # A resource with no Transfer change and no Account change takes any data layer: a
  # resource with no data layer sends and reads through the generic actions, and a row on
  # the ETS data layer reads its Account through the Account calculation.
  use AshTigerBeetle.Test.DataCase, async: true

  import AshTigerBeetle.Test, only: [assert_tigerbeetle_calls: 2]

  alias AshTigerBeetle.{Account, CreateAccountResult, CreateTransferResult, ID}
  alias AshTigerBeetle.Test.Ledger.{Bare, Cached}

  defp run(action, args),
    do: Bare |> Ash.ActionInput.for_action(action, args) |> Ash.run_action()

  test "a resource with no data layer creates, sends and looks up through generic actions" do
    ledger = fresh_ledger()
    [a, b] = for _ <- 1..2, do: ID.generate()
    t = ID.generate()

    assert {:ok, [%CreateAccountResult{status: :created}, %CreateAccountResult{status: :created}]} =
             assert_tigerbeetle_calls([create_accounts: 1], fn ->
               run(:create_accounts, %{
                 accounts: [%{id: a, ledger: ledger, code: 1}, %{id: b, ledger: ledger, code: 1}]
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
                     amount: 5,
                     ledger: ledger,
                     code: 1
                   }
                 ]
               })
             end)

    assert {:ok, [%Account{id: ^a, debits_posted: 5}, %Account{id: ^b, credits_posted: 5}]} =
             assert_tigerbeetle_calls([lookup_accounts: 1], fn ->
               run(:lookup_accounts, %{ids: [a, b]})
             end)
  end

  test "a row on the ETS data layer reads its Account through the Account calculation" do
    account = account!(fresh_ledger())

    row = Ash.create!(Cached, %{account_id: account})

    assert %Account{id: ^account} =
             assert_tigerbeetle_calls([lookup_accounts: 1], fn ->
               Ash.load!(row, :account).account
             end)
  end

  test "a TigerBeetle aggregate over the ETS data layer sums the Accounts of the children" do
    ledger = fresh_ledger()
    [a, b, c] = for _ <- 1..3, do: account!(ledger)
    parent = Ash.create!(Cached, %{account_id: a})

    for child <- [b, c], do: Ash.create!(Cached, %{account_id: child, parent_id: parent.id})

    {:ok, [%{status: :created}]} =
      AshTigerBeetle.Client.create_transfers([
        %TigerBeetlex.Transfer{
          id: AshTigerBeetle.Type.ID.to_wire(ID.generate()),
          debit_account_id: AshTigerBeetle.Type.ID.to_wire(a),
          credit_account_id: AshTigerBeetle.Type.ID.to_wire(b),
          amount: 7,
          ledger: ledger,
          code: 1
        }
      ])

    assert Ash.load!(parent, :children_credits).children_credits == 7
  end

  # Erlang term order compares the fields of a struct in the order of their names: for a
  # DateTime the day comes before the month and the year, so 31 January would be after
  # 1 February. The aggregate must compare as Ash does.
  test "a sort, a min and a max by a time compare the times, not the fields of the struct" do
    ledger = fresh_ledger()
    [bank, older, newer, empty] = for _ <- 1..4, do: account!(ledger)
    parent = Ash.create!(Cached, %{account_id: bank})

    january = ~U[2026-01-31 10:00:00.000000Z]
    february = ~U[2026-02-01 09:00:00.000000Z]
    march = ~U[2026-03-15 00:00:00.000000Z]

    for {account, at, amount} <- [{newer, february, 2}, {older, january, 1}, {empty, march, 0}] do
      Ash.create!(Cached, %{account_id: account, parent_id: parent.id, opened_at: at})

      if amount > 0 do
        {:ok, [%{status: :created}]} =
          AshTigerBeetle.Client.create_transfers([
            %TigerBeetlex.Transfer{
              id: AshTigerBeetle.Type.ID.to_wire(ID.generate()),
              debit_account_id: AshTigerBeetle.Type.ID.to_wire(bank),
              credit_account_id: AshTigerBeetle.Type.ID.to_wire(account),
              amount: amount,
              ledger: ledger,
              code: 1
            }
          ])
      end
    end

    loaded =
      Ash.load!(parent, [
        :newest_child_credits,
        :children_credits_by_time,
        :last_funded_at,
        :first_funded_at
      ])

    assert loaded.newest_child_credits == 0
    assert loaded.children_credits_by_time == [1, 2, 0]
    # The child of March has no credits, so the filter leaves it out.
    assert loaded.last_funded_at == february
    assert loaded.first_funded_at == january
  end
end
