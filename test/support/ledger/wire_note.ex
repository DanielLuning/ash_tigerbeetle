defmodule AshTigerBeetle.Test.Ledger.WireNote do
  @moduledoc false
  # A second resource with the Account calculation in the same GraphQL schema as WireWallet:
  # both use the one GraphQL type of the Account struct.
  use Ash.Resource,
    domain: AshTigerBeetle.Test.Ledger,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource, AshJsonApi.Resource, AshGraphql.Resource]

  postgres do
    table "wallets"
    repo AshTigerBeetle.Test.Repo
    migrate? false
  end

  json_api do
    type "wire_note"

    routes do
      base("/wire_notes")
      index :read
    end
  end

  graphql do
    type :wire_note

    queries do
      list(:list_wire_notes, :read)
    end
  end

  attributes do
    tigerbeetle_id :id, primary_key?: true, public?: true
    tigerbeetle_id :account_id, public?: true
    attribute :ledger, :integer, allow_nil?: false, public?: true
    attribute :deposit, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
  end

  calculations do
    calculate :account, AshTigerBeetle.Account, lookup_account(account_id: :account_id),
      public?: true
  end

  actions do
    defaults [:read]
  end
end
