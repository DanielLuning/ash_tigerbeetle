defmodule AshTigerBeetle.GatePollClientTest do
  # While the client is blocked and the cluster does not answer, the gate keeps at most one
  # poll client alive. A TigerBeetle client with a request in flight cannot be closed: it
  # lives, with a native thread, until the cluster answers, and then registers a session. A
  # new client for each poll would leave one such client for each poll, and when the cluster
  # answers again, past 64 sessions (the cluster's clients_max) they evict the sessions of
  # other clients.
  use ExUnit.Case, async: true

  alias AshTigerBeetle.Client
  alias AshTigerBeetle.Client.Gate
  alias AshTigerBeetle.Test.{Replica, StderrPeer}

  @moduletag timeout: 60_000

  @poll [:ash_tigerbeetle, :client, :poll]
  @unblocked [:ash_tigerbeetle, :client, :unblocked]
  @polls 20

  # The client runs in a peer BEAM, so the native threads of the peer are the clients of this
  # test alone. A port that listens and never accepts is a cluster that does not answer.
  @tag :tmp_dir
  test "polls a cluster that does not answer with one client, and opens when it answers",
       %{tmp_dir: dir} do
    {:ok, socket} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, port} = :inet.port(socket)

    peer = StderrPeer.start!(Path.join(dir, "stderr.log"))
    StderrPeer.collect(peer, [@poll, @unblocked])
    os_pid = StderrPeer.call(peer, System, :pid, [])
    name = :gate_poll_client_test

    StderrPeer.start_process(peer, Client, :start_link, [
      [
        name: name,
        addresses: ["127.0.0.1:#{port}"],
        release_poll: [min: 10, max: 10, timeout: 50]
      ]
    ])

    # The connection's client is alive; the block stops it, and the poll client takes its place.
    before = threads(os_pid)
    :ok = StderrPeer.call(peer, Gate, :block, [name, :client_release_too_high])
    await_polls(peer, @polls)
    assert threads(os_pid) - before <= 0

    # An open with a poll in flight keeps the poll client, and the next block polls with it.
    :ok = StderrPeer.call(peer, Gate, :open, [name])
    :ok = StderrPeer.call(peer, Gate, :block, [name, :client_release_too_high])
    await_polls(peer, 2 * @polls)
    assert threads(os_pid) - before <= 0

    # The cluster answers: the request of the one poll client gets its answer, and the
    # client opens. No poll client is left.
    :gen_tcp.close(socket)
    replica = Replica.start!(port: port)
    on_exit(fn -> Replica.stop!(replica) end)

    # The second open: the first was `Gate.open/1`.
    await(peer, &(Enum.count(&1, fn event -> event == @unblocked end) >= 2), 30_000)
    assert StderrPeer.call(peer, Gate, :state, [name]) == :open
    assert threads(os_pid) - before <= 0
  end

  defp threads(os_pid) do
    case :os.type() do
      {:unix, :linux} ->
        length(File.ls!("/proc/#{os_pid}/task"))

      {:unix, :darwin} ->
        {out, 0} = System.cmd("ps", ["-M", "-p", os_pid])
        length(String.split(out, "\n", trim: true)) - 1
    end
  end

  defp await_polls(peer, n),
    do: await(peer, &(Enum.count(&1, fn event -> event == @poll end) >= n), 10_000)

  defp await(peer, done?, ms) do
    events = StderrPeer.events(peer)

    cond do
      done?.(events) ->
        :ok

      ms > 0 ->
        Process.sleep(100)
        await(peer, done?, ms - 100)

      true ->
        flunk("no such events, got #{inspect(Enum.frequencies(events))}")
    end
  end
end
