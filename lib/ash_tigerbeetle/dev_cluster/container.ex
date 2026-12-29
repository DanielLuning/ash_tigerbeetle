defmodule AshTigerBeetle.DevCluster.Container do
  @moduledoc false
  # The `:podman` and `:docker` runners of the dev cluster: the replica runs in TigerBeetle's
  # own image, on the same data file as the native runner (the data directory is mounted at
  # /data), so a native start, stop or reset works on a file that a container formatted, and
  # the other way round. `AshTigerBeetle.DevCluster` decides when to start, stop or reset;
  # this module runs the container engine.
  #
  # Measured with podman 6.2.1 on macOS (its Linux machine, Fedora kernel 7.2) and TigerBeetle
  # 0.18.1:
  #
  #   * TigerBeetle needs io_uring, which the default seccomp profile blocks ("io_uring is not
  #     available ... disabled by seccomp"), so the container runs with `seccomp=unconfined`.
  #     With that alone, podman still fails ("error: Unexpected"), also on a podman volume;
  #     `label=disable` (no SELinux label) fixes it. Both runners pass both options.
  #   * The replica must listen on 0.0.0.0 inside the container: on 127.0.0.1 the published
  #     port takes the connection and the client never gets an answer. The engine publishes
  #     the configured host and port, so the client config is the same for every runner.
  #   * The podman machine on macOS shares only /Users, /private and /var/folders: another
  #     data directory (a RAM disk under /Volumes) fails at the mount.
  #   * The image runs as root. Rootless podman maps root to the user, so the data file
  #     belongs to the user (measured on macOS).
  #
  # Not measured on this machine (no Docker; podman on Linux runs in CI only): rootful Docker
  # runs as the real root, so `:docker` passes `--user` with the user's ids, so that a native
  # start or reset can use the file afterwards; it gets `label=disable` too, which Docker
  # accepts.

  alias AshTigerBeetle.DevCluster.Location

  # The image of the pinned version, by the digest of its index (amd64 and arm64), read
  # from ghcr.io on 2026-12-22. A tag can move; the digest cannot.
  @image "ghcr.io/tigerbeetle/tigerbeetle:0.18.1@sha256:afc62818f58f3ada4dbc806f27cfd02af1734d89dc3657ed3d5ea2e272e604fc"
  @engines [:podman, :docker]
  @label "ash_tigerbeetle.data_file"
  @ready_timeout_ms 30_000

  @doc "The runners that run the replica in a container."
  def engines, do: @engines

  @doc "The pinned image."
  def image, do: @image

  @doc """
  The name of the container of a data directory: `ash_tigerbeetle-<app>-<env>-<hash>`. The
  hash of the data directory keeps the containers of two git worktrees of one app apart:
  each worktree has its own `_build`, so its own data directory.
  """
  def name(app, env, data_dir) do
    hash = :crypto.hash(:sha256, data_dir) |> Base.encode16(case: :lower) |> binary_part(0, 8)
    "ash_tigerbeetle-#{app}-#{env}-#{hash}"
  end

  @doc "The engine's executable. Raises when it is not installed."
  def executable!(engine) do
    System.find_executable(to_string(engine)) ||
      Mix.raise(
        "the #{engine} runner needs `#{engine}`, which is not on the PATH. " <>
          "Install it, or use another runner (--runner native)"
      )
  end

  @doc """
  `{:running, engine}` when a container of this data file runs in an installed engine,
  else `:stopped`. A container with our name but another data file is not ours. An engine
  that cannot answer (the podman machine is stopped, the docker daemon is down) runs no
  container.
  """
  def status(settings) do
    Enum.find_value(@engines, :stopped, fn engine ->
      if System.find_executable(to_string(engine)) &&
           container_state(settings, engine) == :running,
         do: {:running, engine}
    end)
  end

  defp container_state(settings, engine) do
    format = "{{.State.Running}}|{{index .Config.Labels \"#{@label}\"}}"

    case System.cmd(
           to_string(engine),
           ["container", "inspect", "--format", format, settings.container],
           stderr_to_stdout: true
         ) do
      {out, 0} ->
        state(String.split(String.trim(out), "|", parts: 2), Location.data_file(settings))

      _ ->
        :missing
    end
  end

  # A container with our name holds another data file when its label differs: not ours.
  defp state([running, file], file), do: if(running == "true", do: :running, else: :exited)
  defp state(_fields, _file), do: :other

  @doc "Formats the data file in a container: the command for `DevCluster.format!/2`."
  def format!(settings, engine) do
    args =
      ["run", "--rm"] ++
        options(engine) ++
        [
          "-v",
          "#{settings.data_dir}:/data",
          @image,
          "format",
          "--cluster=#{settings.cluster_id}",
          "--replica=0",
          "--replica-count=1",
          "--development",
          "/data/" <> Path.basename(Location.data_file(settings))
        ]

    case System.cmd(to_string(engine), args, stderr_to_stdout: true) do
      {_, 0} ->
        :ok

      {out, code} ->
        Mix.raise(
          "tigerbeetle format in #{engine} failed (exit #{code}):\n#{out}" <>
            mount_hint(out, settings)
        )
    end
  end

  defp mount_hint(out, settings) do
    if out =~ "statfs" do
      "\nThe #{settings.runner} engine cannot mount #{settings.data_dir}. On macOS its " <>
        "Linux machine shares only some folders (for podman: /Users, /private and " <>
        "/var/folders), so a data directory elsewhere, such as a RAM disk under /Volumes, " <>
        "does not work with a container runner." <> variable_hint(settings)
    else
      ""
    end
  end

  defp variable_hint(%{data_dir_env: nil}), do: ""

  defp variable_hint(%{data_dir_env: name}) do
    if System.get_env(name) in [nil, ""],
      do: "",
      else: " #{name} names it: unset it, or use the native runner."
  end

  # See the moduledoc for the reason of each option.
  defp options(engine) do
    ["--security-opt", "seccomp=unconfined", "--security-opt", "label=disable"] ++ user(engine)
  end

  defp user(:docker), do: ["--user", "#{id("-u")}:#{id("-g")}"]
  defp user(:podman), do: []

  defp id(flag) do
    {out, 0} = System.cmd("id", [flag])
    String.trim(out)
  end

  @doc false
  def start_args(settings, engine) do
    file = Location.data_file(settings)

    options(engine) ++
      [
        "--name",
        settings.container,
        "--label",
        "#{@label}=#{file}",
        "-p",
        "#{settings.host}:#{settings.port}:#{settings.port}",
        "-v",
        "#{settings.data_dir}:/data",
        @image,
        "start",
        "--addresses=0.0.0.0:#{settings.port}",
        "--development",
        "/data/" <> Path.basename(file)
      ]
  end

  @doc """
  Prepares a start: removes a container of ours that has exited, so its name is free (a
  detached container stays when the podman machine or the docker daemon stops), and says
  when the engine pulls the image first.
  """
  def prepare!(settings, engine) do
    if container_state(settings, engine) == :exited, do: remove(settings, engine)

    case System.cmd(to_string(engine), ["image", "inspect", @image], stderr_to_stdout: true) do
      {_, 0} -> :ok
      _missing -> Mix.shell().info("Pulling #{@image} with #{engine}")
    end
  end

  @doc """
  Starts the container in the background and returns `{:ok, name}` when the replica
  listens and the published port accepts connections.
  """
  def start_detached!(settings, engine) do
    case System.cmd(to_string(engine), ["run", "-d" | start_args(settings, engine)],
           stderr_to_stdout: true
         ) do
      {_, 0} -> :ok
      {out, code} -> Mix.raise("#{engine} run failed (exit #{code}):\n#{out}")
    end

    wait_until_ready!(settings, engine, System.monotonic_time(:millisecond) + @ready_timeout_ms)

    Mix.shell().info(
      "TigerBeetle #{settings.version} runs for MIX_ENV=#{settings.env} on " <>
        "#{settings.host}:#{settings.port} (#{engine} container #{settings.container}; " <>
        "log: #{engine} logs #{settings.container})"
    )

    {:ok, settings.container}
  end

  # The engine can accept a connection on the published port before the replica listens,
  # so the port alone does not show that it is ready: the replica's log line does.
  defp wait_until_ready!(settings, engine, deadline) do
    cond do
      container_state(settings, engine) != :running ->
        log = logs(settings, engine)
        remove(settings, engine)
        Mix.raise("TigerBeetle stopped during start. Log:\n#{log}")

      logs(settings, engine) =~ "listening on" and Location.port_open?(settings) ->
        :ok

      System.monotonic_time(:millisecond) > deadline ->
        Mix.raise("TigerBeetle did not open #{settings.host}:#{settings.port} in time")

      true ->
        Process.sleep(100)
        wait_until_ready!(settings, engine, deadline)
    end
  end

  defp logs(settings, engine) do
    {out, _} = System.cmd(to_string(engine), ["logs", settings.container], stderr_to_stdout: true)
    out |> String.split("\n") |> Enum.take(-20) |> Enum.join("\n")
  end

  # The BEAM starts a port program in its own process group, so Ctrl+C in the terminal
  # does not reach the engine. As in the native runner, a watcher reads the BEAM's end of
  # stdin through fd 3; when the BEAM exits, stdin closes and the watcher stops the
  # container. `--rm` removes it after the stop.
  #
  # The engine's client can exit before the container: when the BEAM has closed the port,
  # the next log line of the replica is a write to a closed pipe, and the client dies of
  # SIGPIPE. The wrapper then kills the watcher, maybe before the watcher sent its stop, and
  # the container would run on. So the wrapper stops the container after the client exits,
  # whatever the reason; for a container that has stopped already, the stop does nothing.
  @foreground_wrapper ~S"""
  exec 3<&0
  "$ENGINE" "$@" </dev/null & run=$!
  (cat <&3 >/dev/null; "$ENGINE" stop -t 5 "$NAME") >/dev/null 2>&1 & watcher=$!
  wait "$run"; status=$?
  kill "$watcher" 2>/dev/null
  "$ENGINE" stop -t 5 "$NAME" >/dev/null 2>&1
  exit "$status"
  """

  @doc "The port program of a foreground start: `{program, args, env}`."
  def foreground(settings, engine) do
    {System.find_executable("sh"),
     ["-c", @foreground_wrapper, "sh", "run", "--rm" | start_args(settings, engine)],
     [
       {~c"ENGINE", String.to_charlist(executable!(engine))},
       {~c"NAME", String.to_charlist(settings.container)}
     ]}
  end

  @doc "Stops and removes the container of this data file."
  def stop!(settings, engine) do
    case System.cmd(to_string(engine), ["stop", "-t", "5", settings.container],
           stderr_to_stdout: true
         ) do
      {_, 0} -> remove(settings, engine)
      {out, code} -> Mix.raise("#{engine} stop failed (exit #{code}):\n#{out}")
    end
  end

  defp remove(settings, engine) do
    System.cmd(to_string(engine), ["rm", "-f", settings.container], stderr_to_stdout: true)
    :ok
  end
end
