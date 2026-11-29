defmodule Bench.RunnerTest do
  use ExUnit.Case, async: true

  alias Bench.{Case, Runner, Stats}

  defp sleeping(ms), do: fn _input -> Process.sleep(ms) end

  defp case_with(opts) do
    struct!(
      Case,
      Keyword.merge(
        [
          name: "fake",
          n: 1,
          setup: fn _variant -> :input end,
          variants: %{with: sleeping(6), without: sleeping(2), raw: sleeping(4)}
        ],
        opts
      )
    )
  end

  test "the added cost is the paired difference of with and without, and k uses raw" do
    [result] = Runner.run([case_with([])], rounds: 3, calls: 3)

    assert length(result.rounds) == 3
    # Each round: median(with) - median(without); the case: the median over rounds.
    for round <- result.rounds do
      assert round.added == round.medians.with - round.medians.without
    end

    assert result.added.median == Stats.median(Enum.map(result.rounds, & &1.added))
    assert result.k == result.added.median / result.raw.median
    # 6 ms against 2 ms of sleep: clearly positive, whatever the timer resolution.
    assert result.added.median > 2_000
  end

  test "every round keeps each variant's times, calls times rounds of each" do
    [result] = Runner.run([case_with([])], rounds: 2, calls: 3)

    for round <- result.rounds, variant <- [:with, :without, :raw] do
      assert length(round.times[variant]) == 3
    end
  end

  test "the variant order rotates, so no variant always runs first" do
    test_pid = self()

    record = fn name ->
      fn _ -> send(test_pid, {:ran, name}) end
    end

    c =
      case_with(variants: %{with: record.(:with), without: record.(:without), raw: record.(:raw)})

    Runner.run([c], rounds: 1, calls: 3)

    # Drop the 3 warm-up calls, then the first variant of each call must differ.
    ran = collect([]) |> Enum.drop(3)
    firsts = ran |> Enum.chunk_every(3) |> Enum.map(&hd/1)
    assert Enum.uniq(firsts) |> length() == 3
  end

  test "setup and teardown run outside the timed region" do
    c =
      case_with(
        setup: fn _ ->
          Process.sleep(20)
          :input
        end,
        teardown: fn _, _ -> Process.sleep(20) end,
        variants: %{with: sleeping(1), without: sleeping(1)}
      )

    [result] = Runner.run([c], rounds: 2, calls: 2)
    assert result.with.median < 10_000
  end

  test "a variant that returns an error stops the case instead of timing the error" do
    c = case_with(variants: %{with: fn _ -> {:error, :boom} end, without: sleeping(1)})

    assert_raise RuntimeError, ~r/a bench call failed/, fn ->
      Runner.run([c], rounds: 1, calls: 1)
    end
  end

  test "C concurrent calls are timed together" do
    c = case_with(concurrency: 10, variants: %{with: sleeping(20), without: sleeping(1)})
    [result] = Runner.run([c], rounds: 1, calls: 1)

    # Ten 20 ms calls at once take about 20 ms, not 200 ms.
    assert result.with.median < 100_000
  end

  test "compare_runs checks the order of the cases by median added cost" do
    run = fn added ->
      for {name, a} <- added, do: %{name: name, added: %{median: a}}
    end

    assert Runner.compare_runs(run.([{"a", 1}, {"b", 5}]), run.([{"a", 2}, {"b", 9}])) == :agree

    assert {:disagree, ["a", "b"], ["b", "a"]} =
             Runner.compare_runs(run.([{"a", 1}, {"b", 5}]), run.([{"a", 9}, {"b", 2}]))
  end

  test "stats: median and spread" do
    assert Stats.median([3, 1, 2]) == 2
    assert Stats.median([4, 1, 2, 3]) == 2.5
    assert Stats.spread([5, 1, 4, 2, 3]) == %{min: 1, p25: 2, p75: 4, max: 5}
  end

  defp collect(acc) do
    receive do
      {:ran, name} -> collect([name | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end
end
