defmodule AshTigerBeetle.Test.Ledger.AuditedGroup do
  @moduledoc false
  # The groups table: an aggregate over an aggregate of the holders, and an aggregate over a
  # path of two relationships. The credits are hidden from some actors (see AuditedWallet), so
  # both aggregates are hidden for them. Each is loaded alone in the tests.
  use Ash.Resource,
    domain: AshTigerBeetle.Test.Ledger,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [AshTigerBeetle.Resource]

  postgres do
    table "groups"
    repo AshTigerBeetle.Test.Repo
    migrate? false
  end

  attributes do
    uuid_primary_key :id
  end

  relationships do
    has_many :audited_holders, AshTigerBeetle.Test.Ledger.AuditedHolder,
      destination_attribute: :group_id,
      public?: true
  end

  aggregates do
    tigerbeetle_sum :tb_sum_of_sums, :audited_holders, :tb_sum,
      type: AshTigerBeetle.Type.Amount,
      public?: true

    tigerbeetle_sum :tb_sum_two_steps, [:audited_holders, :audited_wallets], :credits_posted,
      type: AshTigerBeetle.Type.Amount,
      public?: true

    # A join filter on the first step of a path of two steps, on a field of the holder that the
    # actor cannot see (`name`), over a value that the actor can see (`spendable`).
    tigerbeetle_sum :tb_spendable_of_named_holders,
                    [:audited_holders, :audited_wallets],
                    :spendable do
      join_filter [:audited_holders], expr(name == "holder")
      type :integer
      public? true
    end
  end

  actions do
    defaults [:read]
  end

  policies do
    policy action_type(:read) do
      authorize_if always()
    end
  end
end
