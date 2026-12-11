defmodule AshTigerBeetle.Test.Ledger.MergeWallet do
  @moduledoc false
  # The wallets table, with an authorizer. With MergeHolder and MergeGroup it makes two
  # aggregates of one record that go through the same first step (see MergeGroup).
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

  # A check that allows everything and reports the tenant it got: a test sees the tenant of
  # the load that repairs missing rows.
  tigerbeetle do
    tenant_check AshTigerBeetle.Test.Ledger.RecordingCheck
  end

  attributes do
    tigerbeetle_id :id, primary_key?: true
    tigerbeetle_id :account_id
    attribute :ledger, :integer, allow_nil?: false, public?: true
    attribute :deposit, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
  end

  relationships do
    belongs_to :merge_holder, AshTigerBeetle.Test.Ledger.MergeHolder,
      source_attribute: :holder_id,
      attribute_writable?: true,
      public?: true
  end

  calculations do
    calculate :account, AshTigerBeetle.Account, lookup_account(account_id: :account_id),
      public?: true

    calculate :merge_credits, AshTigerBeetle.Type.Amount, expr(account[:credits_posted]),
      public?: true,
      filterable?: false,
      sortable?: false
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
