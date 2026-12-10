defmodule AshTigerBeetle.Test.Ledger.AuditedWallet do
  @moduledoc false
  # The wallets table with field policies: only an auditor sees the Account and the credits.
  # A `:partial` actor sees the Account and the credits of the Wallets that are not closed.
  # Read policies let every actor read every row. Every field of a field policy is public:
  # Ash refuses a field policy that names a private field.
  #
  #   * `account` and `credits_posted` have a field policy;
  #   * `spendable` is a formula over the Account with no field policy of its own: Ash does
  #     not apply the policy of a dependency to a calculation, so it shows its value;
  #   * `lookup_accounts` is a read action with a simple check on the actor.
  use Ash.Resource,
    domain: AshTigerBeetle.Test.Ledger,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [AshTigerBeetle.Resource]

  postgres do
    table "wallets"
    repo AshTigerBeetle.Test.Repo
    migrate? false
  end

  attributes do
    tigerbeetle_id :id, primary_key?: true
    tigerbeetle_id :account_id
    attribute :ledger, :integer, allow_nil?: false, public?: true
    attribute :deposit, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
    attribute :closed, :boolean, allow_nil?: false, default: false, public?: true
  end

  relationships do
    belongs_to :holder, AshTigerBeetle.Test.Ledger.AuditedHolder,
      attribute_writable?: true,
      public?: true
  end

  calculations do
    calculate :account, AshTigerBeetle.Account, lookup_account(account_id: :account_id),
      public?: true

    calculate :credits_posted, AshTigerBeetle.Type.Amount, expr(account[:credits_posted]),
      public?: true,
      filterable?: false,
      sortable?: false

    calculate :spendable,
              :integer,
              expr(account[:credits_posted] - account[:debits_posted] - account[:debits_pending]),
              public?: true,
              filterable?: false,
              sortable?: false
  end

  actions do
    defaults [:read]

    tigerbeetle_lookup_accounts :lookup_accounts
  end

  policies do
    policy action_type(:read) do
      authorize_if always()
    end

    # A simple check on the actor: Ash decides it before the action runs, so a refused actor
    # sends no request.
    policy action(:lookup_accounts) do
      authorize_if actor_attribute_equals(:role, :auditor)
    end
  end

  field_policies do
    field_policy [:account, :credits_posted] do
      authorize_if actor_attribute_equals(:role, :auditor)
      authorize_if expr(closed == false and ^actor(:role) == :partial)
    end

    field_policy :* do
      authorize_if always()
    end
  end
end
