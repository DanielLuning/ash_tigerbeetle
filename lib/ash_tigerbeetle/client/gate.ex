defmodule AshTigerBeetle.Client.Gate do
  @moduledoc false
  # The release gate of a client: a cluster of another TigerBeetle release refuses the
  # client. A release mismatch is not an eviction: a refused client answers the release
  # status on every request, and a new client gets the same refusal, so a restart would
  # loop. The gate blocks the client, stops the connection, and polls the cluster with a new
  # bare client until a poll gets an answer.
  #
  # A poll with no answer keeps its client: tigerbeetlex has no close, and a client with a
  # request in flight lives until the cluster answers, then registers a session. So the next
  # poll waits for the answer to that request and makes no new client: at most one poll
  # client is alive. With a new client for each poll, each poll with no answer leaves a live
  # client, and when the cluster answers again, more than 64 of them (the cluster's
  # clients_max) evict the sessions of other clients. When the gate stops while a poll has
  # no answer, the stop ends the poll process, but its client stays alive until the cluster
  # answers: one client for each stop.
  #
  # Each timer message carries a token, and only the token of the last timer counts, so a
  # timer of an earlier poll or block does nothing.

  use GenServer

  require Logger

  @release [:client_release_too_low, :client_release_too_high]
  @log_every :timer.minutes(1)

  @doc "`:open`, or `{:blocked, reason, since}` with `since` in native monotonic time."
  def state(client), do: :persistent_term.get({__MODULE__, client}, :open)

  @doc "Blocks the client. A no-op when it is already blocked or the gate is not running."
  def block(client, reason) do
    GenServer.call(gate_name(client), {:block, reason})
  catch
    :exit, _ -> :ok
  end

  @doc """
  Opens a blocked client as a poll with an answer does, without the wait for the poll.
  A no-op when the client is open or the gate is not running. For tests that block a
  shared client: they open it again at once, so a slow poll cannot leave it blocked.
  """
  def open(client) do
    GenServer.call(gate_name(client), :open)
  catch
    :exit, _ -> :ok
  end

  def start_link(opts),
    do: GenServer.start_link(__MODULE__, opts, name: gate_name(Keyword.fetch!(opts, :name)))

  defp gate_name(client), do: :"#{client}.Gate"

  @impl true
  def init(opts) do
    client = Keyword.fetch!(opts, :name)
    poll = Keyword.fetch!(opts, :poll)
    :persistent_term.put({__MODULE__, client}, :open)

    {:ok,
     %{
       client: client,
       supervisor: Keyword.fetch!(opts, :supervisor),
       connection: Keyword.fetch!(opts, :connection),
       min: Keyword.get(poll, :min, 1_000),
       max: Keyword.get(poll, :max, 30_000),
       timeout: Keyword.get(poll, :timeout, 10_000),
       reason: nil,
       since: nil,
       delay: nil,
       task: nil,
       started: nil,
       timer: nil,
       logged: nil
     }}
  end

  @impl true
  def handle_call({:block, _reason}, _from, %{reason: reason} = state) when reason != nil,
    do: {:reply, :ok, state}

  def handle_call({:block, reason}, _from, state) do
    since = System.monotonic_time()
    :persistent_term.put({__MODULE__, state.client}, {:blocked, reason, since})
    Supervisor.terminate_child(state.supervisor, :connection)

    Logger.warning(
      "TigerBeetle client #{inspect(state.client)} blocked: #{reason}; #{remedy(reason)}. " <>
        "Every call fails with AshTigerBeetle.Error.Client until a poll of the cluster " <>
        "gets an answer."
    )

    :telemetry.execute(
      [:ash_tigerbeetle, :client, :blocked],
      %{system_time: System.system_time()},
      %{client: state.client, reason: reason}
    )

    # A poll client that `open/1` kept can answer before the first poll: its poll time
    # starts at the block.
    state = %{
      state
      | reason: reason,
        since: since,
        delay: state.min,
        started: since,
        logged: since
    }

    {:reply, :ok, schedule(state, :poll, state.min)}
  end

  def handle_call(:open, _from, %{reason: nil} = state), do: {:reply, :ok, state}

  # A poll client with no answer stays: the next block polls with it.
  def handle_call(:open, _from, state),
    do: {:reply, :ok, open(state, System.monotonic_time())}

  @impl true
  def handle_info({:poll, token}, %{timer: token} = state) do
    task =
      case state.task do
        nil ->
          connection = state.connection
          Task.async(fn -> check(connection) end)

        waiting ->
          waiting
      end

    state = %{state | task: task, started: System.monotonic_time()}
    {:noreply, schedule(state, :poll_timeout, state.timeout)}
  end

  def handle_info({:poll_timeout, token}, %{timer: token} = state),
    do: {:noreply, polled(:no_answer, state)}

  # The answer of the poll client, also when it comes between two polls.
  def handle_info({ref, result}, %{task: %Task{ref: ref}} = state) do
    Process.demonitor(ref, [:flush])
    state = %{state | task: nil}

    case state.reason do
      nil -> {:noreply, state}
      _blocked -> {:noreply, polled(result, state)}
    end
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp schedule(state, message, ms) do
    token = make_ref()
    Process.send_after(self(), {message, token}, ms)
    %{state | timer: token}
  end

  defp polled(result, state) do
    started = state.started
    now = System.monotonic_time()

    {result, reason} =
      case result do
        {:ok, _} -> {:ok, state.reason}
        {:error, reason} when reason in @release -> {:mismatch, reason}
        {:error, other} -> {{:error, other}, state.reason}
        :no_answer -> {:no_answer, state.reason}
      end

    state = %{state | reason: reason}
    blocked = {:blocked, reason, state.since}

    # A put copies the term to every process heap on change, so only on a change.
    if state(state.client) != blocked,
      do: :persistent_term.put({__MODULE__, state.client}, blocked)

    :telemetry.execute(
      [:ash_tigerbeetle, :client, :poll],
      %{duration: now - started},
      %{client: state.client, reason: reason, result: result}
    )

    if result == :ok, do: open(state, now), else: retry(result, state, now)
  end

  defp open(state, now) do
    case Supervisor.restart_child(state.supervisor, :connection) do
      {:error, reason} when reason not in [:running, :restarting] ->
        retry({:error, {:connection_not_started, reason}}, state, now)

      _started ->
        :persistent_term.put({__MODULE__, state.client}, :open)
        duration = now - state.since

        Logger.info(
          "TigerBeetle client #{inspect(state.client)} unblocked after " <>
            "#{System.convert_time_unit(duration, :native, :millisecond)} ms (#{state.reason})"
        )

        :telemetry.execute(
          [:ash_tigerbeetle, :client, :unblocked],
          %{duration: duration},
          %{client: state.client, reason: state.reason}
        )

        %{state | reason: nil, since: nil, delay: nil, started: nil, timer: nil, logged: nil}
    end
  end

  defp retry(result, state, now) do
    logged =
      if System.convert_time_unit(now - state.logged, :native, :millisecond) >= @log_every do
        Logger.warning(
          "TigerBeetle client #{inspect(state.client)} still blocked: #{state.reason} " <>
            "(last poll: #{inspect(result)}); #{remedy(state.reason)}"
        )

        now
      else
        state.logged
      end

    delay = min(state.delay * 2, state.max)
    schedule(%{state | delay: delay, logged: logged}, :poll, delay)
  end

  defp remedy(:client_release_too_high),
    do: "the client is newer than the cluster: upgrade the cluster"

  defp remedy(:client_release_too_low),
    do: "the cluster no longer supports this client: deploy a newer client"

  # One lookup on a new bare client, so a refused session is never reused.
  defp check(connection) do
    with {:ok, client} <-
           TigerBeetlex.Client.new(
             Keyword.fetch!(connection, :cluster_id),
             Keyword.fetch!(connection, :addresses)
           ),
         {:ok, ref} <- TigerBeetlex.Client.lookup_accounts(client, [<<1::128>>]) do
      TigerBeetlex.Client.receive_and_decode(ref)
    end
  catch
    kind, reason -> {:error, {kind, reason}}
  end
end
