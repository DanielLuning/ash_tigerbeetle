defmodule AshTigerBeetle.Changes.Run do
  @moduledoc false
  # The shared run step of the Account change and the Transfer change, for one create or
  # one update: build the events from the written record, send one request, map the
  # statuses. It also holds the run step of the two generic actions.

  alias AshTigerBeetle.{Client, Error, Plan}

  @doc "Reads the compiled plan; raises when the resource lacks the extension."
  def plan!(opts, changeset, kind) do
    case Plan.fetch(opts) do
      {:ok, %Plan{kind: ^kind} = plan} ->
        plan

      _ ->
        raise ArgumentError, """
        #{inspect(changeset.resource)} uses an AshTigerBeetle change, but the resource does not \
        list the AshTigerBeetle.Resource extension, so its field plan was never compiled. Add it:

            use Ash.Resource,
              data_layer: AshPostgres.DataLayer,
              extensions: [AshTigerBeetle.Resource]
        """
    end
  end

  @doc "Refuses an Ash bulk action: adds the error before any request."
  def refuse_bulk(changeset, change) do
    Ash.Changeset.add_error(changeset, Error.BulkNotSupported.exception(change: change))
  end

  @doc """
  The atomic/3 of both changes (update actions). In a bulk
  update, Ash calls atomic/3 with `bulk?: false`, but passes
  `%Ash.Changeset.OriginalDataNotAvailable{reason: :atomic_query_update}` as the data,
  where a single update passes the loaded row (probe, Ash 3.38.1). That marker is refused
  like a bulk call; otherwise the change adds its after_action hook.
  """
  def atomic(changeset, opts, kind, change) do
    case changeset.data do
      %Ash.Changeset.OriginalDataNotAvailable{reason: :atomic_query_update} ->
        {:error, Error.BulkNotSupported.exception(change: change)}

      _ ->
        plan = plan!(opts, changeset, kind)

        with :ok <- AshTigerBeetle.Chain.check_early(plan, changeset) do
          {:ok, Ash.Changeset.after_action(changeset, &after_action(plan, &1, &2))}
        end
    end
  end

  @doc """
  The after_action hook: one request for the change's events. A list argument that is nil
  or empty gives no events: no request, and the metadata is `[]`.
  """
  def after_action(plan, changeset, record) do
    kind = plan.kind

    with {:ok, events} <- Plan.Build.build(plan, changeset, record),
         :ok <- AshTigerBeetle.Chain.check_built(kind, events),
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

  @generic_options [:argument]

  @doc """
  The run step of the generic actions `AshTigerBeetle.Actions.CreateAccounts` and
  `AshTigerBeetle.Actions.CreateTransfers`: one request for the list argument, no row.
  """
  def generic(kind, input, opts) do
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

    # One result for each event: independent events may partly succeed,
    # and a stored success must not hide inside an error.
    with {:ok, events} <-
           Plan.Build.build_list(kind, name, Ash.ActionInput.get_argument(input, name)),
         {:ok, chunks} <- chunks(kind, name, events),
         {:ok, results} <- request_chunks(kind, chunks) do
      AshTigerBeetle.Changes.Results.per_event(kind, events, results)
    end
  end

  # A row action sends its events in one request: they are one linked chain (Transfers)
  # or the events of one row, so they cannot be split.
  defp check_size(plan, events) do
    max = Client.request_events_max()
    count = length(events)

    if count <= max do
      :ok
    else
      message =
        "the action has #{count} #{noun(plan.kind)}, and one request takes at most " <>
          "#{max} (config :ash_tigerbeetle, :request_events_max). A row action sends its " <>
          "#{noun(plan.kind)} in one request, so it cannot split them"

      {:error,
       if(plan.list,
         do: Ash.Error.Changes.InvalidArgument.exception(field: plan.list, message: message),
         else: Ash.Error.Changes.InvalidChanges.exception(message: message)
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
         Ash.Error.Changes.InvalidArgument.exception(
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
  # call: the chunks before it may be stored, so the outcome is unknown, and a retry with
  # the same ids is safe.
  defp request_chunks(kind, chunks) do
    chunks
    |> Enum.reduce_while({:ok, []}, fn chunk, {:ok, acc} ->
      case request(kind, Enum.map(chunk, &elem(&1, 0))) do
        {:ok, results} -> {:cont, {:ok, [results | acc]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, parts} -> {:ok, parts |> Enum.reverse() |> Enum.concat()}
      error -> error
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
      AshTigerBeetle.Changes.Results.map(kind, events, results)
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
