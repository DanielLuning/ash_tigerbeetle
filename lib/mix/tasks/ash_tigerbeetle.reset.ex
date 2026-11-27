defmodule Mix.Tasks.AshTigerbeetle.Reset do
  @shortdoc "Deletes the local TigerBeetle data file of the current MIX_ENV"

  @moduledoc """
  Deletes the data file of the local replica for the current `MIX_ENV`. The next
  `mix ash_tigerbeetle.start` formats a new, empty one.

      mix ash_tigerbeetle.reset
      MIX_ENV=test mix ash_tigerbeetle.reset

  The task refuses while the replica runs. Stop it first with `mix ash_tigerbeetle.stop`.

  TigerBeetle cannot delete records. Reset the test replica whenever you reset the test
  database (for example `MIX_ENV=test mix ecto.reset`), or ids and ledger numbers from the
  database repeat and collide with records of earlier runs.
  """

  use Mix.Task

  alias AshTigerBeetle.DevCluster

  @impl Mix.Task
  def run(args) do
    {_opts, _} = OptionParser.parse!(args, strict: [])
    DevCluster.refuse_windows!()
    Mix.Task.run("app.config")
    DevCluster.reset!(DevCluster.settings())
  end
end
