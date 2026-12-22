defmodule Mix.Tasks.AshTigerbeetle.Stop do
  @shortdoc "Stops the local TigerBeetle replica of the current MIX_ENV"

  @moduledoc """
  Stops the replica that `mix ash_tigerbeetle.start --detach` started for the current
  `MIX_ENV`, with SIGTERM.

      mix ash_tigerbeetle.stop
      MIX_ENV=test mix ash_tigerbeetle.stop

  The task stops only the process named in its own pid file, and only when that process
  is the TigerBeetle binary the start task installed, or the container that the start
  task named for this data file (`podman stop` or `docker stop`), whatever the configured
  runner is. It never stops another process or container.
  """

  use Mix.Task

  alias AshTigerBeetle.DevCluster

  @impl Mix.Task
  def run(args) do
    DevCluster.no_arguments!(args)
    DevCluster.refuse_windows!()
    Mix.Task.run("app.config")
    DevCluster.stop!(DevCluster.settings())
  end
end
