defmodule AshTigerBeetle.Changes.Results do
  @moduledoc false
  # Maps the statuses of one create request to result entries or errors (design.md
  # section 6, items 3, 6, 7 and 10).
  #
  #   * Events are grouped into linked chains by their flags; an event without `linked`
  #     after a non-linked one is a group of its own.
  #   * A group whose events all answer `created` or `exists` gives one entry per event.
  #   * A single failed event gives one error.
  #   * A failed chain gives one error: the cause (the first event whose status is not
  #     linked_event_failed), with `chain: first..last` (S5.2). An open chain's cause is its
  #     last event, with linked_event_chain_open.
  #   * A failed chain whose cause is `exists` is settled by a lookup (ADR 0007, S5.3): one
  #     lookup request for all such chains, with the events after each cause and the
  #     pending Transfer of each post or void among them, compared by AshTigerBeetle.Exists.

  alias AshTigerBeetle.{Client, Error, Exists}
  alias AshTigerBeetle.Type.ID

  @success [:created, :exists]
  @lookup_max 8189

  @doc "Returns {:ok, entries} or {:error, errors}, with errors in index order."
  def map(kind, events, results) do
    items =
      events
      |> Enum.zip(results)
      |> Enum.with_index()
      |> Enum.map(fn {{{struct, sources, path}, result}, index} ->
        %{struct: struct, sources: sources, path: path, result: result, index: index}
      end)

    groups = chains(items)
    {settled, to_look_up} = Enum.split_with(groups, &(not exists_caused?(&1)))

    with {:ok, looked_up} <- look_up(kind, to_look_up) do
      outcomes =
        Enum.map(settled, &outcome(kind, &1)) ++
          Enum.map(to_look_up, &settle(kind, &1, looked_up))

      collect(outcomes)
    end
  end

  ## Grouping

  defp chains(items) do
    {groups, current} =
      Enum.reduce(items, {[], []}, fn item, {groups, current} ->
        current = [item | current]

        if item.struct.flags.linked,
          do: {groups, current},
          else: {[Enum.reverse(current) | groups], []}
      end)

    # A trailing linked event leaves an open chain.
    groups = if current == [], do: groups, else: [Enum.reverse(current) | groups]
    Enum.reverse(groups)
  end

  defp chain?(group), do: length(group) > 1 or hd(group).struct.flags.linked

  defp failed?(group), do: Enum.any?(group, &(&1.result.status not in @success))

  defp cause(group), do: Enum.find(group, &(&1.result.status != :linked_event_failed))

  defp exists_caused?(group) do
    chain?(group) and failed?(group) and match?(%{result: %{status: :exists}}, cause(group))
  end

  ## Groups that need no lookup

  defp outcome(kind, group) do
    cond do
      not failed?(group) ->
        {:entries, Enum.map(group, &entry(&1, &1.result.timestamp, &1.result.status))}

      not chain?(group) ->
        [item] = group
        {:errors, [error(kind, item, item.result.status, nil)]}

      true ->
        cause = cause(group)
        {:errors, [error(kind, cause, cause.result.status, range(group))]}
    end
  end

  ## The lookup (ADR 0007)

  defp after_cause(group) do
    cause = cause(group)
    Enum.filter(group, &(&1.index > cause.index))
  end

  defp look_up(_kind, []), do: {:ok, %{}}

  defp look_up(kind, groups) do
    after_items = Enum.flat_map(groups, &after_cause/1)

    pending_ids =
      for item <- after_items,
          kind == :transfer,
          post_or_void?(item.struct),
          do: item.struct.pending_id

    ids = Enum.uniq(Enum.map(after_items, & &1.struct.id) ++ pending_ids)

    ids
    |> Enum.chunk_every(@lookup_max)
    |> Enum.reduce_while({:ok, %{}}, fn chunk, {:ok, acc} ->
      case lookup(kind, chunk) do
        {:ok, records} -> {:cont, {:ok, Enum.into(records, acc, &{&1.id, &1})}}
        {:error, error} -> {:halt, {:error, [error]}}
      end
    end)
  end

  defp lookup(:account, ids), do: Client.lookup_accounts(ids)
  defp lookup(:transfer, ids), do: Client.lookup_transfers(ids)

  # The cause is the chain's first event and every later event is stored with the same
  # fields: a success, each event `exists` with its stored timestamp. Otherwise one error
  # for each event that does not match (design.md section 6, item 10).
  defp settle(kind, group, stored) do
    cause = cause(group)

    verdicts =
      Enum.map(group, fn item ->
        cond do
          item.index < cause.index -> {item, :linked_event_failed}
          item.index == cause.index -> {item, :exists}
          true -> {item, compare(kind, item.struct, stored)}
        end
      end)

    if cause.index == hd(group).index and Enum.all?(verdicts, &(elem(&1, 1) == :exists)) do
      {:entries,
       Enum.map(group, fn item ->
         timestamp =
           if item.index == cause.index,
             do: item.result.timestamp,
             else: Map.fetch!(stored, item.struct.id).timestamp

         entry(item, timestamp, :exists)
       end)}
    else
      {:errors,
       for {item, status} <- verdicts, status != :exists do
         error(kind, item, status, range(group))
       end}
    end
  end

  defp compare(kind, input, stored) do
    case Map.fetch(stored, input.id) do
      :error ->
        # Not stored: the event was checked by no one and is proved not created.
        :linked_event_failed

      {:ok, record} when kind == :account ->
        Exists.account(input, record)

      {:ok, record} ->
        pending = if post_or_void?(input), do: Map.get(stored, input.pending_id)
        Exists.transfer(input, record, pending)
    end
  end

  defp post_or_void?(%TigerBeetlex.Transfer{flags: flags}),
    do: flags.post_pending_transfer or flags.void_pending_transfer

  defp post_or_void?(_account), do: false

  ## Building blocks

  defp range(group), do: hd(group).index..List.last(group).index

  # With the event index, so entries of settled and looked-up groups sort into event order.
  defp entry(item, timestamp, status),
    do: {item.index, %{id: ID.from_wire(item.struct.id), timestamp: timestamp, status: status}}

  defp error(kind, item, status, chain) do
    {operation, module} =
      if kind == :account,
        do: {:create_accounts, Error.CreateAccount},
        else: {:create_transfers, Error.CreateTransfer}

    fields =
      operation
      |> Error.fields_for_status(status)
      |> Enum.map(&item.sources[&1])
      |> Enum.reject(&is_nil/1)

    module.exception(
      status: status,
      index: item.index,
      id: ID.from_wire(item.struct.id),
      fields: fields,
      path: item.path,
      chain: chain,
      vars: [status: status, index: item.index, operation: operation]
    )
  end

  defp collect(outcomes) do
    {entries, errors} =
      Enum.reduce(outcomes, {[], []}, fn
        {:entries, e}, {entries, errors} -> {entries ++ e, errors}
        {:errors, e}, {entries, errors} -> {entries, errors ++ e}
      end)

    case errors do
      [] -> {:ok, entries |> Enum.sort_by(&elem(&1, 0)) |> Enum.map(&elem(&1, 1))}
      errors -> {:error, Enum.sort_by(errors, & &1.index)}
    end
  end
end
