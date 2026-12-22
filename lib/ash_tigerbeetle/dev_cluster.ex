defmodule AshTigerBeetle.DevCluster do
  @moduledoc false
  # The single-replica TigerBeetle cluster for development and tests, behind
  # `mix ash_tigerbeetle.start`, `mix ash_tigerbeetle.stop` and `mix ash_tigerbeetle.reset`.
  # The `:native` runner runs the pinned binary on the host; `:podman` and `:docker` run the
  # pinned image (`DevCluster.Container`). Every runner uses the same data file, and `start`,
  # `stop` and `reset` see a replica of either kind, whatever the configured runner is.

  alias AshTigerBeetle.DevCluster.Container

  @version "0.18.1"

  # TigerBeetle publishes no checksums or signatures for a release, so the extension pins
  # its own. These values were taken from the 0.18.1 release assets on 2026-12-16.
  @assets %{
    "x86_64-linux" => "9e8f2cd6e0e4b80a846caf73ec3e881cc3dae92f1196e136caab358124d29a49",
    "aarch64-linux" => "3144d2257a5e7abf4d73c8a16e5c0a5a90e50e3078b7cc7f0ae2c599c8ffa147",
    "universal-macos" => "eae7af624c44cd6423a140a3959e0ad22a145de845f855a34e6850b31534114f"
  }

  @port_env %{dev: "TIGERBEETLE_DEV_PORT", test: "TIGERBEETLE_TEST_PORT"}
  # Only the test replica: it starts empty at each start, so its data file can live in
  # memory (a RAM disk), where a request does not wait for a disk sync.
  @data_dir_env %{test: "TIGERBEETLE_TEST_DATA_DIR"}
  @data_file "0_0.tigerbeetle"
  @ready_timeout_ms 30_000
  @port_release_ms 5_000

  @doc "The pinned TigerBeetle version. It must match the tigerbeetlex version in mix.exs."
  def version, do: @version

  @doc false
  def assets, do: @assets

  @doc """
  Builds the settings for one environment from the app config.

  Options override the derived values (used by tests): `:env`, `:cluster_id`, `:addresses`,
  `:data_dir`, `:binary`, `:runner`, `:container`, and `:version` with `:checksums` (a map
  from target to sha256) for another TigerBeetle release than the pinned one.
  """
  def settings(opts \\ []) do
    env = Keyword.get_lazy(opts, :env, &Mix.env/0)
    build_root = Path.dirname(Mix.Project.build_path())

    data_dir =
      Keyword.get_lazy(opts, :data_dir, fn ->
        data_dir(env, build_root, env_value(Map.get(@data_dir_env, env)))
      end)

    cluster_id = Keyword.get_lazy(opts, :cluster_id, fn -> config!(:cluster_id) end)
    addresses = Keyword.get_lazy(opts, :addresses, fn -> config!(:addresses) end)
    {host, port} = parse_address(List.first(List.wrap(addresses)))
    version = Keyword.get(opts, :version, @version)

    %{
      env: env,
      version: version,
      checksums: Keyword.get(opts, :checksums, @assets),
      cluster_id: cluster_id,
      host: host,
      port: port,
      port_env: Map.get(@port_env, env),
      data_dir_env: Map.get(@data_dir_env, env),
      data_dir: data_dir,
      runner: Keyword.get_lazy(opts, :runner, &configured_runner/0),
      container:
        Keyword.get_lazy(opts, :container, fn ->
          Container.name(Mix.Project.config()[:app], env, data_dir)
        end),
      binary:
        Keyword.get_lazy(opts, :binary, fn ->
          Path.join(build_root, "tigerbeetle-#{version}-#{target!()}")
        end)
    }
  end

  @doc """
  The data directory of an environment: `value` (the value of its data directory variable,
  or nil) when it is set, else `_build/tigerbeetle/<env>`.
  """
  def data_dir(env, build_root, value) when value in [nil, ""],
    do: Path.join([build_root, "tigerbeetle", to_string(env)])

  def data_dir(_env, _build_root, value), do: value

  defp env_value(nil), do: nil
  defp env_value(name), do: System.get_env(name)

  defp config!(key) do
    case Application.fetch_env(:ash_tigerbeetle, key) do
      {:ok, value} ->
        value

      :error ->
        Mix.raise("config :ash_tigerbeetle, #{inspect(key)} is not set for MIX_ENV=#{Mix.env()}")
    end
  end

  @doc """
  Parses a TigerBeetle address: `"3001"`, `"127.0.0.1:3001"` or an integer port.
  A bare port means `127.0.0.1`, as in TigerBeetle.
  """
  def parse_address(port) when is_integer(port), do: {"127.0.0.1", port}

  def parse_address(address) when is_binary(address) do
    case String.split(address, ":") do
      [port] -> {"127.0.0.1", parse_port!(port, address)}
      [host, port] -> {host, parse_port!(port, address)}
      _ -> Mix.raise("cannot read the TigerBeetle address #{inspect(address)}")
    end
  end

  def parse_address(other),
    do: Mix.raise("cannot read the TigerBeetle address #{inspect(other)}")

  defp parse_port!(text, address) do
    case Integer.parse(text) do
      {port, ""} when port in 1..65_535 -> port
      _ -> Mix.raise("cannot read the port in the TigerBeetle address #{inspect(address)}")
    end
  end

  @doc "The release asset for this host. Raises on Windows and on other systems."
  def target! do
    target(:os.type(), to_string(:erlang.system_info(:system_architecture)))
  end

  @doc false
  def target({:unix, :darwin}, _arch), do: "universal-macos"

  def target({:unix, :linux}, arch) do
    cond do
      String.starts_with?(arch, "x86_64") -> "x86_64-linux"
      String.starts_with?(arch, "aarch64") -> "aarch64-linux"
      true -> Mix.raise("no TigerBeetle #{@version} release for the architecture #{arch}")
    end
  end

  def target({:win32, _}, _arch), do: raise_on_windows!()

  def target(os, arch),
    do: Mix.raise("no TigerBeetle #{@version} release for #{inspect(os)} #{arch}")

  @doc "Refuses on Windows before any other work: the tasks do not support Windows."
  def refuse_windows! do
    case :os.type() do
      {:win32, _} -> raise_on_windows!()
      _other -> :ok
    end
  end

  @spec raise_on_windows!() :: no_return()
  defp raise_on_windows! do
    Mix.raise("""
    mix ash_tigerbeetle.start, stop and reset do not run on Windows.
    Start TigerBeetle by hand; the testing guide gives the commands.
    """)
  end

  @doc "Refuses any option or argument: for the tasks that take none."
  def no_arguments!(args) do
    case OptionParser.parse!(args, strict: []) do
      {[], []} -> :ok
      {[], extra} -> Mix.raise("unexpected arguments #{inspect(extra)}; the task takes none")
    end
  end

  @runner_names %{"native" => :native, "podman" => :podman, "docker" => :docker}

  @doc """
  The runner from `--runner`, else from `config :ash_tigerbeetle, :dev_cluster, runner: ...`,
  else `:native`. Raises for an unknown runner, and for a container runner whose engine is
  not installed.
  """
  def check_runner!(flag) do
    runner =
      case flag do
        nil -> configured_runner()
        # A name from the command line becomes an atom only when it is a runner.
        text -> Map.get(@runner_names, text, text)
      end

    case runner do
      :native ->
        :native

      engine when engine in [:podman, :docker] ->
        Container.executable!(engine)
        engine

      other ->
        Mix.raise("unknown runner #{inspect(other)}; use :native, :podman or :docker")
    end
  end

  defp configured_runner do
    :ash_tigerbeetle
    |> Application.get_env(:dev_cluster, [])
    |> Keyword.get(:runner, :native)
  end

  ## Binary

  @doc "Downloads and checks the binary when it is missing. Returns its path."
  def ensure_binary!(%{binary: binary} = settings) do
    if File.exists?(binary), do: binary, else: install_binary!(settings)
  end

  defp install_binary!(%{binary: binary, version: version, checksums: checksums}) do
    target = target!()
    asset = "tigerbeetle-#{target}.zip"

    url =
      "https://github.com/tigerbeetle/tigerbeetle/releases/download/#{version}/#{asset}"

    Mix.shell().info("Downloading TigerBeetle #{version} (#{asset})")
    zip = download!(url)
    verify_checksum!(zip, Map.fetch!(checksums, target), asset)

    {:ok, [{_name, executable}]} = :zip.unzip(zip, [:memory])
    File.mkdir_p!(Path.dirname(binary))
    tmp = binary <> ".tmp"
    File.write!(tmp, executable)
    File.chmod!(tmp, 0o755)
    File.rename!(tmp, binary)
    binary
  end

  @doc false
  def verify_checksum!(zip, expected, asset) do
    actual = :crypto.hash(:sha256, zip) |> Base.encode16(case: :lower)

    if actual != expected do
      Mix.raise("""
      The checksum of #{asset} does not match the value pinned in ash_tigerbeetle.
        expected: #{expected}
        actual:   #{actual}
      """)
    end

    :ok
  end

  defp download!(url) do
    {:ok, _} = Application.ensure_all_started([:inets, :ssl])

    ssl = [
      verify: :verify_peer,
      cacerts: :public_key.cacerts_get(),
      depth: 4,
      customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
    ]

    case :httpc.request(:get, {String.to_charlist(url), []}, [ssl: ssl], body_format: :binary) do
      {:ok, {{_, 200, _}, _headers, body}} -> body
      {:ok, {{_, status, _}, _, _}} -> Mix.raise("download of #{url} failed: HTTP #{status}")
      {:error, reason} -> Mix.raise("download of #{url} failed: #{inspect(reason)}")
    end
  end

  ## Start, stop, reset

  @doc false
  def data_file(%{data_dir: dir}), do: Path.join(dir, @data_file)
  @doc false
  def pid_file(%{data_dir: dir}), do: Path.join(dir, "tigerbeetle.pid")
  @doc false
  def log_file(%{data_dir: dir}), do: Path.join(dir, "tigerbeetle.log")

  @doc """
  Starts the replica. With `detach: true` it runs in the background and this function
  returns when the port accepts connections; otherwise it runs in the foreground until
  it stops.
  """
  def start!(settings, opts \\ []) do
    refuse_windows!()
    refuse_if_running!(settings)
    refuse_if_port_taken!(settings)
    detach? = Keyword.get(opts, :detach, false)

    case settings.runner do
      :native ->
        binary = ensure_binary!(settings)
        format!(settings, fn -> native_format!(settings, binary) end)

        if detach?,
          do: start_detached!(settings, binary),
          else: start_foreground!(settings, binary)

      engine ->
        Container.executable!(engine)
        Container.prepare!(settings, engine)
        format!(settings, fn -> Container.format!(settings, engine) end)

        if detach?,
          do: Container.start_detached!(settings, engine),
          else: start_foreground!(settings, Container.foreground(settings, engine))
    end
  end

  # Test reformats at each start, so each test run starts empty; dev keeps its data.
  defp format!(settings, run_format) do
    make_data_dir!(settings)
    file = data_file(settings)
    if settings.env == :test, do: File.rm(file)

    unless File.exists?(file) do
      Mix.shell().info("Formatting #{file}")
      run_format.()
    end
  end

  defp native_format!(settings, binary) do
    args = [
      "format",
      "--cluster=#{settings.cluster_id}",
      "--replica=0",
      "--replica-count=1",
      "--development",
      data_file(settings)
    ]

    case System.cmd(binary, args, stderr_to_stdout: true) do
      {_, 0} -> :ok
      {out, code} -> Mix.raise("tigerbeetle format failed (exit #{code}):\n#{out}")
    end
  end

  defp make_data_dir!(settings) do
    case File.mkdir_p(settings.data_dir) do
      :ok ->
        :ok

      {:error, reason} ->
        hint =
          if settings.data_dir_env && System.get_env(settings.data_dir_env) not in [nil, ""],
            do: " #{settings.data_dir_env} names it: is its volume (the RAM disk) mounted?",
            else: ""

        Mix.raise(
          "Cannot make the data directory #{settings.data_dir} (#{:file.format_error(reason)})." <>
            hint
        )
    end
  end

  @doc false
  def start_args(settings) do
    [
      "start",
      "--addresses=#{settings.host}:#{settings.port}",
      "--development",
      data_file(settings)
    ]
  end

  defp start_detached!(settings, binary) do
    log = log_file(settings)
    script = ~S(nohup "$0" "$@" >>"$LOG" 2>&1 </dev/null & echo $!)

    {out, 0} =
      System.cmd("sh", ["-c", script, binary | start_args(settings)], env: [{"LOG", log}])

    pid = String.trim(out)
    File.write!(pid_file(settings), pid)
    wait_until_ready!(settings, pid)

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

  defp start_foreground!(settings, binary) when is_binary(binary) do
    pid_file = pid_file(settings)

    program =
      {System.find_executable("sh"), ["-c", @foreground_wrapper, binary | start_args(settings)],
       [{~c"PID_FILE", String.to_charlist(pid_file)}]}

    try do
      run_foreground(settings, program)
    after
      File.rm(pid_file)
    end
  end

  defp start_foreground!(settings, {_executable, _args, _env} = program),
    do: run_foreground(settings, program)

  defp run_foreground(settings, {executable, args, env}) do
    port =
      Port.open({:spawn_executable, executable}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: args,
        env: env
      ])

    Mix.shell().info(
      "TigerBeetle #{settings.version} runs for MIX_ENV=#{settings.env} on " <>
        "#{settings.host}:#{settings.port}. Press Ctrl+C twice to stop it."
    )

    stream_until_exit(port)
  end

  defp stream_until_exit(port) do
    receive do
      {^port, {:data, data}} ->
        IO.write(data)
        stream_until_exit(port)

      {^port, {:exit_status, status}} ->
        {:exited, status}
    end
  end

  defp wait_until_ready!(settings, pid) do
    deadline = System.monotonic_time(:millisecond) + @ready_timeout_ms
    wait_until_ready!(settings, pid, deadline)
  end

  defp wait_until_ready!(settings, pid, deadline) do
    cond do
      not ours_alive?(settings, pid) ->
        File.rm(pid_file(settings))
        Mix.raise("TigerBeetle stopped during start. Log:\n#{log_tail(settings)}")

      port_open?(settings) ->
        :ok

      System.monotonic_time(:millisecond) > deadline ->
        Mix.raise("TigerBeetle did not open #{settings.host}:#{settings.port} in time")

      true ->
        Process.sleep(100)
        wait_until_ready!(settings, pid, deadline)
    end
  end

  defp log_tail(settings) do
    case File.read(log_file(settings)) do
      {:ok, text} -> text |> String.split("\n") |> Enum.take(-20) |> Enum.join("\n")
      _ -> "(no log)"
    end
  end

  @doc """
  Stops the replica that `start` started for this environment: a native process by
  SIGTERM, a container with the engine's `stop`. It never stops a process or a container
  it did not start.
  """
  def stop!(settings) do
    refuse_windows!()

    case status(settings) do
      {:running, pid} ->
        {_, 0} = System.cmd("kill", ["-TERM", pid])
        wait_for_exit(settings, pid, 100)
        File.rm(pid_file(settings))
        wait_for_port(settings, System.monotonic_time(:millisecond) + @port_release_ms)
        Mix.shell().info("Stopped TigerBeetle for MIX_ENV=#{settings.env} (pid #{pid})")
        :stopped

      {:container, engine} ->
        Container.stop!(settings, engine)
        wait_for_port(settings, System.monotonic_time(:millisecond) + @port_release_ms)

        Mix.shell().info(
          "Stopped TigerBeetle for MIX_ENV=#{settings.env} (#{engine} container #{settings.container})"
        )

        :stopped

      :stopped ->
        File.rm(pid_file(settings))
        Mix.shell().info("No TigerBeetle replica runs for MIX_ENV=#{settings.env}")
        :not_running
    end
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

  # On Linux the listening socket can outlive the process by some tens of milliseconds
  # (measured: about 25 ms in 2 of 53 stops), so a start right after the stop could find
  # the port open. Wait until a start would not refuse the port. After the limit, return
  # anyway: the process is gone, and a start names the port if it is still held.
  defp wait_for_port(settings, deadline) do
    cond do
      not port_open?(settings) and port_free?(settings) ->
        :ok

      System.monotonic_time(:millisecond) > deadline ->
        :ok

      true ->
        Process.sleep(20)
        wait_for_port(settings, deadline)
    end
  end

  @doc "Deletes the data file. Refuses while the replica runs."
  def reset!(settings) do
    refuse_windows!()

    case status(settings) do
      {:running, pid} ->
        Mix.raise("""
        TigerBeetle runs for MIX_ENV=#{settings.env} (pid #{pid}). Stop it first:
            MIX_ENV=#{settings.env} mix ash_tigerbeetle.stop
        """)

      {:container, engine} ->
        Mix.raise("""
        TigerBeetle runs for MIX_ENV=#{settings.env} (#{engine} container #{settings.container}). Stop it first:
            MIX_ENV=#{settings.env} mix ash_tigerbeetle.stop
        """)

      :stopped ->
        File.rm(pid_file(settings))
        file = data_file(settings)

        case File.rm(file) do
          :ok -> Mix.shell().info("Deleted #{file}; the next start formats a new one")
          {:error, :enoent} -> Mix.shell().info("No data file at #{file}")
        end

        :ok
    end
  end

  @doc """
  `{:running, os_pid}` when the pid file names a live process of our binary,
  `{:container, engine}` when a container of this data file runs, else `:stopped`. It looks
  for both kinds whatever the configured runner is, so a task never misses a replica that
  the other kind of runner started.
  """
  def status(settings) do
    with {:ok, text} <- File.read(pid_file(settings)),
         pid = String.trim(text),
         true <- ours_alive?(settings, pid) do
      {:running, pid}
    else
      _ ->
        case Container.status(settings) do
          {:running, engine} -> {:container, engine}
          :stopped -> :stopped
        end
    end
  end

  # A pid can be reused, so a live pid alone is not proof: the command must be our binary.
  defp ours_alive?(settings, pid) do
    case System.cmd("ps", ["-p", pid, "-o", "command="], stderr_to_stdout: true) do
      # The dev and test replicas share the binary, so the data file must match too: a
      # stale pid file of one environment never stops the replica of the other.
      {command, 0} ->
        command = String.trim(command)

        our_binary?(settings, command) and String.ends_with?(command, data_file(settings))

      _ ->
        false
    end
  end

  # A replica that an earlier version of the extension started runs the binary of its own
  # TigerBeetle version, next to ours in the same folder. After a version change it is
  # still ours: stop must stop it, and reset must not delete its data file under it.
  defp our_binary?(settings, command) do
    other_versions =
      ~r/\A#{Regex.escape(Path.dirname(settings.binary))}\/tigerbeetle-[^\s\/]+-#{Regex.escape(target!())}\s/

    String.starts_with?(command, settings.binary <> " ") or
      Regex.match?(other_versions, command)
  end

  defp refuse_if_running!(settings) do
    case status(settings) do
      :stopped ->
        :ok

      running ->
        which =
          case running do
            {:running, pid} -> "pid #{pid}"
            {:container, engine} -> "#{engine} container #{settings.container}"
          end

        Mix.raise("""
        TigerBeetle already runs for MIX_ENV=#{settings.env} (#{which}, data #{settings.data_dir}).
        Stop it with: MIX_ENV=#{settings.env} mix ash_tigerbeetle.stop
        """)
    end
  end

  defp refuse_if_port_taken!(settings) do
    if port_open?(settings) or not port_free?(settings) do
      hint =
        if settings.port_env,
          do: "Set #{settings.port_env} to a free port to use another one.",
          else: "Change the port in the addresses config."

      Mix.raise(
        "Another process holds #{settings.host}:#{settings.port}, so TigerBeetle cannot start. " <>
          hint
      )
    end
  end

  @doc false
  def port_open?(settings) do
    case :gen_tcp.connect(String.to_charlist(settings.host), settings.port, [], 500) do
      {:ok, socket} ->
        :gen_tcp.close(socket)
        true

      {:error, _} ->
        false
    end
  end

  # The bind that TigerBeetle does: it sets SO_REUSEADDR, so a socket in TIME_WAIT does not
  # stop it. A stop leaves one when a client was connected, on Linux and on macOS, because
  # the replica closes the connection first; that socket holds the port for up to a minute. A live
  # listener still fails this bind, except a listener on 0.0.0.0 on macOS, which
  # `port_open?` finds.
  defp port_free?(settings) do
    {:ok, ip} = :inet.getaddr(String.to_charlist(settings.host), :inet)

    case :gen_tcp.listen(settings.port, ip: ip, reuseaddr: true) do
      {:ok, socket} ->
        :gen_tcp.close(socket)
        true

      {:error, _} ->
        false
    end
  end
end
