defmodule Recipes.RateLimitTest do
  # R7 (research-6je.23): https://docs.tigerbeetle.com/coding/recipes/rate-limiting/
  use Recipes.DataCase, async: true

  alias AshTigerBeetle.Error
  alias Recipes.RateLimit

  # The recipe's windows are 60 seconds and one day; the tests use 1 second, and wait for
  # the expiry as the library's own timeout test does.
  @window 1
  @past_window 2_500

  defp rate_limited(transfers), do: Recipes.rate_limit_transfers(transfers)

  describe "request rate" do
    setup do
      ledger = fresh_ledger()
      operator = open!(ledger)
      user = open!(ledger, [:debits_must_not_exceed_credits])
      {:ok, _} = rate_limited(RateLimit.grant(operator, user, ledger, 10))
      %{ledger: ledger, operator: operator, user: user}
    end

    test "ten requests in the window, the eleventh is refused, and the window refills", ctx do
      request = fn ->
        rate_limited(RateLimit.request(ctx.user, ctx.operator, ctx.ledger, 1, @window))
      end

      assert {:ok, [%{status: :created}]} =
               assert_tigerbeetle_calls([create_transfers: 1], request)

      for _ <- 2..10, do: assert({:ok, _} = request.())

      assert {:error, %Ash.Error.Invalid{errors: [error]}} = request.()
      assert %Error.CreateTransfer{status: :exceeds_credits, index: 0} = error
      assert_account(ctx.user, credits_posted: 10, debits_pending: 10, debits_posted: 0)

      Process.sleep(@past_window)
      assert_account(ctx.user, debits_pending: 0, debits_posted: 0)
      assert {:ok, _} = request.()
    end
  end

  describe "bandwidth" do
    test "requests by size: 10 MB in the window", _ctx do
      ledger = fresh_ledger()
      operator = open!(ledger)
      user = open!(ledger, [:debits_must_not_exceed_credits])
      {:ok, _} = rate_limited(RateLimit.grant(operator, user, ledger, 10_000_000))
      request = fn bytes -> rate_limited(RateLimit.request(user, operator, ledger, bytes, 60)) end

      assert {:ok, _} = request.(6_000_000)

      assert {:error, %Ash.Error.Invalid{errors: [%{status: :exceeds_credits}]}} =
               request.(5_000_000)

      assert {:ok, _} = request.(4_000_000)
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
      assert {{:ok, _}, _} = pay(ctx, 1_000, %{window_seconds: @window})
      assert {{:error, _}, _} = pay(ctx, 1, %{window_seconds: @window})
      Process.sleep(@past_window)
      assert {{:ok, _}, _} = pay(ctx, 1_000, %{window_seconds: @window})
      assert_account(ctx.destination, credits_posted: 2_000)
    end
  end
end
