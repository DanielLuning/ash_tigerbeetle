defmodule AshTigerBeetle.ClientEvictionTest do
  # The eviction test of design.md section 13, item 16: after an eviction, the client stops
  # the connection that answered, its supervisor starts a new session, and the next call
  # works. async: false, so it runs after the async tests. The eviction run keeps the shared
  # default client alive (test/support/eviction.ex), so it evicts no session in use.
  use ExUnit.Case, async: false

  alias AshTigerBeetle.Client
  alias AshTigerBeetle.Error
  alias TigerBeetlex.{Account, ID}

  @moduletag timeout: 120_000

  test "an evicted call fails with Error.Client; the client restarts and works again" do
    name = :client_eviction_test
    start_supervised!({Client, name: name})
    assert {:ok, _} = Client.lookup_accounts([ID.generate()], name: name)
    old = GenServer.whereis(name)

    :ok = AshTigerBeetle.Test.Facts.Eviction.register_sessions(70)

    account = %Account{id: ID.generate(), ledger: 1, code: 1}

    # :client_evicted, or :client_closed when the client's own ping learned of the eviction
    # first (see the facts test, research-6je.30). The client restarts on both.
    assert {:error, %Error.Client{operation: :create_accounts, reason: reason}} =
             Client.create_accounts([account], name: name)

    assert reason in [:client_evicted, :client_closed]

    new = await_new_connection(name, old)
    assert new != old

    # The evicted request may have been committed; a retry with the same id settles it.
    assert {:ok, [%{status: status}]} = Client.create_accounts([account], name: name)
    assert status in [:created, :exists]
    assert {:ok, [%Account{}]} = Client.lookup_accounts([account.id], name: name)
  end

  defp await_new_connection(name, old, tries \\ 50) do
    case GenServer.whereis(name) do
      pid when is_pid(pid) and pid != old ->
        pid

      _ when tries > 0 ->
        Process.sleep(50)
        await_new_connection(name, old, tries - 1)

      other ->
        flunk("no new connection, got #{inspect(other)}")
    end
  end
end
