defmodule AshTigerBeetle.Test.Ledger.Cached do
  @moduledoc false
  # A row on the ETS data layer, which has no transaction: it has no Transfer change and no
  # Account change, so the extension takes it. The Account calculation reads TigerBeetle,
  # and a row sums the credits of its children with `tigerbeetle_sum`.
  use Ash.Resource,
    domain: AshTigerBeetle.Test.Ledger,
    data_layer: Ash.DataLayer.Ets,
    extensions: [AshTigerBeetle.Resource]

  attributes do
    tigerbeetle_id :id, primary_key?: true
    attribute :account_id, AshTigerBeetle.Type.ID, allow_nil?: false, public?: true
    attribute :parent_id, :uuid_v7, public?: true
  end

  relationships do
    has_many :children, __MODULE__, destination_attribute: :parent_id, public?: true
  end

  calculations do
    calculate :account, AshTigerBeetle.Account, lookup_account(account_id: :account_id)

    calculate :credits_posted, AshTigerBeetle.Type.Amount, expr(account[:credits_posted]),
      filterable?: false,
      sortable?: false
  end

  aggregates do
    tigerbeetle_sum :children_credits, :children, :credits_posted,
      type: AshTigerBeetle.Type.Amount,
      public?: true
  end

  actions do
    defaults [:read, create: :*]
  end
end
