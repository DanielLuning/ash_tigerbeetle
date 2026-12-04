defmodule Recipes.AccountClosingTest do
  # TigerBeetle's close-account recipe:
  # https://docs.tigerbeetle.com/coding/recipes/close-account/
  # A linked balancing Transfer moves the balance, and a pending closing Transfer closes the
  # Account; a void of the closing Transfer opens it again.
  use Recipes.DataCase, async: true

  alias AshTigerBeetle.Error

  # The recipe's starting balances: A (credit balance) 10 debits, 20 credits; B (debit
  # balance) 30 debits, 5 credits; C is the control Account.
  setup do
    ledger = fresh_ledger()
    bank = open!(ledger)
    a = open!(ledger, [:debits_must_not_exceed_credits])
    b = open!(ledger, [:credits_must_not_exceed_debits])
    c = open!(ledger)
    fund!(bank, a, ledger, 20)
    fund!(a, bank, ledger, 10)
    fund!(b, bank, ledger, 30)
    fund!(bank, b, ledger, 5)
    %{ledger: ledger, bank: bank, a: a, b: b, c: c}
  end

  defp close(action, ctx, account, extra \\ %{}) do
    input =
      Map.merge(%{account_id: account, control_account_id: ctx.c, ledger: ctx.ledger}, extra)

    assert_tigerbeetle_calls([create_transfers: 1], fn ->
      apply(Recipes, action, [input])
    end)
  end

  # One plain Transfer through the public API, to see whether an Account takes Transfers.
  defp pay(ctx, from, to) do
    Recipes.record_entry(%{
      reference: "after close",
      transfers: [
        %{
          id: AshTigerBeetle.ID.generate(),
          debit_account_id: from,
          credit_account_id: to,
          amount: 1,
          ledger: ctx.ledger,
          code: 1
        }
      ]
    })
  end

  test "closing entries zero both Accounts and close them; a void opens them again", ctx do
    assert {:ok, closing_a} = close(:close_credit_balance, ctx, ctx.a)
    assert {:ok, closing_b} = close(:close_debit_balance, ctx, ctx.b)

    # The balancing Transfers were sent with AMOUNT_MAX and stored with the net balance.
    assert_transfer(closing_a.balancing_transfer_id, amount: 10)
    assert_transfer(closing_b.balancing_transfer_id, amount: 25)
    assert_transfer(closing_a.id, amount: 0, flags: [:pending, :closing_debit])

    assert_account(ctx.a,
      debits_posted: 20,
      credits_posted: 20,
      flags: [:debits_must_not_exceed_credits, :closed]
    )

    assert_account(ctx.b,
      debits_posted: 30,
      credits_posted: 30,
      flags: [:credits_must_not_exceed_debits, :closed]
    )

    assert_account(ctx.c, debits_posted: 25, credits_posted: 10)

    assert {:error, %Ash.Error.Invalid{errors: [%Error.CreateTransfer{status: status}]}} =
             pay(ctx, ctx.bank, ctx.a)

    assert status == :credit_account_already_closed

    # Re-open: void the pending closing Transfer, as an update of the closing row.
    for closing <- [closing_a, closing_b] do
      assert {:ok, _} =
               assert_tigerbeetle_calls([create_transfers: 1], fn ->
                 Recipes.reopen(closing, %{reopen_transfer_id: AshTigerBeetle.ID.generate()})
               end)
    end

    assert_account(ctx.a,
      debits_posted: 20,
      credits_posted: 20,
      flags: [:debits_must_not_exceed_credits]
    )

    assert_account(ctx.b, flags: [:credits_must_not_exceed_debits])
    assert {:ok, _} = pay(ctx, ctx.bank, ctx.a)
  end

  test "closing a closed Account is refused as one chain: no second balancing Transfer",
       ctx do
    assert {:ok, _} = close(:close_credit_balance, ctx, ctx.a)
    ids = %{id: AshTigerBeetle.ID.generate(), balancing_transfer_id: AshTigerBeetle.ID.generate()}

    assert {:error, %Ash.Error.Invalid{errors: [error]}} =
             close(:close_credit_balance, ctx, ctx.a, ids)

    assert %Error.CreateTransfer{status: :debit_account_already_closed, index: 0, chain: 0..1} =
             error

    refute_transfer(ids.balancing_transfer_id)
    refute_transfer(ids.id)
    assert [_one] = Ash.read!(Recipes.AccountClosing)
  end
end
