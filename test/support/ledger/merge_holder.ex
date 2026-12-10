defmodule AshTigerBeetle.Test.Ledger.MergeHolder do
  @moduledoc false
  # The holders table, with an authorizer and an aggregate over its wallets. MergeGroup reads
  # this aggregate, and the wallets are also the second step of its other aggregate.
  use Ash.Resource,
    domain: AshTigerBeetle.Test.Ledger,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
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
    belongs_to :merge_group, AshTigerBeetle.Test.Ledger.MergeGroup,
      source_attribute: :group_id,
      attribute_writable?: true,
      public?: true

    has_many :merge_wallets, AshTigerBeetle.Test.Ledger.MergeWallet,
      destination_attribute: :holder_id,
      public?: true
  end

  aggregates do
    tigerbeetle_sum :merge_holder_total, :merge_wallets, :merge_credits,
      type: AshTigerBeetle.Type.Amount,
      public?: true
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
