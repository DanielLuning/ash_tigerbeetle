defmodule Bench.Ledger.Payment do
  @moduledoc false
  # The bench resource: each action that writes TigerBeetle events has a twin without the
  # change, so a case can time the same action with and without TigerBeetle
  # (design.md section 8, item 1).
  use Ash.Resource,
    domain: Bench.Ledger,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource]

  postgres do
    table "payments"
    repo Bench.Repo
  end

  attributes do
    attribute :id, AshTigerBeetle.Type.ID,
      primary_key?: true,
      allow_nil?: false,
      default: &AshTigerBeetle.ID.generate/0,
      public?: true

    attribute :amount, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
    attribute :ledger, :integer, allow_nil?: false, public?: true
    attribute :debit_account_id, AshTigerBeetle.Type.ID, allow_nil?: false, public?: true
    attribute :credit_account_id, AshTigerBeetle.Type.ID, allow_nil?: false, public?: true
  end

  actions do
    defaults [:read]

    # Single create, one Transfer (N = 1).
    create :pay do
      accept [:amount, :ledger, :debit_account_id, :credit_account_id]

      change {AshTigerBeetle.Changes.CreateTransfers,
              transfers: [
                [
                  id: {:attribute, :id},
                  debit_account_id: {:attribute, :debit_account_id},
                  credit_account_id: {:attribute, :credit_account_id},
                  amount: {:attribute, :amount},
                  ledger: {:attribute, :ledger},
                  code: 1
                ]
              ]}
    end

    create :pay_without do
      accept [:amount, :ledger, :debit_account_id, :credit_account_id]
    end

    # S4: single update, one Transfer with a new id from an argument (no target).
    update :repay do
      argument :transfer_id, AshTigerBeetle.Type.ID, allow_nil?: false
      change atomic_update(:amount, expr(amount + 1))

      change {AshTigerBeetle.Changes.CreateTransfers,
              transfers: [
                [
                  id: {:argument, :transfer_id},
                  debit_account_id: {:attribute, :credit_account_id},
                  credit_account_id: {:attribute, :debit_account_id},
                  amount: 1,
                  ledger: {:attribute, :ledger},
                  code: 2
                ]
              ]}
    end

    update :repay_without do
      argument :transfer_id, AshTigerBeetle.Type.ID, allow_nil?: false
      change atomic_update(:amount, expr(amount + 1))
    end

    # One record with a list argument of N Transfers.
    create :pay_list do
      accept [:amount, :ledger, :debit_account_id, :credit_account_id]
      argument :transfers, {:array, AshTigerBeetle.Transfer}, allow_nil?: false
      change {AshTigerBeetle.Changes.CreateTransfers, transfers: {:argument, :transfers}}
    end

    create :pay_list_without do
      accept [:amount, :ledger, :debit_account_id, :credit_account_id]
      argument :transfers, {:array, AshTigerBeetle.Transfer}, allow_nil?: false
    end

    # The generic action, and a twin that casts the same argument and does nothing.
    action :create_transfers, {:array, :map} do
      argument :transfers, {:array, AshTigerBeetle.Transfer}, allow_nil?: false
      run AshTigerBeetle.Actions.CreateTransfers
    end

    action :create_transfers_without, {:array, :map} do
      argument :transfers, {:array, AshTigerBeetle.Transfer}, allow_nil?: false
      run fn _input, _context -> {:ok, []} end
    end
  end
end
