defmodule AshTigerBeetle.Test.Ledger.WireWallet do
  @moduledoc false
  # A row on the wallets table that shows each TigerBeetle type in AshJsonApi and AshGraphql:
  # an id, an Amount, the Account calculation, and the generic actions that take and return
  # the typed structs. The wire tests send each request through the real router and schema.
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
    type "wire_wallet"

    routes do
      base("/wire_wallets")

      index :read
      get(:read)
      post(:create)
      route(:post, "/create_accounts", :create_accounts)
      route(:post, "/create_transfers", :create_transfers)
      route(:post, "/get_account_balances", :get_account_balances)
      route(:post, "/lookup_transfers", :lookup_transfers)
      route(:post, "/query_transfers", :query_transfers)
    end
  end

  graphql do
    type :wire_wallet

    # Absinthe cannot map a name with an underscore before a digit to a GraphQL name and back
    # (absinthe issue 601), so AshGraphql wants another name for these arguments.
    argument_names(
      query_transfers: [
        user_data_128: :user_data128,
        user_data_64: :user_data64,
        user_data_32: :user_data32
      ],
      get_account_balances: [
        user_data_128: :user_data128,
        user_data_64: :user_data64,
        user_data_32: :user_data32
      ]
    )

    queries do
      list(:list_wire_wallets, :read)
      action :get_account_balances, :get_account_balances
      action :lookup_transfers, :lookup_transfers
      action :query_transfers, :query_transfers
    end

    mutations do
      action :create_accounts, :create_accounts
      action :create_transfers, :create_transfers
    end
  end

  attributes do
    tigerbeetle_id :id, primary_key?: true, public?: true, default: &AshTigerBeetle.ID.generate/0
    tigerbeetle_id :account_id, public?: true
    attribute :ledger, :integer, allow_nil?: false, public?: true
    attribute :deposit, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
  end

  calculations do
    calculate :account, AshTigerBeetle.Account, lookup_account(account_id: :account_id),
      public?: true

    # The way to an exact amount in JSON:API, for an amount of the app's own attribute: a
    # string of its digits next to the number.
    calculate :deposit_text,
              :string,
              fn records, _context ->
                Enum.map(records, &Integer.to_string(&1.deposit))
              end,
              public?: true
  end

  actions do
    defaults [:read]

    create :create do
      accept [:account_id, :ledger, :deposit]
    end

    tigerbeetle_create_accounts :create_accounts
    tigerbeetle_create_transfers :create_transfers
    tigerbeetle_get_account_balances :get_account_balances
    tigerbeetle_lookup_transfers :lookup_transfers
    tigerbeetle_query_transfers :query_transfers
  end
end
