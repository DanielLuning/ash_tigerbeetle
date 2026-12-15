defmodule AshTigerBeetle.ReactorTest do
  # Ash.Reactor runs the actions of the extension: a create step calls Ash.create once, a
  # bulk step is refused, and an undo adds a reversing Transfer, because TigerBeetle cannot
  # delete an event. A transaction block rolls back the rows, not the Transfers.
  use AshTigerBeetle.Test.DataCase, async: true

  import AshTigerBeetle.Test
  alias AshTigerBeetle.Test.Ledger.{ReactorPayment, Reactors}

  @amount 30

  setup do
    ledger = fresh_ledger()
    %{ledger: ledger, from: account!(ledger), to: account!(ledger)}
  end

  defp payment(ctx) do
    %{
      id: AshTigerBeetle.ID.generate(),
      reversal_id: AshTigerBeetle.ID.generate(),
      from_account_id: ctx.from,
      to_account_id: ctx.to,
      ledger: ctx.ledger,
      amount: @amount
    }
  end

  defp run(reactor, payment, fail?),
    do: Reactor.run(reactor, %{payment: payment, fail?: fail?}, %{}, async?: false)

  defp rows(payment), do: Ash.read!(ReactorPayment) |> Enum.filter(&(&1.id == payment.id))

  test "a create step sends the Transfer and saves the row", ctx do
    payment = payment(ctx)

    assert {:ok, %ReactorPayment{reversed: false}} = run(Reactors.Undo, payment, false)
    assert_transfer(payment.id, amount: @amount)
    refute_transfer(payment.reversal_id)
  end

  test "a later step fails: the undo update sends the reversing Transfer", ctx do
    payment = payment(ctx)

    assert {:error, _} = run(Reactors.Undo, payment, true)

    # The row stays, marked reversed; the two Transfers cancel out.
    assert [%{reversed: true}] = rows(payment)
    assert_transfer(payment.id, amount: @amount)
    assert_transfer(payment.reversal_id, amount: @amount)
    assert_account(ctx.to, credits_posted: @amount, debits_posted: @amount)
  end

  describe "a transaction block" do
    test "with no undo: the row rolls back, the Transfer stays", ctx do
      payment = payment(ctx)

      assert {:error, _} = run(Reactors.InTransaction, payment, true)

      assert rows(payment) == []
      assert_transfer(payment.id, amount: @amount)
      assert_account(ctx.to, credits_posted: @amount, debits_posted: 0)
    end

    test "with undo :outside_transaction: no undo runs, the Transfer stays", ctx do
      payment = payment(ctx)

      assert {:error, _} = run(Reactors.InTransactionUndoOutside, payment, true)

      assert rows(payment) == []
      assert_transfer(payment.id, amount: @amount)
      refute_transfer(payment.reversal_id)
    end

    test "with undo :always: the undo runs before the rollback, the Transfers cancel out",
         ctx do
      payment = payment(ctx)

      assert {:error, _} = run(Reactors.InTransactionUndoAlways, payment, true)

      assert rows(payment) == []
      assert_transfer(payment.id, amount: @amount)
      assert_transfer(payment.reversal_id, amount: @amount)
      assert_account(ctx.to, credits_posted: @amount, debits_posted: @amount)
    end
  end

  test "a bulk_create step is refused before any request", ctx do
    payment = payment(ctx)

    assert {:error, %Reactor.Error.Invalid{errors: [%{error: %Ash.BulkResult{errors: errors}}]}} =
             Reactor.run(Reactors.Bulk, %{payments: [payment]}, %{}, async?: false)

    assert [%Ash.Error.Invalid{errors: inner}] = errors
    assert Enum.any?(inner, &match?(%AshTigerBeetle.Error.BulkNotSupported{}, &1))
    refute_transfer(payment.id)
  end
end
