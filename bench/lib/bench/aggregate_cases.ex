defmodule Bench.AggregateCases do
  @moduledoc false
  # The cases of the `tigerbeetle_*` aggregates over a large relationship. Each times a read
  # that loads a `tb_*` aggregate (in memory, over credits_posted from TigerBeetle) against
  # the same read with the `sql_*` aggregate (SQL, over the database field `deposit`, which
  # holds the same value). Raw is the lookup of the same Account ids.
  #
  #   * one Group with 1000, 10000 and 50000 Pockets, `sum`;
  #   * 1000 Groups with 10 Pockets each, `sum` on each Group;
  #   * one Region with 100 Groups of 100 Pockets, `sum` over the path of two steps;
  #   * one Group with 10000 Pockets, `count` with a filter over the value.
  #
  # Each read asserts the value against the one that the setup computed. Each case records
  # the peak heap of the call (the calling process and the processes it starts) for both
  # variants, as `peak_heap_mb` in the result.

  require Ash.Query

  alias AshTigerBeetle.{Client, ID}
  alias AshTigerBeetle.Type.ID, as: TypeID
  alias Bench.Case
  alias Bench.Ledger.{Group, Region}

  @full 8189
  @accounts 50_000

  def all(ledger) do
    data = data!(ledger)

    [
      for(n <- [1_000, 10_000, 50_000], do: one_group(data, n)),
      many_groups(data),
      path(data),
      filtered(data)
    ]
    |> List.flatten()
  end

  defp one_group(data, n) do
    %{id: group, expected: expected, wires: wires} = Map.fetch!(data.groups, n)
    read = fn load -> Group |> Ash.Query.filter(id == ^group) |> read_one(load) end

    aggregate_case(
      "tigerbeetle_sum over one Group, #{n} rows",
      n,
      fn -> read.(:tb_sum) |> value!(:tb_sum, expected) end,
      fn -> read.(:sql_sum) |> value!(:sql_sum, expected) end,
      wires
    )
  end

  defp many_groups(data) do
    %{region: region, groups: count, expected: expected, wires: wires} = data.many

    read = fn load ->
      Group |> Ash.Query.filter(region_id == ^region) |> Ash.Query.load(load) |> Ash.read()
    end

    total = fn {:ok, groups}, field ->
      if length(groups) != count, do: raise("read #{length(groups)} Groups, not #{count}")
      groups |> Enum.map(&Map.fetch!(&1, field)) |> Enum.sum() |> check!(expected)
    end

    aggregate_case(
      "tigerbeetle_sum on each of #{count} Groups, #{length(wires)} rows",
      length(wires),
      fn -> read.(:tb_sum) |> total.(:tb_sum) end,
      fn -> read.(:sql_sum) |> total.(:sql_sum) end,
      wires
    )
  end

  defp path(data) do
    %{region: region, expected: expected, wires: wires} = data.path
    read = fn load -> Region |> Ash.Query.filter(id == ^region) |> read_one(load) end

    aggregate_case(
      "tigerbeetle_sum over a path of two steps, #{length(wires)} rows",
      length(wires),
      fn -> read.(:tb_sum) |> value!(:tb_sum, expected) end,
      fn -> read.(:sql_sum) |> value!(:sql_sum, expected) end,
      wires
    )
  end

  defp filtered(data) do
    %{id: group, positive: expected, wires: wires} = Map.fetch!(data.groups, 10_000)
    read = fn load -> Group |> Ash.Query.filter(id == ^group) |> read_one(load) end

    aggregate_case(
      "tigerbeetle_count with a filter over the value, 10000 rows",
      10_000,
      fn -> read.(:tb_count) |> value!(:tb_count, expected) end,
      fn -> read.(:sql_count) |> value!(:sql_count, expected) end,
      wires
    )
  end

  defp aggregate_case(name, n, with, without, wires) do
    %Case{
      name: name,
      n: n,
      notes: ["aggregate read; no target"],
      setup: fn _variant -> nil end,
      variants: %{
        with: fn _ -> with.() end,
        without: fn _ -> without.() end,
        raw: fn _ -> Client.lookup_accounts(wires) |> looked_up!(length(wires)) end
      },
      extra: fn ->
        %{
          peak_heap_mb: %{with: peak_heap_mb(with), without: peak_heap_mb(without)},
          requests: Bench.Cases.requests(with)
        }
      end
    }
  end

  defp read_one(query, load), do: query |> Ash.Query.load(load) |> Ash.read_one()

  defp value!({:ok, %{} = record}, field, expected),
    do: record |> Map.fetch!(field) |> check!(expected)

  defp value!(other, _field, _expected), do: raise("an aggregate read gave #{inspect(other)}")

  defp check!(value, expected) when value == expected, do: {:ok, value}
  defp check!(value, expected), do: raise("an aggregate gave #{inspect(value)}, not #{expected}")

  defp looked_up!({:ok, list} = result, n) when length(list) == n, do: result
  defp looked_up!(other, n), do: raise("a lookup of #{n} ids gave #{inspect(other, limit: 3)}")

  @doc """
  The peak heap of `fun` in MB: it runs in a fresh process, and each garbage collection of
  that process, or of a process it starts, records the heap size before the collection.
  The largest value of one process and the sum of the largest value of each process are
  returned.
  """
  def peak_heap_mb(fun) do
    tracer = spawn(fn -> trace_loop(%{}) end)

    {pid, ref} =
      spawn_monitor(fn ->
        receive do
          :go -> :ok
        end

        fun.()
        {:total_heap_size, words} = Process.info(self(), :total_heap_size)
        send(tracer, {:final, self(), words})
      end)

    :erlang.trace(pid, true, [:garbage_collection, :set_on_spawn, {:tracer, tracer}])
    send(pid, :go)

    receive do
      {:DOWN, ^ref, :process, ^pid, :normal} -> :ok
      {:DOWN, ^ref, :process, ^pid, reason} -> raise "the heap probe failed: #{inspect(reason)}"
    end

    send(tracer, {:report, self()})

    peaks =
      receive do
        {:peaks, peaks} -> peaks
      end

    words = Map.values(peaks)
    mb = fn w -> Float.round(w * :erlang.system_info(:wordsize) / 1_048_576, 1) end

    %{
      largest: mb.(Enum.max(words, fn -> 0 end)),
      all: mb.(Enum.sum(words)),
      processes: length(words)
    }
  end

  defp trace_loop(peaks) do
    receive do
      {:trace, pid, kind, info} when kind in [:gc_minor_start, :gc_major_start] ->
        size = info[:heap_block_size] + info[:old_heap_block_size] + info[:mbuf_size]
        trace_loop(Map.update(peaks, pid, size, &max(&1, size)))

      {:trace, _pid, _kind, _info} ->
        trace_loop(peaks)

      {:final, pid, words} ->
        trace_loop(Map.update(peaks, pid, words, &max(&1, words)))

      {:report, from} ->
        # The trace messages of the last collections can arrive after the DOWN message.
        drain(peaks, from)
    end
  end

  defp drain(peaks, from) do
    receive do
      {:trace, pid, kind, info} when kind in [:gc_minor_start, :gc_major_start] ->
        size = info[:heap_block_size] + info[:old_heap_block_size] + info[:mbuf_size]
        drain(Map.update(peaks, pid, size, &max(&1, size)), from)

      {:trace, _, _, _} ->
        drain(peaks, from)
    after
      50 -> send(from, {:peaks, peaks})
    end
  end

  ## The data

  # 50000 Accounts on one ledger; Account i gets credits_posted rem(i, 3), from one source
  # Account. The Pockets of each case point at distinct Accounts, so a lookup sends one id
  # for each row.
  def data!(ledger) do
    Bench.Repo.query!("TRUNCATE pockets, groups, regions")

    ids = for _ <- 1..@accounts, do: ID.generate()
    source = ID.generate()
    deposits = for i <- 0..(@accounts - 1), do: rem(i, 3)

    {:ok, _} =
      [source | ids]
      |> Enum.map(&%TigerBeetlex.Account{id: TypeID.to_wire(&1), ledger: ledger, code: 1})
      |> Enum.chunk_every(@full)
      |> send_all(&Client.create_accounts/1)

    {:ok, _} =
      ids
      |> Enum.zip(deposits)
      |> Enum.reject(fn {_id, amount} -> amount == 0 end)
      |> Enum.map(fn {id, amount} ->
        %TigerBeetlex.Transfer{
          id: TypeID.to_wire(ID.generate()),
          debit_account_id: TypeID.to_wire(source),
          credit_account_id: TypeID.to_wire(id),
          amount: amount,
          ledger: ledger,
          code: 1
        }
      end)
      |> Enum.chunk_every(@full)
      |> send_all(&Client.create_transfers/1)

    accounts = Enum.zip(ids, deposits)

    groups =
      Map.new([1_000, 10_000, 50_000], fn n ->
        group = insert_group!(nil)
        rows = Enum.take(accounts, n)
        insert_pockets!(group, rows)
        {n, summary(rows) |> Map.put(:id, group)}
      end)

    %{
      groups: groups,
      many: region_of!(Enum.take(accounts, 10_000), 1_000),
      path: region_of!(Enum.take(accounts, 10_000), 100)
    }
  end

  # A Region with `count` Groups that share the rows evenly.
  defp region_of!(rows, count) do
    region = Ecto.UUID.generate()
    Bench.Repo.insert_all("regions", [%{id: Ecto.UUID.dump!(region)}])

    rows
    |> Enum.chunk_every(div(length(rows), count))
    |> Enum.each(&insert_pockets!(insert_group!(region), &1))

    summary(rows) |> Map.merge(%{region: region, groups: count})
  end

  defp summary(rows) do
    %{
      expected: rows |> Enum.map(&elem(&1, 1)) |> Enum.sum(),
      positive: Enum.count(rows, fn {_id, amount} -> amount > 0 end),
      wires: Enum.map(rows, fn {id, _} -> TypeID.to_wire(id) end)
    }
  end

  defp insert_group!(region) do
    group = Ecto.UUID.generate()

    Bench.Repo.insert_all("groups", [
      %{id: Ecto.UUID.dump!(group), region_id: region && Ecto.UUID.dump!(region)}
    ])

    group
  end

  defp insert_pockets!(group, rows) do
    rows
    |> Enum.map(fn {id, amount} ->
      %{
        id: Ecto.UUID.dump!(ID.generate()),
        account_id: Ecto.UUID.dump!(id),
        deposit: amount,
        group_id: Ecto.UUID.dump!(group)
      }
    end)
    |> Enum.chunk_every(5_000)
    |> Enum.each(&Bench.Repo.insert_all("pockets", &1))
  end

  defp send_all(chunks, send) do
    Enum.reduce_while(chunks, {:ok, []}, fn chunk, {:ok, acc} ->
      case send.(chunk) do
        {:ok, results} ->
          if Enum.all?(results, &(&1.status == :created)),
            do: {:cont, {:ok, [results | acc]}},
            else: {:halt, {:error, Enum.reject(results, &(&1.status == :created))}}

        error ->
          {:halt, error}
      end
    end)
  end
end
