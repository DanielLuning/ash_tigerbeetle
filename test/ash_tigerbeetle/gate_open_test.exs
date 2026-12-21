defmodule AshTigerBeetle.GateOpenTest do
  # A test that blocks a shared client opens it again at once with `Gate.open/1`, so a slow
  # poll cannot leave the client blocked for the next tests.
  use ExUnit.Case, async: true

  alias AshTigerBeetle.Client
  alias AshTigerBeetle.Client.Gate
  alias AshTigerBeetle.Test.TelemetryForward
  alias TigerBeetlex.ID

  test "opens a blocked client at once, and the scheduled poll does not open it twice" do
    name = :gate_open_test

    ref =
      TelemetryForward.attach(
        [[:ash_tigerbeetle, :client, :unblocked], [:ash_tigerbeetle, :client, :poll]],
        &(&1.client == name)
      )

    start_supervised!({Client, name: name, release_poll: [min: 200, max: 400, timeout: 3_000]})

    # Open: a no-op.
    assert Gate.open(name) == :ok
    assert Gate.state(name) == :open

    Gate.block(name, :client_release_too_high)
    assert {:blocked, :client_release_too_high, _} = Gate.state(name)

    assert Gate.open(name) == :ok
    assert Gate.state(name) == :open
    assert_receive {^ref, [:ash_tigerbeetle, :client, :unblocked], _, _}
    assert {:ok, []} = Client.lookup_accounts([ID.generate()], name: name)

    # The poll that the block scheduled (after 200 ms) neither polls nor opens again.
    refute_receive {^ref, [:ash_tigerbeetle, :client, _], _, _}, 600
    assert Gate.state(name) == :open
  end

  test "is a no-op when the gate does not run" do
    assert Gate.open(:no_such_client) == :ok
  end
end
