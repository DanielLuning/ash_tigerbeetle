defmodule AshTigerBeetle.Test.Ledger.HookedHolder do
  @moduledoc false
  # The holders table with a tenant check, and an aggregate over wallets that have none
  # (Wallet): the check of the holder does not reach the Account calculation of the wallets.
  use Ash.Resource,
    domain: AshTigerBeetle.Test.Ledger,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource]

  postgres do
    table "holders"
    repo AshTigerBeetle.Test.Repo
    migrate? false
  end

  tigerbeetle do
    tenant_check AshTigerBeetle.Test.Ledger.TenantLedgers
  end

  attributes do
    uuid_primary_key :id
    attribute :name, :string, public?: true
  end

  relationships do
    has_many :wallets, AshTigerBeetle.Test.Ledger.Wallet,
      destination_attribute: :holder_id,
      public?: true
  end

  aggregates do
    tigerbeetle_sum :wallet_total, :wallets, :credits_posted,
      type: AshTigerBeetle.Type.Amount,
      public?: true
  end

  actions do
    defaults [:read]
  end
end
