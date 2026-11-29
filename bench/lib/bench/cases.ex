defmodule Bench.Cases do
  @moduledoc false
  # The cases of design.md section 8, item 6, as changed by S2 (Ash bulk actions are
  # refused, ADR 0008) and decided for S3 (Daniel, 2026-11-29):
  #
  #   * single create, N = 1 (target);
  #   * one record with a list argument, N = 1, 100, 1000, 8189 (targets at 1 and 8189);
  #   * the generic action CreateTransfers, N = 1, 100, 1000, 8189 (targets at 1 and 8189);
  #   * the generic action behind Ash.Policy.Authorizer and one simple check (no target);
  #   * C = 10 and 100 concurrent single creates at pool sizes 10, 50 and 100 (no target),
  #     with the events per TigerBeetle request inferred from the Transfer timestamps.
  #
  # Each Ash case times the whole call (changeset or input, then the action), with and
  # without TigerBeetle; "raw" is create_transfers through the client at the same N.

  alias AshTigerBeetle.{Client, ID}
  alias AshTigerBeetle.Type.ID, as: TypeID
  alias Bench.{Case, Session}
  alias Bench.Ledger.{Guarded, Payment}

  @sizes [1, 100, 1000, 8189]
  @targets [1, 8189]

  def all(_ctx) do
    List.flatten([
      single_create(1_001),
      single_update(1_002),
      for({n, i} <- Enum.with_index(@sizes), do: list_argument(n, 1_100 + i)),
      for({n, i} <- Enum.with_index(@sizes), do: generic(n, 1_200 + i)),
      for({n, i} <- Enum.with_index([1, 8189]), do: generic_policy(n, 1_300 + i)),
      for(
        {{c, pool}, i} <-
          Enum.with_index(for c <- [10, 100], pool <- [10, 50, 100], do: {c, pool}),
        do: concurrent(c, pool, 1_400 + i)
      )
    ])
  end

  ## The cases

  defp single_create(ledger) do
    {a, b} = accounts!(ledger)
    params = %{amount: 1, ledger: ledger, debit_account_id: a, credit_account_id: b}

    %Case{
      name: "single create",
      n: 1,
      target?: true,
      setup: fn
        :raw -> raw_structs(1, ledger, a, b)
        _ -> params
      end,
      variants: %{
        with: &create(:pay, &1),
        without: &create(:pay_without, &1),
        raw: &Client.create_transfers/1
      },
      round_teardown: &truncate/0
    }
  end

  defp single_update(ledger) do
    {a, b} = accounts!(ledger)
    params = %{amount: 1, ledger: ledger, debit_account_id: a, credit_account_id: b}

    %Case{
      name: "single update",
      n: 1,
      notes: ["S4 update case; no target"],
      setup: fn
        :raw ->
          raw_structs(1, ledger, b, a)

        _ ->
          {:ok, payment} = create(:pay_without, params)
          {payment, %{transfer_id: ID.generate()}}
      end,
      variants: %{
        with: fn {payment, args} -> update(payment, :repay, args) end,
        without: fn {payment, args} -> update(payment, :repay_without, args) end,
        raw: &Client.create_transfers/1
      },
      round_teardown: &truncate/0
    }
  end

  defp list_argument(n, ledger) do
    {a, b} = accounts!(ledger)

    %Case{
      name: "list argument, N=#{n}",
      n: n,
      target?: n in @targets,
      setup: fn
        :raw ->
          raw_structs(n, ledger, a, b)

        _ ->
          %{
            amount: n,
            ledger: ledger,
            debit_account_id: a,
            credit_account_id: b,
            transfers: transfer_maps(n, ledger, a, b)
          }
      end,
      variants: %{
        with: &create(:pay_list, &1),
        without: &create(:pay_list_without, &1),
        raw: &Client.create_transfers/1
      },
      round_teardown: &truncate/0
    }
  end

  defp generic(n, ledger) do
    {a, b} = accounts!(ledger)

    %Case{
      name: "generic action, N=#{n}",
      n: n,
      target?: n in @targets,
      setup: fn
        :raw -> raw_structs(n, ledger, a, b)
        _ -> %{transfers: transfer_maps(n, ledger, a, b)}
      end,
      variants: %{
        with: &run_action(Payment, :create_transfers, &1),
        without: &run_action(Payment, :create_transfers_without, &1),
        raw: &Client.create_transfers/1
      }
    }
  end

  defp generic_policy(n, ledger) do
    {a, b} = accounts!(ledger)
    actor = %{id: 1}

    %Case{
      name: "generic action with a policy, N=#{n}",
      n: n,
      notes: ["Ash.Policy.Authorizer with one simple check (actor_present); no target"],
      setup: fn
        :raw -> raw_structs(n, ledger, a, b)
        _ -> %{transfers: transfer_maps(n, ledger, a, b)}
      end,
      variants: %{
        with: &run_action(Guarded, :create_transfers, &1, actor: actor),
        without: &run_action(Guarded, :create_transfers_without, &1, actor: actor),
        raw: &Client.create_transfers/1
      }
    }
  end

  defp concurrent(c, pool, ledger) do
    {a, b} = accounts!(ledger)
    table = :ets.new(:"bench_ts_#{ledger}", [:public, :bag])
    params = %{amount: 1, ledger: ledger, debit_account_id: a, credit_account_id: b}

    %Case{
      name: "concurrent single creates, C=#{c}, pool=#{pool}",
      n: 1,
      concurrency: c,
      notes: ["no target; events per request inferred from Transfer timestamps"],
      prepare: fn -> Session.restart_repo!(pool_size: pool) end,
      setup: fn _ -> params end,
      variants: %{
        with: fn params ->
          with {:ok, payment} <- create(:pay, params) do
            [%{timestamp: ts}] = payment.__metadata__.tigerbeetle_transfers
            :ets.insert(table, {:ts, ts})
            {:ok, payment}
          end
        end,
        without: &create(:pay_without, &1)
      },
      round_teardown: &truncate/0,
      extra: fn ->
        timestamps = for {:ts, ts} <- :ets.tab2list(table), do: ts
        :ets.delete_all_objects(table)
        Session.restart_repo!(pool_size: 10)
        %{inferred_events_per_request: inferred_groups(timestamps)}
      end
    }
  end

  ## Helpers

  defp create(action, params) do
    Payment |> Ash.Changeset.for_create(action, params) |> Ash.create()
  end

  defp update(record, action, args) do
    record |> Ash.Changeset.for_update(action, args) |> Ash.update()
  end

  defp run_action(resource, action, args, opts \\ []) do
    resource |> Ash.ActionInput.for_action(action, args, opts) |> Ash.run_action()
  end

  defp accounts!(ledger) do
    [a, b] = for _ <- 1..2, do: ID.generate()

    accounts =
      for id <- [a, b], do: %TigerBeetlex.Account{id: TypeID.to_wire(id), ledger: ledger, code: 1}

    {:ok, [%{status: :created}, %{status: :created}]} = Client.create_accounts(accounts)
    {a, b}
  end

  defp transfer_maps(n, ledger, a, b) do
    for _ <- 1..n do
      %{
        id: ID.generate(),
        debit_account_id: a,
        credit_account_id: b,
        amount: 1,
        ledger: ledger,
        code: 1
      }
    end
  end

  defp raw_structs(n, ledger, a, b) do
    {wa, wb} = {TypeID.to_wire(a), TypeID.to_wire(b)}

    for _ <- 1..n do
      %TigerBeetlex.Transfer{
        id: TypeID.to_wire(ID.generate()),
        debit_account_id: wa,
        credit_account_id: wb,
        amount: 1,
        ledger: ledger,
        code: 1
      }
    end
  end

  defp truncate, do: Bench.Repo.query!("TRUNCATE payments")

  @doc """
  Groups Transfer timestamps into runs of consecutive values: the events of one request
  get consecutive timestamps, so each run is one request (inferred, not observed).
  """
  def inferred_groups([]), do: %{requests: 0}

  def inferred_groups(timestamps) do
    sizes =
      timestamps
      |> Enum.sort()
      |> Enum.chunk_while(
        [],
        fn
          ts, [] -> {:cont, [ts]}
          ts, [prev | _] = acc when ts == prev + 1 -> {:cont, [ts | acc]}
          ts, acc -> {:cont, length(acc), [ts]}
        end,
        fn
          [] -> {:cont, []}
          acc -> {:cont, length(acc), []}
        end
      )

    %{
      requests: length(sizes),
      events: length(timestamps),
      median_events: Bench.Stats.median(sizes),
      max_events: Enum.max(sizes)
    }
  end

  ## The smoke case

  @doc """
  One smoke case that exercises the whole pipeline: a one-id lookup through the client
  ("with"), nothing ("without"), and the same lookup as "raw". Not a design case.
  """
  def smoke(_ctx) do
    id = TypeID.to_wire(ID.generate())

    [
      %Case{
        name: "smoke: client lookup_accounts, 1 id",
        n: 1,
        notes: ["smoke case, not a design case"],
        setup: fn _variant -> [id] end,
        variants: %{
          with: &Client.lookup_accounts/1,
          without: fn _ -> :ok end,
          raw: &Client.lookup_accounts/1
        }
      }
    ]
  end
end
