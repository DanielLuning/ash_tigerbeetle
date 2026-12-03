defmodule AshTigerBeetle.Error do
  @moduledoc """
  The map from a TigerBeetle create status to the TigerBeetle field or fields it is about
  (design.md section 6, item 4).

  A status that names a field maps to that field; a status that names an object maps to its
  id field; `exceeds_*` and `overflows_*` (not `overflows_timeout`) map to `amount`, which
  is this library's choice, because TigerBeetle names no field. A status about no input
  field maps to `[]`.
  """

  @id_fields [:id, :debit_account_id, :credit_account_id, :pending_id]
  @balance_fields [:debits_pending, :debits_posted, :credits_pending, :credits_posted]

  @doc """
  The TigerBeetle fields of a status. `operation` is `:create_accounts` or
  `:create_transfers`.
  """
  @spec fields_for_status(:create_accounts | :create_transfers, atom()) :: [atom()]
  def fields_for_status(_operation, status) when is_atom(status) do
    status |> Atom.to_string() |> fields()
  end

  @doc false
  # The message of a create error: the operation, the position of the event in the request
  # and the status, for example "create_transfers[0]: debit_account_not_found". For an event
  # of a linked chain, the range of the chain follows the position:
  # "create_transfers[1] (chain 0..2): exceeds_credits". A reader of a log or of a test
  # failure then knows which event of which request failed. The text for a person comes
  # from the application (the guide "Translating status messages with Gettext").
  def status_message(operation, status, index, chain) do
    position = if is_integer(index), do: "[#{index}]", else: ""
    range = if match?(%Range{}, chain), do: " (chain #{chain.first}..#{chain.last})", else: ""
    "#{operation}#{position}#{range}: #{status}"
  end

  defp fields("exists_with_different_" <> field), do: [String.to_existing_atom(field)]
  defp fields("pending_transfer_has_different_" <> field), do: [String.to_existing_atom(field)]
  defp fields("pending_transfer_" <> _), do: [:pending_id]
  defp fields("pending_id_" <> _), do: [:pending_id]
  defp fields("debit_account_" <> _), do: [:debit_account_id]
  defp fields("credit_account_" <> _), do: [:credit_account_id]
  defp fields("accounts_must_" <> _), do: [:debit_account_id, :credit_account_id]
  defp fields("transfer_must_have_the_same_ledger_as_accounts"), do: [:ledger]
  defp fields("id_already_failed"), do: [:id]
  defp fields("overflows_timeout"), do: [:timeout]
  defp fields("timeout_reserved_for_pending_transfer"), do: [:timeout]
  defp fields("imported_event_timeout_must_be_zero"), do: [:timeout]
  defp fields("imported_event_timestamp_" <> _), do: [:timestamp]
  defp fields("timestamp_must_be_zero"), do: [:timestamp]
  defp fields("exceeds_" <> _), do: [:amount]
  defp fields("overflows_" <> _), do: [:amount]

  defp fields(status)
       when status in [
              "flags_are_mutually_exclusive",
              "reserved_flag",
              "closing_transfer_must_be_pending",
              "linked_event_chain_open",
              "imported_event_expected",
              "imported_event_not_expected"
            ],
       do: [:flags]

  defp fields(status) do
    Enum.find_value(@id_fields ++ @balance_fields ++ [:ledger, :code], [], fn field ->
      prefix = Atom.to_string(field) <> "_must_"
      if String.starts_with?(status, prefix), do: [field]
    end)
  end
end
