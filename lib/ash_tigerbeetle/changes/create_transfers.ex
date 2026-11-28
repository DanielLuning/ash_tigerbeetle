defmodule AshTigerBeetle.Changes.CreateTransfers do
  @moduledoc """
  Creates TigerBeetle Transfers in the same action that writes the row.

      create :deposit do
        accept [:amount]
        argument :from_account_id, AshTigerBeetle.Type.ID, allow_nil?: false

        change {AshTigerBeetle.Changes.CreateTransfers,
                transfers: [
                  [
                    id: {:attribute, :id},
                    debit_account_id: {:argument, :from_account_id},
                    credit_account_id: {:attribute, :wallet_account_id},
                    amount: {:attribute, :amount},
                    ledger: 1,
                    code: 1
                  ]
                ]}
      end

  The resource must use AshPostgres and list the `AshTigerBeetle.Resource` extension.

  ## Options

    * `:transfers` - the Transfers to create, in send order: a list of keyword lists with
      TigerBeetle's Transfer fields (`id`, `debit_account_id`, `credit_account_id`,
      `amount`, `pending_id`, `user_data_128`, `user_data_64`, `user_data_32`, `timeout`,
      `ledger`, `code`, `flags`, `timestamp`). The sources are the same as for
      `AshTigerBeetle.Changes.CreateAccounts`, but `amount` needs a source like `id`: a
      missing amount, or a source that gives `nil`, is an error, never 0. TigerBeetle
      accepts amount 0, so a silent 0 would move no money. To send 0, write `amount: 0`.

      Or `{:argument, name}`, for an argument of type `{:array, AshTigerBeetle.Transfer}`:
      each element is one Transfer, in list order. This form is the whole option; it does
      not mix with static specs. A `nil` or empty list sends no request. An error on an
      element has the path `[name, index]` and the struct field in `fields`.

      You set `linked` yourself. When TigerBeetle refuses a later Transfer of a record,
      the earlier Transfers that are not linked stay stored, and the row rolls back. For
      all-or-nothing, set `linked` on every Transfer except the last.

  ## Behaviour

  The change sends one `create_transfers` request in an `after_action` hook, inside the
  database transaction, with the values of the written record. A Transfer that TigerBeetle
  refuses rolls back the row: the action fails with one
  `AshTigerBeetle.Error.CreateTransfer` for each Transfer that was not created. On success
  the record's metadata `:tigerbeetle_transfers` holds `%{id: id, timestamp: timestamp,
  status: status}` for each Transfer, in list order. There is no timeout.

  Documented gap (ADR 0002): the database commit can fail after TigerBeetle stored the
  Transfer.

  ## Policies

  The change adds a `before_transaction` hook that does nothing (ADR 0005). With it, Ash
  refuses an action whose policy needs a filter check on the inserted row with
  `Ash.Error.Forbidden.CannotFilterCreates`, before any write. Without it, that check
  would run after the Transfer was written. Ash's `allow_post_action_authorization? true`
  opts out, and brings the gap back.

  ## Bulk actions

  Ash bulk actions are not supported yet. In a bulk call the change adds
  `AshTigerBeetle.Error.BulkNotSupported` to every changeset, before any TigerBeetle
  request. This includes a code interface called with a list of inputs, and the
  `manage_relationship` paths that Ash runs as a bulk create (for example new related
  records in one batch). Use `Ash.create` for each record.

  Only create actions are supported so far.
  """

  use Ash.Resource.Change

  alias AshTigerBeetle.Changes.Run

  @impl true
  def change(changeset, _opts, %{bulk?: true}), do: Run.refuse_bulk(changeset, __MODULE__)

  def change(changeset, opts, _context) do
    plan = Run.plan!(opts, changeset, :transfer)

    changeset
    |> Ash.Changeset.before_transaction(&no_op/1)
    |> Ash.Changeset.after_action(fn changeset, record ->
      Run.after_action(plan, changeset, record)
    end)
  end

  # ADR 0005: the hook's presence makes Ash refuse a deferred filter check on this action.
  defp no_op(changeset), do: changeset
end
