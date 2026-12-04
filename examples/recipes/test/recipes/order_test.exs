defmodule Recipes.OrderTest do
  # TigerBeetle's correcting-transfers recipe:
  # https://docs.tigerbeetle.com/coding/recipes/correcting-transfers/
  # A correction is a new Transfer back, never a change to a stored one; a code tells the
  # correction from the payment, and one user_data_128 holds the history of the order.
  use Recipes.DataCase, async: true

  alias AshTigerBeetle.Error

  setup do
    ledger = fresh_ledger()
    a = open!(ledger)
    x = open!(ledger)
    # The fee Account cannot go below zero, so a correction larger than the fee fails.
    y = open!(ledger, [:debits_must_not_exceed_credits])

    order =
      assert_tigerbeetle_calls([create_transfers: 1], fn ->
        Recipes.place_order!(%{
          payer_account_id: a,
          payee_account_id: x,
          fee_account_id: y,
          ledger: ledger,
          amount: 10_000,
          fee: 50
        })
      end)

    %{ledger: ledger, a: a, x: x, y: y, order: order}
  end

  defp correct(order, amount, fee) do
    ids = %{
      amount_transfer_id: AshTigerBeetle.ID.generate(),
      fee_transfer_id: AshTigerBeetle.ID.generate()
    }

    result =
      assert_tigerbeetle_calls([create_transfers: 1], fn ->
        Recipes.correct_order(
          order,
          Map.merge(ids, %{amount_correction: amount, fee_correction: fee})
        )
      end)

    {result, ids}
  end

  test "the order's Transfers carry its id and the recipe's codes", ctx do
    assert_transfer(ctx.order.id, amount: 10_000, code: 600, user_data_128: ctx.order.id)

    assert_transfer(ctx.order.fee_transfer_id,
      amount: 50,
      code: 9000,
      user_data_128: ctx.order.id
    )
  end

  test "a 10% correction adds two Transfers; the originals stay as they were", ctx do
    assert {{:ok, order}, ids} = correct(ctx.order, 1_000, 5)

    assert order.amount == 9_000
    assert order.fee == 45

    assert_transfer(ids.amount_transfer_id,
      debit_account_id: ctx.x,
      credit_account_id: ctx.a,
      amount: 1_000,
      code: 10_000,
      user_data_128: order.id
    )

    assert_transfer(ids.fee_transfer_id, amount: 5, code: 10_000, user_data_128: order.id)
    assert_transfer(ctx.order.id, amount: 10_000)
    assert_account(ctx.a, debits_posted: 10_050, credits_posted: 1_005)
    assert_account(ctx.x, credits_posted: 10_000, debits_posted: 1_000)

    # A correction of the correction is one more pair of Transfers.
    assert {{:ok, order}, _} = correct(order, 0, 1)
    assert order.fee == 44
    assert_account(ctx.y, credits_posted: 50, debits_posted: 6)
  end

  test "a correction that TigerBeetle refuses changes nothing: no Transfer, no row update",
       ctx do
    # The fee Account spent 10 of its 50, so it cannot pay back 45.
    fund!(ctx.y, open!(ctx.ledger), ctx.ledger, 10)
    assert {{:error, %Ash.Error.Invalid{errors: [error]}}, ids} = correct(ctx.order, 1_000, 45)

    assert %Error.CreateTransfer{status: :exceeds_credits, index: 1, chain: 0..1} = error
    refute_transfer(ids.amount_transfer_id)
    refute_transfer(ids.fee_transfer_id)

    assert %{amount: 10_000, fee: 50} = Ash.get!(Recipes.Order, ctx.order.id)
  end

  # Type.Amount checks the result of an atomic expression in the database, so a fee below 0
  # is invalid input before the write and before any TigerBeetle request. Ash does not set
  # the field on this error (fields: nil), as for its own types. The row stays as it was.
  test "a correction larger than the stored fee fails before TigerBeetle, as invalid input",
       ctx do
    input = %{
      amount_transfer_id: AshTigerBeetle.ID.generate(),
      fee_transfer_id: AshTigerBeetle.ID.generate(),
      amount_correction: 0,
      fee_correction: 51
    }

    assert {:error, %Ash.Error.Invalid{errors: [error]}} =
             assert_tigerbeetle_calls([], fn -> Recipes.correct_order(ctx.order, input) end)

    assert %Ash.Error.Changes.InvalidChanges{
             message: "must be from 0 to 2^128 - 1",
             fields: nil
           } = error

    assert %{fee: 50} = Ash.get!(Recipes.Order, ctx.order.id)
    refute_transfer(input.fee_transfer_id)
  end
end
