defmodule Recipes.LinkedBatchTest do
  # TigerBeetle's linked events: https://docs.tigerbeetle.com/coding/linked-events/
  # One request of five Transfers: A, the chain B, C, D, and E. A failure in the chain
  # fails the whole chain and nothing else.
  use Recipes.DataCase, async: true

  alias AshTigerBeetle.{CreateTransferResult, Error}

  setup do
    ledger = fresh_ledger()
    bank = open!(ledger)
    # D debits this Account, which holds less than D's amount (exceeds_credits, as in the
    # page's example).
    limited = open!(ledger, [:debits_must_not_exceed_credits])
    other = open!(ledger)
    fund!(bank, limited, ledger, 10)
    %{ledger: ledger, bank: bank, limited: limited, other: other}
  end

  defp transfer(ctx, debit, amount, flags \\ []) do
    %{
      id: AshTigerBeetle.ID.generate(),
      debit_account_id: debit,
      credit_account_id: ctx.other,
      amount: amount,
      ledger: ctx.ledger,
      code: 1,
      flags: flags
    }
  end

  test "a failed event fails its chain; the events outside the chain do not depend on it",
       ctx do
    a = transfer(ctx, ctx.bank, 1)
    b = transfer(ctx, ctx.bank, 2, [:linked])
    c = transfer(ctx, ctx.bank, 3, [:linked])
    d = transfer(ctx, ctx.limited, 11)
    e = transfer(ctx, ctx.bank, 5)

    assert {:ok, [ra, rb, rc, rd, re]} =
             assert_tigerbeetle_calls([create_transfers: 1], fn ->
               Recipes.linked_transfers([a, b, c, d, e])
             end)

    assert %CreateTransferResult{status: :created} = ra
    assert %CreateTransferResult{status: :created} = re

    # The cause has its own status; the other events of the chain fail with it.
    assert %Error.CreateTransfer{index: 3, status: :exceeds_credits} = rd
    assert %Error.CreateTransfer{index: 1, status: :linked_event_failed} = rb
    assert %Error.CreateTransfer{index: 2, status: :linked_event_failed} = rc

    # The chain was rolled back as a whole: only A and E moved money.
    assert_account(ctx.other, credits_posted: 1 + 5)
    for t <- [b, c, d], do: refute_transfer(t.id)
  end

  test "a chain whose events all succeed is stored as a whole", ctx do
    b = transfer(ctx, ctx.bank, 2, [:linked])
    c = transfer(ctx, ctx.bank, 3, [:linked])
    d = transfer(ctx, ctx.limited, 10)

    assert {:ok, results} = Recipes.linked_transfers([b, c, d])
    assert Enum.all?(results, &match?(%CreateTransferResult{status: :created}, &1))
    assert_account(ctx.other, credits_posted: 2 + 3 + 10)
  end

  test "a chain left open at the end of the request is refused; A is not in it", ctx do
    a = transfer(ctx, ctx.bank, 1)
    b = transfer(ctx, ctx.bank, 2, [:linked])

    assert {:ok,
            [
              %CreateTransferResult{status: :created},
              %Error.CreateTransfer{index: 1, status: :linked_event_chain_open}
            ]} = Recipes.linked_transfers([a, b])

    refute_transfer(b.id)
  end
end
