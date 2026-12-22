defmodule Recipes.ConditionalPaymentTest do
  # TigerBeetle's balance-conditional-transfers recipe:
  # https://docs.tigerbeetle.com/coding/recipes/balance-conditional-transfers/
  # A payment goes through only when the source balance reaches a threshold: a pending check
  # Transfer of the threshold, its void and the payment, linked.
  use Recipes.DataCase, async: true

  alias AshTigerBeetle.Error

  setup do
    ledger = fresh_ledger()
    %{ledger: ledger, bank: open!(ledger), control: open!(ledger), destination: open!(ledger)}
  end

  defp pay(action, ctx, source, threshold, amount) do
    ids = %{
      id: AshTigerBeetle.ID.generate(),
      check_transfer_id: AshTigerBeetle.ID.generate(),
      void_transfer_id: AshTigerBeetle.ID.generate()
    }

    input =
      Map.merge(ids, %{
        source_account_id: source,
        destination_account_id: ctx.destination,
        control_account_id: ctx.control,
        ledger: ctx.ledger,
        threshold: threshold,
        amount: amount
      })

    result =
      assert_tigerbeetle_calls([create_transfers: 1], fn -> apply(Recipes, action, [input]) end)

    {result, ids}
  end

  describe "source Account with a credit balance" do
    setup ctx do
      source = open!(ctx.ledger, [:debits_must_not_exceed_credits])
      fund!(ctx.bank, source, ctx.ledger, 100)
      %{source: source}
    end

    test "balance at the threshold: the payment goes through, the check leaves no trace",
         ctx do
      assert {{:ok, _}, ids} = pay(:pay_from_credit_balance, ctx, ctx.source, 100, 30)

      assert_transfer(ids.check_transfer_id, amount: 100, flags: [:linked, :pending])
      assert_transfer(ids.void_transfer_id, pending_id: ids.check_transfer_id)
      # The recipe: the source had the threshold, so the payment left its net balance at
      # 100 - 30; the void returned the threshold, so the control Account is empty.
      assert %{
               credit_balance: 70,
               account: %{debits_posted: 30, credits_posted: 100, debits_pending: 0}
             } = Recipes.get_account!(ctx.source)

      assert %{
               credit_balance: 0,
               account: %{debits_posted: 0, credits_posted: 0, credits_pending: 0}
             } = Recipes.get_account!(ctx.control)

      assert_account(ctx.destination, credits_posted: 30)
    end

    test "balance below the threshold: nothing is stored, though the payment alone would fit",
         ctx do
      assert {{:error, %Ash.Error.Invalid{errors: [error]}}, ids} =
               pay(:pay_from_credit_balance, ctx, ctx.source, 101, 30)

      assert %Error.CreateTransfer{status: :exceeds_credits, index: 0, chain: 0..2} = error
      Enum.each(Map.values(ids), &refute_transfer/1)
      assert_account(ctx.source, debits_posted: 0, debits_pending: 0)
      assert_account(ctx.destination, credits_posted: 0)
    end
  end

  describe "source Account with a debit balance" do
    setup ctx do
      source = open!(ctx.ledger, [:credits_must_not_exceed_debits])
      fund!(source, ctx.bank, ctx.ledger, 100)
      %{source: source}
    end

    test "balance at the threshold: the payment goes through", ctx do
      assert {{:ok, _}, _ids} = pay(:pay_from_debit_balance, ctx, ctx.source, 100, 30)

      assert %{
               debit_balance: 70,
               account: %{debits_posted: 100, credits_posted: 30, credits_pending: 0}
             } = Recipes.get_account!(ctx.source)

      assert_account(ctx.destination, debits_posted: 30)
    end

    test "balance below the threshold: nothing is stored", ctx do
      assert {{:error, %Ash.Error.Invalid{errors: [error]}}, ids} =
               pay(:pay_from_debit_balance, ctx, ctx.source, 101, 30)

      assert %Error.CreateTransfer{status: :exceeds_debits, index: 0, chain: 0..2} = error
      Enum.each(Map.values(ids), &refute_transfer/1)
    end
  end
end
