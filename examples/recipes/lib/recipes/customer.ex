defmodule Recipes.Customer do
  @moduledoc """
  A customer with any number of Accounts: one `Recipes.CustomerAccount` row for each.

  The aggregate `total_balance` sums the balance of the customer's Accounts. The balance
  comes from TigerBeetle, so the database cannot sum it: a `tigerbeetle_sum` reads the
  related rows and their Accounts and sums them in memory. A load for a page of customers
  reads the rows of all of them with one database query and their Accounts with one
  `lookup_accounts`.

  A sum over no rows is `nil`, as in Ash; `default: 0` makes it 0 for a customer with no
  Account.
  """
  use Ash.Resource,
    domain: Recipes,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource]

  postgres do
    table "customers"
    repo Recipes.Repo
  end

  attributes do
    uuid_primary_key :id
    attribute :name, :string, allow_nil?: false, public?: true
  end

  relationships do
    has_many :accounts, Recipes.CustomerAccount
  end

  aggregates do
    # Runs as SQL: the database has the rows.
    count :account_count, :accounts

    # Runs in memory: the balance comes from TigerBeetle.
    tigerbeetle_sum :total_balance, :accounts, :balance, type: :integer, default: 0
  end

  actions do
    defaults create: [:name]

    read :read do
      primary? true
      pagination keyset?: true, required?: false
    end
  end
end
