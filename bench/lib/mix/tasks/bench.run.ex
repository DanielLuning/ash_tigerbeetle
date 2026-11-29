defmodule Mix.Tasks.Bench.Run do
  @shortdoc "Runs the benchmark: two runs of every case on the run's own replica"
  @moduledoc """
  Starts the run's own TigerBeetle replica (no `--development`), runs every case twice in
  paired rounds, writes `bench/results/<stamp>.json` and `.md`, and removes the replica.

      mix bench.run            # every case
      mix bench.run --smoke    # one smoke case, to check the setup
      mix bench.run --rounds 5 --calls 5

  Report only, no gate (design.md section 8, item 4).
  """
  use Mix.Task

  @impl true
  def run(args) do
    {opts, _, _} =
      OptionParser.parse(args, strict: [smoke: :boolean, rounds: :integer, calls: :integer])

    Mix.Task.run("app.start")

    cases_fun = if opts[:smoke], do: &Bench.Cases.smoke/1, else: &Bench.Cases.all/1
    runner_opts = Keyword.take(opts, [:rounds, :calls])

    {result, {json, md}} = Bench.Session.run!(cases_fun, runner_opts)

    Mix.shell().info(File.read!(md))
    Mix.shell().info("results: #{json}")

    if match?({:disagree, _, _}, result.order),
      do: Mix.shell().error("the two runs disagree on the order of the cases")
  end
end
