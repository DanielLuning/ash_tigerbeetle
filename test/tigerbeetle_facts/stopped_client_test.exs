defmodule AshTigerBeetle.Facts.StoppedClientTest do
  # Fact: a TigerBeetle client lives, with a native thread, until it is closed or no process
  # holds it. tigerbeetlex 0.18.1 closes the client when its connection stops, so a stopped
  # connection leaves no thread, also when the process that started it holds the client as
  # garbage on its heap. So `AshTigerBeetle.Client` collects no garbage after a start. Last
  # checked on 0.18.1.
  use ExUnit.Case, async: true

  alias AshTigerBeetle.Test.{Facts, StderrPeer}
  alias TigerBeetlex.{Connection, ID}

  @moduletag tigerbeetle_version: "0.18.1"

  # The client runs in a peer BEAM, so the native threads of the peer are the clients of
  # this test alone. The connection runs under a supervisor, as in `AshTigerBeetle.Client`:
  # `Connection.start_link/1` makes the client in the supervisor.
  @tag :tmp_dir
  test "a stopped connection leaves no client thread, with no garbage collection",
       %{tmp_dir: dir} do
    peer = StderrPeer.start!(Path.join(dir, "stderr.log"))
    name = :stopped_client_test
    opts = [name: name, cluster_id: ID.from_int(0), addresses: Facts.addresses()]
    child = %{id: :connection, start: {Connection, :start_link, [opts]}, type: :supervisor}

    before = StderrPeer.threads(peer)

    supervisor =
      StderrPeer.start_process(peer, Supervisor, :start_link, [[child], [strategy: :one_for_one]])

    assert {:ok, []} =
             StderrPeer.call(peer, Connection, :lookup_accounts, [name, [ID.generate()]])

    assert StderrPeer.threads(peer) == before + 1

    :ok = StderrPeer.call(peer, Supervisor, :terminate_child, [supervisor, :connection])
    assert wait_until(fn -> StderrPeer.threads(peer) == before end)
  end

  defp wait_until(check, tries \\ 50) do
    cond do
      check.() -> true
      tries == 0 -> false
      true -> Process.sleep(100) && wait_until(check, tries - 1)
    end
  end
end
