defmodule AshTigerBeetle.Changes.Run do
  @moduledoc false
  # The shared run step of the Account and Transfer changes on the single create path:
  # build the events from the written record, send one request, map the statuses.

  alias AshTigerBeetle.{Client, Error, Plan}
  alias AshTigerBeetle.Type.ID

  @success [:created, :exists]

  @doc "Reads the compiled plan; raises when the resource lacks the extension."
  def plan!(opts, changeset, kind) do
    case opts[:__plan__] do
      [kind: ^kind, events: _] = plan ->
        plan

      [kind: ^kind, list: _] = plan ->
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
  The atomic/3 of both changes (update and destroy actions, research-6je.4). In a bulk
  update or destroy, Ash calls atomic/3 with `bulk?: false`, but passes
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
        {:ok, Ash.Changeset.after_action(changeset, &after_action(plan, &1, &2))}
    end
  end

  @doc """
  The after_action hook: one request for the change's events. A list argument that is nil
  or empty gives no events: no request, and the metadata is `[]`.
  """
  def after_action(plan, changeset, record) do
    kind = plan[:kind]

    with {:ok, events} <- Plan.build(plan, changeset, record),
         {:ok, entries} <- send_events(kind, events) do
      {:ok, Ash.Resource.put_metadata(record, metadata_key(kind), entries)}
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

    name = Keyword.get(opts, :argument, Plan.option(kind))

    unless Enum.any?(input.action.arguments, &(&1.name == name)) do
      raise ArgumentError,
            "#{inspect(input.resource)}.#{input.action.name} has no argument #{inspect(name)}; " <>
              "name the list argument with the :argument option"
    end

    with {:ok, events} <- Plan.build_list(kind, name, Ash.ActionInput.get_argument(input, name)) do
      send_events(kind, events)
    end
  end

  @doc "The options of the generic actions."
  def generic_options, do: @generic_options

  # One request for the events (none for an empty list), and the statuses mapped to
  # result entries or errors.
  defp send_events(kind, events) do
    with {:ok, results} <- request_unless_empty(kind, Enum.map(events, &elem(&1, 0))) do
      map_results(kind, events, results)
    end
  end

  @doc "The record metadata key that holds the results, in list order."
  def metadata_key(:account), do: :tigerbeetle_accounts
  def metadata_key(:transfer), do: :tigerbeetle_transfers

  defp request_unless_empty(_kind, []), do: {:ok, []}
  defp request_unless_empty(kind, events), do: request(kind, events)

  defp request(:account, accounts), do: Client.create_accounts(accounts)
  defp request(:transfer, transfers), do: Client.create_transfers(transfers)

  defp map_results(kind, events, results) do
    operation = if kind == :account, do: :create_accounts, else: :create_transfers
    error_module = if kind == :account, do: Error.CreateAccount, else: Error.CreateTransfer

    {entries, errors} =
      events
      |> Enum.zip(results)
      |> Enum.with_index()
      |> Enum.reduce({[], []}, fn {{{struct, sources, path}, result}, index}, {entries, errors} ->
        id = ID.from_wire(struct.id)

        if result.status in @success do
          {[%{id: id, timestamp: result.timestamp, status: result.status} | entries], errors}
        else
          tb_fields = Error.fields_for_status(operation, result.status)
          ash_fields = tb_fields |> Enum.map(&sources[&1]) |> Enum.reject(&is_nil/1)

          error =
            error_module.exception(
              status: result.status,
              index: index,
              id: id,
              fields: ash_fields,
              path: path,
              vars: [status: result.status, index: index, operation: operation]
            )

          {entries, [error | errors]}
        end
      end)

    case errors do
      [] -> {:ok, Enum.reverse(entries)}
      errors -> {:error, Enum.reverse(errors)}
    end
  end
end
