defmodule Bench.Report do
  @moduledoc false
  # Writes a run pair to bench/results/<stamp>.json (everything, every round) and
  # <stamp>.md (the summary). Local; git ignores bench/results/.

  @dir Path.expand("../../results", __DIR__)

  def write!(%{env: env, runs: [run_1, run_2], order: order} = result) do
    File.mkdir_p!(@dir)
    stamp = env.recorded_at |> String.replace(~r/[^0-9T]/, "") |> String.slice(0, 15)
    json = Path.join(@dir, "#{stamp}.json")
    md = Path.join(@dir, "#{stamp}.md")

    File.write!(json, JSON.encode!(jsonable(result)))
    File.write!(md, markdown(env, run_1, run_2, order, Map.get(result, :forwarder_rtt)))
    {json, md}
  end

  defp markdown(env, run_1, run_2, order, rtt) do
    rows =
      Enum.zip(run_1, run_2)
      |> Enum.map(fn {a, b} ->
        "| #{a.name} | #{a.n} | #{a.concurrency} | #{if a.target?, do: "yes", else: ""} | " <>
          "#{ms(a.added.median)} / #{ms(b.added.median)} | " <>
          "#{ms(a.added.spread[:min])}..#{ms(a.added.spread[:max])} / " <>
          "#{ms(b.added.spread[:min])}..#{ms(b.added.spread[:max])} | " <>
          "#{ms(a.raw.median)} / #{ms(b.raw.median)} | #{k(a.k)} / #{k(b.k)} |"
      end)

    """
    # Bench run #{env.recorded_at}

    * Machine: #{inspect(env.machine)}
    * Load: #{env.load}
    * Versions: #{inspect(env.versions)}
    * Network: #{env.network.path}
    * Forwarder round trip (raw lookup_accounts, one id): #{rtt_text(rtt)}
    * Case order (by median added cost): #{order_text(order)}

    Times in ms, run 1 / run 2. Added = with TigerBeetle minus without, paired by round.
    k = median added / median raw: the same TigerBeetle work through the client (the same
    requests, or the same read).

    | Case | N | C | Target | Added median | Added min..max | Raw median | k |
    |---|---|---|---|---|---|---|---|
    #{Enum.join(rows, "\n")}

    #{extras(run_1, run_2)}
    """
  end

  # Per-case extras, for example the inferred events per request of the concurrency cases.
  @extras_head "Extras (an `inferred_` value is inferred; `requests` are counted from the " <>
                 "client's telemetry):\n\n"

  defp extras(run_1, run_2) do
    lines =
      for {a, b} <- Enum.zip(run_1, run_2), a.extra != %{} do
        "* #{a.name}: run 1 #{inspect(a.extra)}; run 2 #{inspect(b.extra)}"
      end

    if lines == [],
      do: "",
      else: IO.iodata_to_binary([@extras_head | Enum.intersperse(lines, "\n")])
  end

  defp order_text(:agree), do: "the two runs agree (cases with overlapping ranges count as tied)"

  defp order_text({:disagree, pairs}),
    do: "DISAGREE on untied pairs (lower, higher in run 1): #{inspect(pairs)}"

  defp rtt_text(nil), do: "not measured"
  defp rtt_text(%{median: m, spread: s}), do: "#{ms(m)} ms (#{ms(s.min)}..#{ms(s.max)})"

  defp ms(nil), do: "-"
  defp ms(us), do: :erlang.float_to_binary(us / 1000, decimals: 2)

  defp k(nil), do: "-"
  defp k(v), do: :erlang.float_to_binary(v / 1, decimals: 2)

  # JSON keeps every round; tuples and atoms become strings or lists.
  defp jsonable(%{__struct__: _} = s), do: s |> Map.from_struct() |> jsonable()

  defp jsonable(map) when is_map(map),
    do: Map.new(map, fn {k, v} -> {to_string(k), jsonable(v)} end)

  defp jsonable(list) when is_list(list), do: Enum.map(list, &jsonable/1)
  defp jsonable(tuple) when is_tuple(tuple), do: tuple |> Tuple.to_list() |> jsonable()
  defp jsonable(atom) when is_atom(atom) and atom not in [nil, true, false], do: to_string(atom)
  defp jsonable(other), do: other
end
