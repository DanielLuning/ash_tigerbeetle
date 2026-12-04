defmodule Mix.Tasks.Bench.Run do
  @shortdoc "Runs the benchmark: two runs of every case on the run's own replica"
  @moduledoc """
  Starts the run's own TigerBeetle replica (no `--development`), runs every case twice in
  paired rounds, writes `bench/results/<stamp>.json` and `.md`, and removes the replica.

      mix bench.run            # every case
      mix bench.run --smoke    # one smoke case, to check the setup
      mix bench.run --only "N=8189"   # only the cases whose name contains the text
      mix bench.run --rounds 5 --calls 5

  Report only, no gate: run it by hand before a release and after a change to a hot path.
  """
  use Mix.Task

  @impl true
  def run(args) do
    {opts, _, _} =
      OptionParser.parse(args,
        strict: [smoke: :boolean, rounds: :integer, calls: :integer, only: :string]
      )

    Mix.Task.run("app.start")

    cases_fun =
      cond do
        opts[:smoke] ->
          &Bench.Cases.smoke/1

        only = opts[:only] ->
          fn ctx -> ctx |> Bench.Cases.all() |> Enum.filter(&String.contains?(&1.name, only)) end

        true ->
          &Bench.Cases.all/1
      end

    runner_opts = Keyword.take(opts, [:rounds, :calls])

    {result, {json, md}} = Bench.Session.run!(cases_fun, runner_opts)

    Mix.shell().info(File.read!(md))
    Mix.shell().info("results: #{json}")

    if match?({:disagree, _}, result.order),
      do: Mix.shell().error("the two runs disagree on the order of the cases")
  end
end
