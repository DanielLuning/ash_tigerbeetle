defmodule AshTigerBeetle.Changes.ListSourceTest do
  # S2.1: a list argument of AshTigerBeetle.Transfer or AshTigerBeetle.Account typed structs
  # as the events of a change (design.md section 4.1, item 4; section 4.2, item 5).
  use AshTigerBeetle.Test.DataCase, async: true

  import AshTigerBeetle.Test,
    only: [assert_tigerbeetle_calls: 2, refute_transfer: 1, refute_account: 1]

  alias AshTigerBeetle.Error
  alias AshTigerBeetle.CreateTransferResult
  alias AshTigerBeetle.ID
  alias AshTigerBeetle.Test.Ledger.Wallet

  defp fund_many(ledger, transfers) do
    Wallet
    |> Ash.Changeset.for_create(:fund_many, %{ledger: ledger, deposit: 0, transfers: transfers})
    |> Ash.create()
  end

  defp transfer(ledger, from, to, amount, extra \\ []) do
    Map.merge(
      %{
        id: ID.generate(),
        debit_account_id: from,
        credit_account_id: to,
        amount: amount,
        ledger: ledger,
        code: 1
      },
      Map.new(extra)
    )
  end

  test "every element becomes a Transfer, in one request, in list order" do
    ledger = fresh_ledger()
    [a, b, c] = for _ <- 1..3, do: account!(ledger)
    t1 = transfer(ledger, a, b, 5, user_data_64: 9, flags: [:linked])
    t2 = AshTigerBeetle.Transfer.new!(transfer(ledger, b, c, 2))

    result =
      assert_tigerbeetle_calls([create_transfers: 1], fn -> fund_many(ledger, [t1, t2]) end)

    assert {:ok, wallet} = result

    assert [
             %CreateTransferResult{id: id1, status: :created},
             %CreateTransferResult{id: id2, status: :created}
           ] = wallet.__metadata__.tigerbeetle_transfers

    assert {id1, id2} == {t1.id, t2.id}
    assert lookup(:transfer, t1.id).user_data_64 == 9
    assert lookup(:account, c).credits_posted == 2
  end

  test "a refused element names its index and path, and the row rolls back" do
    ledger = fresh_ledger()
    [a, b] = for _ <- 1..2, do: account!(ledger)
    # A row action sends several Transfers only as one linked chain (research-6je.43).
    good = transfer(ledger, a, b, 1, flags: [:linked])
    bad = transfer(ledger, ID.generate(), b, 1)

    assert {:error, %Ash.Error.Invalid{errors: [error]}} = fund_many(ledger, [good, bad])

    assert %Error.CreateTransfer{
             status: :debit_account_not_found,
             index: 1,
             fields: [:debit_account_id],
             path: [:transfers, 1],
             chain: 0..1
           } = error

    assert Ash.read!(Wallet) == []
    # One chain: nothing of it is stored, so nothing stays behind the rolled-back row.
    refute_transfer(good.id)
  end

  test "linked elements are all-or-nothing" do
    ledger = fresh_ledger()
    [a, b] = for _ <- 1..2, do: account!(ledger)
    first = transfer(ledger, a, b, 1, flags: [:linked])
    bad = transfer(ledger, ID.generate(), b, 1)

    assert {:error, %Ash.Error.Invalid{errors: errors}} = fund_many(ledger, [first, bad])
    assert Enum.any?(errors, &match?(%Error.CreateTransfer{index: 1, path: [:transfers, 1]}, &1))
    refute_transfer(first.id)
    assert Ash.read!(Wallet) == []
  end

  test "an element without an id is refused by Ash before any call" do
    ledger = fresh_ledger()
    no_id = ledger |> transfer(account!(ledger), account!(ledger), 1) |> Map.delete(:id)

    result = assert_tigerbeetle_calls([], fn -> fund_many(ledger, [no_id]) end)

    assert {:error, %Ash.Error.Invalid{errors: [%{field: :id, path: [:transfers, 0]}]}} = result
    assert Ash.read!(Wallet) == []
  end

  test "an element value outside its field's range is refused by Ash before any call" do
    ledger = fresh_ledger()
    t = transfer(ledger, account!(ledger), account!(ledger), 1, code: 70_000)

    result = assert_tigerbeetle_calls([], fn -> fund_many(ledger, [t]) end)

    assert {:error, %Ash.Error.Invalid{errors: [%{field: :code, path: [:transfers, 0]}]}} = result
  end

  test "a misspelled key in an element is refused before any call, not sent as 0" do
    ledger = fresh_ledger()

    typo =
      ledger
      |> transfer(account!(ledger), account!(ledger), 5)
      |> Map.delete(:amount)
      |> Map.put(:amout, 5)

    result = assert_tigerbeetle_calls([], fn -> fund_many(ledger, [typo]) end)

    assert {:error, %Ash.Error.Invalid{errors: [error]}} = result
    assert %Ash.Error.Changes.InvalidAttribute{field: :amout, path: [:transfers, 0]} = error
    assert Exception.message(error) =~ "unknown Transfer field(s) [:amout]"
    refute_transfer(typo.id)
  end

  test "string keys, as from JSON input, are accepted" do
    ledger = fresh_ledger()
    t = transfer(ledger, account!(ledger), account!(ledger), 3)
    json = Map.new(t, fn {k, v} -> {Atom.to_string(k), v} end)

    assert {:ok, _} = fund_many(ledger, [json])
    assert lookup(:transfer, t.id).amount == 3
  end

  test "new/1 refuses a misspelled key in a map or a keyword list" do
    assert {:error, error} = AshTigerBeetle.Transfer.new(%{id: 1, amout: 5})
    assert %Ash.Error.Changes.InvalidAttribute{field: :amout} = error
    assert Exception.message(error) =~ "[:amout]"
    assert {:error, _} = AshTigerBeetle.Transfer.new(id: 1, amout: 5)
    assert {:error, _} = AshTigerBeetle.Account.new(%{"id" => 1, "ledgr" => 1})

    assert {:ok, %AshTigerBeetle.Account{ledger: 1}} =
             AshTigerBeetle.Account.new(id: 1, ledger: 1)
  end

  test "an unknown flag is refused by Ash before any call" do
    ledger = fresh_ledger()
    t = transfer(ledger, account!(ledger), account!(ledger), 1, flags: [:pendng])

    result = assert_tigerbeetle_calls([], fn -> fund_many(ledger, [t]) end)
    assert {:error, %Ash.Error.Invalid{}} = result
  end

  for {label, value} <- [{"nil", nil}, {"an empty list", []}] do
    test "#{label} sends no request and gives empty metadata" do
      ledger = fresh_ledger()

      result = assert_tigerbeetle_calls([], fn -> fund_many(ledger, unquote(value)) end)

      assert {:ok, wallet} = result
      assert wallet.__metadata__.tigerbeetle_transfers == []
    end
  end

  test "a list over the batch size gives too_much_data in one request, and the row rolls back" do
    ledger = fresh_ledger()
    [a, b] = for _ <- 1..2, do: account!(ledger)
    # 254 is over the batch size of the test replica (--development).
    # One linked chain, so the list passes the one-chain rule (research-6je.43).
    transfers =
      for i <- 1..254,
          do: transfer(ledger, a, b, 1, flags: if(i < 254, do: [:linked], else: []))

    result =
      assert_tigerbeetle_calls([create_transfers: 1], fn -> fund_many(ledger, transfers) end)

    assert {:error, error} = result
    assert [%Error.Client{reason: :too_much_data, events: 254} = client_error] = error.errors

    # Ash puts the bread crumbs of the action before the text.
    assert Exception.message(client_error) =~
             "TigerBeetle create_transfers failed: too_much_data (254 events in one request)"

    assert Ash.read!(Wallet) == []
    assert lookup(:account, b).credits_posted == 0
  end

  describe "Accounts" do
    defp open_accounts(ledger, accounts) do
      Wallet
      |> Ash.Changeset.for_create(:open_accounts, %{
        ledger: ledger,
        deposit: 0,
        accounts: accounts
      })
      |> Ash.create()
    end

    test "every element becomes an Account" do
      ledger = fresh_ledger()
      [a, b] = for _ <- 1..2, do: ID.generate()

      assert {:ok, wallet} =
               open_accounts(ledger, [
                 %{id: a, ledger: ledger, code: 3, flags: [:history]},
                 %{id: b, ledger: ledger, code: 4, user_data_32: 8}
               ])

      assert [%{id: ^a}, %{id: ^b}] = wallet.__metadata__.tigerbeetle_accounts
      assert lookup(:account, a).flags.history
      assert lookup(:account, b).user_data_32 == 8
    end

    test "a non-zero balance is sent, and TigerBeetle refuses it on its field" do
      ledger = fresh_ledger()
      a = ID.generate()

      assert {:error, %Ash.Error.Invalid{errors: [error]}} =
               open_accounts(ledger, [%{id: a, ledger: ledger, code: 1, debits_posted: 5}])

      assert %Error.CreateAccount{
               status: :debits_posted_must_be_zero,
               fields: [:debits_posted],
               path: [:accounts, 0]
             } = error

      refute_account(a)
    end
  end
end
