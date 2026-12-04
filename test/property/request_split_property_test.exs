defmodule AshTigerBeetle.Property.RequestSplitTest do
  # The split of a generic create action's list into requests of at most
  # `request_events_max` events:
  #
  #   * the split itself: the requests hold every event once and in order, each is at most
  #     the limit, and no request ends inside a linked chain;
  #   * on the replica: a split list gives the same result for each event as the same list
  #     sent in one request, and each request of the split is at most the limit.
  #
  # The tests change the app config, so the module is not async.
  use AshTigerBeetle.Test.DataCase, async: false
  use PropCheck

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

    assert quickcheck(property, numtests: runs() * 10, max_size: 30)
  end

  defp linked?({struct, _, _}), do: struct.flags.linked

  test "a split list gives the same result for each event as one request" do
    property =
      forall {groups, max} <- {non_empty(groups_gen()), integer(1, 8)} do
        longest = groups |> Enum.map(&elem(&1, 0)) |> Enum.max()
        max = Kernel.max(max, longest)

        ledger = fresh_ledger()
        [a, b] = for _ <- 1..2, do: account!(ledger)

        split = send_list(groups, ledger, a, b, max)
        whole = send_list(groups, ledger, a, b, 8189)

        statuses(split.results) == statuses(whole.results) and
          Enum.all?(split.sizes, &(&1 <= max)) and length(whole.sizes) == 1 and
          Enum.sum(split.sizes) == Enum.sum(whole.sizes)
      end

    assert quickcheck(property, numtests: runs(), max_size: 12)
  end

  defp send_list(groups, ledger, a, b, max) do
    Application.put_env(:ash_tigerbeetle, :request_events_max, max)

    list =
      Enum.flat_map(groups, fn {size, bad} ->
        for i <- 0..(size - 1) do
          %{
            id: ID.generate(),
            debit_account_id: a,
            credit_account_id: if(i == bad, do: ID.generate(), else: b),
            amount: 1,
            ledger: ledger,
            code: 1,
            flags: if(i < size - 1, do: [:linked], else: [])
          }
        end
      end)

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

  defp sizes(ref, acc) do
    receive do
      {^ref, events} -> sizes(ref, [events | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp statuses(results), do: Enum.map(results, &{&1.__struct__, &1.status})
end
