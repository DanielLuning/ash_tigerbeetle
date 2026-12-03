defmodule Recipes.RateLimitTest do
  # TigerBeetle's rate-limiting recipe:
  # https://docs.tigerbeetle.com/coding/recipes/rate-limiting/
  # Pending Transfers with the window as timeout limit the requests, the bandwidth or the
  # amount of a user in each window.
  use Recipes.DataCase, async: true

  alias AshTigerBeetle.{CreateTransferResult, Error}
  alias Recipes.RateLimit

  # The recipe's windows are 60 seconds and one day. The refused-request tests use 60
  # seconds, so no hold can expire during the test on a slow runner. The refill tests use a
  # 1-second window with one call before the wait, and wait 2.5 seconds, as the library's
  # own timeout test does.
  @window 60
  @short_window 1
  @past_short_window 2_500

  defp rate_limited(transfers), do: Recipes.rate_limit_transfers(transfers)

  describe "request rate" do
    setup do
      ledger = fresh_ledger()
      operator = open!(ledger)
      user = open!(ledger, [:debits_must_not_exceed_credits])
      {:ok, _} = rate_limited(RateLimit.grant(operator, user, ledger, 10))
      %{ledger: ledger, operator: operator, user: user}
    end

    defp request(ctx, units, window) do
      rate_limited(RateLimit.request(ctx.user, ctx.operator, ctx.ledger, units, window))
    end

    test "ten requests in the window, the eleventh is refused", ctx do
      assert {:ok, [%CreateTransferResult{status: :created}]} =
               assert_tigerbeetle_calls([create_transfers: 1], fn -> request(ctx, 1, @window) end)

      for _ <- 2..10,
          do: assert({:ok, [%CreateTransferResult{status: :created}]} = request(ctx, 1, @window))

      # The generic action gives one result for each event; a refusal is a result: the
      # error itself.
      assert {:ok, [%Error.CreateTransfer{status: :exceeds_credits, index: 0}]} =
               request(ctx, 1, @window)

      assert_account(ctx.user, credits_posted: 10, debits_pending: 10, debits_posted: 0)
    end

    test "the window refills when the holds expire", ctx do
      # One call takes all ten units, so the expiry cannot start before the last hold.
      assert {:ok, [%CreateTransferResult{status: :created}]} = request(ctx, 10, @short_window)
      assert {:ok, [%Error.CreateTransfer{status: :exceeds_credits}]} = request(ctx, 1, @window)

      Process.sleep(@past_short_window)
      assert_account(ctx.user, debits_pending: 0, debits_posted: 0)
      assert {:ok, [%CreateTransferResult{status: :created}]} = request(ctx, 1, @window)
    end
  end

  describe "bandwidth" do
    test "requests by size: 10 MB in the window", _ctx do
      ledger = fresh_ledger()
      operator = open!(ledger)
      user = open!(ledger, [:debits_must_not_exceed_credits])
      {:ok, _} = rate_limited(RateLimit.grant(operator, user, ledger, 10_000_000))
      request = fn bytes -> rate_limited(RateLimit.request(user, operator, ledger, bytes, 60)) end

      assert {:ok, [%CreateTransferResult{status: :created}]} = request.(6_000_000)
      assert {:ok, [%Error.CreateTransfer{status: :exceeds_credits}]} = request.(5_000_000)
      assert {:ok, [%CreateTransferResult{status: :created}]} = request.(4_000_000)
      assert_account(user, debits_pending: 10_000_000)
    end
  end

  describe "transfer amount" do
    setup do
      [limits, usd] = [fresh_ledger(), fresh_ledger()]
      limit_operator = open!(limits)
      limit_account = open!(limits, [:debits_must_not_exceed_credits])
      bank = open!(usd)
      account = open!(usd, [:debits_must_not_exceed_credits])
      {:ok, _} = rate_limited(RateLimit.grant(limit_operator, limit_account, limits, 1_000))
      fund!(bank, account, usd, 5_000)

      %{
        limits: limits,
        usd: usd,
        limit_operator: limit_operator,
        limit_account: limit_account,
        account: account,
        destination: open!(usd)
      }
    end

    defp pay(ctx, amount, extra \\ %{}) do
      ids = %{id: AshTigerBeetle.ID.generate(), limit_transfer_id: AshTigerBeetle.ID.generate()}

      input =
        Map.merge(ids, %{
          limit_account_id: ctx.limit_account,
          limit_operator_account_id: ctx.limit_operator,
          limit_ledger: ctx.limits,
          account_id: ctx.account,
          destination_account_id: ctx.destination,
          ledger: ctx.usd,
          amount: amount
        })
        |> Map.merge(extra)

      result =
        assert_tigerbeetle_calls([create_transfers: 1], fn -> Recipes.limited_pay(input) end)

      {result, ids}
    end

    test "at most 1000 a day: a payment past the limit is refused with its limit Transfer",
         ctx do
      assert {{:ok, payment}, _} = pay(ctx, 600)
      assert payment.window_seconds == 86_400

      assert {{:error, %Ash.Error.Invalid{errors: [error]}}, ids} = pay(ctx, 500)
      assert %Error.CreateTransfer{status: :exceeds_credits, index: 0, chain: 0..1} = error
      refute_transfer(ids.id)
      refute_transfer(ids.limit_transfer_id)

      assert {{:ok, _}, _} = pay(ctx, 400)
      assert_account(ctx.account, debits_posted: 1_000)
      assert_account(ctx.destination, credits_posted: 1_000)
      assert_account(ctx.limit_account, debits_pending: 1_000)
    end

    test "the limit refills when the window ends; the payments stay", ctx do
      assert {{:ok, _}, _} = pay(ctx, 1_000, %{window_seconds: @short_window})
      assert {{:error, _}, _} = pay(ctx, 1)
      Process.sleep(@past_short_window)
      assert {{:ok, _}, _} = pay(ctx, 1_000)
      assert_account(ctx.destination, credits_posted: 2_000)
    end
  end
end
