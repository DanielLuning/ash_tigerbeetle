defmodule AshTigerBeetle.ClientTest do
  use ExUnit.Case, async: true

  alias AshTigerBeetle.Client
  alias AshTigerBeetle.Error
  alias AshTigerBeetle.Test.TelemetryForward
  alias TigerBeetlex.{Account, ID}

  defp start_client!(opts \\ []) do
    name = :"client_#{System.unique_integer([:positive])}"
    start_supervised!({Client, [name: name] ++ opts})
    name
  end

  # A call has no timeout: the outcome of a write that gets no answer is unknown, and only a
  # retry with the same ids settles it. A port that listens and never accepts is a cluster
  # that does not answer.
  test "a call waits with no error and no end while the cluster does not answer" do
    {:ok, socket} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, port} = :inet.port(socket)
    name = start_client!(addresses: ["127.0.0.1:#{port}"])

    assert AshTigerBeetle.Test.Facts.reply_within(
             fn -> Client.lookup_accounts([ID.generate()], name: name) end,
             2_000
           ) == :no_reply

    :gen_tcp.close(socket)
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
      TelemetryForward.attach(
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

  describe "reads with a filter" do
    setup do
      ledger = Enum.random(1_000..4_000_000_000)
      [a, b] = for _ <- 1..2, do: ID.generate()

      {:ok, [%{status: :created}, %{status: :created}]} =
        Client.create_accounts([
          %Account{
            id: a,
            ledger: ledger,
            code: 1,
            flags: %TigerBeetlex.AccountFlags{history: true}
          },
          %Account{id: b, ledger: ledger, code: 1}
        ])

      {:ok, [%{status: :created}]} =
        Client.create_transfers([
          %TigerBeetlex.Transfer{
            id: ID.generate(),
            debit_account_id: a,
            credit_account_id: b,
            amount: 3,
            ledger: ledger,
            code: 1
          }
        ])

      %{a: a, ledger: ledger}
    end

    defp events_of(operation, fun) do
      me = self()
      ref = make_ref()

      :telemetry.attach(
        ref,
        [:ash_tigerbeetle, :client, :request, :stop],
        fn _, _, meta, _ ->
          if meta.caller == me and meta.operation == operation, do: send(me, {ref, meta.events})
        end,
        nil
      )

      result =
        try do
          AshTigerBeetle.Test.assert_tigerbeetle_calls([{operation, 1}], fun)
        after
          :telemetry.detach(ref)
        end

      assert_received {^ref, 1}
      result
    end

    test "each is one request with one event, and gives the tigerbeetlex records",
         %{a: a, ledger: ledger} do
      both = %TigerBeetlex.AccountFilterFlags{debits: true, credits: true}
      account_filter = %TigerBeetlex.AccountFilter{account_id: a, limit: 10, flags: both}
      query_filter = %TigerBeetlex.QueryFilter{ledger: ledger, limit: 10}

      assert {:ok, [%TigerBeetlex.Transfer{amount: 3}]} =
               events_of(:get_account_transfers, fn ->
                 Client.get_account_transfers(account_filter)
               end)

      assert {:ok, [%TigerBeetlex.AccountBalance{debits_posted: 3}]} =
               events_of(:get_account_balances, fn ->
                 Client.get_account_balances(account_filter)
               end)

      assert {:ok, [_, _]} =
               events_of(:query_accounts, fn -> Client.query_accounts(query_filter) end)

      assert {:ok, [%TigerBeetlex.Transfer{}]} =
               events_of(:query_transfers, fn -> Client.query_transfers(query_filter) end)
    end

    test "a limit that the reply cannot hold gets too_much_data, with no count", %{
      ledger: ledger
    } do
      assert {:error, %Error.Client{operation: :query_transfers, reason: :too_much_data} = e} =
               Client.query_transfers(%TigerBeetlex.QueryFilter{ledger: ledger, limit: 8190})

      assert e.events == 1
      assert Exception.message(e) == "TigerBeetle query_transfers failed: too_much_data"
    end
  end
end
