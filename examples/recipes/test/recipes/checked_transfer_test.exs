defmodule Recipes.CheckedTransferTest do
  # TigerBeetle's balance-invariant-transfers recipe:
  # https://docs.tigerbeetle.com/coding/recipes/balance-invariant-transfers/
  # A Transfer fails when it breaks an invariant of an Account's balance: a pending
  # balancing check against a control Account and its void, linked with the Transfer.
  use Recipes.DataCase, async: true

  alias AshTigerBeetle.Error

  setup do
    ledger = fresh_ledger()
    # The destination has no limit flag: only Transfers made with the check are checked.
    %{ledger: ledger, bank: open!(ledger), source: open!(ledger), destination: open!(ledger)}
  end

  defp send(action, ctx, amount) do
    ids =
      Map.new([:id, :check_transfer_id, :void_transfer_id], &{&1, AshTigerBeetle.ID.generate()})

    input =
      Map.merge(ids, %{
        source_account_id: ctx.source,
        destination_account_id: ctx.destination,
        control_account_id: ctx.control,
        ledger: ctx.ledger,
        amount: amount
      })

    result =
      assert_tigerbeetle_calls([create_transfers: 1], fn -> apply(Recipes, action, [input]) end)

    {result, ids}
  end

  describe "per-Transfer credits_must_not_exceed_debits" do
    setup ctx do
      fund!(ctx.destination, ctx.bank, ctx.ledger, 200)
      %{control: open!(ctx.ledger, [:credits_must_not_exceed_debits])}
    end

    test "credits within the debits: the check moves 0 and the Transfer is stored", ctx do
      assert {{:ok, _}, ids} = send(:credit_with_check, ctx, 123)
      assert_transfer(ids.check_transfer_id, amount: 0)
      assert_account(ctx.destination, debits_posted: 200, credits_posted: 123, debits_pending: 0)
      # The recipe: "The control account will have a 0 balance".
      assert %{debit_balance: 0, account: %{credits_pending: 0}} =
               Recipes.get_account!(ctx.control)
    end

    test "credits past the debits: the check fails the chain", ctx do
      assert {{:ok, _}, _} = send(:credit_with_check, ctx, 123)

      assert {{:error, %Ash.Error.Invalid{errors: [error]}}, ids} =
               send(:credit_with_check, ctx, 100)

      # The recipe: "transfer 2 will fail with exceeds_debits".
      assert %Error.CreateTransfer{status: :exceeds_debits, index: 1, chain: 0..2} = error
      Enum.each(Map.values(ids), &refute_transfer/1)
      assert_account(ctx.destination, credits_posted: 123)
    end

    test "a plain Transfer is not checked: the invariant is per Transfer", ctx do
      fund!(ctx.bank, ctx.destination, ctx.ledger, 500)
      assert_account(ctx.destination, debits_posted: 200, credits_posted: 500)
    end
  end

  describe "per-Transfer debits_must_not_exceed_credits" do
    setup ctx do
      fund!(ctx.bank, ctx.destination, ctx.ledger, 200)
      %{control: open!(ctx.ledger, [:debits_must_not_exceed_credits])}
    end

    test "debits within the credits: the Transfer is stored", ctx do
      assert {{:ok, _}, ids} = send(:debit_with_check, ctx, 123)
      assert_transfer(ids.check_transfer_id, amount: 0)
      assert_account(ctx.destination, debits_posted: 123, credits_posted: 200)

      assert %{credit_balance: 0, account: %{debits_pending: 0}} =
               Recipes.get_account!(ctx.control)
    end

    test "debits past the credits: the check fails the chain", ctx do
      assert {{:ok, _}, _} = send(:debit_with_check, ctx, 123)

      assert {{:error, %Ash.Error.Invalid{errors: [error]}}, ids} =
               send(:debit_with_check, ctx, 100)

      assert %Error.CreateTransfer{status: :exceeds_credits, index: 1, chain: 0..2} = error
      Enum.each(Map.values(ids), &refute_transfer/1)
    end
  end
end
