defmodule AshTigerBeetle.Changes.AmountTest do
  # S2.5: a Transfer without an amount is never sent as 0, because TigerBeetle accepts
  # amount 0 and no money moves. To send 0, write 0.
  use AshTigerBeetle.Test.DataCase, async: true

  import AshTigerBeetle.Test, only: [assert_tigerbeetle_calls: 2, refute_transfer: 1]

  alias AshTigerBeetle.ID
  alias AshTigerBeetle.Test.Ledger.Wallet

  defp move(ledger, from, to, amount) do
    Wallet
    |> Ash.Changeset.for_create(:move_argument_amount, %{
      ledger: ledger,
      deposit: 0,
      amount: amount,
      from_account_id: from,
      to_account_id: to
    })
    |> Ash.create()
  end

  defp fund_many(ledger, transfers) do
    Wallet
    |> Ash.Changeset.for_create(:fund_many, %{ledger: ledger, deposit: 0, transfers: transfers})
    |> Ash.create()
  end

  test "an argument amount that is nil is an error before any call" do
    ledger = fresh_ledger()
    [a, b] = for _ <- 1..2, do: account!(ledger)

    result = assert_tigerbeetle_calls([], fn -> move(ledger, a, b, nil) end)

    assert {:error,
            %Ash.Error.Invalid{
              errors: [%Ash.Error.Changes.InvalidArgument{field: :amount} = error]
            }} = result

    assert Exception.message(error) =~ "give 0 to send an amount of 0"
    assert Ash.read!(Wallet) == []
  end

  test "an argument amount of 0 is sent as 0" do
    ledger = fresh_ledger()
    [a, b] = for _ <- 1..2, do: account!(ledger)

    assert {:ok, wallet} = move(ledger, a, b, 0)
    assert lookup(:transfer, wallet.id).amount == 0
  end

  test "a list element without an amount is refused by Ash before any call" do
    ledger = fresh_ledger()
    [a, b] = for _ <- 1..2, do: account!(ledger)
    t = %{id: ID.generate(), debit_account_id: a, credit_account_id: b, ledger: ledger, code: 1}

    result = assert_tigerbeetle_calls([], fn -> fund_many(ledger, [t]) end)

    assert {:error, %Ash.Error.Invalid{errors: [%{field: :amount, path: [:transfers, 0]}]}} =
             result

    refute_transfer(t.id)
  end

  test "a list element with amount 0 is sent as 0" do
    ledger = fresh_ledger()
    [a, b] = for _ <- 1..2, do: account!(ledger)

    t = %{
      id: ID.generate(),
      debit_account_id: a,
      credit_account_id: b,
      amount: 0,
      ledger: ledger,
      code: 1
    }

    assert {:ok, _} = fund_many(ledger, [t])
    assert lookup(:transfer, t.id).amount == 0
  end

  test "AshTigerBeetle.Transfer.new/1 requires an amount" do
    assert {:error, _} = AshTigerBeetle.Transfer.new(id: 1)

    assert {:ok, %AshTigerBeetle.Transfer{amount: 0}} =
             AshTigerBeetle.Transfer.new(id: 1, amount: 0)
  end
end
