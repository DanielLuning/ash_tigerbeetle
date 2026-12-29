defmodule AshTigerBeetle.Test.StderrPeer do
  @moduledoc false
  # A second BEAM whose standard error goes to a file. The TigerBeetle client in tigerbeetlex
  # writes its log lines (an eviction, a refused release) straight to the standard error of
  # the operating system process: Logger and the capture of ExUnit cannot catch them. A test
  # that causes such a line runs its client in this peer and asserts on the lines of the
  # file. So the terminal of a test run shows no line, and the line itself is checked.
  #
  # The peer is connected over its standard input and output, with no distribution. So the
  # peer runs only compiled modules (lib, test/support and the dependencies), takes plain
  # terms, and cannot send a message to a test process: telemetry events are collected in
  # the peer, and a test fetches them with a call. Logger of the peer also writes to the
  # file, at the level of the test configuration, so every line of the peer is in one place.

  import ExUnit.Callbacks, only: [on_exit: 1]

  @call_timeout 15_000
  @collector Module.concat(__MODULE__, Events)

  @doc "Starts a peer whose standard error goes to the file `log`. The peer stops on exit."
  def start!(log) do
    erl = System.find_executable("erl") |> String.to_charlist()

    {:ok, peer, _node} =
      :peer.start(%{
        connection: :standard_io,
        # The shell takes the file from the environment, so no path needs quoting.
        exec: {~c"/bin/sh", [~c"-c", ~c"exec \"$0\" \"$@\" 2>\"$STDERR_LOG\"", erl]},
        env: [{~c"STDERR_LOG", String.to_charlist(log)}],
        args: [~c"-noshell" | Enum.flat_map(:code.get_path(), &[~c"-pa", &1])]
      })

    on_exit(fn -> stop(peer) end)

    call(peer, Application, :put_all_env, [
      [ash_tigerbeetle: Application.get_all_env(:ash_tigerbeetle)]
    ])

    for app <- [:elixir, :logger, :telemetry, :tigerbeetlex] do
      {:ok, _} = call(peer, Application, :ensure_all_started, [app])
    end

    :ok = call(peer, __MODULE__, :log_to_stderr, [Logger.level()])
    peer
  end

  @doc """
  The number of native threads of the peer's operating system process: each TigerBeetle
  client that is alive holds one.
  """
  def threads(peer) do
    os_pid = call(peer, System, :pid, [])

    case :os.type() do
      {:unix, :linux} ->
        length(File.ls!("/proc/#{os_pid}/task"))

      {:unix, :darwin} ->
        {out, 0} = System.cmd("ps", ["-M", "-p", os_pid])
        length(String.split(out, "\n", trim: true)) - 1
    end
  end

  @doc "Runs `apply(module, fun, args)` in the peer."
  def call(peer, module, fun, args, timeout \\ @call_timeout),
    do: :peer.call(peer, module, fun, args, timeout)

  @doc """
  Starts a process in the peer with `apply(module, fun, args)`, which returns `{:ok, pid}`.
  The process outlives the call.
  """
  def start_process(peer, module, fun, args),
    do: call(peer, __MODULE__, :start_unlinked, [module, fun, args])

  @doc "Collects the telemetry `events` in the peer. Fetch them with `events/1`."
  def collect(peer, events), do: :ok = call(peer, __MODULE__, :start_collector, [events])

  @doc "The names of the collected telemetry events, oldest first."
  def events(peer), do: call(peer, Agent, :get, [@collector, Enum, :reverse, []])

  @doc """
  Stops the peer and returns the lines of its standard error. The peer stops first, so the
  file holds every line that the peer wrote.
  """
  def stop_and_read!(peer, log) do
    stop(peer)
    log |> File.read!() |> String.split("\n", trim: true)
  end

  defp stop(peer) do
    if Process.alive?(peer), do: :peer.stop(peer)
    :ok
  end

  # Run in the peer.

  @doc false
  def log_to_stderr(level) do
    :ok = :logger.remove_handler(:default)

    :ok =
      :logger.add_handler(:default, :logger_std_h, %{
        config: %{type: :standard_error},
        filter_default: :log,
        filters: [],
        formatter: Logger.default_formatter()
      })

    Logger.configure(level: level)
  end

  @doc false
  def start_unlinked(module, fun, args) do
    {:ok, pid} = apply(module, fun, args)
    # The call runs in a process of its own, which ends with the call.
    Process.unlink(pid)
    pid
  end

  @doc false
  def start_collector(events) do
    {:ok, _} = Agent.start(fn -> [] end, name: @collector)
    :telemetry.attach_many(@collector, events, &__MODULE__.handle_event/4, nil)
  end

  @doc false
  def handle_event(event, _measurements, _metadata, nil),
    do: Agent.update(@collector, &[event | &1])
end
