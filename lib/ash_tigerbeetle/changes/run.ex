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

  @doc "Refuses an Ash bulk action (S2.2): adds the error before any request."
  def refuse_bulk(changeset, change) do
    Ash.Changeset.add_error(changeset, Error.BulkNotSupported.exception(change: change))
  end

  @doc """
  The atomic/3 of both changes (update actions, research-6je.4). In a bulk
  update, Ash calls atomic/3 with `bulk?: false`, but passes
  `%Ash.Changeset.OriginalDataNotAvailable{reason: :atomic_query_update}` as the data,
  where a single update passes the loaded row (probe, Ash 3.38.1). That marker is refused
  like a bulk call (ADR 0008); otherwise the change adds its after_action hook.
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
         {:ok, entries} <- send_events(kind, events) do
      {:ok, Ash.Resource.put_metadata(record, metadata_key(kind), entries)}
    else
      # One error class, not a bare list: Ash adds each element of a list to the front of
      # changeset.errors (Ash.Changeset.add_error/2), which would reverse the index order
      # (design.md section 6, item 7; research-6je.48).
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

    # One result for each event (research-6je.46): independent events may partly succeed,
    # and a stored success must not hide inside an error.
    with {:ok, events} <-
           Plan.Build.build_list(kind, name, Ash.ActionInput.get_argument(input, name)),
         {:ok, results} <- request_unless_empty(kind, Enum.map(events, &elem(&1, 0))) do
      AshTigerBeetle.Changes.Results.per_event(kind, events, results)
    end
  end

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
