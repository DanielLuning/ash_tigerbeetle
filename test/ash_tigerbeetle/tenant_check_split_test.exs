defmodule AshTigerBeetle.TenantCheckSplitTest do
  # A generic action splits a long list into requests of at most `request_events_max` events.
  # The tenant check runs on the whole list before the first request, so an event outside
  # the tenant at the end of the list stops the call before the first request is sent.
  #
  # The tests change the app config, so the module is not async: ExUnit runs it after the
  # async modules, when no other test reads the value.
  use AshTigerBeetle.Test.DataCase, async: false

  import AshTigerBeetle.Test, only: [assert_tigerbeetle_calls: 2]

  alias AshTigerBeetle.ID
  alias AshTigerBeetle.Test.Ledger.{TenantLedgers, TenantWallet}

  setup do
    before = Application.fetch_env(:ash_tigerbeetle, :request_events_max)
    Application.put_env(:ash_tigerbeetle, :request_events_max, 2)

    on_exit(fn ->
      case before do
        {:ok, value} -> Application.put_env(:ash_tigerbeetle, :request_events_max, value)
        :error -> Application.delete_env(:ash_tigerbeetle, :request_events_max)
      end
    end)

    ledger = fresh_ledger()
    other = fresh_ledger()
    TenantLedgers.allow("acme", [ledger])
    %{ledger: ledger, other: other, from: account!(ledger), other_from: account!(other)}
  end

  defp run(transfers) do
    TenantWallet
    |> Ash.ActionInput.for_action(:create_transfers, %{transfers: transfers}, tenant: "acme")
    |> Ash.run_action()
  end

  defp transfer(ledger, from, to) do
    %{
      id: ID.generate(),
      debit_account_id: from,
      credit_account_id: to,
      amount: 1,
      ledger: ledger,
      code: 1
    }
  end

  test "a list in the tenant is split into three requests, with one call of the function",
       ctx do
    to = account!(ctx.ledger)
    list = for _ <- 1..5, do: transfer(ctx.ledger, ctx.from, to)

    assert {:ok, results} = assert_tigerbeetle_calls([create_transfers: 3], fn -> run(list) end)
    assert length(results) == 5

    ledger = ctx.ledger
    assert_received {:tenant_check, "acme", [{:transfer, ^ledger, 1}]}
    refute_received {:tenant_check, _tenant, _pairs}
  end

  test "an event outside the tenant at the end of the list stops the call before any request",
       ctx do
    to = account!(ctx.ledger)
    list = for(_ <- 1..4, do: transfer(ctx.ledger, ctx.from, to))
    list = list ++ [transfer(ctx.other, ctx.other_from, account!(ctx.other))]

    result = assert_tigerbeetle_calls([create_transfers: 0], fn -> run(list) end)

    assert {:error, %Ash.Error.Forbidden{errors: [%AshTigerBeetle.Error.TenantCheck{}]}} =
             result
  end
end
