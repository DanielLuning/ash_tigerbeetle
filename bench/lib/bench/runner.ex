defmodule Bench.Runner do
  @moduledoc false
  # The paired-rounds runner (design.md section 8, items 2 and 7).
  #
  # For each case: one warm-up call of each variant, then `rounds` rounds of `calls` calls
  # of each variant. Inside a round the variants alternate, and the order rotates from call
  # to call, so no variant always runs first. Each call runs in a fresh BEAM process; setup
  # and teardown run outside the timed region. A round's added cost is the median `:with`
  # time minus the median `:without` time of that round. The case result keeps every
  # round's values.

  alias Bench.{Case, Stats}

  @defaults [rounds: 5, calls: 5]

  @doc "Runs the cases once (one run) and returns a list of case results."
  def run(cases, opts \\ []) do
    opts = Keyword.merge(@defaults, opts)
    Enum.map(cases, &run_case(&1, opts))
  end

  def run_case(%Case{} = c, opts) do
    variants = variant_order(c)
    if c.prepare, do: c.prepare.()

    # Warm-up: one call of each variant, not recorded.
    Enum.each(variants, &time_call(c, &1))
    if c.round_teardown, do: c.round_teardown.()

    rounds =
      for round <- 1..opts[:rounds] do
        times =
          for i <- 0..(opts[:calls] - 1), variant <- rotate(variants, i), reduce: %{} do
            acc ->
              micros = time_call(c, variant)
              Map.update(acc, variant, [micros], &[micros | &1])
          end

        if c.round_teardown, do: c.round_teardown.()
        round_result(round, times)
      end

    summarize(c, rounds)
  end

  defp variant_order(%Case{variants: variants}) do
    Enum.filter([:with, :without, :raw], &Map.has_key?(variants, &1))
  end

  defp rotate(list, i) do
    k = rem(i, length(list))
    Enum.drop(list, k) ++ Enum.take(list, k)
  end

  @doc "Times one call of a variant in a fresh process. Returns microseconds."
  def time_call(%Case{concurrency: 1} = c, variant) do
    input = c.setup.(variant)
    fun = Map.fetch!(c.variants, variant)
    micros = in_fresh_process(fn -> timed(fn -> fun.(input) end) end) |> checked()
    if c.teardown, do: c.teardown.(variant, input)
    micros
  end

  # C concurrent calls, timed together from the first start to the last end.
  def time_call(%Case{concurrency: n} = c, variant) when n > 1 do
    inputs = for _ <- 1..n, do: c.setup.(variant)
    fun = Map.fetch!(c.variants, variant)

    micros =
      in_fresh_process(fn ->
        timed(fn ->
          inputs
          |> Task.async_stream(fun, max_concurrency: n, timeout: :infinity, ordered: false)
          |> Enum.find(:ok, &match?({:ok, {:error, _}}, &1))
          |> case do
            {:ok, error} -> error
            :ok -> :ok
          end
        end)
      end)
      |> checked()

    if c.teardown, do: Enum.each(inputs, &c.teardown.(variant, &1))
    micros
  end

  defp timed(fun) do
    t0 = System.monotonic_time(:microsecond)
    result = fun.()
    t1 = System.monotonic_time(:microsecond)
    {t1 - t0, result}
  end

  # A call that fails makes the measurement worthless: stop the case, do not time errors.
  defp checked({_micros, {:error, error}}),
    do: raise("a bench call failed: #{inspect(error, limit: 5)}")

  defp checked({micros, _result}), do: micros

  defp in_fresh_process(fun) do
    {pid, ref} = spawn_monitor(fn -> exit({:bench_result, fun.()}) end)

    receive do
      {:DOWN, ^ref, :process, ^pid, {:bench_result, timed}} -> timed
      {:DOWN, ^ref, :process, ^pid, reason} -> raise "a bench call crashed: #{inspect(reason)}"
    end
  end

  defp round_result(round, times) do
    medians = Map.new(times, fn {variant, values} -> {variant, Stats.median(values)} end)

    added =
      if medians[:with] && medians[:without], do: medians[:with] - medians[:without]

    %{round: round, times: times, medians: medians, added: added}
  end

  @doc "Median and spread of the paired added cost over the rounds, and k against raw."
  def summarize(%Case{} = c, rounds) do
    added = rounds |> Enum.map(& &1.added) |> Enum.reject(&is_nil/1)
    raw = rounds |> Enum.map(& &1.medians[:raw]) |> Enum.reject(&is_nil/1)

    median_added = Stats.median(added)
    median_raw = Stats.median(raw)

    %{
      name: c.name,
      n: c.n,
      concurrency: c.concurrency,
      target?: c.target?,
      notes: c.notes,
      rounds: rounds,
      added: %{median: median_added, spread: Stats.spread(added)},
      with: median_of(rounds, :with),
      without: median_of(rounds, :without),
      raw: %{median: median_raw, spread: Stats.spread(raw)},
      k: if(median_added && median_raw && median_raw > 0, do: median_added / median_raw),
      extra: if(c.extra, do: c.extra.(), else: %{})
    }
  end

  defp median_of(rounds, variant) do
    values = rounds |> Enum.map(& &1.medians[variant]) |> Enum.reject(&is_nil/1)
    %{median: Stats.median(values), spread: Stats.spread(values)}
  end

  @doc """
  Compares two runs (design.md section 8, item 7, with ties: Daniel, 2026-11-29). Two
  cases whose added-cost ranges (min..max over the rounds) overlap in either run count as
  tied. For every pair of cases that is not tied, the two runs must order them the same
  way by median added cost. Returns :agree, or {:disagree, pairs} with the pairs that
  swapped, each as {lower in run 1, higher in run 1}.
  """
  def compare_runs(run_1, run_2) do
    by_name = fn run -> Map.new(run, &{&1.name, &1.added}) end
    {r1, r2} = {by_name.(run_1), by_name.(run_2)}

    names =
      for c <- run_1, r1[c.name][:median] && r2[c.name][:median], do: c.name

    swapped =
      for {x, i} <- Enum.with_index(names),
          y <- Enum.drop(names, i + 1),
          not tied?(r1[x], r1[y]) and not tied?(r2[x], r2[y]),
          r1[x].median < r1[y].median != r2[x].median < r2[y].median do
        if r1[x].median < r1[y].median, do: {x, y}, else: {y, x}
      end

    if swapped == [], do: :agree, else: {:disagree, swapped}
  end

  defp tied?(%{spread: a}, %{spread: b}), do: a.min <= b.max and b.min <= a.max
end
