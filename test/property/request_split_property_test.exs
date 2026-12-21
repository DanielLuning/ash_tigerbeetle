defmodule AshTigerBeetle.Property.RequestSplitTest do
  # The split of a generic create action's list into requests of at most
  # `request_events_max` events:
  #
  #   * the split itself: the requests hold every event once and in order, each is at most
  #     the limit, and no request ends inside a linked chain;
  #   * on the replica: a split list gives the same result for each event as the same list
  #     sent in one request, and each request of the split is at most the limit. The list
  #     mixes events whose result depends on earlier events: a pending Transfer and its post
  #     (possibly in a later request), debits from an Account with a limit flag, and a chain
  #     that was stored before (answered `exists`, then settled by a lookup).
  #
  # The tests change the app config, so the module is not async.
  use AshTigerBeetle.Test.DataCase, async: false
  use PropCheck

  import AshTigerBeetle.Test.PropertyCheck

  alias AshTigerBeetle.{Chain, ID}
  alias AshTigerBeetle.Test.Ledger.Wallet

  @moduletag :property
  @moduletag timeout: :infinity

  setup do
    before = Application.fetch_env(:ash_tigerbeetle, :request_events_max)

    on_exit(fn ->
      case before do
        {:ok, value} -> Application.put_env(:ash_tigerbeetle, :request_events_max, value)
        :error -> Application.delete_env(:ash_tigerbeetle, :request_events_max)
      end
    end)
  end

  defp runs, do: String.to_integer(System.get_env("PROPERTY_RUNS", "100"))

  # A group is a single event or a linked chain: {length, index of a bad event or nil}.
  defp groups_gen do
    list(
      let size <- oneof([1, 1, 1, integer(2, 6)]) do
        let bad <- oneof([nil, nil, nil, integer(0, size - 1)]) do
          {size, bad}
        end
      end
    )
  end

  # The links of a list of groups, and an open chain at the end when `open?`.
  defp links(groups, open?) do
    links =
      Enum.flat_map(groups, fn {size, _bad} -> List.duplicate(true, size - 1) ++ [false] end)

    if open? and links != [], do: List.replace_at(links, -1, true), else: links
  end

  defp event(linked?, index),
    do: {%{flags: %{linked: linked?}}, [], index}

  test "the split holds every event once, in order, and never cuts a chain" do
    property =
      forall {groups, open?, max} <- {groups_gen(), boolean(), integer(1, 8)} do
        events = groups |> links(open?) |> Enum.with_index(&event/2)
        longest = groups |> Enum.map(&elem(&1, 0)) |> Enum.max(fn -> 0 end)

        case Chain.chunks(events, max) do
          {:ok, chunks} ->
            ends = chunks |> Enum.drop(-1) |> Enum.map(&List.last/1)

            longest <= max and Enum.concat(chunks) == events and
              Enum.all?(chunks, &(length(&1) in 1..max)) and
              Enum.all?(ends, fn {struct, _, _} -> not struct.flags.linked end)

          {:error, first..last//1} ->
            # The first chain over the limit is named.
            last - first + 1 > max and
              Enum.slice(events, first..last) |> Enum.drop(-1) |> Enum.all?(&linked?/1)
        end
      end

    assert_quickcheck(property, numtests: runs() * 10, max_size: 30)
  end

  defp linked?({struct, _, _}), do: struct.flags.linked

  # The groups of the replica property: plain events and chains (with a bad event), a
  # pending Transfer, a post of the latest earlier pending Transfer, a debit from an Account
  # with a limit flag, and a chain stored before the call.
  defp mixed_gen do
    list(
      frequency([
        {4, let({size, bad} <- {integer(1, 4), oneof([nil, nil, 0])}, do: {:plain, size, bad})},
        {1, exactly(:pending)},
        {1, exactly(:post)},
        {2, exactly(:limited)},
        {1, let(size <- integer(1, 3), do: {:retry, size})}
      ])
    )
  end

  defp group_size({:plain, size, _bad}), do: size
  defp group_size({:retry, size}), do: size
  defp group_size(_single), do: 1

  test "a split list gives the same result for each event as one request" do
    seen = :ets.new(:statuses, [:set, :public])

    property =
      forall {groups, max} <- {non_empty(mixed_gen()), integer(1, 8)} do
        longest = groups |> Enum.map(&group_size/1) |> Enum.max()
        max = Kernel.max(max, longest)

        split = send_list(groups, max)
        whole = send_list(groups, 8189)
        for {_, status} <- statuses(split.results), do: :ets.insert(seen, {status})

        statuses(split.results) == statuses(whole.results) and
          Enum.all?(split.sizes, &(&1 <= max)) and match?([_], whole.sizes) and
          Enum.sum(split.sizes) == Enum.sum(whole.sizes)
      end

    assert_quickcheck(property, numtests: runs(), max_size: 12)

    # The cases whose result depends on earlier events occur. With 50 runs (CI on each
    # push) a simulation of the generator missed a status in fewer than 1 of 3000 suites.
    statuses = seen |> :ets.tab2list() |> Enum.map(&elem(&1, 0))

    for status <- [:created, :exists, :exceeds_credits, :linked_event_failed],
        do: assert(status in statuses, "no #{status} in #{runs()} runs")
  end

  # The events of one generated group, and the pending Transfer that a later :post posts.
  defp group_events({:plain, size, bad}, pending, {ledger, a, b, _limited}) do
    events =
      for i <- 0..(size - 1) do
        to = if i == bad, do: ID.generate(), else: b
        event(ledger, a, to, chain_flags(i, size - 1))
      end

    {events, pending}
  end

  defp group_events(:pending, _pending, {ledger, a, b, _limited}) do
    event = event(ledger, a, b, [:pending])
    {[event], event.id}
  end

  defp group_events(:post, nil, {ledger, a, b, _limited}), do: {[event(ledger, a, b, [])], nil}

  defp group_events(:post, pending, {ledger, a, b, _limited}),
    do: {[event(ledger, a, b, [:post_pending_transfer], pending_id: pending)], nil}

  defp group_events(:limited, pending, {ledger, _a, b, limited}),
    do: {[event(ledger, limited, b, [])], pending}

  # A chain that is already stored: the split sends it again, and each event exists.
  defp group_events({:retry, size}, pending, {ledger, a, b, _limited}) do
    chain = for i <- 1..size, do: event(ledger, a, b, chain_flags(i, size))
    run!(chain, 8189)
    {chain, pending}
  end

  # Every event of a chain but the last is linked.
  defp chain_flags(i, last) when i < last, do: [:linked]
  defp chain_flags(_i, _last), do: []

  # Each run has its own Accounts and ids, so the two runs of one case do not meet.
  defp send_list(groups, max) do
    ledger = fresh_ledger()
    [a, b] = for _ <- 1..2, do: account!(ledger)
    limited = account!(ledger, %TigerBeetlex.AccountFlags{debits_must_not_exceed_credits: true})
    # One credit: the second debit from `limited` in a case exceeds the credits. With two
    # credits a case needed three such debits, and about 3 % of the 50-run suites had none.
    run!([event(ledger, b, limited, [], amount: 1)], 8189)

    accounts = {ledger, a, b, limited}
    {list, _pending} = Enum.flat_map_reduce(groups, nil, &group_events(&1, &2, accounts))

    Application.put_env(:ash_tigerbeetle, :request_events_max, max)

    me = self()
    ref = make_ref()

    :telemetry.attach(
      ref,
      [:ash_tigerbeetle, :client, :request, :start],
      fn _event, _measurements, meta, _ ->
        if meta.caller == me and meta.operation == :create_transfers,
          do: send(me, {ref, meta.events})
      end,
      nil
    )

    {:ok, results} =
      try do
        Wallet
        |> Ash.ActionInput.for_action(:create_transfers, %{transfers: list})
        |> Ash.run_action()
      after
        :telemetry.detach(ref)
      end

    %{results: results, sizes: sizes(ref, [])}
  end

  defp event(ledger, from, to, flags, extra \\ []) do
    Map.merge(
      %{
        id: ID.generate(),
        debit_account_id: from,
        credit_account_id: to,
        amount: 1,
        ledger: ledger,
        code: 1,
        flags: flags
      },
      Map.new(extra)
    )
  end

  defp run!(list, max) do
    Application.put_env(:ash_tigerbeetle, :request_events_max, max)

    {:ok, results} =
      Wallet
      |> Ash.ActionInput.for_action(:create_transfers, %{transfers: list})
      |> Ash.run_action()

    true = Enum.all?(results, &match?(%AshTigerBeetle.CreateTransferResult{}, &1))
  end

  defp sizes(ref, acc) do
    receive do
      {^ref, events} -> sizes(ref, [events | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp statuses(results), do: Enum.map(results, &{&1.__struct__, &1.status})
end
