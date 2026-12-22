defmodule AshTigerBeetle.Client do
  @moduledoc """
  The one shared TigerBeetle client of an application.

  Add it to the supervision tree after the Repo:

      children = [
        MyApp.Repo,
        AshTigerBeetle.Client
      ]

  It reads its options from the app config when it starts:

      config :ash_tigerbeetle,
        cluster_id: 0,
        addresses: ["127.0.0.1:3000"]

  ## Options

  #{NimbleOptions.docs(AshTigerBeetle.Client.Options.schema())}

  Options given to the child spec override the app config. A missing or wrong option
  raises when the client starts.

  ## One client

  TigerBeetle merges concurrent calls of the same operation inside one client, and its
  docs say to share one client. The client wraps one `TigerBeetlex.Connection`. Calls
  have no timeout.

  ## Request size

  One TigerBeetle request takes a limited number of events. The replica sets the limit, and
  the client cannot read it, so the app config gives it:

      config :ash_tigerbeetle, request_events_max: 8189

  The default is 8189, the limit of a replica in TigerBeetle's default configuration. A
  replica started with `--development` (the dev cluster of this library) takes 253 events,
  so set 253 for it. The value counts Accounts and Transfers of 128 bytes. The same value
  is safe for a lookup: measured with TigerBeetle 0.18.1, a default replica takes 8189 ids
  in one lookup, and a replica with `--development` takes 2031.

  A lookup with more ids than the limit is sent as several requests, one after another, and
  the results are joined in the order of the ids. A value above the replica's limit gets
  `too_much_data` from TigerBeetle: that is a configuration error, and the client does not
  try again with a smaller request.

  ## Eviction

  When a call answers `:client_evicted` or `:client_closed`, the client stops the
  connection that answered (that process, not a newer one), and its supervisor starts a
  new one with a new session. The call itself fails with `AshTigerBeetle.Error.Client`;
  the client does not retry it. More than 3 restarts in 5 seconds stop the client, and the
  application's supervisor decides.

  ## Release mismatch

  When a call answers `:client_release_too_high` or `:client_release_too_low`, the client
  blocks: it stops the connection, and every call fails at once with
  `AshTigerBeetle.Error.Client` and the release status, without sending anything. It polls
  the cluster with a new client, first after 1 second and then at doubling intervals up to
  30 seconds. A poll waits up to 10 seconds for an answer. A poll with no answer keeps its
  client, and the next poll waits for the answer to the same request: a TigerBeetle client
  with a request in flight cannot be closed, so a cluster that does not answer gets one
  poll client, not one for each poll. A poll that gets an answer starts the connection
  again and opens the client.
  `:client_release_too_high` ends when the cluster is upgraded; `:client_release_too_low`
  only when a newer client is deployed.

  ## Telemetry

    * `[:ash_tigerbeetle, :client, :request, :start | :stop | :exception]` - a span for
      each request. Metadata: `:operation`, `:client` (the name), `:events` (the number of
      events or ids; 1 for a filter), `:caller` (the calling pid) and `:callers` (its
      `$callers`); the
      `:stop` event adds `:result`, `:ok` or `{:error, reason}`. Inside an action span the
      metadata adds `:parent` (the action span's `:telemetry_span_context`) and `:request`
      (the request's number in the action, from 1).
    * `[:ash_tigerbeetle, :action, :start | :stop | :exception]` - a span for the
      TigerBeetle work of each entry point call: a row action's change (one span for each
      change), a generic create action, a read action, and the Account calculation. An
      aggregate's lookup runs in the Account calculation of the related resource, so it is
      that calculation's span. Metadata: `:resource`, `:action` (`nil` for a calculation),
      `:kind` (`:create`, `:read` or `:calculation`; an update action is `:create`) and
      `:change` (for a change, `{module, position}` in the action's changes, so the two
      spans of an action with an Account change and a Transfer change differ; otherwise
      `nil`). The `:exception` event has the start metadata. The `:stop` event adds
      `:requests`, `:events` (the totals of the span's requests) and `:result` (`:ok` or
      `:error`; refused events in an `{:ok, results}` list are `:ok`). The same work is an
      `Ash.Tracer` span of type `:custom`, named `"tigerbeetle <Resource>.<action>"`, with
      the tracer of the action's context and the `:stop` metadata.
    * `[:ash_tigerbeetle, :client, :blocked]` - the client blocked. Metadata: `:client`,
      `:reason`.
    * `[:ash_tigerbeetle, :client, :poll]` - a poll while blocked. Measurements:
      `:duration`; metadata: `:client`, `:reason`, `:result`.
    * `[:ash_tigerbeetle, :client, :unblocked]` - a poll got an answer and the client
      opened. Measurements: `:duration` (time blocked); metadata: `:client`, `:reason`.
  """

  use Supervisor

  alias AshTigerBeetle.Client.Gate
  alias AshTigerBeetle.Client.Options
  alias AshTigerBeetle.Error

  @stop_on [:client_evicted, :client_closed]
  @release [:client_release_too_low, :client_release_too_high]
  @request_events_max 8189

  @doc """
  The most events (or ids) that the client sends in one request: the app config
  `:request_events_max`, or 8189. See "Request size" in the module docs.

  The value must be an integer from 1 to 8189: no TigerBeetle replica takes more than 8189
  events in one request. The client checks it when it starts, so a wrong value stops the
  boot. The check cannot find a value that is too high for the replica (no API gives the
  replica's limit); that value gets `too_much_data` at the first large request.
  """
  def request_events_max do
    case Application.get_env(:ash_tigerbeetle, :request_events_max, @request_events_max) do
      max when is_integer(max) and max in 1..@request_events_max//1 ->
        max

      other ->
        raise ArgumentError,
              "config :ash_tigerbeetle, :request_events_max must be an integer from 1 to " <>
                "#{@request_events_max} (no TigerBeetle replica takes more in one request), " <>
                "got: #{inspect(other)}"
    end
  end

  @doc false
  def child_spec(opts) do
    opts = Options.validate!(opts)

    %{
      id: {__MODULE__, opts[:name]},
      start: {__MODULE__, :start_link, [opts]},
      type: :supervisor
    }
  end

  @doc "Starts the client. See the module docs for the options."
  def start_link(opts \\ []) do
    opts = Options.validate!(opts)
    Supervisor.start_link(__MODULE__, opts)
  end

  @impl Supervisor
  def init(opts) do
    name = opts[:name]
    # A wrong value stops the boot, not the first request.
    _ = request_events_max()

    connection_opts =
      [
        name: name,
        cluster_id: TigerBeetlex.ID.from_int(opts[:cluster_id]),
        addresses: opts[:addresses]
      ] ++ if(opts[:partitions], do: [partitions: opts[:partitions]], else: [])

    children = [
      {Gate,
       name: name, supervisor: self(), connection: connection_opts, poll: opts[:release_poll]},
      %{
        id: :connection,
        start: {__MODULE__, :start_connection, [connection_opts]},
        type: :supervisor
      }
    ]

    Supervisor.init(children, strategy: :rest_for_one, max_restarts: 3, max_seconds: 5)
  end

  # `TigerBeetlex.Connection.start_link/1` makes the TigerBeetle client in the calling
  # process, this supervisor, and the client stays on the supervisor's heap as garbage. A
  # TigerBeetle client lives, with a native thread and its connections to the cluster, until
  # no process holds it. So without a collection, a connection that a block or an eviction
  # stops leaves its client alive until the next garbage collection of an idle supervisor.
  @doc false
  def start_connection(opts) do
    started = TigerBeetlex.Connection.start_link(opts)
    :erlang.garbage_collect()
    started
  end

  @doc "Sends `create_accounts` with a list of `TigerBeetlex.Account` structs."
  def create_accounts(accounts, opts \\ []) when is_list(accounts),
    do: call(:create_accounts, accounts, opts)

  @doc "Sends `create_transfers` with a list of `TigerBeetlex.Transfer` structs."
  def create_transfers(transfers, opts \\ []) when is_list(transfers),
    do: call(:create_transfers, transfers, opts)

  @doc """
  Sends `lookup_accounts` with a list of 16-byte tigerbeetlex ids, in requests of at most
  `request_events_max/0` ids. TigerBeetle skips an id that it does not know.
  """
  def lookup_accounts(ids, opts \\ []) when is_list(ids),
    do: lookup(:lookup_accounts, ids, opts)

  @doc """
  Sends `lookup_transfers` with a list of 16-byte tigerbeetlex ids, in requests of at most
  `request_events_max/0` ids. TigerBeetle skips an id that it does not know.
  """
  def lookup_transfers(ids, opts \\ []) when is_list(ids),
    do: lookup(:lookup_transfers, ids, opts)

  @doc "Sends `get_account_transfers` with a `TigerBeetlex.AccountFilter`."
  def get_account_transfers(%TigerBeetlex.AccountFilter{} = filter, opts \\ []),
    do: call(:get_account_transfers, filter, opts)

  @doc "Sends `get_account_balances` with a `TigerBeetlex.AccountFilter`."
  def get_account_balances(%TigerBeetlex.AccountFilter{} = filter, opts \\ []),
    do: call(:get_account_balances, filter, opts)

  @doc "Sends `query_accounts` with a `TigerBeetlex.QueryFilter`."
  def query_accounts(%TigerBeetlex.QueryFilter{} = filter, opts \\ []),
    do: call(:query_accounts, filter, opts)

  @doc "Sends `query_transfers` with a `TigerBeetlex.QueryFilter`."
  def query_transfers(%TigerBeetlex.QueryFilter{} = filter, opts \\ []),
    do: call(:query_transfers, filter, opts)

  # One request for each chunk, one after another; the first error stops the lookup. A
  # lookup stores nothing, so a failed lookup leaves nothing behind.
  defp lookup(_operation, [], _opts), do: {:ok, []}

  defp lookup(operation, ids, opts) do
    ids
    |> Enum.chunk_every(request_events_max())
    |> Enum.reduce_while({:ok, []}, fn chunk, {:ok, acc} ->
      case call(operation, chunk, opts) do
        {:ok, records} -> {:cont, {:ok, [records | acc]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, parts} -> {:ok, parts |> Enum.reverse() |> Enum.concat()}
      error -> error
    end
  end

  defp call(operation, payload, opts) do
    name = Keyword.get(opts, :name, __MODULE__)

    events = events(payload)

    metadata =
      Map.merge(
        %{
          operation: operation,
          client: name,
          events: events,
          caller: self(),
          callers: Process.get(:"$callers", [])
        },
        AshTigerBeetle.Telemetry.request(events)
      )

    :telemetry.span([:ash_tigerbeetle, :client, :request], metadata, fn ->
      result = request(operation, name, payload)
      {result, Map.put(metadata, :result, result_tag(result))}
    end)
  end

  # A filter is one event of its request.
  defp events(payload) when is_list(payload), do: length(payload)
  defp events(_filter), do: 1

  defp result_tag({:ok, _}), do: :ok
  defp result_tag({:error, %Error.Client{reason: reason}}), do: {:error, reason}

  defp request(operation, name, payload) do
    case Gate.state(name) do
      {:blocked, reason, _since} -> error(operation, reason, payload)
      :open -> send_request(operation, name, payload)
    end
  end

  defp send_request(operation, name, payload) do
    pid = GenServer.whereis(name)

    result =
      try do
        apply(TigerBeetlex.Connection, operation, [name, payload])
      rescue
        # A connection that is starting has its name but not yet its partitions.
        error in ArgumentError ->
          if partition_lookup?(__STACKTRACE__),
            do: {:error, :not_running},
            else: reraise(error, __STACKTRACE__)
      catch
        :exit, {:noproc, _} -> {:error, :not_running}
        :exit, {{:noproc, _}, _} -> {:error, :not_running}
        :exit, _ -> {:error, :connection_stopped}
      end

    case result do
      {:ok, _} = ok ->
        ok

      {:error, reason} when reason in @release ->
        Gate.block(name, reason)
        error(operation, reason, payload)

      {:error, reason} when reason in @stop_on and is_pid(pid) ->
        stop(pid, reason)
        error(operation, reason, payload)

      {:error, reason} ->
        error(operation, reason, payload)
    end
  end

  defp error(operation, reason, payload) do
    {:error,
     Error.Client.exception(operation: operation, reason: reason, events: events(payload))}
  end

  defp partition_lookup?(stacktrace),
    do: Enum.any?(stacktrace, &match?({PartitionSupervisor, _, _, _}, &1))

  # Stops the connection that answered, by pid: a newer one started by another caller's
  # stop stays. The exit counts toward the supervisor's restart limit.
  defp stop(pid, reason) do
    Supervisor.stop(pid, {:shutdown, reason})
  catch
    :exit, _ -> :ok
  end
end
