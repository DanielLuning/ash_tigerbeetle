defmodule Recipes.PayoutTest do
  # A payout that an AshOban trigger sends from a background job. The trigger runs a
  # non-atomic update action; an atomic one is refused; a retry with the stored id is safe;
  # a transient refusal marks the row failed, and :retry sends it with a new id.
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
    refute_transfer(ctx.payout.transfer_id)

    # One job for the scheduler and one for the payout.
    assert %{success: 2, failure: 0} =
             AshOban.Test.schedule_and_run_triggers({Recipes.Payout, :send})

    assert Ash.reload!(ctx.payout).sent
    assert_transfer(ctx.payout.transfer_id, amount: @amount)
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
        id: ctx.payout.transfer_id,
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
    refute_transfer(ctx.payout.transfer_id)
  end

  describe "a failed payout" do
    setup ctx do
      # A payer that may not go below zero, with no money yet.
      payer = open!(ctx.ledger, [:debits_must_not_exceed_credits])

      payout =
        Recipes.schedule_payout!(%{
          payer_account_id: payer,
          payee_account_id: ctx.payee,
          ledger: ctx.ledger,
          amount: @amount
        })

      %{poor_payer: payer, poor_payout: payout}
    end

    test "a transient refusal marks the row failed; :retry sends it with a new id", ctx do
      # with_scheduled and with_recursion: Oban runs the later attempts of a job now, not
      # after their backoff.
      run = fn ->
        AshOban.Test.schedule_and_run_triggers({Recipes.Payout, :send},
          with_safety: true,
          with_scheduled: true,
          with_recursion: true
        )
      end

      run.()
      failed = Ash.reload!(ctx.poor_payout)
      refute failed.sent
      # The first attempt got exceeds_credits; the later ones, with the same id, got
      # id_already_failed.
      assert failed.failed_status == "id_already_failed"

      # The id is burned: the same id can never succeed. The trigger skips the row now.
      bank = open!(ctx.ledger)
      fund!(bank, ctx.poor_payer, ctx.ledger, 100)
      run.()
      refute Ash.reload!(ctx.poor_payout).sent

      retried = failed |> Ash.Changeset.for_update(:retry) |> Ash.update!()
      assert retried.transfer_id != failed.transfer_id
      assert retried.failed_status == nil

      run.()
      assert Ash.reload!(ctx.poor_payout).sent
      assert_transfer(retried.transfer_id, amount: @amount)
      refute_transfer(failed.transfer_id)
    end

    test "after another error, :retry keeps the Transfer id: a stored Transfer is not paid twice",
         ctx do
      # A network problem on the last attempt, after TigerBeetle stored the Transfer: the
      # reply was lost, and the row was marked failed.
      bank = open!(ctx.ledger)
      fund!(bank, ctx.poor_payer, ctx.ledger, 100)

      AshTigerBeetle.Test.create_transfers!([
        [
          id: ctx.poor_payout.transfer_id,
          debit_account_id: ctx.poor_payer,
          credit_account_id: ctx.payee,
          amount: @amount,
          ledger: ctx.ledger,
          code: 1
        ]
      ])

      failed =
        ctx.poor_payout
        |> Ash.Changeset.for_update(:mark_failed, %{error: %RuntimeError{message: "lost"}})
        |> Ash.update!()

      assert failed.failed_status == "not_refused"

      retried = failed |> Ash.Changeset.for_update(:retry) |> Ash.update!()
      assert retried.transfer_id == failed.transfer_id

      AshOban.Test.schedule_and_run_triggers({Recipes.Payout, :send}, with_safety: true)
      assert Ash.reload!(ctx.poor_payout).sent
      # The payer of this payout paid once.
      assert_account(ctx.poor_payer, debits_posted: @amount)
    end

    test ":retry refuses a payout that has not failed", ctx do
      assert {:error, %Ash.Error.Invalid{}} =
               ctx.poor_payout |> Ash.Changeset.for_update(:retry) |> Ash.update()
    end
  end
end
