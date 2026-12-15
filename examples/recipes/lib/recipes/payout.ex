defmodule Recipes.Payout do
  @moduledoc """
  A payout that a background job sends: an AshOban trigger runs an update action that sends
  the Transfer and marks the row as sent.

  `:schedule` writes the row and sends nothing. The trigger `:send` finds each row that is
  not sent and not failed, and runs `:send` on it in an Oban job. `:send` sends one
  Transfer and sets `sent`, in one database transaction: a refused Transfer rolls back the
  row.

  Three rules make the changes of the extension work in a trigger:

    * **The action is not atomic** (`require_atomic? false`). AshOban runs a trigger on an
      atomic update action with `Ash.bulk_update`, and the changes refuse every bulk call
      with `AshTigerBeetle.Error.BulkNotSupported`. Ash makes an update action atomic by
      default. With `require_atomic? false`, AshOban runs one `Ash.update` for each row.
      The action `:send_atomic` and its trigger show the refusal.
    * **The trigger has no `chunks`.** A trigger with chunks sends many rows in one bulk
      call, which the changes refuse too.
    * **The Transfer id is stored in the row** (`transfer_id`). When TigerBeetle stored the
      Transfer and the database commit failed, the next run sends the same id:
      TigerBeetle answers `exists`, the extension counts it as stored, and the row is
      marked sent. An id that is new for each run, such as the default of an argument,
      would send a second Transfer.

  ## A failed payout

  A refusal that depends on the state of TigerBeetle (a transient status, such as
  `exceeds_credits` when the payer has too little money) burns the Transfer id: the same id
  can never succeed, and TigerBeetle answers each later send with `id_already_failed`. So a
  failed job must not simply run again with the same id.

  The trigger tries a job three times, with the same Transfer id. After the last attempt,
  AshOban runs the trigger's `on_error` action, `:mark_failed`. It stores the status of the
  refusal in `failed_status` (or `"not_refused"` for any other error, such as a network
  problem), and the trigger skips the row from then on. A transient refusal on the first
  attempt gives `id_already_failed` on the next ones, so that is the status that the row
  usually stores.

  `:retry` clears `failed_status`, and the trigger sends the payout at its next run:

    * after a burned id (a transient status, or `id_already_failed`), with a new Transfer
      id. TigerBeetle stored nothing for the old id, so the new id cannot pay twice;
    * after any other error, with the same Transfer id. The Transfer may be stored (a lost
      reply): TigerBeetle then answers `exists`, and the payout is not paid twice.

  Nothing calls `:retry` by itself: a person or the application decides, for example after
  the payer got the money.

  A trigger on a generic action, and a scheduled action, call `Ash.run_action` once for
  each job, not a bulk call, so the refusal of bulk calls does not apply to them.
  """
  use Ash.Resource,
    domain: Recipes,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource, AshOban]

  postgres do
    table "payouts"
    repo Recipes.Repo
  end

  oban do
    triggers do
      trigger :send do
        action :send
        where expr(sent == false and is_nil(failed_status))
        on_error :mark_failed
        # A short network problem should not fail the payout: Oban runs the job again,
        # with the same Transfer id. AshOban's default is one attempt.
        max_attempts 3
        worker_module_name Recipes.Payout.AshOban.Worker.Send
        scheduler_module_name Recipes.Payout.AshOban.Scheduler.Send
      end

      # The refusal: the same Transfer from an atomic action.
      trigger :send_atomic do
        action :send_atomic
        where expr(sent == false and is_nil(failed_status))
        worker_module_name Recipes.Payout.AshOban.Worker.SendAtomic
        scheduler_module_name Recipes.Payout.AshOban.Scheduler.SendAtomic
      end
    end
  end

  attributes do
    tigerbeetle_id :id, primary_key?: true

    # The id of the payout's Transfer. `:retry` replaces it after a transient refusal.
    tigerbeetle_id :transfer_id

    attribute :ledger, :integer, allow_nil?: false, public?: true
    attribute :amount, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
    attribute :sent, :boolean, allow_nil?: false, default: false, public?: true

    # The status of the refusal after the last attempt of a job, else nil.
    attribute :failed_status, :string, public?: true
  end

  relationships do
    belongs_to :payer_account, Recipes.Account,
      attribute_type: AshTigerBeetle.Type.ID,
      attribute_public?: true,
      allow_nil?: false

    belongs_to :payee_account, Recipes.Account,
      attribute_type: AshTigerBeetle.Type.ID,
      attribute_public?: true,
      allow_nil?: false
  end

  @transfer [
    id: {:attribute, :transfer_id},
    debit_account_id: {:attribute, :payer_account_id},
    credit_account_id: {:attribute, :payee_account_id},
    amount: {:attribute, :amount},
    ledger: {:attribute, :ledger},
    code: 1
  ]

  actions do
    defaults [:read]

    create :schedule do
      accept [:id, :transfer_id, :payer_account_id, :payee_account_id, :ledger, :amount]
    end

    update :send do
      require_atomic? false
      change set_attribute(:sent, true)
      change create_transfers(transfers: [@transfer])
    end

    update :send_atomic do
      change set_attribute(:sent, true)
      change create_transfers(transfers: [@transfer])
    end

    # AshOban passes the error of the last attempt.
    update :mark_failed do
      require_atomic? false
      argument :error, :term
      change Recipes.Payout.MarkFailed
    end

    update :retry do
      require_atomic? false
      validate present(:failed_status), message: "the payout has not failed"
      change Recipes.Payout.Retry
    end
  end
end

defmodule Recipes.Payout.MarkFailed do
  @moduledoc """
  Stores the status of the refusal that failed the last attempt, or `"not_refused"`.
  """
  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    error = Ash.Changeset.get_argument(changeset, :error)
    Ash.Changeset.force_change_attribute(changeset, :failed_status, status(error))
  end

  defp status(%AshTigerBeetle.Error.CreateTransfer{status: status}), do: Atom.to_string(status)
  defp status(%{errors: errors}) when is_list(errors), do: errors |> Enum.map(&status/1) |> pick()
  defp status(_error), do: "not_refused"

  # One Transfer, so one refusal; any other error wins.
  defp pick([status]), do: status
  defp pick(_statuses), do: "not_refused"
end

defmodule Recipes.Payout.Retry do
  @moduledoc """
  Clears `failed_status`. Gives a new Transfer id only when the old one is burned.
  """
  use Ash.Resource.Change

  # A refusal that depends on the state of TigerBeetle at that moment (a transient status),
  # and the answer to each later send of that id. TigerBeetle stored nothing for the id,
  # and the id can never succeed.
  @burned ~w(debit_account_not_found credit_account_not_found pending_transfer_not_found
             exceeds_credits exceeds_debits debit_account_already_closed
             credit_account_already_closed id_already_failed)

  @impl true
  def change(changeset, _opts, _context) do
    changeset = Ash.Changeset.force_change_attribute(changeset, :failed_status, nil)

    if changeset.data.failed_status in @burned do
      Ash.Changeset.force_change_attribute(changeset, :transfer_id, AshTigerBeetle.ID.generate())
    else
      changeset
    end
  end
end
