defmodule AshTigerBeetle.Test.Ledger do
  @moduledoc false
  use Ash.Domain,
    validate_config_inclusion?: false,
    extensions: [AshJsonApi.Domain, AshGraphql.Domain]

  # The routes and the queries of NamedRow, for the wire tests of the name types. The wire
  # tests of the TigerBeetle types use the routes and queries of WireWallet and WireNote.
  json_api do
    routes do
      base_route "/named_rows", AshTigerBeetle.Test.Ledger.NamedRow do
        index :read
        get(:read)
        post(:create)
        patch(:update)
      end
    end
  end

  graphql do
    queries do
      list AshTigerBeetle.Test.Ledger.NamedRow, :list_named_rows, :read
    end

    mutations do
      create AshTigerBeetle.Test.Ledger.NamedRow, :create_named_row, :create
    end
  end

  resources do
    resource AshTigerBeetle.Test.Ledger.Wallet do
      define :open_wallet, action: :open
    end

    resource AshTigerBeetle.Test.Ledger.TemporalWallet
    resource AshTigerBeetle.Test.Ledger.ReactorPayment
    resource AshTigerBeetle.Test.Ledger.AuditedGroup
    resource AshTigerBeetle.Test.Ledger.AuditedHolder
    resource AshTigerBeetle.Test.Ledger.AuditedWallet
    resource AshTigerBeetle.Test.Ledger.Bare
    resource AshTigerBeetle.Test.Ledger.Cached
    resource AshTigerBeetle.Test.Ledger.Generated
    resource AshTigerBeetle.Test.Ledger.Group
    resource AshTigerBeetle.Test.Ledger.GuardedWallet
    resource AshTigerBeetle.Test.Ledger.HookedHolder
    resource AshTigerBeetle.Test.Ledger.HookedWallet
    resource AshTigerBeetle.Test.Ledger.Holder
    resource AshTigerBeetle.Test.Ledger.MergeGroup
    resource AshTigerBeetle.Test.Ledger.MergeHolder
    resource AshTigerBeetle.Test.Ledger.MergeWallet
    resource AshTigerBeetle.Test.Ledger.NamedRow
    resource AshTigerBeetle.Test.Ledger.NamedWallet
    resource AshTigerBeetle.Test.Ledger.Organization
    resource AshTigerBeetle.Test.Ledger.Payment
    resource AshTigerBeetle.Test.Ledger.PlainHolder
    resource AshTigerBeetle.Test.Ledger.RetryRow
    resource AshTigerBeetle.Test.Ledger.TenantWallet
    resource AshTigerBeetle.Test.Ledger.WireNote
    resource AshTigerBeetle.Test.Ledger.WirePayment
    resource AshTigerBeetle.Test.Ledger.WireWallet
  end
end
