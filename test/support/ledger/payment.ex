defmodule AshTigerBeetle.Test.Ledger.Payment do
  @moduledoc false
  # A policy that needs the inserted row (a filter through a relationship): Ash defers it
  # to after the insert, so the Transfer change's before_transaction hook makes Ash refuse
  # it (design.md section 4.8, ADR 0005).
  use Ash.Resource,
    domain: AshTigerBeetle.Test.Ledger,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [AshTigerBeetle.Resource]

  postgres do
    table "payments"
    repo AshTigerBeetle.Test.Repo
  end

  attributes do
    attribute :id, AshTigerBeetle.Type.ID,
      primary_key?: true,
      allow_nil?: false,
      default: &AshTigerBeetle.ID.generate/0,
      public?: true

    attribute :amount, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
    attribute :ledger, :integer, allow_nil?: false, public?: true
  end

  relationships do
    belongs_to :organization, AshTigerBeetle.Test.Ledger.Organization,
      allow_nil?: false,
      attribute_writable?: true,
      public?: true
  end

  @transfer [
    [
      id: {:attribute, :id},
      debit_account_id: {:argument, :debit_account_id},
      credit_account_id: {:argument, :credit_account_id},
      amount: {:attribute, :amount},
      ledger: {:attribute, :ledger},
      code: 1
    ]
  ]

  actions do
    defaults [:read]

    create :pay do
      accept [:amount, :ledger, :organization_id]
      argument :debit_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :credit_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      change {AshTigerBeetle.Changes.CreateTransfers, transfers: @transfer}
    end

    update :adjust do
      accept [:amount]
      argument :transfer_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :debit_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :credit_account_id, AshTigerBeetle.Type.ID, allow_nil?: false

      change {AshTigerBeetle.Changes.CreateTransfers,
              transfers: [
                [
                  id: {:argument, :transfer_id},
                  debit_account_id: {:argument, :debit_account_id},
                  credit_account_id: {:argument, :credit_account_id},
                  amount: {:attribute, :amount},
                  ledger: {:attribute, :ledger},
                  code: 1
                ]
              ]}
    end

    create :pay_after_write do
      accept [:amount, :ledger, :organization_id]
      argument :debit_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :credit_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      allow_post_action_authorization? true
      change {AshTigerBeetle.Changes.CreateTransfers, transfers: @transfer}
    end
  end

  policies do
    policy action_type(:read) do
      authorize_if always()
    end

    policy action_type(:create) do
      authorize_if expr(organization.owner_id == ^actor(:id))
    end

    policy action_type(:update) do
      authorize_if expr(organization.owner_id == ^actor(:id))
    end
  end
end
