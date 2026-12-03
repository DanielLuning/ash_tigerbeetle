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

  describe "the message of a create error" do
    test "names the operation, the index and the status" do
      error = AshTigerBeetle.Error.CreateTransfer.exception(status: :exceeds_credits, index: 2)
      assert Exception.message(error) == "create_transfers[2]: exceeds_credits"

      error =
        AshTigerBeetle.Error.CreateAccount.exception(status: :ledger_must_not_be_zero, index: 0)

      assert Exception.message(error) == "create_accounts[0]: ledger_must_not_be_zero"
    end

    test "gives the range of the chain for an event of a linked chain" do
      error =
        AshTigerBeetle.Error.CreateTransfer.exception(
          status: :exceeds_credits,
          index: 1,
          chain: 0..2
        )

      assert Exception.message(error) == "create_transfers[1] (chain 0..2): exceeds_credits"

      error =
        AshTigerBeetle.Error.CreateAccount.exception(
          status: :linked_event_failed,
          index: 0,
          chain: 0..1
        )

      assert Exception.message(error) == "create_accounts[0] (chain 0..1): linked_event_failed"
    end

    test "an error built with no index still gives the operation and the status" do
      error = AshTigerBeetle.Error.CreateTransfer.exception(status: :exceeds_credits)
      assert Exception.message(error) == "create_transfers: exceeds_credits"
    end
  end

  describe "the message of a client error" do
    alias AshTigerBeetle.Error.Client

    test "too_much_data gives the count of events of the request" do
      error = Client.exception(operation: :create_transfers, reason: :too_much_data, events: 8190)

      assert Exception.message(error) ==
               "TigerBeetle create_transfers failed: too_much_data (8190 events in one request)"
    end

    test "too_much_data on a lookup gives the count of ids" do
      error = Client.exception(operation: :lookup_accounts, reason: :too_much_data, events: 300)

      assert Exception.message(error) ==
               "TigerBeetle lookup_accounts failed: too_much_data (300 ids in one request)"
    end

    test "another reason, or an error built with no count, gives the operation and the reason" do
      error = Client.exception(operation: :create_accounts, reason: :client_evicted, events: 3)
      assert Exception.message(error) == "TigerBeetle create_accounts failed: client_evicted"

      error = Client.exception(operation: :create_accounts, reason: :too_much_data)
      assert Exception.message(error) == "TigerBeetle create_accounts failed: too_much_data"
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
