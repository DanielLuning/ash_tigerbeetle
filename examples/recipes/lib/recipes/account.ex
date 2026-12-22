defmodule Recipes.Account do
  @moduledoc """
  A TigerBeetle Account with a row: the row's id is the Account's id. Every recipe opens
  its Accounts with this resource.

  The calculation `account` reads the Account from TigerBeetle. The two formulas over it
  are the balances of TigerBeetle's page "Data Modeling": a credit balance is credits
  minus debits, a debit balance is debits minus credits. Both count posted Transfers only.
  Which one is the balance depends on the Account: the recipes use both kinds. Ash runs
  the calculation once for all fields of a load, so a load of both formulas and the
  Account sends one `lookup_accounts`.
  """
  use Ash.Resource,
    domain: Recipes,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource]

  postgres do
    table "accounts"
    repo Recipes.Repo
  end

  attributes do
    tigerbeetle_id :id, primary_key?: true

    attribute :ledger, :integer, allow_nil?: false, public?: true
    attribute :code, :integer, allow_nil?: false, public?: true
  end

  calculations do
    calculate :account, AshTigerBeetle.Account, lookup_account(account_id: :id)

    calculate :credit_balance,
              :integer,
              expr(account[:credits_posted] - account[:debits_posted]),
              filterable?: false,
              sortable?: false

    calculate :debit_balance,
              :integer,
              expr(account[:debits_posted] - account[:credits_posted]),
              filterable?: false,
              sortable?: false
  end

  actions do
    defaults [:read]

    create :open do
      accept [:ledger, :code]
      argument :flags, {:array, :atom}, default: []

      change create_accounts(
               accounts: [
                 [
                   id: {:attribute, :id},
                   ledger: {:attribute, :ledger},
                   code: {:attribute, :code},
                   flags: {:argument, :flags}
                 ]
               ]
             )
    end
  end
end
