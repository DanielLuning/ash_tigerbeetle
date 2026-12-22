defmodule Mix.Tasks.AshTigerbeetle.Start do
  @shortdoc "Starts a local TigerBeetle replica for the current MIX_ENV"

  @moduledoc """
  Starts a single-replica TigerBeetle cluster for development or tests.

      mix ash_tigerbeetle.start [--detach] [--runner native|podman|docker]
      MIX_ENV=test mix ash_tigerbeetle.start --detach

  The cluster id and the address come from the app config of the current `MIX_ENV`:

      config :ash_tigerbeetle,
        cluster_id: 0,
        addresses: ["127.0.0.1:" <> System.get_env("TIGERBEETLE_TEST_PORT", "3001")]

  The task downloads the pinned TigerBeetle release for this host into `_build/`, checks
  its sha256, and keeps the data file at `_build/tigerbeetle/<env>/0_0.tigerbeetle`. In
  the test environment it formats a new data file at each start, so a test replica always
  starts empty, and `TIGERBEETLE_TEST_DATA_DIR` puts the data file in another directory
  (a RAM disk: see the testing guide). The dev data file stays.

  Without `--detach`, the replica runs in the foreground; Ctrl+C stops it. With
  `--detach`, it runs in the background, writes a pid file and a log file next to the
  data file, and the task returns when the replica accepts connections.

  The task refuses when a replica of this environment already runs, when another process
  holds the port, and on Windows.

  ## Runners

  The `native` runner (the default) runs the TigerBeetle binary on the host. The `podman`
  and `docker` runners run TigerBeetle's image of the same version, pinned by its digest,
  on the same data file (the data directory is mounted into the container), so the runners
  can take turns on one data file. A container runs with `seccomp=unconfined` and
  `label=disable`, because TigerBeetle needs io_uring, which the default profile blocks. It
  listens on every address inside the container, and the engine publishes the configured
  address on the host. With `--detach`, the container is named
  `ash_tigerbeetle-<app>-<env>-<hash>`; `<engine> logs <name>` shows its log.

  On macOS the engine runs in a Linux machine that shares only some host folders (podman:
  `/Users`, `/private` and `/var/folders`). A data directory elsewhere, such as a RAM disk
  under `/Volumes`, works with the native runner only.

  `mix ash_tigerbeetle.stop` and `mix ash_tigerbeetle.reset` find the replica of either
  kind, whatever the configured runner is.

  ## Options

    * `--detach` - run in the background.
    * `--runner` - `native` (the default), `podman` or `docker`. Overrides
      `config :ash_tigerbeetle, :dev_cluster, runner: ...` for one call.
  """

  use Mix.Task

  alias AshTigerBeetle.DevCluster

  @impl Mix.Task
  def run(args) do
    {opts, _} = OptionParser.parse!(args, strict: [detach: :boolean, runner: :string])
    DevCluster.refuse_windows!()
    Mix.Task.run("app.config")
    runner = DevCluster.check_runner!(opts[:runner])

    DevCluster.start!(DevCluster.settings(runner: runner),
      detach: Keyword.get(opts, :detach, false)
    )
  end
end
