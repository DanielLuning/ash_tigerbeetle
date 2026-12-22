defmodule Recipes.CustomerAccount do
  @moduledoc """
  One TigerBeetle Account of a `Recipes.Customer`: the row's id is the Account's id.

  The model: money that the customer holds comes in as credits and goes out as debits, so
  the balance is the credit balance. It can go below zero: the Accounts have no balance
  limit flag.
  """
  use Ash.Resource,
    domain: Recipes,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource]

  postgres do
    table "customer_accounts"
    repo Recipes.Repo
  end

  attributes do
    tigerbeetle_id :id, primary_key?: true
    attribute :ledger, :integer, allow_nil?: false, public?: true
  end

  relationships do
    belongs_to :customer, Recipes.Customer, allow_nil?: false, attribute_public?: true
  end

  calculations do
    calculate :account, AshTigerBeetle.Account, lookup_account(account_id: :id)

    calculate :balance,
              :integer,
              expr(account[:credits_posted] - account[:debits_posted]),
              filterable?: false,
              sortable?: false
  end

  actions do
    defaults [:read]

    create :open do
      accept [:customer_id, :ledger]

      change create_accounts(
               accounts: [[id: {:attribute, :id}, ledger: {:attribute, :ledger}, code: 1]]
             )
    end
  end
end
