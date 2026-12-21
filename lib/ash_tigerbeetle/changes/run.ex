defmodule AshTigerBeetle.Changes.Run do
  @moduledoc false
  # The shared run step of the Account change and the Transfer change, for one create or
  # one update: build the events from the written record, send one request, map the
  # statuses. It also holds the run step of the two generic create actions, which split
  # their list into requests of the configured size.

  alias Ash.Error.Changes.InvalidArgument
  alias Ash.Error.Changes.InvalidChanges
  alias Ash.Resource.Info
  alias AshTigerBeetle.Changes.Results
  alias AshTigerBeetle.{Client, Error, Plan}
  alias AshTigerBeetle.Resource.Required

  @doc "Reads the compiled plan; raises when the resource lacks the extension."
  def plan!(opts, changeset, kind) do
    case Plan.fetch(opts) do
      {:ok, %Plan{kind: ^kind} = plan} ->
        plan

      _ ->
        raise ArgumentError, Required.message(changeset.resource, "an AshTigerBeetle change")
    end
  end

  @doc "Refuses an Ash bulk action: adds the error before any request."
  def refuse_bulk(changeset, change) do
    Ash.Changeset.add_error(changeset, Error.BulkNotSupported.exception(change: change))
  end

  @doc """
  Refuses a write to a temporal resource that has an `as_of` of its own (see
  `AshTigerBeetle.Error.DatedWrite`). TigerBeetle stores an event at the time of its
  cluster, so only a write at now keeps the row and its events at one time.

  A write is at now in two cases:

    * Ash gave it the time of now. Ash then keeps that instant in the private context as
      `temporal_recorded_at`, and the `as_of` is the same instant. Ash has no public way to
      tell this write from a write with its own `as_of`, so this reads the private context;
      a test fails when an Ash release changes it.
    * Its `as_of` is an instant at most 5 seconds before now, and not after now. A
      write nested in an action at now gets the instant of that action as its `as_of`, with
      no `temporal_recorded_at`: it is a few milliseconds old. A deliberate back-dated write
      is days or months old. A write in the window that was back-dated on purpose gives a
      row and events at most that window apart.

  The change calls it twice: when it builds the changeset, so a refused write does not
  write the row (an `as_of` that is still nil passes here, because Ash may not have set it
  yet), and in the `after_action` hook, before the request, where the `as_of` is final.
  """
  def check_write_time(changeset, change, phase) do
    if Info.temporal?(changeset.resource) and
         not at_now?(changeset.as_of, changeset.context, phase) do
      {:error, Error.DatedWrite.exception(change: change, as_of: changeset.as_of)}
    else
      :ok
    end
  end

  @now_window_ms 5_000

  @doc "The window of a write at now, in milliseconds (see `check_write_time/3`)."
  def now_window_ms, do: @now_window_ms

  defp at_now?(nil, _context, :early), do: true

  defp at_now?(%DateTime{} = as_of, context, _phase) do
    case context do
      %{private: %{temporal_recorded_at: %DateTime{} = pinned}} ->
        DateTime.compare(as_of, pinned) == :eq or in_now_window?(as_of)

      _context ->
        in_now_window?(as_of)
    end
  end

  defp at_now?(_as_of, _context, _phase), do: false

  defp in_now_window?(as_of) do
    age = DateTime.diff(DateTime.utc_now(), as_of, :millisecond)
    age >= 0 and age <= @now_window_ms
  end

  @doc """
  The atomic/3 of both changes (update actions). In a bulk
  update, Ash calls atomic/3 with `bulk?: false`, but passes
  `%Ash.Changeset.OriginalDataNotAvailable{reason: :atomic_query_update}` as the data,
  where a single update passes the loaded row (probe, Ash 3.38.1). That marker is refused
  like a bulk call; otherwise the change adds its after_action hook.
  """
  def atomic(changeset, opts, kind, change, tracer) do
    span = {tracer, change_key(changeset, change, opts)}

    case changeset.data do
      %Ash.Changeset.OriginalDataNotAvailable{reason: :atomic_query_update} ->
        {:error, Error.BulkNotSupported.exception(change: change)}

      _ ->
        plan = plan!(opts, changeset, kind)

        with :ok <- check_write_time(changeset, change, :early),
             :ok <- check_size_early(plan, changeset),
             :ok <- AshTigerBeetle.Chain.check_early(plan, changeset) do
          {:ok, Ash.Changeset.after_action(changeset, &after_action(plan, &1, &2, span))}
        end
    end
  end

  @doc """
  The after_action hook: one request for the change's events. A list argument that is nil
  or empty gives no events: no request, and the metadata is `[]`. It runs in an action span
  (`AshTigerBeetle.Telemetry`): `span` is `{tracer, change}`, the tracer of the change's
  context and `change_key/3`.
  """
  def after_action(plan, changeset, record, {tracer, change}) do
    meta = %{
      resource: changeset.resource,
      action: changeset.action.name,
      kind: :create,
      change: change
    }

    AshTigerBeetle.Telemetry.action_span(meta, tracer, fn ->
      {module, _position} = change

      with :ok <- check_write_time(changeset, module, :final) do
        send_change(plan, changeset, record)
      end
    end)
  end

  defp send_change(plan, changeset, record) do
    kind = plan.kind

    with {:ok, events} <- Plan.Build.build(plan, changeset, record),
         :ok <- AshTigerBeetle.Chain.check_built(kind, events),
         :ok <- AshTigerBeetle.Tenant.check(changeset.resource, changeset.tenant, kind, events),
         :ok <- check_size(plan, events),
         {:ok, entries} <- send_events(kind, events) do
      {:ok, Ash.Resource.put_metadata(record, metadata_key(kind), entries)}
    else
      # One error class, not a bare list: Ash adds each element of a list to the front of
      # changeset.errors (Ash.Changeset.add_error/2), which would reverse the index order
      # so the errors must keep the order of the events.
      {:error, errors} when is_list(errors) -> {:error, Ash.Error.to_error_class(errors)}
      {:error, error} -> {:error, error}
    end
  end

  @doc """
  The `:change` of an action span: the change module and its position in the action's
  changes (nil for a change that the action does not list, such as a global change). An
  action with an Account change and a Transfer change has two spans; this tells them
  apart. The options hold the change's compiled plan, so they identify it.
  """
  def change_key(changeset, module, opts) do
    position =
      Enum.find_index(changeset.action.changes, fn
        %Ash.Resource.Change{change: {^module, ^opts}} -> true
        _other -> false
      end)

    {module, position}
  end

  @generic_options [:argument]

  defp action_module(:transfer), do: AshTigerBeetle.Actions.CreateTransfers
  defp action_module(:account), do: AshTigerBeetle.Actions.CreateAccounts

  @doc """
  The run step of the generic actions `AshTigerBeetle.Actions.CreateAccounts` and
  `AshTigerBeetle.Actions.CreateTransfers`: the list argument in requests of at most
  `request_events_max` events, with no linked chain cut, and no row.
  """
  def generic(kind, input, opts, tracer \\ nil) do
    Required.check!(input.resource, "the generic action #{inspect(action_module(kind))}")

    case Keyword.keys(opts) -- @generic_options do
      [] ->
        :ok

      unknown ->
        raise ArgumentError,
              "unknown options #{inspect(unknown)}; the options are #{inspect(@generic_options)}"
    end

    name = Keyword.get(opts, :argument, Plan.Fields.option(kind))

    unless Enum.any?(input.action.arguments, &(&1.name == name)) do
      raise ArgumentError,
            "#{inspect(input.resource)}.#{input.action.name} has no argument #{inspect(name)}; " <>
              "name the list argument with the :argument option"
    end

    meta = %{resource: input.resource, action: input.action.name, kind: :create, change: nil}
    AshTigerBeetle.Telemetry.action_span(meta, tracer, fn -> send_list(kind, name, input) end)
  end

  # One result for each event: independent events may partly succeed,
  # and a stored success must not hide inside an error.
  defp send_list(kind, name, input) do
    with {:ok, events} <-
           Plan.Build.build_list(kind, name, Ash.ActionInput.get_argument(input, name)),
         :ok <- AshTigerBeetle.Tenant.check(input.resource, input.tenant, kind, events),
         {:ok, chunks} <- chunks(kind, name, events) do
      case request_chunks(kind, chunks) do
        {:ok, results} ->
          Results.per_event(kind, events, results)

        {:error, error, answered_events, answered_results} ->
          {:error, with_answered(error, kind, answered_events, answered_results)}
      end
    end
  end

  # A request of a split failed as a whole: the error keeps the results of the requests
  # answered before it. A chain never spans two requests, so those results are complete. If
  # their mapping needs a lookup that fails, the error has no results.
  defp with_answered(%Error.Client{} = error, kind, events, results) do
    case Results.per_event(kind, events, results) do
      {:ok, entries} -> %{error | results: entries}
      {:error, _} -> error
    end
  end

  @doc """
  The size check before the row is written, when the count of events is already known: a
  static list, or a list argument. Events from a function or an attribute are counted only
  in the `after_action` hook.
  """
  def check_size_early(%Plan{events: events} = plan, _changeset) when is_list(events),
    do: check_count(plan, length(events))

  def check_size_early(%Plan{list: name} = plan, changeset) when name != nil do
    case Ash.Changeset.get_argument(changeset, name) do
      list when is_list(list) -> check_count(plan, length(list))
      _nil -> :ok
    end
  end

  def check_size_early(_plan, _changeset), do: :ok

  # A row action sends its events in one request: they are one linked chain (Transfers)
  # or the events of one row, so they cannot be split.
  defp check_size(plan, events), do: check_count(plan, length(events))

  defp check_count(plan, count) do
    max = Client.request_events_max()

    if count <= max do
      :ok
    else
      message =
        "the action has #{count} #{noun(plan.kind)}, and one request takes at most " <>
          "#{max} (config :ash_tigerbeetle, :request_events_max). A row action sends its " <>
          "#{noun(plan.kind)} in one request, so it cannot split them"

      {:error,
       if(plan.list,
         do: InvalidArgument.exception(field: plan.list, message: message),
         else: InvalidChanges.exception(message: message)
       )}
    end
  end

  defp chunks(kind, name, events) do
    max = Client.request_events_max()

    case AshTigerBeetle.Chain.chunks(events, max) do
      {:ok, chunks} ->
        {:ok, chunks}

      {:error, first..last//1} ->
        {:error,
         InvalidArgument.exception(
           field: name,
           message:
             "the linked chain of elements #{first}..#{last} has #{last - first + 1} " <>
               "#{noun(kind)}, and one request takes at most #{max} (config " <>
               ":ash_tigerbeetle, :request_events_max). A linked chain is never split over " <>
               "two requests"
         )}
    end
  end

  # One request for each chunk, one after another. A chunk that fails as a whole stops the
  # call: the chunks before it are stored, the failed chunk may be stored, so the outcome is
  # unknown, and a retry with the same ids is safe. The error comes with the events and the
  # results of the chunks answered before it.
  defp request_chunks(kind, chunks) do
    chunks
    |> Enum.reduce_while({:ok, [], []}, fn chunk, {:ok, events, results} ->
      case request(kind, Enum.map(chunk, &elem(&1, 0))) do
        {:ok, answered} -> {:cont, {:ok, [chunk | events], [answered | results]}}
        {:error, error} -> {:halt, {:error, error, events, results}}
      end
    end)
    |> case do
      {:ok, _events, results} ->
        {:ok, results |> Enum.reverse() |> Enum.concat()}

      {:error, error, events, results} ->
        {:error, error, events |> Enum.reverse() |> Enum.concat(),
         results |> Enum.reverse() |> Enum.concat()}
    end
  end

  defp noun(:account), do: "Accounts"
  defp noun(:transfer), do: "Transfers"

  @doc "The options of the generic actions."
  def generic_options, do: @generic_options

  # One request for the events (none for an empty list), and the statuses mapped to
  # result entries or errors.
  defp send_events(kind, events) do
    with {:ok, results} <- request_unless_empty(kind, Enum.map(events, &elem(&1, 0))) do
      Results.map(kind, events, results)
    end
  end

  @doc "The record metadata key that holds the results, in list order."
  def metadata_key(:account), do: :tigerbeetle_accounts
  def metadata_key(:transfer), do: :tigerbeetle_transfers

  defp request_unless_empty(_kind, []), do: {:ok, []}
  defp request_unless_empty(kind, events), do: request(kind, events)

  defp request(:account, accounts), do: Client.create_accounts(accounts)
  defp request(:transfer, transfers), do: Client.create_transfers(transfers)
end
