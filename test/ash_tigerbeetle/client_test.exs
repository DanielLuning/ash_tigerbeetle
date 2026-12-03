defmodule AshTigerBeetle.ClientTest do
  use ExUnit.Case, async: true

  alias AshTigerBeetle.Client
  alias AshTigerBeetle.Error
  alias TigerBeetlex.{Account, ID}

  defp start_client!(opts \\ []) do
    name = :"client_#{System.unique_integer([:positive])}"
    start_supervised!({Client, [name: name] ++ opts})
    name
  end

  describe "options" do
    test "a wrong option raises and names it" do
      assert_raise NimbleOptions.ValidationError, ~r/:cluster_id/, fn ->
        Client.child_spec(cluster_id: -1)
      end

      assert_raise NimbleOptions.ValidationError, ~r/:addresses/, fn ->
        Client.child_spec(addresses: "127.0.0.1:3001")
      end

      assert_raise NimbleOptions.ValidationError, ~r/unknown options \[:timeout\]/, fn ->
        Client.child_spec(timeout: 5_000)
      end
    end

    test "the app config gives cluster_id and addresses; options override it" do
      spec = Client.child_spec(name: :x)
      assert {Client, :start_link, [opts]} = spec.start
      assert opts[:cluster_id] == Application.fetch_env!(:ash_tigerbeetle, :cluster_id)
      assert opts[:addresses] == Application.fetch_env!(:ash_tigerbeetle, :addresses)

      assert Client.child_spec(name: :x, cluster_id: 7).start
             |> elem(2)
             |> hd()
             |> Keyword.fetch!(:cluster_id) == 7
    end
  end

  test "calls reach TigerBeetle through the named client" do
    name = start_client!()
    id = ID.generate()

    assert {:ok, [%{status: :created}]} =
             Client.create_accounts([%Account{id: id, ledger: 1, code: 1}], name: name)

    assert {:ok, [%Account{id: ^id}]} = Client.lookup_accounts([id], name: name)
  end

  test "each call emits a telemetry span with the caller" do
    name = start_client!()
    test = self()

    ref =
      AshTigerBeetle.Test.TelemetryForward.attach(
        [[:ash_tigerbeetle, :client, :request, :stop]],
        &(&1.client == name)
      )

    Task.async(fn -> Client.lookup_transfers([ID.generate(), ID.generate()], name: name) end)
    |> Task.await()

    assert_receive {^ref, _event, %{duration: _}, metadata}
    assert metadata.operation == :lookup_transfers
    assert metadata.client == name
    assert metadata.events == 2
    assert metadata.result == :ok
    assert test in metadata.callers
  end

  test "a call with no client running sends nothing and fails with :not_running" do
    assert {:error, %Error.Client{operation: :lookup_accounts, reason: :not_running, events: 2}} =
             Client.lookup_accounts([ID.generate(), ID.generate()], name: :no_such_client)
  end

  # The outcome of such a call is unknown: TigerBeetle possibly stored the events. The
  # caller gets an error value and sends the same ids again.
  test "a call that waits when the client stops fails with :connection_stopped" do
    # No replica listens on this port, so the call gets no reply and waits.
    {:ok, socket} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, port} = :inet.port(socket)
    :gen_tcp.close(socket)

    name = start_client!(addresses: ["127.0.0.1:#{port}"])
    call = Task.async(fn -> Client.lookup_accounts([ID.generate()], name: name) end)
    assert Task.yield(call, 500) == nil

    :ok = stop_supervised({Client, name})

    assert {:error, %Error.Client{operation: :lookup_accounts, reason: :connection_stopped}} =
             Task.await(call, 5_000)
  end
end
