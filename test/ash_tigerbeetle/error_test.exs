defmodule AshTigerBeetle.ErrorTest do
  use ExUnit.Case, async: true

  import AshTigerBeetle.Error, only: [fields_for_status: 2]

  @transfer_statuses TigerBeetlex.CreateTransferStatus
  @account_statuses TigerBeetlex.CreateAccountStatus

  test "statuses map to their TigerBeetle fields" do
    for {status, fields} <- [
          id_must_not_be_zero: [:id],
          debit_account_id_must_not_be_int_max: [:debit_account_id],
          debit_account_not_found: [:debit_account_id],
          credit_account_already_closed: [:credit_account_id],
          accounts_must_be_different: [:debit_account_id, :credit_account_id],
          pending_transfer_not_found: [:pending_id],
          pending_transfer_has_different_amount: [:amount],
          exists_with_different_code: [:code],
          exceeds_credits: [:amount],
          overflows_debits_posted: [:amount],
          overflows_timeout: [:timeout],
          flags_are_mutually_exclusive: [:flags],
          closing_transfer_must_be_pending: [:flags],
          ledger_must_not_be_zero: [:ledger],
          code_must_not_be_zero: [:code],
          transfer_must_have_the_same_ledger_as_accounts: [:ledger],
          imported_event_timestamp_out_of_range: [:timestamp],
          id_already_failed: [:id],
          exists: [],
          linked_event_failed: []
        ] do
      assert fields_for_status(:create_transfers, status) == fields, inspect(status)
    end
  end

  test "every field a status names is a TigerBeetle field of its operation" do
    # The status lists must not be empty, or this test checks nothing.
    assert :exceeds_credits in statuses(:create_transfers)
    assert :flags_are_mutually_exclusive in statuses(:create_accounts)
    assert length(statuses(:create_transfers)) > 60

    for {operation, kind} <- [create_transfers: :transfer, create_accounts: :account],
        status <- statuses(operation) do
      known =
        Keyword.keys(AshTigerBeetle.Plan.Fields.fields(kind)) ++
          [:debits_pending, :debits_posted, :credits_pending, :credits_posted]

      assert fields_for_status(operation, status) -- known == [], inspect({operation, status})
    end
  end

  defp statuses(:create_transfers), do: status_atoms(@transfer_statuses)
  defp statuses(:create_accounts), do: status_atoms(@account_statuses)

  defp status_atoms(module) do
    for code <- 0..255, atom = safe_to_atom(module, code), atom != nil, do: atom
  end

  defp safe_to_atom(module, code) do
    module.to_atom(code)
  rescue
    _ -> nil
  end
end
