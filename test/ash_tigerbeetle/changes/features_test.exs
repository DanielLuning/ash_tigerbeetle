defmodule AshTigerBeetle.Changes.FeaturesTest do
  # S5.4: two-phase Transfers, balancing, closing and imported through the extension
  # (design.md sections 4.5, 5 items 2 to 4, 9 item 12).
  use AshTigerBeetle.Test.DataCase, async: true

  import AshTigerBeetle.Test, only: [assert_account: 2]

  alias AshTigerBeetle.Error
  alias AshTigerBeetle.CreateTransferResult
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

  defp transfers(list) do
    Wallet
    |> Ash.ActionInput.for_action(:create_transfers, %{transfers: list})
    |> Ash.run_action()
  end

  describe "two-phase through the changes" do
    test "a post with AMOUNT_MAX posts the whole hold; zeros take the pending's values" do
      ledger = fresh_ledger()
      {wallet, from} = hold!(ledger, 30)
      assert lookup(:account, from).debits_pending == 30
      post = ID.generate()

      assert {:ok, _} =
               wallet
               |> Ash.Changeset.for_update(:post_hold, %{post_id: post, amount: @amount_max})
               |> Ash.update()

      stored = lookup(:transfer, post)
      assert stored.amount == 30
      assert stored.ledger == ledger
      assert stored.code == 2
      assert lookup(:account, from).debits_posted == 30
      assert lookup(:account, from).debits_pending == 0
    end

    test "a partial post posts its amount and resolves the hold" do
      ledger = fresh_ledger()
      {wallet, from} = hold!(ledger, 30)

      assert {:ok, _} =
               wallet
               |> Ash.Changeset.for_update(:post_hold, %{post_id: ID.generate(), amount: 12})
               |> Ash.update()

      assert lookup(:account, from).debits_posted == 12
      assert lookup(:account, from).debits_pending == 0
    end

    test "a void with amount 0 voids the whole hold; a second post is refused on pending_id" do
      ledger = fresh_ledger()
      {wallet, from} = hold!(ledger, 30)

      assert {:ok, voided} =
               wallet
               |> Ash.Changeset.for_update(:void_hold, %{void_id: ID.generate()})
               |> Ash.update()

      assert lookup(:account, from).debits_pending == 0
      assert lookup(:account, from).debits_posted == 0

      assert {:error, %Ash.Error.Invalid{errors: [error]}} =
               voided
               |> Ash.Changeset.for_update(:post_hold, %{post_id: ID.generate(), amount: 1})
               |> Ash.update()

      # pending_id comes from the attribute :id in this action.
      assert %Error.CreateTransfer{status: :pending_transfer_already_voided, fields: [:id]} =
               error
    end

    test "a pending Transfer past its timeout cannot be posted" do
      ledger = fresh_ledger()
      [a, b] = [account!(ledger), account!(ledger)]
      pending = ID.generate()

      assert {:ok, _} =
               transfers([
                 %{
                   id: pending,
                   debit_account_id: a,
                   credit_account_id: b,
                   amount: 5,
                   ledger: ledger,
                   code: 1,
                   flags: [:pending],
                   timeout: 1
                 }
               ])

      Process.sleep(2_500)

      assert {:ok, results} =
               transfers([
                 %{
                   id: ID.generate(),
                   pending_id: pending,
                   amount: @amount_max,
                   flags: [:post_pending_transfer]
                 }
               ])

      [error] = refusals(results)

      assert %Error.CreateTransfer{status: :pending_transfer_expired, fields: [:pending_id]} =
               error
    end
  end

  test "balancing_debit with AMOUNT_MAX moves only what the balance allows; a lookup shows it" do
    ledger = fresh_ledger()
    limited = account!(ledger, %TigerBeetlex.AccountFlags{debits_must_not_exceed_credits: true})
    other = account!(ledger)

    assert {:ok, _} =
             transfers([
               %{
                 id: ID.generate(),
                 debit_account_id: other,
                 credit_account_id: limited,
                 amount: 8,
                 ledger: ledger,
                 code: 1
               }
             ])

    balancing = ID.generate()

    assert {:ok, [%CreateTransferResult{id: ^balancing, status: :created}]} =
             transfers([
               %{
                 id: balancing,
                 debit_account_id: limited,
                 credit_account_id: other,
                 amount: @amount_max,
                 ledger: ledger,
                 code: 1,
                 flags: [:balancing_debit]
               }
             ])

    # The entry does not carry the moved amount (design.md 4.6, item 2): look it up.
    assert lookup(:transfer, balancing).amount == 8
    assert_account(limited, debits_posted: 8, credits_posted: 8)
  end

  test "closing_debit closes the Account; a void of the closing Transfer opens it again" do
    ledger = fresh_ledger()
    [closing_account, other] = [account!(ledger), account!(ledger)]
    closing = ID.generate()

    assert {:ok, _} =
             transfers([
               %{
                 id: closing,
                 debit_account_id: closing_account,
                 credit_account_id: other,
                 amount: 0,
                 ledger: ledger,
                 code: 1,
                 flags: [:pending, :closing_debit]
               }
             ])

    assert lookup(:account, closing_account).flags.closed

    assert {:ok, results} =
             transfers([
               %{
                 id: ID.generate(),
                 debit_account_id: closing_account,
                 credit_account_id: other,
                 amount: 1,
                 ledger: ledger,
                 code: 1
               }
             ])

    [error] = refusals(results)

    assert %Error.CreateTransfer{
             status: :debit_account_already_closed,
             fields: [:debit_account_id]
           } =
             error

    assert {:ok, _} =
             transfers([
               %{
                 id: ID.generate(),
                 pending_id: closing,
                 amount: 0,
                 flags: [:void_pending_transfer]
               }
             ])

    refute lookup(:account, closing_account).flags.closed
  end
end
