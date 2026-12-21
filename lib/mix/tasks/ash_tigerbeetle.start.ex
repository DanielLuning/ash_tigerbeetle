defmodule Mix.Tasks.AshTigerbeetle.Start do
  @shortdoc "Starts a local TigerBeetle replica for the current MIX_ENV"

  @moduledoc """
  Starts a single-replica TigerBeetle cluster for development or tests.

      mix ash_tigerbeetle.start [--detach] [--runner native]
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

  ## Options

    * `--detach` - run in the background.
    * `--runner` - `native` (the default). Overrides
      `config :ash_tigerbeetle, :dev_cluster, runner: ...` for one call.
  """

  use Mix.Task

  alias AshTigerBeetle.DevCluster

  @impl Mix.Task
  def run(args) do
    {opts, _} = OptionParser.parse!(args, strict: [detach: :boolean, runner: :string])
    DevCluster.refuse_windows!()
    Mix.Task.run("app.config")
    DevCluster.check_runner!(opts[:runner])
    DevCluster.start!(DevCluster.settings(), detach: Keyword.get(opts, :detach, false))
  end
end
