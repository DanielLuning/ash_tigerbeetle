defmodule Recipes.JournalEntryTest do
  # TigerBeetle's multi-debit/credit-transfers recipe:
  # https://docs.tigerbeetle.com/coding/recipes/multi-debit-credit-transfers/
  # A compound entry is a linked chain of Transfers: one to many, many to one, and many to
  # many through a control Account.
  use Recipes.DataCase, async: true

  require Ash.Query

  alias AshTigerBeetle.Error
  alias Recipes.JournalEntry.Legs

  setup do
    usd = fresh_ledger()
    %{usd: usd, opts: [ledger: usd, code: 1], bank: open!(usd)}
  end

  defp record(transfers) do
    assert_tigerbeetle_calls([create_transfers: 1], fn ->
      Recipes.record_entry(%{reference: "entry", transfers: transfers})
    end)
  end

  defp accounts(ctx, n, flags \\ []), do: for(_ <- 1..n, do: open!(ctx.usd, flags))

  # The cumulative credit balance of some Accounts: one database read of the rows and one
  # lookup of their Accounts.
  defp credit_balance(ids) do
    assert_tigerbeetle_calls([lookup_accounts: 1], fn ->
      Recipes.Account
      |> Ash.Query.filter(id in ^ids)
      |> Ash.Query.load(:credit_balance)
      |> Ash.read!()
      |> Enum.sum_by(& &1.credit_balance)
    end)
  end

  test "single debit, multiple credits", ctx do
    a = open!(ctx.usd)
    [x, y, z] = accounts(ctx, 3)

    transfers = Legs.one_to_many(a, [{x, 10_000}, {y, 50}, {z, 10}], ctx.opts)
    assert Enum.map(transfers, & &1.flags) == [[:linked], [:linked], []]
    assert {:ok, entry} = record(transfers)
    assert length(entry.__metadata__.tigerbeetle_transfers) == 3

    assert_account(a, debits_posted: 10_060)
    assert_account(x, credits_posted: 10_000)
    assert_account(y, credits_posted: 50)
    assert_account(z, credits_posted: 10)
  end

  test "multiple debits, single credit; one refused debit stores none of them", ctx do
    [a, b, c] = accounts(ctx, 3, [:debits_must_not_exceed_credits])
    x = open!(ctx.usd)
    fund!(ctx.bank, a, ctx.usd, 10_000)
    fund!(ctx.bank, b, ctx.usd, 50)

    # c holds nothing: its debit is refused, and the chain with it.
    transfers = Legs.many_to_one([{a, 10_000}, {b, 50}, {c, 10}], x, ctx.opts)
    assert {:error, %Ash.Error.Invalid{errors: [error]}} = record(transfers)
    assert %Error.CreateTransfer{status: :exceeds_credits, index: 2, chain: 0..2} = error
    assert %Error.CreateTransfer{path: [:transfers, 2]} = error
    Enum.each(transfers, &refute_transfer(&1.id))

    # The refusal depends on the state, so it burns the id of the Transfer that caused it
    # (ids.md, Retries): the same list again gets id_already_failed, even after c is funded.
    fund!(ctx.bank, c, ctx.usd, 10)

    assert {:error,
            %Ash.Error.Invalid{
              errors: [%Error.CreateTransfer{status: :id_already_failed, index: 2}]
            }} = record(transfers)

    # A new chain with new ids goes through.
    assert {:ok, _} = record(Legs.many_to_one([{a, 10_000}, {b, 50}, {c, 10}], x, ctx.opts))
    assert_account(x, credits_posted: 10_060)
  end

  test "multiple debits, single credit, balancing debits: each pays what it can, in order",
       ctx do
    [a, b, c] = accounts(ctx, 3, [:debits_must_not_exceed_credits])
    x = open!(ctx.usd)
    setup = open!(ctx.usd)
    limit = open!(ctx.usd, [:debits_must_not_exceed_credits])
    fund!(ctx.bank, a, ctx.usd, 60)
    fund!(ctx.bank, b, ctx.usd, 30)
    fund!(ctx.bank, c, ctx.usd, 50)
    # The recipe's condition: the cumulative credit balance of A + B + C is at least 100.
    assert credit_balance([a, b, c]) == 140

    transfers = Legs.balancing_debits([a, b, c], x, 100, [setup: setup, limit: limit], ctx.opts)
    assert {:ok, _} = record(transfers)

    # The stored amounts are what each Account could give: 60, 30, then 10 of c's 50.
    [_, ta, tb, tc, _, tlimit] = transfers
    assert_transfer(ta.id, amount: 60)
    assert_transfer(tb.id, amount: 30)
    assert_transfer(tc.id, amount: 10)
    assert_transfer(tlimit.id, amount: 100)

    assert_account(a, debits_posted: 60, credits_posted: 60)
    assert_account(c, debits_posted: 10, credits_posted: 50)
    assert %{credit_balance: 100} = Recipes.get_account!(x)
    # Both control Accounts end at a net balance of zero.
    assert_account(setup, debits_posted: 200, credits_posted: 200)
    assert_account(limit, debits_posted: 100, credits_posted: 100)
  end

  test "balancing debits: not enough together, so the last Transfer fails the chain", ctx do
    [a, b, c] = accounts(ctx, 3, [:debits_must_not_exceed_credits])
    x = open!(ctx.usd)
    setup = open!(ctx.usd)
    limit = open!(ctx.usd, [:debits_must_not_exceed_credits])
    fund!(ctx.bank, a, ctx.usd, 20)
    fund!(ctx.bank, b, ctx.usd, 30)
    fund!(ctx.bank, c, ctx.usd, 40)
    # The recipe's condition fails: the cumulative credit balance is less than 100.
    assert credit_balance([a, b, c]) == 90

    transfers = Legs.balancing_debits([a, b, c], x, 100, [setup: setup, limit: limit], ctx.opts)
    assert {:error, %Ash.Error.Invalid{errors: [error]}} = record(transfers)

    # The recipe: "transfer 6 will return exceeds_credits".
    assert %Error.CreateTransfer{status: :exceeds_credits, index: 5, chain: 0..5} = error
    Enum.each(transfers, &refute_transfer(&1.id))
    assert %{credit_balance: 0} = Recipes.get_account!(x)
  end

  test "many to many through a control Account", ctx do
    [a, b] = accounts(ctx, 2)
    [x, y, z] = accounts(ctx, 3)
    control = open!(ctx.usd)

    transfers =
      Legs.many_to_many(
        [{a, 10_000}, {b, 50}],
        [{x, 9_000}, {y, 1_000}, {z, 50}],
        control,
        ctx.opts
      )

    assert length(transfers) == 5
    assert {:ok, _} = record(transfers)
    assert_account(control, debits_posted: 10_050, credits_posted: 10_050)
    assert_account(x, credits_posted: 9_000)
    assert_account(z, credits_posted: 50)
  end

  test "many to many: unequal sides are refused before any request", ctx do
    assert_raise ArgumentError, ~r/same total/, fn ->
      Legs.many_to_many([{ctx.bank, 10}], [{ctx.bank, 9}], ctx.bank, ctx.opts)
    end
  end
end
