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
  The after_action hook: one request for the change's events. A list argument that is nil
  or empty gives no events: no request, and the metadata is `[]`.
  """
  def after_action(plan, changeset, record) do
    kind = plan[:kind]

    with {:ok, events} <- Plan.build(plan, changeset, record),
         {:ok, results} <- request_unless_empty(kind, Enum.map(events, &elem(&1, 0))) do
      case map_results(kind, events, results) do
        {:ok, entries} -> {:ok, Ash.Resource.put_metadata(record, metadata_key(kind), entries)}
        {:error, errors} -> {:error, errors}
      end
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
