defmodule Recipes.BoundedPaymentTest do
  # TigerBeetle's balance-bounds recipe:
  # https://docs.tigerbeetle.com/coding/recipes/balance-bounds/
  # A payment goes through only when the destination balance stays within a limit: a pending
  # balancing check against the limit and its void, linked with the payment.
  use Recipes.DataCase, async: true

  alias AshTigerBeetle.Error

  @ids [:id, :limit_transfer_id, :check_transfer_id, :void_transfer_id, :reset_transfer_id]

  setup do
    ledger = fresh_ledger()
    %{ledger: ledger, bank: open!(ledger), source: open!(ledger), operator: open!(ledger)}
  end

  defp pay(action, ctx, amount, limit) do
    ids = Map.new(@ids, &{&1, AshTigerBeetle.ID.generate()})

    input =
      Map.merge(ids, %{
        source_account_id: ctx.source,
        destination_account_id: ctx.destination,
        control_account_id: ctx.control,
        operator_account_id: ctx.operator,
        ledger: ctx.ledger,
        amount: amount,
        limit: limit
      })

    result =
      assert_tigerbeetle_calls([create_transfers: 1], fn -> apply(Recipes, action, [input]) end)

    {result, ids}
  end

  describe "destination with a credit balance" do
    setup ctx do
      destination = open!(ctx.ledger, [:debits_must_not_exceed_credits])
      fund!(ctx.bank, destination, ctx.ledger, 50)

      %{
        destination: destination,
        control: open!(ctx.ledger, [:credits_must_not_exceed_debits])
      }
    end

    test "a payment up to the limit goes through; control and operator end at zero", ctx do
      assert {{:ok, _}, ids} = pay(:pay_to_credit_balance, ctx, 50, 100)

      # The pending check took the destination's whole balance, 100, and was voided.
      assert_transfer(ids.check_transfer_id, amount: 100)
      assert_account(ctx.destination, credits_posted: 100, debits_posted: 0, debits_pending: 0)
      # The recipe: the fifth Transfer "resets the Control Account's net balance to zero".
      assert %{
               debit_balance: 0,
               account: %{debits_posted: 100, credits_posted: 100, credits_pending: 0}
             } = Recipes.get_account!(ctx.control)

      assert_account(ctx.operator, debits_posted: 100, credits_posted: 100)
    end

    test "a payment past the limit stores nothing", ctx do
      assert {{:error, %Ash.Error.Invalid{errors: [error]}}, ids} =
               pay(:pay_to_credit_balance, ctx, 51, 100)

      assert %Error.CreateTransfer{status: :exceeds_debits, index: 2, chain: 0..4} = error
      Enum.each(Map.values(ids), &refute_transfer/1)
      assert_account(ctx.destination, credits_posted: 50)
    end
  end

  describe "destination with a debit balance" do
    setup ctx do
      destination = open!(ctx.ledger, [:credits_must_not_exceed_debits])
      fund!(destination, ctx.bank, ctx.ledger, 50)

      %{
        destination: destination,
        control: open!(ctx.ledger, [:debits_must_not_exceed_credits])
      }
    end

    test "a payment up to the limit goes through", ctx do
      assert {{:ok, _}, _ids} = pay(:pay_to_debit_balance, ctx, 50, 100)
      assert_account(ctx.destination, debits_posted: 100, credits_posted: 0, credits_pending: 0)

      assert %{
               credit_balance: 0,
               account: %{debits_posted: 100, credits_posted: 100, debits_pending: 0}
             } = Recipes.get_account!(ctx.control)
    end

    test "a payment past the limit stores nothing", ctx do
      assert {{:error, %Ash.Error.Invalid{errors: [error]}}, ids} =
               pay(:pay_to_debit_balance, ctx, 51, 100)

      assert %Error.CreateTransfer{status: :exceeds_credits, index: 2, chain: 0..4} = error
      Enum.each(Map.values(ids), &refute_transfer/1)
    end
  end
end
