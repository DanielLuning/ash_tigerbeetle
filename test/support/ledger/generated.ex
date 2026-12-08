defmodule AshTigerBeetle.Test.Ledger.Generated do
  @moduledoc false
  # The generic actions of the eight TigerBeetle operations in their short form: one line
  # each. It writes no row; the table is never created.
  use Ash.Resource,
    domain: AshTigerBeetle.Test.Ledger,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource]

  postgres do
    table "never_created"
    repo AshTigerBeetle.Test.Repo
    migrate? false
  end

  attributes do
    tigerbeetle_id :id, primary_key?: true
  end

  actions do
    tigerbeetle_create_accounts :create_accounts
    tigerbeetle_create_transfers :create_transfers
    tigerbeetle_lookup_accounts :lookup_accounts
    tigerbeetle_lookup_transfers :lookup_transfers
    tigerbeetle_get_account_transfers :account_transfers
    tigerbeetle_get_account_balances :account_balances
    tigerbeetle_query_accounts :query_accounts
    tigerbeetle_query_transfers :query_transfers
    tigerbeetle_get_account_balances :balance_poll, check_empty: false

    # The do block: an app default for a required argument, and an argument of the app.
    tigerbeetle_get_account_transfers :recent_transfers do
      description "The last transfers of an account."
      argument :limit, :integer, allow_nil?: false, default: 10
      argument :flags, {:array, :atom}, allow_nil?: false, default: [:debits, :credits, :reversed]
    end
  end
end
