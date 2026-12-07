defmodule AshTigerBeetle.Test.Ledger.GuardedWallet do
  @moduledoc false
  # The wallets table with a read policy: an actor sees only the Wallets that are not closed.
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
    attribute :deposit, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
    attribute :closed, :boolean, allow_nil?: false, default: false, public?: true
    attribute :holder_id, :uuid, public?: true
  end

  calculations do
    calculate :account, AshTigerBeetle.Account, lookup_account(account_id: :account_id),
      public?: true

    calculate :credits_posted, AshTigerBeetle.Type.Amount, expr(account[:credits_posted]),
      public?: true,
      filterable?: false,
      sortable?: false
  end

  actions do
    defaults [:read]
  end

  policies do
    policy action_type(:read) do
      authorize_if expr(closed == false)
    end
  end
end
