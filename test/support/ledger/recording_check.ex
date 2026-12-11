defmodule AshTigerBeetle.Test.Ledger.RecordingCheck do
  @moduledoc false
  # A tenant check that allows everything and tells the process that called it what it got.
  # Fixtures with other tests use it, so the tests of the extension see the calls and no
  # test is refused.
  @behaviour AshTigerBeetle.TenantCheck

  @impl true
  def check(tenant, pairs) do
    send(self(), {:tenant_check, tenant, pairs})
    :ok
  end
end
