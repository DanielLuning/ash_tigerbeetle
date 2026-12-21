defmodule AshTigerBeetle.Changes.Results do
  @moduledoc false
  # Maps the statuses of one create request to result entries or errors: `map/3` for a row
  # action (all or nothing), `per_event/3` for a generic action (one result for each event,
  # so that a stored event is never hidden inside the error of another event).
  #
  #   * Events are grouped into linked chains by their flags; an event without `linked`
  #     after a non-linked one is a group of its own.
  #   * A group whose events all answer `created` or `exists` gives one entry per event.
  #   * A single failed event gives one error.
  #   * A failed chain gives one error: the cause (the first event whose status is not
  #     linked_event_failed), with `chain: first..last`. An open chain's cause is its
  #     last event, with linked_event_chain_open.
  #   * A failed chain whose cause is `exists` is settled by a lookup: TigerBeetle stops at the
  #     first failed event, so the same reply comes for a true retry, an id reuse and a
  #     changed retry. One lookup request for all such chains, with the events after each
  #     cause and the pending Transfer of each post or void among them, compared by
  #     AshTigerBeetle.Exists.

  alias AshTigerBeetle.{Client, CreateAccountResult, CreateTransferResult, Error, Exists}
  alias AshTigerBeetle.Type.ID

  @success [:created, :exists]

  @doc """
  For a row action: `{:ok, entries}` or `{:error, errors}`, with errors in index order (one
  for each failed single event or chain; for a chain settled by a lookup, one for each event
  that does not match).
  """
  def map(kind, events, results) do
    with {:ok, outcomes} <- outcomes(kind, events, results) do
      case Enum.flat_map(outcomes, & &1.reported) do
        [] -> {:ok, outcomes |> per_item() |> Enum.map(fn {:stored, entry} -> entry end)}
        errors -> {:error, Enum.sort_by(errors, & &1.index)}
      end
    end
  end

  @doc """
  For a generic action: `{:ok, results}` with one result for each event,
  in list order. A stored event gives an `AshTigerBeetle.CreateTransferResult` or
  `CreateAccountResult` (`created` or `exists`); an event that was not stored gives the
  `AshTigerBeetle.Error.CreateTransfer` or `CreateAccount` that names it.
  `{:error, errors}` only when the outcome is unknown (a failed lookup).
  """
  def per_event(kind, events, results) do
    with {:ok, outcomes} <- outcomes(kind, events, results) do
      {:ok,
       outcomes
       |> per_item()
       |> Enum.map(fn
         {:stored, entry} -> entry
         {:refused, error} -> error
       end)}
    end
  end

  # Each group: `items`, one {index, {:stored, entry} | {:refused, error}} for each event,
  # and `reported`, the errors a row action returns.
  defp outcomes(kind, events, results) do
    check_counts!(kind, events, results)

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
      {:ok,
       Enum.map(settled, &outcome(kind, &1)) ++
         Enum.map(to_look_up, &settle(kind, &1, looked_up))}
    end
  end

  # TigerBeetle answers with one result for each event of a request, in the order of the
  # events. The code pairs an event with its result by position. With another count, each
  # event after the gap would get the result of another event, and a stored Transfer could
  # be reported as refused. That is a defect of the client and not an error of the input,
  # so the call stops. (A client before release 0.17.0 answered only for the events that
  # failed; this library needs the newer form.)
  defp check_counts!(kind, events, results) do
    {sent, answered} = {length(events), length(results)}

    if sent != answered do
      operation = if kind == :account, do: :create_accounts, else: :create_transfers

      raise "TigerBeetle #{operation} answered with #{answered} results for #{sent} events. " <>
              "One result for each event is expected, so no result can be matched to its " <>
              "event. The events of this request may be stored; look them up by id."
    end
  end

  defp per_item(outcomes) do
    outcomes
    |> Enum.flat_map(& &1.items)
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.map(&elem(&1, 1))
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

  defp chain?([_, _ | _]), do: true
  defp chain?([event]), do: event.struct.flags.linked

  defp failed?(group), do: Enum.any?(group, &(&1.result.status not in @success))

  defp cause(group), do: Enum.find(group, &(&1.result.status != :linked_event_failed))

  defp exists_caused?(group) do
    chain?(group) and failed?(group) and match?(%{result: %{status: :exists}}, cause(group))
  end

  ## Groups that need no lookup

  defp outcome(kind, group) do
    cond do
      not failed?(group) ->
        %{
          items: Enum.map(group, &entry(kind, &1, &1.result.timestamp, &1.result.status)),
          reported: []
        }

      not chain?(group) ->
        [item] = group
        error = error(kind, item, item.result.status, nil)
        %{items: [{item.index, {:refused, error}}], reported: [error]}

      true ->
        # Every event of a failed chain gets its own error with TigerBeetle's status; a row
        # action reports only the cause's.
        cause = cause(group)

        errors =
          Map.new(group, &{&1.index, error(kind, &1, &1.result.status, range(group))})

        %{
          items: Enum.map(group, &{&1.index, {:refused, Map.fetch!(errors, &1.index)}}),
          reported: [Map.fetch!(errors, cause.index)]
        }
    end
  end

  ## The lookup of a chain whose cause is exists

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

    # The client splits the ids into requests of at most its request size.
    case lookup(kind, ids) do
      {:ok, records} -> {:ok, Map.new(records, &{&1.id, &1})}
      {:error, error} -> {:error, [error]}
    end
  end

  defp lookup(:account, ids), do: Client.lookup_accounts(ids)
  defp lookup(:transfer, ids), do: Client.lookup_transfers(ids)

  # The cause is the chain's first event and every later event is stored with the same
  # fields: a success, each event `exists` with its stored timestamp. Otherwise one error
  # for each event that does not match.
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

    # A matching event is stored: its result is `exists` with the stored timestamp, also when
    # another event of the chain does not match.
    timestamp = fn item ->
      if item.index == cause.index,
        do: item.result.timestamp,
        else: Map.fetch!(stored, item.struct.id).timestamp
    end

    items =
      Enum.map(verdicts, fn
        {item, :exists} -> entry(kind, item, timestamp.(item), :exists)
        {item, status} -> {item.index, {:refused, error(kind, item, status, range(group))}}
      end)

    if cause.index == hd(group).index and Enum.all?(verdicts, &(elem(&1, 1) == :exists)) do
      %{items: items, reported: []}
    else
      %{items: items, reported: for({_, {:refused, error}} <- items, do: error)}
    end
  end

  defp compare(kind, input, stored) do
    case Map.fetch(stored, input.id) do
      :error ->
        # Not stored: the event was checked by no one and is proved not created.
        :linked_event_failed

      {:ok, record} ->
        compare_stored(kind, input, record, stored)
    end
  end

  defp compare_stored(:account, input, record, _stored), do: Exists.account(input, record)

  defp compare_stored(:transfer, input, record, stored) do
    pending = if post_or_void?(input), do: Map.get(stored, input.pending_id)
    Exists.transfer(input, record, pending)
  end

  defp post_or_void?(%TigerBeetlex.Transfer{flags: flags}),
    do: flags.post_pending_transfer or flags.void_pending_transfer

  defp post_or_void?(_account), do: false

  ## Building blocks

  defp range(group), do: hd(group).index..List.last(group).index

  # With the event index, so the results of settled and looked-up groups sort into event
  # order. A struct literal: the fields come from TigerBeetle and need no
  # cast.
  defp entry(:account, item, timestamp, status),
    do:
      {item.index,
       {:stored,
        %CreateAccountResult{
          id: ID.from_wire(item.struct.id),
          timestamp: timestamp,
          status: status
        }}}

  defp entry(:transfer, item, timestamp, status),
    do:
      {item.index,
       {:stored,
        %CreateTransferResult{
          id: ID.from_wire(item.struct.id),
          timestamp: timestamp,
          status: status
        }}}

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
end
