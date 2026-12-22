defmodule AshTigerBeetle.Changes.CreateTransfers do
  @moduledoc """
  Creates TigerBeetle Transfers in the same action that writes the row.

      create :deposit do
        accept [:amount]
        argument :from_account_id, AshTigerBeetle.Type.ID, allow_nil?: false

        change create_transfers(
                 transfers: [
                   [
                     id: {:attribute, :id},
                     debit_account_id: {:argument, :from_account_id},
                     credit_account_id: {:attribute, :wallet_account_id},
                     amount: {:attribute, :amount},
                     ledger: 1,
                     code: 1
                   ]
                 ]
               )
      end

  The resource must use AshPostgres and list the `AshTigerBeetle.Resource` extension. The
  extension imports `AshTigerBeetle.Resource.Builtins.create_transfers/1`, which returns
  `{AshTigerBeetle.Changes.CreateTransfers, opts}`. The tuple form also works.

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

      You set `linked` yourself, and several Transfers must be one linked chain: `linked`
      on every Transfer except the last, so TigerBeetle stores them all or none. A failed
      row action must not leave a stored Transfer behind its rolled-back row, so the change
      refuses another shape before any request (a compile error for literal flags,
      `Ash.Error.Changes.InvalidArgument` for a list argument, `InvalidChanges` for flags
      from a source). An action takes one Transfer change. For independent Transfers, use
      `AshTigerBeetle.Actions.CreateTransfers`, which writes no row.

    * `:defaults` - fields that every static spec takes when it does not set them itself,
      with the same sources: `debit_account_id`, `credit_account_id`, `ledger`, `code`,
      `user_data_128`, `user_data_64` and `user_data_32`. A field a spec sets wins.
      `id`, `amount`, `flags`, `pending_id`, `timeout` and `timestamp` cannot have a
      default (a compile error): each spec names its own. Defaults also go into a post or
      void spec, so their `ledger`, `code` and account ids must equal the pending
      Transfer's; TigerBeetle 0.18.1 accepts equal values. A list argument takes
      no defaults (a compile error); `defaults: []` is no defaults.

          change create_transfers(
                   transfers: [
                     [id: {:attribute, :id}, debit_account_id: {:argument, :from},
                      credit_account_id: {:attribute, :account_id}, amount: {:attribute, :amount},
                      flags: [:linked]],
                     [id: {:argument, :fee_id}, debit_account_id: {:argument, :from},
                      credit_account_id: {:argument, :fees}, amount: {:argument, :fee}]
                   ],
                   defaults: [ledger: {:attribute, :ledger}, code: 1]
                 )

  ## Behaviour

  The change sends one `create_transfers` request in an `after_action` hook, inside the
  database transaction, with the values of the written record. A Transfer that TigerBeetle
  refuses rolls back the row: the action fails with one
  `AshTigerBeetle.Error.CreateTransfer` for each Transfer that was not created. On success
  the record's metadata `:tigerbeetle_transfers` holds an
  `AshTigerBeetle.CreateTransferResult` (`id`, `timestamp`, `status`) for each Transfer, in
  list order. With the `AshTigerBeetle.Resource` extension, the action declares that
  metadata, unless you declared it yourself. There is no timeout.

  The change must be the last change of the action, because a change after it runs after
  TigerBeetle stored the Transfers and, when it fails, rolls back the row while the
  Transfers stay: TigerBeetle has no rollback. A change after it does not compile; a
  validation after it is allowed. Ash turns a non-dynamic `emit` into a change in its place:
  after this change, an `emit` in phase `:after_action` (Ash's default) does not compile,
  and an `emit` in phase `:before_action` or `:after_transaction` compiles in any position.
  An `emit` with `dynamic?: true` is not in the list of changes, so the check does not see
  it. A resource-level change whose `on` covers the action runs after it too, and gives a
  compile warning, unless its `where` holds `negate(action_is(...))` that names the action.

  Documented gap: the database commit can fail after TigerBeetle stored the Transfer.
  The row is then gone, and the Transfer stays. This is rare.

  ## Policies

  The change adds a `before_transaction` hook that does nothing. With it, Ash
  refuses an action whose policy needs a filter check on the inserted row with
  `Ash.Error.Forbidden.CannotFilterCreates`, before any write. Without it, that check
  would run after the Transfer was written. Ash's opt-out,
  `allow_post_action_authorization? true`, does not compile on an action with this change:
  with it, the Transfer would stay while the row rolls back. Use a check
  on the changeset, or a simple check that looks up related data before the action.

  ## Bulk actions

  Ash bulk actions are not supported yet. In a bulk call the change adds
  `AshTigerBeetle.Error.BulkNotSupported` to every changeset, before any TigerBeetle
  request. This includes a bulk update, a code interface called with a list of inputs, and
  `manage_relationship` with its option `bulk?: true`. Use `Ash.create` for each record.

  Ash runs a create or update listener of a signal (`signals_in`) as a bulk action, so an
  action with this change cannot be the action of a listener: it does not compile. Listen
  with a generic action, which calls this action with `Ash.create` or `Ash.update`, or
  sends the events with a generic create action (the guide "Creating Accounts and
  Transfers", section "Ash signals").

  ## Update actions

  The change also works in update actions, which stay atomic (Ash's default
  `require_atomic? true`). It implements `atomic/3`, which adds the same `after_action`
  hook; a bulk update is refused (see above). An `atomic_update` expression in the same
  action runs in the database first, and an `{:attribute, name}` source reads the row
  after the write. Give each new event a new id, for example from an
  argument: the row's own id is usually taken by the event of its create action.

  A destroy action cannot hold the change, and does not compile with it: a stored event is
  immutable, and the delete would remove the row that holds the event ids. To close a
  row, use an update action that marks it closed.
  """

  use Ash.Resource.Change

  alias AshTigerBeetle.Changes.Run

  # Safe on a temporal resource for a write at now, the only write that it lets through:
  # it refuses a write with an `as_of` of its own (AshTigerBeetle.Error.DatedWrite), because
  # TigerBeetle stores an event at the time of its cluster (Changes.Run.check_write_time/3). Without this callback, Ash
  # refuses every action with the change on a temporal resource.
  @impl true
  def temporal_safe?(_opts), do: true

  @impl true
  def change(changeset, _opts, %{bulk?: true}), do: Run.refuse_bulk(changeset, __MODULE__)

  def change(changeset, opts, context) do
    plan = Run.plan!(opts, changeset, :transfer)
    span = {context.tracer, Run.change_key(changeset, __MODULE__, opts)}

    # No hidden partial state: several Transfers only as one linked chain, refused here
    # before the row is written when the flags are already known (AshTigerBeetle.Chain).
    with :ok <- Run.check_write_time(changeset, __MODULE__, :early),
         :ok <- Run.check_size_early(plan, changeset),
         :ok <- AshTigerBeetle.Chain.check_early(plan, changeset) do
      changeset
      |> deferred_filter_guard()
      |> Ash.Changeset.after_action(fn changeset, record ->
        Run.after_action(plan, changeset, record, span)
      end)
    else
      {:error, error} -> Ash.Changeset.add_error(changeset, error)
    end
  end

  @impl true
  def atomic(changeset, opts, context),
    do: Run.atomic(changeset, opts, :transfer, __MODULE__, context.tracer)

  # On a create action, the hook's presence makes Ash refuse a deferred filter check before
  # any write. Create only: on an update the hook would make the action non-atomic.
  defp deferred_filter_guard(%{action_type: :create} = changeset),
    do: Ash.Changeset.before_transaction(changeset, &no_op/1)

  defp deferred_filter_guard(changeset), do: changeset

  defp no_op(changeset), do: changeset
end
