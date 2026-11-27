defmodule AshTigerBeetle.ClientReleaseTest do
  # Design.md section 7, item 7: against an older cluster the client blocks, fails every
  # call at once without sending, polls, and opens when the cluster is upgraded.
  use ExUnit.Case, async: true

  alias AshTigerBeetle.Client
  alias AshTigerBeetle.Error
  alias AshTigerBeetle.Test.Replica
  alias TigerBeetlex.ID

  @moduletag timeout: 180_000

  test "blocks on a release mismatch and opens after the cluster upgrade" do
    old = Replica.start!(version: "0.16.77")
    on_exit(fn -> Replica.stop!(old) end)

    name = :client_release_test

    ref =
      AshTigerBeetle.Test.TelemetryForward.attach(
        [[:ash_tigerbeetle, :client, :blocked], [:ash_tigerbeetle, :client, :unblocked]],
        &(&1.client == name)
      )

    start_supervised!(
      {Client,
       name: name,
       addresses: [Replica.address(old)],
       release_poll: [min: 200, max: 400, timeout: 3_000]}
    )

    assert {:error, %Error.Client{reason: :client_release_too_high}} =
             Client.lookup_accounts([ID.generate()], name: name)

    assert_receive {^ref, [:ash_tigerbeetle, :client, :blocked], _, _}

    # Blocked: the call fails at once, nothing is sent.
    {micros, reply} = :timer.tc(fn -> Client.lookup_accounts([ID.generate()], name: name) end)
    assert {:error, %Error.Client{reason: :client_release_too_high}} = reply
    assert micros < 50_000

    # The cluster is upgraded: the same port now runs the pinned release.
    Replica.stop!(old)
    new = Replica.start!(port: old.port)
    on_exit(fn -> Replica.stop!(new) end)

    assert_receive {^ref, [:ash_tigerbeetle, :client, :unblocked], _, _}, 30_000
    assert {:ok, []} = Client.lookup_accounts([ID.generate()], name: name)
  end
end
