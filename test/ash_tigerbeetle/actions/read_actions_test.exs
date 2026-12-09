defmodule AshTigerBeetle.Actions.ReadActionsTest do
  # The six read actions on the Wallet test resource: the lookups with one entry for each
  # id, the filter reads with one argument for each field, the check of an empty
  # balance history, and the filter check before the send.
  use AshTigerBeetle.Test.DataCase, async: true

  import AshTigerBeetle.Test, only: [assert_tigerbeetle_calls: 2]

  alias AshTigerBeetle.{Account, AccountBalance, ID, Transfer, Type}
  alias AshTigerBeetle.Error.AccountNotFound
  alias AshTigerBeetle.Test.Ledger.Wallet

  defp run(action, args),
    do: Wallet |> Ash.ActionInput.for_action(action, args) |> Ash.run_action()

  defp transfer!(ledger, from, to, fields \\ %{}) do
    id = ID.generate()

    {:ok, [%{status: :created}]} =
      run(:create_transfers, %{
        transfers: [
          Map.merge(
            %{
              id: id,
              debit_account_id: from,
              credit_account_id: to,
              amount: 1,
              ledger: ledger,
              code: 1
            },
            fields
          )
        ]
      })

    id
  end

  # The InvalidArgument of a refused call, and that the call sent nothing.
  defp refused(action, args) do
    assert {:error, %Ash.Error.Invalid{errors: [%Ash.Error.Changes.InvalidArgument{} = error]}} =
             assert_tigerbeetle_calls([], fn -> run(action, args) end)

    error
  end

  describe "lookup_accounts and lookup_transfers" do
    test "give one entry for each id in order, nil for a missing id, with one request" do
      ledger = fresh_ledger()
      [a, b] = for _ <- 1..2, do: account!(ledger)
      missing = ID.generate()

      assert {:ok, [%Account{id: ^b}, nil, %Account{id: ^a}, %Account{id: ^b}]} =
               assert_tigerbeetle_calls([lookup_accounts: 1], fn ->
                 run(:lookup_accounts, %{ids: [b, missing, a, b]})
               end)

      t = transfer!(ledger, a, b)

      assert {:ok, [nil, %Transfer{id: ^t, debit_account_id: ^a, credit_account_id: ^b}]} =
               assert_tigerbeetle_calls([lookup_transfers: 1], fn ->
                 run(:lookup_transfers, %{ids: [missing, t]})
               end)
    end

    test "an empty list sends no request" do
      assert {:ok, []} = assert_tigerbeetle_calls([], fn -> run(:lookup_accounts, %{ids: []}) end)
    end
  end

  describe "get_account_transfers" do
    test "filters by the declared fields; reversed gives newest first" do
      ledger = fresh_ledger()
      [a, b] = for _ <- 1..2, do: account!(ledger)
      tag = ID.generate()

      first = transfer!(ledger, a, b, %{code: 7, user_data_128: tag})
      second = transfer!(ledger, b, a, %{code: 7, user_data_64: 64})
      _other = transfer!(ledger, a, b, %{code: 8})

      ids = fn {:ok, transfers} -> Enum.map(transfers, & &1.id) end

      assert ids.(run(:account_transfers, %{account_id: a, code: 7})) == [first, second]
      assert ids.(run(:account_transfers, %{account_id: a, code: 7, flags: [:debits]})) == [first]

      assert ids.(
               run(:account_transfers, %{account_id: a, code: 7, flags: [:credits, :reversed]})
             ) ==
               [second]

      assert ids.(run(:account_transfers, %{account_id: a, user_data_128: tag})) == [first]
      assert ids.(run(:account_transfers, %{account_id: a, user_data_64: 64})) == [second]

      assert ids.(
               run(:account_transfers, %{
                 account_id: a,
                 code: 7,
                 flags: [:debits, :credits, :reversed]
               })
             ) ==
               [second, first]

      assert ids.(run(:account_transfers, %{account_id: a, code: 7, limit: 1})) == [first]
    end

    test "a typed code and a flags enum filter as the plain types do" do
      ledger = fresh_ledger()
      [a, b] = for _ <- 1..2, do: account!(ledger)
      t = transfer!(ledger, a, b, %{code: 7})
      transfer!(ledger, b, a, %{code: 7})
      transfer!(ledger, a, b, %{code: 8})

      assert {:ok, [%Transfer{id: ^t}]} = run(:typed_transfers, %{account_id: a, code: 7})
    end

    test "an argument of the app's own works with a preparation that sets account_id" do
      ledger = fresh_ledger()
      from = account!(ledger)

      wallet =
        Wallet
        |> Ash.Changeset.for_create(:open, %{ledger: ledger, deposit: 6, from_account_id: from})
        |> Ash.create!()

      assert {:ok, [%Transfer{id: id, credit_account_id: account_id, amount: 6}]} =
               run(:wallet_transfers, %{wallet_id: wallet.id})

      assert {id, account_id} == {wallet.id, wallet.account_id}
    end

    test "an Account that does not exist gives an empty list, with no check" do
      assert {:ok, []} =
               assert_tigerbeetle_calls([get_account_transfers: 1], fn ->
                 run(:account_transfers, %{account_id: ID.generate()})
               end)
    end

    test "the timestamps select a range, inclusive" do
      ledger = fresh_ledger()
      [a, b] = for _ <- 1..2, do: account!(ledger)
      ids = for _ <- 1..3, do: transfer!(ledger, a, b)
      {:ok, transfers} = run(:account_transfers, %{account_id: a})
      [_t1, t2, t3] = Enum.map(transfers, & &1.timestamp)

      assert {:ok, [%{id: id2}, %{id: id3}]} =
               run(:account_transfers, %{account_id: a, timestamp_min: t2, timestamp_max: t3})

      assert [id2, id3] == Enum.drop(ids, 1)
    end
  end

  describe "get_account_balances" do
    test "gives the balances after each Transfer of an Account with history" do
      ledger = fresh_ledger()
      a = account!(ledger, %TigerBeetlex.AccountFlags{history: true})
      b = account!(ledger)
      transfer!(ledger, a, b, %{amount: 2})
      transfer!(ledger, b, a, %{amount: 5})

      assert {:ok,
              [
                %AccountBalance{debits_posted: 2, credits_posted: 0},
                %AccountBalance{debits_posted: 2, credits_posted: 5}
              ]} =
               assert_tigerbeetle_calls([get_account_balances: 1], fn ->
                 run(:balance_history, %{account_id: a})
               end)
    end

    test "an empty list: one lookup tells a missing Account and no history flag apart" do
      ledger = fresh_ledger()
      plain = account!(ledger)
      history = account!(ledger, %TigerBeetlex.AccountFlags{history: true})
      missing = ID.generate()

      assert {:error, %Ash.Error.Invalid{errors: [%AccountNotFound{} = not_found]}} =
               assert_tigerbeetle_calls([get_account_balances: 1, lookup_accounts: 1], fn ->
                 run(:balance_history, %{account_id: missing})
               end)

      assert not_found.account_id == missing
      assert not_found.field == :account_id

      assert {:error, %Ash.Error.Invalid{errors: [%Ash.Error.Changes.InvalidArgument{} = error]}} =
               run(:balance_history, %{account_id: plain})

      assert error.field == :account_id
      assert error.value == plain
      assert error.message =~ "no history flag"

      # An Account with history and no matching Transfer: a normal empty list.
      assert {:ok, []} =
               assert_tigerbeetle_calls([get_account_balances: 1, lookup_accounts: 1], fn ->
                 run(:balance_history, %{account_id: history})
               end)
    end

    test "with check_empty false an empty list sends no lookup" do
      for id <- [ID.generate(), account!(fresh_ledger())] do
        assert {:ok, []} =
                 assert_tigerbeetle_calls([get_account_balances: 1], fn ->
                   run(:balance_poll, %{account_id: id})
                 end)
      end
    end
  end

  describe "query_accounts and query_transfers" do
    test "find the records by their fields" do
      ledger = fresh_ledger()
      tag = ID.generate()

      {:ok, [%{status: :created}, %{status: :created}, %{status: :created}]} =
        run(:create_accounts, %{
          accounts: [
            %{id: a = ID.generate(), ledger: ledger, code: 3, user_data_128: tag},
            %{id: b = ID.generate(), ledger: ledger, code: 3, user_data_32: 32},
            %{id: ID.generate(), ledger: ledger, code: 4}
          ]
        })

      ids = fn {:ok, records} -> Enum.map(records, & &1.id) end

      assert ids.(run(:find_accounts, %{ledger: ledger, code: 3})) == [a, b]
      assert ids.(run(:find_accounts, %{ledger: ledger, code: 3, flags: [:reversed]})) == [b, a]
      assert ids.(run(:find_accounts, %{user_data_128: tag})) == [a]
      assert ids.(run(:find_accounts, %{ledger: ledger, user_data_32: 32})) == [b]
      assert ids.(run(:find_accounts, %{ledger: ledger, code: 3, limit: 1})) == [a]

      t = transfer!(ledger, a, b, %{code: 9, user_data_64: 6})
      assert {:ok, [%Transfer{id: ^t}]} = run(:find_transfers, %{ledger: ledger, user_data_64: 6})
      assert {:ok, []} = run(:find_transfers, %{ledger: ledger, code: 10})
    end
  end

  describe "the filter check before the send" do
    test "refuses a filter for which TigerBeetle returns nothing" do
      account = ID.generate()

      for {args, field, text} <- [
            {%{limit: 0}, :limit, "from 1 to 8189"},
            {%{limit: nil}, :limit, "from 1 to 8189"},
            {%{limit: 8190}, :limit, "one reply holds at most 8189"},
            {%{flags: []}, :flags, ":debits, :credits or both"},
            {%{flags: [:reversed]}, :flags, ":debits, :credits or both"},
            {%{timestamp_min: 5, timestamp_max: 4}, :timestamp_min, "after timestamp_max"},
            {%{account_id: nil}, :account_id, "is required"},
            {%{account_id: Type.ID.from_integer(0)}, :account_id, "is the id 0"},
            {%{account_id: 0}, :account_id, "is the id 0"},
            {%{account_id: "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF"}, :account_id, "largest id"},
            {%{timestamp_min: 9_223_372_036_854_775_808}, :timestamp_min, "below 2^63"},
            {%{timestamp_max: 9_223_372_036_854_775_808}, :timestamp_max, "below 2^63"}
          ] do
        error = refused(:account_transfers, Map.merge(%{account_id: account}, args))
        assert {error.field, error.message =~ text} == {field, true}
      end
    end

    test "the two ids that no Account has are refused for account_id only" do
      for id <- [Type.ID.from_integer(0), Type.ID.from_integer(2 ** 128 - 1)] do
        error = refused(:balance_history, %{account_id: id})
        assert {error.field, error.value} == {:account_id, id}

        # A lookup answers nil for such an id, as for each id that TigerBeetle does not
        # know, and user_data_128 takes each value.
        assert {:ok, [nil]} = run(:lookup_accounts, %{ids: [id]})
        assert {:ok, _} = run(:find_accounts, %{user_data_128: id, limit: 1})
      end
    end

    test "the error has the value that the caller gave" do
      account = ID.generate()

      for {action, args, field, value} <- [
            {:account_transfers, %{account_id: account, limit: 8190}, :limit, 8190},
            {:account_transfers, %{account_id: account, flags: [:reversed]}, :flags, [:reversed]},
            {:account_transfers, %{account_id: account, timestamp_min: 5, timestamp_max: 4},
             :timestamp_min, 5},
            {:find_accounts, %{code: -1}, :code, -1}
          ] do
        error = refused(action, args)
        assert {error.field, error.value} == {field, value}
        assert Exception.message(error) =~ inspect(value)
      end
    end

    test "refuses an unknown flag and a value out of its field's range" do
      for {action, args, field, text} <- [
            {:account_transfers, %{account_id: ID.generate(), flags: [:debits, :x]}, :flags,
             "unknown flags [:x]"},
            {:find_accounts, %{flags: [:debits]}, :flags, "unknown flags [:debits]"},
            {:find_accounts, %{user_data_32: 4_294_967_296}, :user_data_32, "0 to 4294967295"},
            {:find_accounts, %{code: -1}, :code, "0 to 65535"},
            {:find_transfers, %{timestamp_max: 18_446_744_073_709_551_615}, :timestamp_max,
             "below 2^63"}
          ] do
        error = refused(action, args)
        assert {error.field, error.message =~ text} == {field, true}
      end
    end

    test "the bounds that TigerBeetle accepts are sent and return records" do
      ledger = fresh_ledger()
      [a, b] = for _ <- 1..2, do: account!(ledger)
      ids = for _ <- 1..3, do: transfer!(ledger, a, b)
      {:ok, transfers} = run(:account_transfers, %{account_id: a, limit: 8189})
      assert Enum.map(transfers, & &1.id) == ids
      [t1, t2, t3] = Enum.map(transfers, & &1.timestamp)

      timestamps = fn args ->
        run(:account_transfers, Map.put(args, :account_id, a))
        |> then(fn {:ok, l} -> Enum.map(l, & &1.timestamp) end)
      end

      # A timestamp_min alone, a timestamp_max alone, and the largest bound.
      assert timestamps.(%{timestamp_min: t2}) == [t2, t3]
      assert timestamps.(%{timestamp_max: t2}) == [t1, t2]

      assert timestamps.(%{timestamp_min: t1, timestamp_max: 9_223_372_036_854_775_807}) == [
               t1,
               t2,
               t3
             ]

      # Paging as the docs say: the next page starts at the last timestamp + 1, or, with
      # reversed, ends at the last timestamp - 1.
      assert timestamps.(%{limit: 1}) == [t1]
      assert timestamps.(%{limit: 1, timestamp_min: t1 + 1}) == [t2]
      assert timestamps.(%{limit: 1, flags: [:debits, :credits, :reversed]}) == [t3]

      assert timestamps.(%{
               limit: 1,
               timestamp_max: t3 - 1,
               flags: [:debits, :credits, :reversed]
             }) ==
               [t2]

      assert {:ok, [_ | _]} = run(:find_transfers, %{ledger: ledger, limit: 8189})
    end
  end
end
