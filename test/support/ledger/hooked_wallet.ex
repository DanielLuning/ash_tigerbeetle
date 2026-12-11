defmodule AshTigerBeetle.Test.Ledger.HookedWallet do
  @moduledoc false
  # The wallets table with a tenant check, under a holder with no check (PlainHolder): the
  # aggregate of the holder reads the Accounts through the Account calculation of this
  # resource, so it follows the check of this resource.
  use Ash.Resource,
    domain: AshTigerBeetle.Test.Ledger,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource]

  postgres do
    table "wallets"
    repo AshTigerBeetle.Test.Repo
    migrate? false
  end

  tigerbeetle do
    tenant_check AshTigerBeetle.Test.Ledger.TenantLedgers
  end

  attributes do
    tigerbeetle_id :id, primary_key?: true
    tigerbeetle_id :account_id
    attribute :ledger, :integer, allow_nil?: false, public?: true
    attribute :deposit, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
    attribute :closed, :boolean, allow_nil?: false, default: false, public?: true
  end

  relationships do
    belongs_to :holder, AshTigerBeetle.Test.Ledger.PlainHolder,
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
  end

  actions do
    defaults [:read]
  end
end
