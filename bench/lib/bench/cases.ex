defmodule Bench.Cases do
  @moduledoc false
  # The cases. There is no bulk case, because the changes refuse Ash bulk actions. There is
  # no case for one record with a list argument of N unlinked Transfers, because a row action
  # sends several Transfers only as one linked chain; independent Transfers go through the
  # generic action below.
  #
  #   * single create, N = 1 (target);
  #   * single update, N = 1 (no target);
  #   * the generic action CreateTransfers, N = 1, 100, 1000, 8189 (targets at 1 and 8189);
  #   * the generic action behind Ash.Policy.Authorizer and one simple check (no target);
  #   * C = 10 and 100 concurrent single creates at pool sizes 10, 50 and 100 (no target),
  #     with the events per TigerBeetle request inferred from the Transfer timestamps;
  #   * the generic action over the request size: 16378 unlinked Transfers (two requests)
  #     and 16380 Transfers in linked chains of 10 (three requests, no chain cut);
  #   * the six read actions at one full reply (8189), and lookup_accounts over the request
  #     size (16378 ids, two requests);
  #   * the Account calculation for 1000 rows, and for 10000 rows (two requests), and three
  #     formulas over it for 1000 rows (one request);
  #   * the `tigerbeetle_*` aggregates over a large relationship (Bench.AggregateCases).
  #
  # Each Ash case times the whole call (changeset or input, then the action), with and
  # without TigerBeetle; "raw" is the same TigerBeetle work through the client: create_transfers
  # at the same N (one request for each request of the split), or the same read.
  # The cases over the request size and the calculation cases record the requests that one
  # call sends, as `requests` in the result.

  require Ash.Query

  alias AshTigerBeetle.{Client, ID}
  alias AshTigerBeetle.Type.ID, as: TypeID
  alias Bench.{Case, Session}
  alias Bench.Ledger.{Guarded, Holder, Payment}

  @sizes [1, 100, 1000, 8189]
  @targets [1, 8189]

  # One full request (and one full reply) of a replica in TigerBeetle's default
  # configuration, the value of `request_events_max` when nothing is configured.
  @full 8189

  def all(_ctx) do
    reads = read_data!(1_600, 1_601)

    List.flatten([
      single_create(1_001),
      single_update(1_002),
      for({n, i} <- Enum.with_index(@sizes), do: generic(n, 1_200 + i)),
      for({n, i} <- Enum.with_index([1, 8189]), do: generic_policy(n, 1_300 + i)),
      for(
        {{c, pool}, i} <-
          Enum.with_index(for c <- [10, 100], pool <- [10, 50, 100], do: {c, pool}),
        do: concurrent(c, pool, 1_400 + i)
      ),
      generic_split(2 * @full, 1, 1_500),
      generic_split(16_380, 10, 1_501),
      read_actions(reads),
      calculation(reads, :small, "Account calculation, 1000 rows", [:account], [:fake_account]),
      calculation(
        reads,
        :large,
        "Account calculation over the request size, 10000 rows",
        [:account],
        [:fake_account]
      ),
      calculation(
        reads,
        :small,
        "three formulas over the Account calculation, 1000 rows",
        [:posted, :pending, :spendable],
        [:fake_posted, :fake_pending, :fake_spendable]
      ),
      Bench.AggregateCases.all(1_700)
    ])
  end

  ## The cases

  defp single_create(ledger) do
    {a, b} = accounts!(ledger)
    params = payment_params(ledger, a, b)

    %Case{
      name: "single create",
      n: 1,
      target?: true,
      setup: fn
        :raw -> raw_structs(1, ledger, a, b)
        _ -> params
      end,
      variants:
        variants(&create(:pay, &1), &create(:pay_without, &1), &Client.create_transfers/1),
      round_teardown: &truncate/0
    }
  end

  defp single_update(ledger) do
    {a, b} = accounts!(ledger)
    params = payment_params(ledger, a, b)

    %Case{
      name: "single update",
      n: 1,
      notes: ["update case; no target"],
      setup: fn
        :raw ->
          raw_structs(1, ledger, b, a)

        _ ->
          {:ok, payment} = create(:pay_without, params)
          {payment, %{transfer_id: ID.generate()}}
      end,
      variants:
        variants(
          fn {payment, args} -> update(payment, :repay, args) end,
          fn {payment, args} -> update(payment, :repay_without, args) end,
          &Client.create_transfers/1
        ),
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
      variants:
        variants(
          &run_action(Payment, :create_transfers, &1),
          &run_action(Payment, :create_transfers_without, &1),
          &Client.create_transfers/1
        )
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
      variants:
        variants(
          &run_action(Guarded, :create_transfers, &1, actor: actor),
          &run_action(Guarded, :create_transfers_without, &1, actor: actor),
          &Client.create_transfers/1
        )
    }
  end

  defp concurrent(c, pool, ledger) do
    {a, b} = accounts!(ledger)
    table = :ets.new(:"bench_ts_#{ledger}", [:public, :bag])
    params = payment_params(ledger, a, b)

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

  # The generic action over the request size. `chain` is the length of each linked chain
  # (1: unlinked). The extension packs whole chains into requests of at most @full events;
  # raw sends the same requests, cut the same way.
  defp generic_split(n, chain, ledger) do
    {a, b} = accounts!(ledger)
    per_request = div(@full, chain) * chain

    %Case{
      name:
        if(chain == 1,
          do: "generic action over the request size, N=#{n}",
          else: "generic action over the request size, chains of #{chain}, N=#{n}"
        ),
      n: n,
      notes: ["no target; #{div(n + per_request - 1, per_request)} requests for each call"],
      setup: fn
        :raw -> raw_structs(n, ledger, a, b) |> link(chain) |> Enum.chunk_every(per_request)
        _ -> %{transfers: transfer_maps(n, ledger, a, b) |> link(chain)}
      end,
      variants:
        variants(
          &run_action(Payment, :create_transfers, &1),
          &run_action(Payment, :create_transfers_without, &1),
          &raw_requests(&1, fn chunk -> Client.create_transfers(chunk) end)
        ),
      extra: fn ->
        input = %{transfers: transfer_maps(n, ledger, a, b) |> link(chain)}
        %{requests: requests(fn -> run_action(Payment, :create_transfers, input) end)}
      end
    }
  end

  # Sets the linked flag on each Transfer but the last of each chain of `chain`.
  defp link(transfers, 1), do: transfers

  defp link(transfers, chain) do
    transfers
    |> Enum.with_index()
    |> Enum.map(fn {transfer, i} ->
      if rem(i + 1, chain) == 0, do: transfer, else: linked(transfer)
    end)
  end

  defp linked(%TigerBeetlex.Transfer{} = t),
    do: %{t | flags: %TigerBeetlex.TransferFlags{linked: true}}

  defp linked(%{} = t), do: Map.put(t, :flags, [:linked])

  # Sends each request in order; the first error stops it.
  defp raw_requests(chunks, send) do
    Enum.reduce_while(chunks, {:ok, []}, fn chunk, {:ok, acc} ->
      case send.(chunk) do
        {:ok, results} -> {:cont, {:ok, [results | acc]}}
        error -> {:halt, error}
      end
    end)
    |> then(fn
      {:ok, acc} -> {:ok, acc |> Enum.reverse() |> Enum.concat()}
      error -> error
    end)
  end

  # The read data, made once for a session on the run's own replica: Accounts over the
  # request size on one ledger, an Account with history and its Transfers (one full
  # reply) on another, and the rows of the calculation cases.
  defp read_data!(accounts_ledger, transfers_ledger) do
    Bench.Repo.query!("TRUNCATE holders")

    accounts = for _ <- 1..(2 * @full), do: ID.generate()

    {:ok, _} =
      accounts
      |> Enum.map(
        &%TigerBeetlex.Account{id: TypeID.to_wire(&1), ledger: accounts_ledger, code: 1}
      )
      |> Enum.chunk_every(@full)
      |> raw_requests(&Client.create_accounts/1)

    [history, other] = for _ <- 1..2, do: ID.generate()

    {:ok, [%{status: :created}, %{status: :created}]} =
      Client.create_accounts([
        %TigerBeetlex.Account{
          id: TypeID.to_wire(history),
          ledger: transfers_ledger,
          code: 1,
          flags: %TigerBeetlex.AccountFlags{history: true}
        },
        %TigerBeetlex.Account{id: TypeID.to_wire(other), ledger: transfers_ledger, code: 1}
      ])

    transfers = raw_structs(@full, transfers_ledger, history, other)
    {:ok, results} = Client.create_transfers(transfers)
    true = Enum.all?(results, &(&1.status == :created))

    small = insert_holders!(Enum.take(accounts, 1_000), 1)
    large = insert_holders!(Enum.take(accounts, 10_000), 2)

    %{
      accounts: accounts,
      accounts_ledger: accounts_ledger,
      history: history,
      transfer_ids: Enum.map(transfers, &TypeID.from_wire(&1.id)),
      transfers_ledger: transfers_ledger,
      small: small,
      large: large
    }
  end

  # Inserts one row for each Account id, outside Ash (setup only). Returns the batch and
  # the wire ids.
  defp insert_holders!(account_ids, batch) do
    account_ids
    |> Enum.map(fn id ->
      %{id: Ecto.UUID.dump!(ID.generate()), account_id: Ecto.UUID.dump!(id), batch: batch}
    end)
    |> Enum.chunk_every(5_000)
    |> Enum.each(&Bench.Repo.insert_all("holders", &1))

    %{batch: batch, wires: Enum.map(account_ids, &TypeID.to_wire/1), n: length(account_ids)}
  end

  defp read_actions(reads) do
    wires = fn ids -> Enum.map(ids, &TypeID.to_wire/1) end
    full = Enum.take(reads.accounts, @full)

    account_filter = %TigerBeetlex.AccountFilter{
      account_id: TypeID.to_wire(reads.history),
      limit: @full,
      flags: %TigerBeetlex.AccountFilterFlags{debits: true, credits: true}
    }

    [
      read_case("lookup_accounts action, N=#{@full}", @full, :lookup_accounts, %{ids: full}, fn ->
        Client.lookup_accounts(wires.(full))
      end),
      read_case(
        "lookup_accounts action over the request size, N=#{2 * @full}",
        2 * @full,
        :lookup_accounts,
        %{ids: reads.accounts},
        fn -> Client.lookup_accounts(wires.(reads.accounts)) end,
        requests?: true
      ),
      read_case(
        "lookup_transfers action, N=#{@full}",
        @full,
        :lookup_transfers,
        %{ids: reads.transfer_ids},
        fn -> Client.lookup_transfers(wires.(reads.transfer_ids)) end
      ),
      read_case(
        "get_account_transfers action, limit=#{@full}",
        @full,
        :account_transfers,
        %{account_id: reads.history, limit: @full},
        fn -> Client.get_account_transfers(account_filter) end
      ),
      read_case(
        "get_account_balances action, limit=#{@full}",
        @full,
        :account_balances,
        %{account_id: reads.history, limit: @full},
        fn -> Client.get_account_balances(account_filter) end
      ),
      read_case(
        "query_accounts action, limit=#{@full}",
        @full,
        :query_accounts,
        %{ledger: reads.accounts_ledger, limit: @full},
        fn ->
          Client.query_accounts(%TigerBeetlex.QueryFilter{
            ledger: reads.accounts_ledger,
            limit: @full
          })
        end
      ),
      read_case(
        "query_transfers action, limit=#{@full}",
        @full,
        :query_transfers,
        %{ledger: reads.transfers_ledger, limit: @full},
        fn ->
          Client.query_transfers(%TigerBeetlex.QueryFilter{
            ledger: reads.transfers_ledger,
            limit: @full
          })
        end
      )
    ]
  end

  # A read action with TigerBeetle, its twin that casts the same arguments and returns an
  # empty list, and the same read through the client. Every read returns `n` records.
  defp read_case(name, n, action, args, raw, opts \\ []) do
    %Case{
      name: name,
      n: n,
      notes: ["read; no target"],
      setup: fn _variant -> args end,
      variants:
        variants(
          fn args -> run_action(Holder, action, args) |> returned!(n) end,
          &run_action(Holder, :"#{action}_without", &1),
          fn _args -> raw.() |> returned!(n) end
        ),
      extra:
        if(opts[:requests?],
          do: fn -> %{requests: requests(fn -> run_action(Holder, action, args) end)} end
        )
    }
  end

  # The Account calculation, or formulas over it, loaded on the rows of one batch, against
  # the same load of the in-memory twin. Raw is the lookup of the same ids.
  defp calculation(reads, size, name, load, fake_load) do
    %{batch: batch, wires: wires, n: n} = Map.fetch!(reads, size)

    read = fn load ->
      Holder |> Ash.Query.filter(batch == ^batch) |> Ash.Query.load(load) |> Ash.read()
    end

    %Case{
      name: name,
      n: n,
      notes: ["read of #{n} rows from the database in each variant but raw; no target"],
      setup: fn _variant -> nil end,
      variants:
        variants(
          fn _ -> read.(load) |> returned!(n) end,
          fn _ -> read.(fake_load) |> returned!(n) end,
          fn _ -> Client.lookup_accounts(wires) |> returned!(n) end
        ),
      extra: fn -> %{requests: requests(fn -> read.(load) end)} end
    }
  end

  defp returned!({:ok, list} = result, n) when length(list) == n, do: result

  defp returned!({:ok, list}, n),
    do: raise("a bench read returned #{length(list)} records, not #{n}")

  defp returned!(error, _n), do: error

  @doc """
  The TigerBeetle requests that `fun` sends from this process, by operation, from the
  client's telemetry.
  """
  def requests(fun) do
    me = self()
    ref = make_ref()

    :telemetry.attach(
      ref,
      [:ash_tigerbeetle, :client, :request, :start],
      fn _event, _measurements, meta, _ ->
        if meta.caller == me, do: send(me, {ref, meta.operation})
      end,
      nil
    )

    try do
      fun.()
    after
      :telemetry.detach(ref)
    end

    collect(ref, %{})
  end

  defp collect(ref, acc) do
    receive do
      {^ref, operation} -> collect(ref, Map.update(acc, operation, 1, &(&1 + 1)))
    after
      0 -> acc
    end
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

  defp transfer_maps(n, ledger, a, b),
    do: for(_ <- 1..n, do: transfer_fields(ID.generate(), a, b, ledger))

  defp raw_structs(n, ledger, a, b) do
    {wa, wb} = {TypeID.to_wire(a), TypeID.to_wire(b)}

    for _ <- 1..n,
        do:
          struct!(
            TigerBeetlex.Transfer,
            transfer_fields(TypeID.to_wire(ID.generate()), wa, wb, ledger)
          )
  end

  # A Transfer of amount 1 and code 1, as a map: the same fields for the extension's input
  # and for the raw client struct.
  defp transfer_fields(id, debit, credit, ledger),
    do: %{
      id: id,
      debit_account_id: debit,
      credit_account_id: credit,
      amount: 1,
      ledger: ledger,
      code: 1
    }

  # The input of the :pay actions: a Transfer of amount 1.
  defp payment_params(ledger, a, b),
    do: %{amount: 1, ledger: ledger, debit_account_id: a, credit_account_id: b}

  # The three ways a case sends its events: with the extension, without it, and raw.
  defp variants(with, without, raw), do: %{with: with, without: without, raw: raw}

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
        variants: variants(&Client.lookup_accounts/1, fn _ -> :ok end, &Client.lookup_accounts/1)
      }
    ]
  end
end
