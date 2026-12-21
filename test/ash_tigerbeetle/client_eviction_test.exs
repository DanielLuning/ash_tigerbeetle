defmodule AshTigerBeetle.ClientEvictionTest do
  # The eviction test: after an eviction, the client stops the connection that answered, its
  # supervisor starts a new session, and the next call works. async: false, so it runs after the
  # async tests. The eviction run keeps the shared default client alive
  # (test/support/eviction.ex), so it evicts no session in use.
  use ExUnit.Case, async: false

  alias AshTigerBeetle.Client
  alias AshTigerBeetle.Error
  alias AshTigerBeetle.Test.Facts.Eviction
  alias AshTigerBeetle.Test.StderrPeer
  alias TigerBeetlex.{Account, ID}

  @moduletag timeout: 120_000

  # The client runs in a peer BEAM: the TigerBeetle client writes the eviction to standard
  # error, and the peer puts that line in a file.
  @tag :tmp_dir
  test "an evicted call fails with Error.Client; the client restarts and works again",
       %{tmp_dir: dir} do
    log = Path.join(dir, "stderr.log")
    peer = StderrPeer.start!(log)
    name = :client_eviction_test
    StderrPeer.start_process(peer, Client, :start_link, [[name: name]])
    call = fn fun, args -> StderrPeer.call(peer, Client, fun, args ++ [[name: name]]) end
    whereis = fn -> StderrPeer.call(peer, GenServer, :whereis, [name]) end

    assert {:ok, _} = call.(:lookup_accounts, [[ID.generate()]])
    old = whereis.()

    :ok = Eviction.register_sessions(70)

    account = %Account{id: ID.generate(), ledger: 1, code: 1}

    # :client_evicted, also when the client's own ping learned of the eviction first (see
    # test/tigerbeetle_facts/eviction_test.exs). The client restarts on it.
    assert {:error, %Error.Client{operation: :create_accounts, reason: reason}} =
             call.(:create_accounts, [[account]])

    assert reason == :client_evicted

    new = await_new_connection(whereis, old)
    assert new != old

    # The evicted request may have been committed; a retry with the same id settles it.
    assert {:ok, [%{status: status}]} = call.(:create_accounts, [[account]])
    assert status in [:created, :exists]
    assert {:ok, [%Account{}]} = call.(:lookup_accounts, [[account.id]])

    lines = StderrPeer.stop_and_read!(peer, log)

    assert [line] = lines, "standard error of the client:\n" <> Enum.join(lines, "\n")
    assert line =~ ~r/^error\(client\): \d+: session evicted: reason=no_session /
  end

  defp await_new_connection(whereis, old, tries \\ 50) do
    case whereis.() do
      pid when is_pid(pid) and pid != old ->
        pid

      _ when tries > 0 ->
        Process.sleep(50)
        await_new_connection(whereis, old, tries - 1)

      other ->
        flunk("no new connection, got #{inspect(other)}")
    end
  end
end
