defmodule Recipes.HoldTest do
  # TigerBeetle's two-phase Transfers:
  # https://docs.tigerbeetle.com/coding/two-phase-transfers/
  # A pending Transfer reserves the amount; a post moves all of it or a part, a void gives
  # it back, and a timeout expires it. The status of the hold comes from TigerBeetle.
  use Recipes.DataCase, async: true

  alias AshTigerBeetle.Error

  # The page's examples use 123, and 100 for the partial post.
  @amount 123

  # A hold that must not expire during a test, and one that expires: TigerBeetle expires a
  # pending Transfer some time after its timeout, so the test waits up to 5 seconds.
  @long 3600
  @short 1

  setup do
    ledger = fresh_ledger()
    payer = open!(ledger)
    payee = open!(ledger)
    %{ledger: ledger, payer: payer, payee: payee}
  end

  defp hold!(ctx, timeout) do
    Recipes.hold!(%{
      payer_account_id: ctx.payer,
      payee_account_id: ctx.payee,
      ledger: ctx.ledger,
      amount: @amount,
      timeout_seconds: timeout
    })
  end

  defp status(hold), do: Ash.load!(hold, :status).status

  test "the hold reserves the amount as pending", ctx do
    hold = assert_tigerbeetle_calls([create_transfers: 1], fn -> hold!(ctx, @long) end)

    assert_account(ctx.payer, debits_pending: @amount, debits_posted: 0)
    assert_account(ctx.payee, credits_pending: @amount, credits_posted: 0)
    assert_transfer(hold.id, amount: @amount, flags: [:pending], timeout: @long)
    assert status(hold) == :pending
  end

  test "post the full pending amount", ctx do
    hold = hold!(ctx, @long)
    hold = Recipes.capture!(hold)

    assert_account(ctx.payer, debits_pending: 0, debits_posted: @amount)
    assert_account(ctx.payee, credits_pending: 0, credits_posted: @amount)
    assert_transfer(hold.post_transfer_id, amount: @amount, pending_id: hold.id)
    assert status(hold) == :posted
  end

  test "post a part of the pending amount: the rest goes back", ctx do
    hold = hold!(ctx, @long)
    hold = Recipes.capture!(hold, %{amount: 100})

    assert_account(ctx.payer, debits_pending: 0, debits_posted: 100)
    assert_account(ctx.payee, credits_pending: 0, credits_posted: 100)
    assert_transfer(hold.post_transfer_id, amount: 100)
    assert status(hold) == :posted
  end

  test "void the pending Transfer: everything goes back", ctx do
    hold = hold!(ctx, @long)
    hold = Recipes.release!(hold)

    assert_account(ctx.payer, debits_pending: 0, debits_posted: 0)
    assert_account(ctx.payee, credits_pending: 0, credits_posted: 0)
    assert status(hold) == :voided
  end

  test "a hold is resolved once: a second post or a void after the post is refused", ctx do
    hold = Recipes.capture!(hold!(ctx, @long))

    # A new post id, so the request is a second post and not a retry of the first.
    again = %{hold | post_transfer_id: AshTigerBeetle.ID.generate()}

    assert {:error, %Ash.Error.Invalid{errors: [%Error.CreateTransfer{status: status}]}} =
             Recipes.capture(again)

    assert status == :pending_transfer_already_posted

    assert {:error, %Ash.Error.Invalid{errors: [%Error.CreateTransfer{status: status}]}} =
             Recipes.release(hold)

    assert status == :pending_transfer_already_posted
    assert status(hold) == :posted
  end

  test "a post above the pending amount is refused", ctx do
    hold = hold!(ctx, @long)

    assert {:error, %Ash.Error.Invalid{errors: [%Error.CreateTransfer{status: status}]}} =
             Recipes.capture(hold, %{amount: @amount + 1})

    assert status == :exceeds_pending_transfer_amount
    assert status(hold) == :pending
  end

  test "after the timeout the hold expires: the amount goes back, a post is refused", ctx do
    hold = hold!(ctx, @short)

    assert wait_until(fn -> status(hold) == :expired end)

    assert wait_until(fn ->
             match?(
               {:error,
                %Ash.Error.Invalid{
                  errors: [%Error.CreateTransfer{status: :pending_transfer_expired}]
                }},
               Recipes.capture(hold)
             )
           end)

    assert_account(ctx.payer, debits_pending: 0, debits_posted: 0)
    assert status(hold) == :expired
  end

  test "a failed hold is retried with the same ids: the hold is still pending", ctx do
    input = %{
      id: AshTigerBeetle.ID.generate(),
      post_transfer_id: AshTigerBeetle.ID.generate(),
      void_transfer_id: AshTigerBeetle.ID.generate(),
      payer_account_id: ctx.payer,
      payee_account_id: ctx.payee,
      ledger: ctx.ledger,
      amount: @amount,
      timeout_seconds: @long
    }

    # A hook after the Transfer change fails the action, so the row rolls back after
    # TigerBeetle stored the pending Transfer.
    assert {:error, _} =
             Recipes.Hold
             |> Ash.Changeset.for_create(:hold, input)
             |> Ash.Changeset.after_action(fn _changeset, _hold -> {:error, "the row failed"} end)
             |> Ash.create()

    assert_account(ctx.payer, debits_pending: @amount)

    # The retry gets exists for the pending Transfer and saves the row.
    hold = Recipes.hold!(input)
    assert status(hold) == :pending
    assert_account(ctx.payer, debits_pending: @amount)
  end

  # TigerBeetle expires a pending Transfer on its own clock, a little after the timeout.
  defp wait_until(fun, tries \\ 25) do
    cond do
      fun.() -> true
      tries == 0 -> false
      true -> Process.sleep(200) && wait_until(fun, tries - 1)
    end
  end
end
