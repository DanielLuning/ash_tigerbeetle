defmodule AshTigerBeetle.Test.Ledger.Payment do
  @moduledoc false
  # A policy that needs the inserted row (a filter through a relationship): Ash defers it
  # to after the insert, so the Transfer change's before_transaction hook makes Ash refuse
  # it before any write, so no Transfer stays when the row rolls back.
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
    tigerbeetle_id :id, primary_key?: true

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
      change create_transfers(transfers: @transfer)
    end

    update :adjust do
      accept [:amount]
      argument :transfer_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :debit_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :credit_account_id, AshTigerBeetle.Type.ID, allow_nil?: false

      change create_transfers(
               transfers: [
                 [
                   id: {:argument, :transfer_id},
                   debit_account_id: {:argument, :debit_account_id},
                   credit_account_id: {:argument, :credit_account_id},
                   amount: {:attribute, :amount},
                   ledger: {:attribute, :ledger},
                   code: 1
                 ]
               ]
             )
    end

    # The same create, with a policy Ash decides before the write: a simple check that
    # looks up the Organization.
    create :pay_checked do
      accept [:amount, :ledger, :organization_id]
      argument :debit_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :credit_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      change create_transfers(transfers: @transfer)
    end

    # A policy on the record's own attribute (`amount <= 1000`) as a filter: Ash defers it to
    # after the insert, so it refuses for every actor. The same rule as a check on the
    # changeset (:pay_capped_checked) works.
    create :pay_capped do
      accept [:amount, :ledger, :organization_id]
      argument :debit_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :credit_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      change create_transfers(transfers: @transfer)
    end

    create :pay_capped_checked do
      accept [:amount, :ledger, :organization_id]
      argument :debit_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :credit_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      change create_transfers(transfers: @transfer)
    end

    # A generic action with a check on which Accounts the actor may debit.
    action :pay_from_own_accounts, {:array, AshTigerBeetle.CreateTransferResult} do
      argument :transfers, {:array, AshTigerBeetle.Transfer}, allow_nil?: false
      run AshTigerBeetle.Actions.CreateTransfers
    end

    # A generic action: Ash runs one strict check for each call.
    action :pay_many, {:array, AshTigerBeetle.CreateTransferResult} do
      argument :organization_id, :uuid, allow_nil?: false
      argument :transfers, {:array, AshTigerBeetle.Transfer}, allow_nil?: false
      run AshTigerBeetle.Actions.CreateTransfers
    end
  end

  policies do
    policy action_type(:read) do
      authorize_if always()
    end

    policy action(:pay) do
      authorize_if expr(organization.owner_id == ^actor(:id))
    end

    policy action([:pay_checked, :pay_many]) do
      authorize_if AshTigerBeetle.Test.Ledger.OwnsOrganization
    end

    policy action(:pay_capped) do
      authorize_if expr(amount <= 1000)
    end

    policy action(:pay_capped_checked) do
      authorize_if {AshTigerBeetle.Test.Ledger.AmountAtMost, max: 1000}
    end

    policy action(:pay_from_own_accounts) do
      authorize_if AshTigerBeetle.Test.Ledger.DebitsOwnAccounts
    end

    policy action_type(:update) do
      authorize_if expr(organization.owner_id == ^actor(:id))
    end
  end
end
