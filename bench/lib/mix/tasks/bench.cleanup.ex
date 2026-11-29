defmodule Mix.Tasks.Bench.Cleanup do
  @shortdoc "Removes every container and volume with the bench label"
  @moduledoc """
  Removes what a crashed bench run left: every Podman container and volume with the label
  `ash-tb-bench`. It touches nothing without that label. A new run does the same at start.

      mix bench.cleanup
  """
  use Mix.Task

  @impl true
  def run(_args) do
    Bench.Replica.remove_leftovers!()
    Mix.shell().info("removed every container and volume with the label ash-tb-bench")
  end
end
