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
  30 seconds. A poll that gets an answer starts the connection again and opens the client.
  `:client_release_too_high` ends when the cluster is upgraded; `:client_release_too_low`
  only when a newer client is deployed.

  ## Telemetry

    * `[:ash_tigerbeetle, :client, :request, :start | :stop | :exception]` - a span for
      each call. Metadata: `:operation`, `:client` (the name), `:events` (the number of
      events or ids), `:caller` (the calling pid) and `:callers` (its `$callers`); the
      `:stop` event adds `:result`, `:ok` or `{:error, reason}`.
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
        start: {TigerBeetlex.Connection, :start_link, [connection_opts]},
        type: :supervisor
      }
    ]

    Supervisor.init(children, strategy: :rest_for_one, max_restarts: 3, max_seconds: 5)
  end

  @doc "Sends `create_accounts` with a list of `TigerBeetlex.Account` structs."
  def create_accounts(accounts, opts \\ []) when is_list(accounts),
    do: call(:create_accounts, accounts, opts)

  @doc "Sends `create_transfers` with a list of `TigerBeetlex.Transfer` structs."
  def create_transfers(transfers, opts \\ []) when is_list(transfers),
    do: call(:create_transfers, transfers, opts)

  @doc "Sends `lookup_accounts` with a list of 16-byte tigerbeetlex ids."
  def lookup_accounts(ids, opts \\ []) when is_list(ids),
    do: call(:lookup_accounts, ids, opts)

  @doc "Sends `lookup_transfers` with a list of 16-byte tigerbeetlex ids."
  def lookup_transfers(ids, opts \\ []) when is_list(ids),
    do: call(:lookup_transfers, ids, opts)

  defp call(operation, payload, opts) do
    name = Keyword.get(opts, :name, __MODULE__)

    metadata = %{
      operation: operation,
      client: name,
      events: length(payload),
      caller: self(),
      callers: Process.get(:"$callers", [])
    }

    :telemetry.span([:ash_tigerbeetle, :client, :request], metadata, fn ->
      result = request(operation, name, payload)
      {result, Map.put(metadata, :result, result_tag(result))}
    end)
  end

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
     Error.Client.exception(operation: operation, reason: reason, events: length(payload))}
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
