defmodule AshTigerBeetle.Changes.TwoPhaseRetryTest do
  # Two cases of a two-phase Transfer through the Transfer change:
  #
  #   * a pending Transfer and its post in one request, as one linked chain;
  #   * a post or a void sent again with the same id. TigerBeetle answers `exists`, the
  #     action succeeds, and no amount moves a second time. This is the safe retry of an
  #     update action whose caller did not get the first answer.
  use AshTigerBeetle.Test.DataCase, async: true

  import AshTigerBeetle.Test, only: [assert_tigerbeetle_calls: 2]

  alias AshTigerBeetle.CreateTransferResult
  alias AshTigerBeetle.Error
  alias AshTigerBeetle.ID
  alias AshTigerBeetle.Test.Ledger.Wallet

  @amount_max Bitwise.bsl(1, 128) - 1

  defp hold!(ledger, amount) do
    from = account!(ledger)

    {:ok, wallet} =
      Wallet
      |> Ash.Changeset.for_create(:hold, %{ledger: ledger, deposit: amount, from_account_id: from})
      |> Ash.create()

    {wallet, from}
  end

  defp post(wallet, id, amount) do
    wallet
    |> Ash.Changeset.for_update(:post_hold, %{post_id: id, amount: amount})
    |> Ash.update()
  end

  defp void(wallet, id) do
    wallet
    |> Ash.Changeset.for_update(:void_hold, %{void_id: id})
    |> Ash.update()
  end

  defp statuses(record), do: Enum.map(record.__metadata__.tigerbeetle_transfers, & &1.status)

  test "a pending Transfer and its post in one request, as one linked chain" do
    ledger = fresh_ledger()
    [a, b] = for _ <- 1..2, do: account!(ledger)
    pending = ID.generate()
    post = ID.generate()

    transfers = [
      %{
        id: pending,
        debit_account_id: a,
        credit_account_id: b,
        amount: 30,
        ledger: ledger,
        code: 1,
        flags: [:pending, :linked]
      },
      %{id: post, pending_id: pending, amount: 12, flags: [:post_pending_transfer]}
    ]

    result =
      assert_tigerbeetle_calls([create_transfers: 1], fn ->
        Wallet
        |> Ash.Changeset.for_create(:fund_many, %{
          ledger: ledger,
          deposit: 0,
          transfers: transfers
        })
        |> Ash.create()
      end)

    assert {:ok, wallet} = result

    assert [
             %CreateTransferResult{id: ^pending, status: :created},
             %CreateTransferResult{id: ^post, status: :created}
           ] = wallet.__metadata__.tigerbeetle_transfers

    # The post takes the Accounts, the ledger and the code from the pending Transfer.
    stored = lookup(:transfer, post)
    assert stored.amount == 12
    assert stored.ledger == ledger

    # The hold of 30 is resolved: 12 are posted, and nothing stays pending.
    assert lookup(:account, a).debits_posted == 12
    assert lookup(:account, a).debits_pending == 0
    assert lookup(:account, b).credits_posted == 12
  end

  describe "a post sent again with the same id" do
    test "a partial post: exists, and the amount moves one time" do
      ledger = fresh_ledger()
      {wallet, from} = hold!(ledger, 30)
      id = ID.generate()

      assert {:ok, first} = post(wallet, id, 12)
      assert statuses(first) == [:created]

      assert {:ok, second} = post(wallet, id, 12)
      assert statuses(second) == [:exists]

      assert lookup(:account, from).debits_posted == 12
      assert lookup(:account, from).debits_pending == 0
    end

    test "a full post sent with the largest amount: exists" do
      ledger = fresh_ledger()
      {wallet, from} = hold!(ledger, 30)
      id = ID.generate()

      assert {:ok, _} = post(wallet, id, @amount_max)
      assert {:ok, second} = post(wallet, id, @amount_max)
      assert statuses(second) == [:exists]
      assert lookup(:account, from).debits_posted == 30
    end

    test "another amount with the same id is refused, and nothing more moves" do
      ledger = fresh_ledger()
      {wallet, from} = hold!(ledger, 30)
      id = ID.generate()

      assert {:ok, _} = post(wallet, id, 12)

      assert {:error, %Ash.Error.Invalid{errors: [error]}} = post(wallet, id, 13)
      assert %Error.CreateTransfer{status: :exists_with_different_amount} = error
      assert lookup(:account, from).debits_posted == 12
    end

    test "a new id is not a retry: the hold is already posted" do
      ledger = fresh_ledger()
      {wallet, from} = hold!(ledger, 30)

      assert {:ok, _} = post(wallet, ID.generate(), 12)

      assert {:error, %Ash.Error.Invalid{errors: [error]}} = post(wallet, ID.generate(), 12)
      assert %Error.CreateTransfer{status: :pending_transfer_already_posted} = error
      assert lookup(:account, from).debits_posted == 12
    end
  end

  describe "a void sent again with the same id" do
    test "exists, and the hold stays voided" do
      ledger = fresh_ledger()
      {wallet, from} = hold!(ledger, 30)
      id = ID.generate()

      assert {:ok, first} = void(wallet, id)
      assert statuses(first) == [:created]

      assert {:ok, second} = void(wallet, id)
      assert statuses(second) == [:exists]

      assert lookup(:account, from).debits_pending == 0
      assert lookup(:account, from).debits_posted == 0
    end

    test "a new id is not a retry: the hold is already voided" do
      ledger = fresh_ledger()
      {wallet, _from} = hold!(ledger, 30)

      assert {:ok, _} = void(wallet, ID.generate())

      assert {:error, %Ash.Error.Invalid{errors: [error]}} = void(wallet, ID.generate())
      assert %Error.CreateTransfer{status: :pending_transfer_already_voided} = error
    end
  end
end
