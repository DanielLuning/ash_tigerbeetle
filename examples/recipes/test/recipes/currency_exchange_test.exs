defmodule Recipes.CurrencyExchangeTest do
  # TigerBeetle's currency-exchange recipe:
  # https://docs.tigerbeetle.com/coding/recipes/currency-exchange/
  # Two linked Transfers on two ledgers move money through a liquidity Account on each
  # ledger; a third Transfer can take a spread.
  use Recipes.DataCase, async: true

  require Ash.Expr

  alias AshTigerBeetle.{CreateTransferResult, Error}

  # The recipe's example: 100.00 USD at 1.00 USD = 82.42135 INR, both at asset scale 2.
  @rate Decimal.new("82.42135")

  setup do
    usd = fresh_ledger()
    inr = fresh_ledger()
    usd_bank = open!(usd)
    inr_bank = open!(inr)

    ctx = %{
      usd: usd,
      inr: inr,
      a1: open!(usd, [:debits_must_not_exceed_credits]),
      l1: open!(usd),
      l2: open!(inr, [:debits_must_not_exceed_credits]),
      a2: open!(inr)
    }

    fund!(usd_bank, ctx.a1, usd, 20_000)
    fund!(inr_bank, ctx.l2, inr, 1_000_000)
    ctx
  end

  defp input(ctx, extra \\ %{}) do
    Map.merge(
      %{
        source_account_id: ctx.a1,
        source_liquidity_account_id: ctx.l1,
        destination_liquidity_account_id: ctx.l2,
        destination_account_id: ctx.a2,
        source_ledger: ctx.usd,
        destination_ledger: ctx.inr,
        source_amount: 10_000,
        rate: @rate
      },
      extra
    )
  end

  test "two linked Transfers on two ledgers, in one request", ctx do
    exchange =
      assert_tigerbeetle_calls([create_transfers: 1], fn ->
        Recipes.exchange!(input(ctx))
      end)

    # 10000 * 82.42135 = 824213.5, rounded down in favour of the liquidity provider.
    assert exchange.destination_amount == 824_213

    assert_account(ctx.a1, debits_posted: 10_000, credits_posted: 20_000)
    assert_account(ctx.l1, credits_posted: 10_000)
    assert_account(ctx.l2, debits_posted: 824_213, credits_posted: 1_000_000)
    assert_account(ctx.a2, credits_posted: 824_213)

    assert_transfer(exchange.id, ledger: ctx.usd, amount: 10_000, flags: [:linked])
    assert_transfer(exchange.destination_transfer_id, ledger: ctx.inr, amount: 824_213, flags: [])
  end

  test "the spread is a third Transfer in the same chain", ctx do
    exchange =
      assert_tigerbeetle_calls([create_transfers: 1], fn ->
        Recipes.exchange_with_spread!(input(ctx, %{spread: 10}))
      end)

    assert_transfer(exchange.spread_transfer_id, amount: 10, code: 2, flags: [:linked])
    assert_account(ctx.a1, debits_posted: 10_010)
    assert_account(ctx.l1, credits_posted: 10_010)
    assert_account(ctx.a2, credits_posted: 824_213)
  end

  test "not enough liquidity on the destination ledger: the source Transfer is not stored",
       ctx do
    # L2 holds 1_000_000; 20_000 USD would need 1_648_427 INR.
    fund!(open!(ctx.usd), ctx.a1, ctx.usd, 20_000)

    ids = %{
      id: AshTigerBeetle.ID.generate(),
      destination_transfer_id: AshTigerBeetle.ID.generate()
    }

    assert {:error, %Ash.Error.Invalid{errors: [error]}} =
             Recipes.exchange(input(ctx, Map.put(ids, :source_amount, 20_000)))

    assert %Error.CreateTransfer{status: :exceeds_credits, index: 1, chain: 0..1} = error

    # Both or neither.
    refute_transfer(ids.id)
    refute_transfer(ids.destination_transfer_id)
    assert_account(ctx.a1, debits_posted: 0)
    assert_account(ctx.l1, credits_posted: 0)
    assert Ash.read!(Recipes.CurrencyExchange) == []
  end

  test "not enough money on the source Account: the destination Transfer is not stored",
       ctx do
    assert {:error, %Ash.Error.Invalid{errors: [error]}} =
             Recipes.exchange_with_spread(input(ctx, %{source_amount: 19_995, spread: 10}))

    # The spread (index 1) takes the source Account (ctx.a1) past its credits.
    assert %Error.CreateTransfer{status: :exceeds_credits, index: 1, chain: 0..2} = error
    assert_account(ctx.l2, debits_posted: 0)
    assert_account(ctx.a2, credits_posted: 0)
  end

  describe "a retry with the same ids after the row was saved" do
    # The first try stored everything, but the caller did not get the answer.
    setup ctx do
      ids = %{
        id: AshTigerBeetle.ID.generate(),
        destination_transfer_id: AshTigerBeetle.ID.generate()
      }

      assert {:ok, _} = Recipes.exchange(input(ctx, ids))
      %{retry: input(ctx, ids)}
    end

    test "a plain create fails on the row key and sends no request", ctx do
      assert {:error,
              %Ash.Error.Invalid{errors: [%Ash.Error.Changes.InvalidAttribute{field: :id}]}} =
               assert_tigerbeetle_calls([], fn -> Recipes.exchange(ctx.retry) end)
    end

    test "an upsert reaches TigerBeetle, which answers exists: a success", ctx do
      assert {:ok, exchange} =
               assert_tigerbeetle_calls([create_transfers: 1, lookup_transfers: 1], fn ->
                 Recipes.exchange(ctx.retry, upsert?: true)
               end)

      assert [%CreateTransferResult{status: :exists}, %CreateTransferResult{status: :exists}] =
               exchange.__metadata__.tigerbeetle_transfers

      assert_account(ctx.a1, debits_posted: 10_000)
    end

    test "an upsert with changed input is refused, and the row keeps its values", ctx do
      assert {:error, %Ash.Error.Invalid{errors: [error]}} =
               Recipes.exchange(%{ctx.retry | source_amount: 10_001}, upsert?: true)

      assert %Error.CreateTransfer{status: :exists_with_different_amount, index: 0} = error
      assert %{source_amount: 10_000} = Ash.get!(Recipes.CurrencyExchange, ctx.retry.id)
    end

    # The retry pattern of ids.md ("Retries"), passed on the call. The row
    # keeps its values, and the app's comparison refuses any changed stored input.
    test "the documented pattern: the same input gives exists, other input an error", ctx do
      condition =
        Ash.Expr.expr(
          id == upsert_conflict(:id) and
            destination_transfer_id == upsert_conflict(:destination_transfer_id) and
            source_account_id == upsert_conflict(:source_account_id) and
            source_liquidity_account_id == upsert_conflict(:source_liquidity_account_id) and
            destination_liquidity_account_id ==
              upsert_conflict(:destination_liquidity_account_id) and
            destination_account_id == upsert_conflict(:destination_account_id) and
            source_ledger == upsert_conflict(:source_ledger) and
            destination_ledger == upsert_conflict(:destination_ledger) and
            source_amount == upsert_conflict(:source_amount) and
            rate == upsert_conflict(:rate)
        )

      opts = [upsert?: true, upsert_fields: [], upsert_condition: condition]

      assert {:ok, exchange} =
               assert_tigerbeetle_calls([create_transfers: 1, lookup_transfers: 1], fn ->
                 Recipes.exchange(ctx.retry, opts)
               end)

      assert [%CreateTransferResult{status: :exists}, %CreateTransferResult{status: :exists}] =
               exchange.__metadata__.tigerbeetle_transfers

      # A rate that rounds to the same destination amount: TigerBeetle would answer exists,
      # so only the comparison refuses it.
      assert {:error, %Ash.Error.Invalid{errors: [%Ash.Error.Changes.StaleRecord{}]}} =
               assert_tigerbeetle_calls([], fn ->
                 Recipes.exchange(%{ctx.retry | rate: Decimal.new("82.421351")}, opts)
               end)

      assert %{rate: rate} = Ash.get!(Recipes.CurrencyExchange, ctx.retry.id)
      assert Decimal.equal?(rate, @rate)
      assert_account(ctx.a1, debits_posted: 10_000)
    end
  end

  test "an Account with no row: the foreign key refuses the exchange, and no Transfer stays",
       ctx do
    # The Account exists in TigerBeetle but has no Recipes.Account row.
    rowless = AshTigerBeetle.ID.generate()

    AshTigerBeetle.Test.create_accounts!([[id: rowless, ledger: ctx.inr, code: 1]])

    ids = %{
      id: AshTigerBeetle.ID.generate(),
      destination_transfer_id: AshTigerBeetle.ID.generate()
    }

    # The insert fails before the Transfer change's after_action hook, so nothing is sent.
    assert {:error,
            %Ash.Error.Invalid{
              errors: [
                %Ash.Error.Changes.InvalidAttribute{
                  field: :destination_account_id,
                  message: "does not exist"
                }
              ]
            }} =
             assert_tigerbeetle_calls([], fn ->
               Recipes.exchange(input(ctx, Map.put(ids, :destination_account_id, rowless)))
             end)

    refute_transfer(ids.id)
    refute_transfer(ids.destination_transfer_id)
    assert_account(ctx.a1, debits_posted: 0)
  end
end
