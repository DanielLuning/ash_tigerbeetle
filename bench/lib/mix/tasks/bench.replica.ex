defmodule Mix.Tasks.Bench.Replica do
  @shortdoc "Starts a bench replica, checks it, and removes it (smoke test of the setup)"
  @moduledoc """
  Runs the preflight, starts the run's own TigerBeetle replica in Podman (no
  `--development`), measures its batch size with one real request, prints the result and
  removes the replica.

      mix bench.replica
  """
  use Mix.Task

  @impl true
  def run(_args) do
    Mix.Task.run("app.start")
    replica = Bench.Replica.start!()
    pre = replica.preflight
    Enum.each(pre.notes, &Mix.shell().info("note: " <> &1))

    try do
      {:ok, conn} =
        TigerBeetlex.Connection.start_link(
          name: :bench_smoke,
          cluster_id: <<0::128>>,
          addresses: [Bench.Replica.address(replica)]
        )

      replica =
        Bench.Replica.check_batch_size(replica, fn accounts ->
          TigerBeetlex.Connection.create_accounts(:bench_smoke, accounts)
        end)

      GenServer.stop(conn)

      Mix.shell().info(
        "replica #{replica.name} (TigerBeetle #{replica.version}) on #{Bench.Replica.address(replica)}: " <>
          "batch size #{inspect(replica.batch_size)}; " <>
          "free disk #{div(pre.disk_free, 1_000_000_000)} GB, free memory " <>
          "#{div(pre.mem_free, 1024 * 1024 * 1024)} GiB"
      )
    after
      Bench.Replica.stop(replica)
      Mix.shell().info("removed the bench replica")
    end
  end
end
