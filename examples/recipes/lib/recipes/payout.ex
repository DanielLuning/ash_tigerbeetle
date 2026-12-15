defmodule Recipes.Payout do
  @moduledoc """
  A payout that a background job sends: an AshOban trigger runs an update action that sends
  the Transfer and marks the row as sent.

  `:schedule` writes the row and sends nothing. The trigger `:send` finds each row that is
  not sent and runs `:send` on it in an Oban job. `:send` sends one Transfer and sets
  `sent`, in one database transaction: a refused Transfer rolls back the row, and the
  trigger tries again at its next run.

  Three rules make the changes of the extension work in a trigger:

    * **The action is not atomic** (`require_atomic? false`). AshOban runs a trigger on an
      atomic update action with `Ash.bulk_update`, and the changes refuse every bulk call
      with `AshTigerBeetle.Error.BulkNotSupported`. Ash makes an update action atomic by
      default. With `require_atomic? false`, AshOban runs one `Ash.update` for each row.
      The action `:send_atomic` and its trigger show the refusal.
    * **The trigger has no `chunks`.** A trigger with chunks sends many rows in one bulk
      call, which the changes refuse too.
    * **The Transfer id is stored in the row.** Oban runs a failed job again. When
      TigerBeetle stored the Transfer and the database commit failed, the next run sends
      the same id: TigerBeetle answers `exists`, the extension counts it as stored, and
      the row is marked sent. An id that is new for each run, such as the default of an
      argument, would send a second Transfer. Here the id of the Transfer is the id of the
      row.

  A trigger on a generic action, and a scheduled action, call `Ash.run_action` once for
  each job, not a bulk call, so the refusal does not apply to them.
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
        where expr(sent == false)
        worker_module_name(Recipes.Payout.AshOban.Worker.Send)
        scheduler_module_name(Recipes.Payout.AshOban.Scheduler.Send)
      end

      # The refusal: the same Transfer from an atomic action. One attempt, so that the
      # test sees the failure at once.
      trigger :send_atomic do
        action :send_atomic
        where expr(sent == false)
        max_attempts(1)
        worker_module_name(Recipes.Payout.AshOban.Worker.SendAtomic)
        scheduler_module_name(Recipes.Payout.AshOban.Scheduler.SendAtomic)
      end
    end
  end

  attributes do
    # The id of the payout's Transfer.
    tigerbeetle_id :id, primary_key?: true

    attribute :ledger, :integer, allow_nil?: false, public?: true
    attribute :amount, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
    attribute :sent, :boolean, allow_nil?: false, default: false, public?: true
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
    id: {:attribute, :id},
    debit_account_id: {:attribute, :payer_account_id},
    credit_account_id: {:attribute, :payee_account_id},
    amount: {:attribute, :amount},
    ledger: {:attribute, :ledger},
    code: 1
  ]

  actions do
    defaults [:read]

    create :schedule do
      accept [:id, :payer_account_id, :payee_account_id, :ledger, :amount]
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
  end
end
