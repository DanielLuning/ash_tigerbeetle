defmodule Recipes.PayoutTest do
  # A payout that an AshOban trigger sends from a background job. The trigger runs a
  # non-atomic update action; an atomic one is refused; a retry with the stored id is safe.
  use Recipes.DataCase, async: false

  @amount 50

  setup do
    ledger = fresh_ledger()
    payer = open!(ledger)
    payee = open!(ledger)

    payout =
      Recipes.schedule_payout!(%{
        payer_account_id: payer,
        payee_account_id: payee,
        ledger: ledger,
        amount: @amount
      })

    %{ledger: ledger, payer: payer, payee: payee, payout: payout}
  end

  test "scheduling sends nothing; the trigger sends the Transfer and marks the row", ctx do
    refute_transfer(ctx.payout.id)

    # One job for the scheduler and one for the payout.
    assert %{success: 2, failure: 0} =
             AshOban.Test.schedule_and_run_triggers({Recipes.Payout, :send})

    assert Ash.reload!(ctx.payout).sent
    assert_transfer(ctx.payout.id, amount: @amount)
    assert_account(ctx.payer, debits_posted: @amount)
    assert_account(ctx.payee, credits_posted: @amount)
  end

  test "a sent payout matches the trigger no more: a second run sends nothing", ctx do
    AshOban.Test.schedule_and_run_triggers({Recipes.Payout, :send})

    assert %{success: 1} = AshOban.Test.schedule_and_run_triggers({Recipes.Payout, :send})
    assert_account(ctx.payee, credits_posted: @amount)
  end

  test "a retry after a lost commit: TigerBeetle answers exists, no second Transfer", ctx do
    # The first run stored the Transfer, and its database transaction did not commit: the
    # row is still not sent. The same Transfer, with the stored id, stands for that run.
    AshTigerBeetle.Test.create_transfers!([
      [
        id: ctx.payout.id,
        debit_account_id: ctx.payer,
        credit_account_id: ctx.payee,
        amount: @amount,
        ledger: ctx.ledger,
        code: 1
      ]
    ])

    assert %{success: 2, failure: 0} =
             AshOban.Test.schedule_and_run_triggers({Recipes.Payout, :send})

    assert Ash.reload!(ctx.payout).sent
    assert_account(ctx.payee, credits_posted: @amount)
  end

  test "a trigger on an atomic action runs Ash.bulk_update: the change refuses it", ctx do
    # with_safety: Oban catches the error of the job, as in production. The trigger has one
    # attempt, so Oban discards the job after it fails: every run fails the same way.
    assert %{success: 1, discard: 1} =
             AshOban.Test.schedule_and_run_triggers({Recipes.Payout, :send_atomic},
               with_safety: true
             )

    refute Ash.reload!(ctx.payout).sent
    refute_transfer(ctx.payout.id)
  end
end
