defmodule AshTigerBeetle.DevCluster.Native do
  @moduledoc false
  # The `:native` runner of the dev cluster: the pinned binary runs on the host, with a pid
  # file and a log file in the data directory. `AshTigerBeetle.DevCluster` decides when to
  # start, stop or reset, and downloads the binary; this module runs the binary.
  #
  # Some functions take `target`, a function that returns the release asset of this host
  # (`DevCluster.target!/0`): the check that a process runs our binary needs it, and it is
  # called only when a live process is found.

  alias AshTigerBeetle.DevCluster.Location

  @ready_timeout_ms 30_000

  @doc false
  def pid_file(%{data_dir: dir}), do: Path.join(dir, "tigerbeetle.pid")
  @doc false
  def log_file(%{data_dir: dir}), do: Path.join(dir, "tigerbeetle.log")

  @doc "Formats the data file with the binary: the command for `DevCluster.format!/2`."
  def format!(settings, binary) do
    args = [
      "format",
      "--cluster=#{settings.cluster_id}",
      "--replica=0",
      "--replica-count=1",
      "--development",
      Location.data_file(settings)
    ]

    case System.cmd(binary, args, stderr_to_stdout: true) do
      {_, 0} -> :ok
      {out, code} -> Mix.raise("tigerbeetle format failed (exit #{code}):\n#{out}")
    end
  end

  @doc false
  def start_args(settings) do
    [
      "start",
      "--addresses=#{settings.host}:#{settings.port}",
      "--development",
      Location.data_file(settings)
    ]
  end

  @doc """
  Starts the binary in the background and returns `{:ok, os_pid}` when the port accepts
  connections.
  """
  def start_detached!(settings, binary, target) do
    log = log_file(settings)
    script = ~S(nohup "$0" "$@" >>"$LOG" 2>&1 </dev/null & echo $!)

    {out, 0} =
      System.cmd("sh", ["-c", script, binary | start_args(settings)], env: [{"LOG", log}])

    pid = String.trim(out)
    File.write!(pid_file(settings), pid)
    wait_until_ready!(settings, pid, target)

    Mix.shell().info(
      "TigerBeetle #{settings.version} runs for MIX_ENV=#{settings.env} on " <>
        "#{settings.host}:#{settings.port} (pid #{pid}, log #{log})"
    )

    {:ok, pid}
  end

  # The BEAM starts a port program in its own process group, so Ctrl+C in the terminal
  # does not reach TigerBeetle. The wrapper watches its stdin, which the BEAM holds open:
  # when the BEAM exits (Ctrl+C twice, or `a` in the BREAK menu), stdin closes and the
  # wrapper stops TigerBeetle with SIGTERM. The wrapper also writes TigerBeetle's own pid.
  # A shell without job control gives a background job /dev/null as stdin, so the watcher
  # reads the real stdin through fd 3.
  @foreground_wrapper ~S"""
  exec 3<&0
  "$0" "$@" </dev/null & tb=$!
  echo "$tb" > "$PID_FILE"
  (cat <&3 >/dev/null; kill -TERM "$tb" 2>/dev/null) >/dev/null 2>&1 & watcher=$!
  wait "$tb"; status=$?
  kill "$watcher" 2>/dev/null
  exit "$status"
  """

  @doc """
  The port program of a foreground start: `{program, args, env}`. The caller removes the
  pid file after the program exits.
  """
  def foreground(settings, binary) do
    {System.find_executable("sh"), ["-c", @foreground_wrapper, binary | start_args(settings)],
     [{~c"PID_FILE", String.to_charlist(pid_file(settings))}]}
  end

  defp wait_until_ready!(settings, pid, target) do
    deadline = System.monotonic_time(:millisecond) + @ready_timeout_ms
    wait_until_ready!(settings, pid, target, deadline)
  end

  defp wait_until_ready!(settings, pid, target, deadline) do
    cond do
      not ours_alive?(settings, pid, target) ->
        File.rm(pid_file(settings))
        Mix.raise("TigerBeetle stopped during start. Log:\n#{log_tail(settings)}")

      Location.port_open?(settings) ->
        :ok

      System.monotonic_time(:millisecond) > deadline ->
        Mix.raise("TigerBeetle did not open #{settings.host}:#{settings.port} in time")

      true ->
        Process.sleep(100)
        wait_until_ready!(settings, pid, target, deadline)
    end
  end

  defp log_tail(settings) do
    case File.read(log_file(settings)) do
      {:ok, text} -> text |> String.split("\n") |> Enum.take(-20) |> Enum.join("\n")
      _ -> "(no log)"
    end
  end

  @doc "`{:running, os_pid}` when the pid file names a live process of our binary, else `:stopped`."
  def status(settings, target) do
    with {:ok, text} <- File.read(pid_file(settings)),
         pid = String.trim(text),
         true <- ours_alive?(settings, pid, target) do
      {:running, pid}
    else
      _ -> :stopped
    end
  end

  @doc "Stops the process with SIGTERM, waits until it is gone and removes the pid file."
  def stop!(settings, pid) do
    {_, 0} = System.cmd("kill", ["-TERM", pid])
    wait_for_exit(settings, pid, 100)
    File.rm(pid_file(settings))
  end

  defp wait_for_exit(_settings, _pid, 0), do: Mix.raise("TigerBeetle did not stop after SIGTERM")

  # Wait until the process is gone, not only until its command changes: while a process
  # exits, `ps` shows its command in parentheses and its port can still accept connections.
  defp wait_for_exit(settings, pid, tries) do
    case System.cmd("ps", ["-p", pid], stderr_to_stdout: true) do
      {_, 0} ->
        Process.sleep(100)
        wait_for_exit(settings, pid, tries - 1)

      _ ->
        :ok
    end
  end

  # A pid can be reused, so a live pid alone is not proof: the command must be our binary.
  defp ours_alive?(settings, pid, target) do
    case System.cmd("ps", ["-p", pid, "-o", "command="], stderr_to_stdout: true) do
      # The dev and test replicas share the binary, so the data file must match too: a
      # stale pid file of one environment never stops the replica of the other.
      {command, 0} ->
        command = String.trim(command)

        our_binary?(settings, command, target) and
          String.ends_with?(command, Location.data_file(settings))

      _ ->
        false
    end
  end

  # A replica that an earlier version of the extension started runs the binary of its own
  # TigerBeetle version, next to ours in the same folder. After a version change it is
  # still ours: stop must stop it, and reset must not delete its data file under it.
  defp our_binary?(settings, command, target) do
    other_versions =
      ~r/\A#{Regex.escape(Path.dirname(settings.binary))}\/tigerbeetle-[^\s\/]+-#{Regex.escape(target.())}\s/

    String.starts_with?(command, settings.binary <> " ") or
      Regex.match?(other_versions, command)
  end
end
