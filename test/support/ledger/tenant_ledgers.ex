defmodule AshTigerBeetle.Test.Ledger.TenantLedgers do
  @moduledoc false
  # The tenant check of the fixtures. A real body is a map in the code or a database query;
  # this one reads the ledgers of a tenant from the process dictionary of the test, because
  # each test uses fresh ledgers. It also sends each call to the process that made it, so
  # a test sees the tenant and the pairs that the extension gave.
  @behaviour AshTigerBeetle.TenantCheck

  @doc "Gives `tenant` the ledgers `ledgers` in this test."
  def allow(tenant, ledgers), do: Process.put({__MODULE__, tenant}, ledgers)

  @impl true
  def check(tenant, pairs) do
    send(self(), {:tenant_check, tenant, pairs})

    case tenant do
      "raises" ->
        raise "the body of the check raised"

      "wrong" ->
        :not_ok

      _other ->
        check_ledgers(Process.get({__MODULE__, tenant}), tenant, pairs)
    end
  end

  defp check_ledgers(nil, tenant, _pairs),
    do: {:error, "the tenant #{inspect(tenant)} has no ledgers"}

  defp check_ledgers(ledgers, _tenant, pairs) do
    case Enum.reject(pairs, fn {_kind, ledger, _code} -> ledger in ledgers end) do
      [] -> :ok
      outside -> {:error, "not a ledger of the tenant: #{inspect(outside)}"}
    end
  end
end
