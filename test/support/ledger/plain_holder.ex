defmodule AshTigerBeetle.Test.Ledger.PlainHolder do
  @moduledoc false
  # The holders table with no tenant check, and an aggregate over wallets that have one
  # (HookedWallet).
  use Ash.Resource,
    domain: AshTigerBeetle.Test.Ledger,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource]

  postgres do
    table "holders"
    repo AshTigerBeetle.Test.Repo
    migrate? false
  end

  attributes do
    uuid_primary_key :id
    attribute :name, :string, public?: true
  end

  relationships do
    has_many :hooked_wallets, AshTigerBeetle.Test.Ledger.HookedWallet,
      destination_attribute: :holder_id,
      public?: true
  end

  aggregates do
    tigerbeetle_sum :hooked_total, :hooked_wallets, :credits_posted,
      type: AshTigerBeetle.Type.Amount,
      public?: true
  end

  actions do
    defaults [:read]
  end
end
