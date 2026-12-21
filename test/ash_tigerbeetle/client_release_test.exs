defmodule AshTigerBeetle.ClientReleaseTest do
  # Against an older cluster the client blocks, fails every call at once without sending, polls,
  # and opens when the cluster is upgraded.
  use ExUnit.Case, async: true

  alias AshTigerBeetle.Client
  alias AshTigerBeetle.Error
  alias AshTigerBeetle.Test.{Replica, StderrPeer}
  alias TigerBeetlex.ID

  @moduletag timeout: 180_000

  @blocked [:ash_tigerbeetle, :client, :blocked]
  @unblocked [:ash_tigerbeetle, :client, :unblocked]

  # The client runs in a peer BEAM: the TigerBeetle client writes the refusal to standard
  # error, and the peer puts that line in a file.
  @tag :tmp_dir
  test "blocks on a release mismatch and opens after the cluster upgrade", %{tmp_dir: dir} do
    old = Replica.start!(version: "0.16.77")
    on_exit(fn -> Replica.stop!(old) end)

    log = Path.join(dir, "stderr.log")
    peer = StderrPeer.start!(log)
    StderrPeer.collect(peer, [@blocked, @unblocked])
    name = :client_release_test

    StderrPeer.start_process(peer, Client, :start_link, [
      [
        name: name,
        addresses: [Replica.address(old)],
        release_poll: [min: 200, max: 400, timeout: 3_000]
      ]
    ])

    lookup = [Client, :lookup_accounts, [[ID.generate()], [name: name]]]

    assert {:error, %Error.Client{reason: :client_release_too_high}} =
             StderrPeer.call(peer, Kernel, :apply, lookup)

    await_event(peer, @blocked, 5_000)

    # Blocked: the call fails at once, nothing is sent. The peer measures the call.
    {micros, reply} = StderrPeer.call(peer, :timer, :tc, lookup)
    assert {:error, %Error.Client{reason: :client_release_too_high}} = reply
    assert micros < 50_000

    # The cluster is upgraded: the same port now runs the pinned release.
    Replica.stop!(old)
    new = Replica.start!(port: old.port)
    on_exit(fn -> Replica.stop!(new) end)

    await_event(peer, @unblocked, 30_000)
    assert {:ok, []} = StderrPeer.call(peer, Kernel, :apply, lookup)

    # The refused session writes the refusal once; Logger of the peer writes the block, and
    # nothing else.
    lines = StderrPeer.stop_and_read!(peer, log)
    output = "standard error of the client:\n" <> Enum.join(lines, "\n")

    {native, logged} = Enum.split_with(lines, &String.starts_with?(&1, "error(client)"))
    assert [refusal] = native, output
    assert refusal =~ ~r/^error\(client\): \d+: session evicted: reason=client_release_too_high /
    assert [_ | _] = logged, output

    for line <- logged do
      assert line =~ ~r/\[warning\] TigerBeetle client :client_release_test (still )?blocked: /,
             output
    end
  end

  defp await_event(peer, event, ms) do
    cond do
      event in StderrPeer.events(peer) ->
        :ok

      ms > 0 ->
        Process.sleep(100)
        await_event(peer, event, ms - 100)

      true ->
        flunk("no #{inspect(event)} event, got #{inspect(StderrPeer.events(peer))}")
    end
  end
end
