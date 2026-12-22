defmodule AshTigerBeetle.Changes.CreateAccounts do
  @moduledoc """
  Creates TigerBeetle Accounts in the same action that writes the row.

      create :open do
        accept [:wallet_account_id]

        change create_accounts(
                 accounts: [
                   [id: {:attribute, :wallet_account_id}, ledger: 1, code: 10]
                 ]
               )
      end

  The resource must use AshPostgres and list the `AshTigerBeetle.Resource` extension. The
  extension imports `AshTigerBeetle.Resource.Builtins.create_accounts/1`, which returns
  `{AshTigerBeetle.Changes.CreateAccounts, opts}`. The tuple form also works.

  ## Options

    * `:accounts` - the Accounts to create, in send order: a list of keyword lists with
      TigerBeetle's Account fields (`id`, `debits_pending`, `debits_posted`,
      `credits_pending`, `credits_posted`, `user_data_128`, `user_data_64`, `user_data_32`,
      `ledger`, `code`, `flags`, `timestamp`). TigerBeetle refuses a non-zero balance.
      Each field takes a source:
      * `{:attribute, name}` - read from the written record. A nil value is an error.
      * `{:argument, name}` - an action argument. nil is 0.
      * a constant, for example `1` or `[:history]` for `flags`.
      * a function of two arguments, the changeset and the record (escape hatch).
      * one of the Ash templates `actor/1` and `context/1`, for a value that is not an
        argument or an attribute, for example `user_data_128: actor(:id)`. Ash fills the
        template before the change runs. A template that gives `nil` is 0, as for an
        argument: with no actor, `actor(:id)` stores 0 and the action does not fail.
        Two templates do not compile. For `arg/1`, write `{:argument, name}`. For
        `tenant/0`, write a function that returns `changeset.tenant`.

      `id` needs a source: the extension never generates an id. An attribute that supplies
      an id field must have the type `AshTigerBeetle.Type.ID`. `flags` is a list of flag
      atoms.

      Or `{:argument, name}`, for an argument of type `{:array, AshTigerBeetle.Account}`:
      each element is one Account, in list order. This form is the whole option; it does
      not mix with static specs. A `nil` or empty list sends no request. An error on an
      element has the path `[name, index]` and the struct field in `fields`.

    * `:defaults` - fields that every static spec takes when it does not set them itself,
      with the same sources: `ledger`, `code`, `user_data_128`, `user_data_64` and
      `user_data_32`. A field a spec sets wins. Any other field cannot have a default (a
      compile error). A list argument takes no defaults (a compile error);
      `defaults: []` is no defaults.

          change create_accounts(
                   accounts: [[id: {:attribute, :cash_id}], [id: {:attribute, :bonus_id}, code: 11]],
                   defaults: [ledger: {:attribute, :ledger}, code: 10]
                 )

  ## Behaviour

  The change sends one `create_accounts` request in an `after_action` hook, inside the
  database transaction, with the values of the written record. When every Account answers
  `created` or `exists`, the record's metadata `:tigerbeetle_accounts` holds an
  `AshTigerBeetle.CreateAccountResult` (`id`, `timestamp`, `status`) for each Account, in
  list order. With the `AshTigerBeetle.Resource` extension, the action declares that
  metadata, unless you declared it yourself.
  Otherwise the action fails with one `AshTigerBeetle.Error.CreateAccount` for each Account
  that was not created, and the row rolls back. An Account created before a later rollback
  stays in TigerBeetle as an unreferenced Account, which is normal.

  An action takes one Account change (a compile error otherwise): put all
  Accounts in one change.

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
    plan = Run.plan!(opts, changeset, :account)
    span = {context.tracer, Run.change_key(changeset, __MODULE__, opts)}

    with :ok <- Run.check_write_time(changeset, __MODULE__, :early),
         :ok <- Run.check_size_early(plan, changeset) do
      Ash.Changeset.after_action(changeset, fn changeset, record ->
        Run.after_action(plan, changeset, record, span)
      end)
    else
      {:error, error} -> Ash.Changeset.add_error(changeset, error)
    end
  end

  @impl true
  def atomic(changeset, opts, context),
    do: Run.atomic(changeset, opts, :account, __MODULE__, context.tracer)
end
