defmodule Recipes.Account do
  @moduledoc """
  A TigerBeetle Account with a row: the row's id is the Account's id. Every recipe opens
  its Accounts with this resource.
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
    attribute :id, AshTigerBeetle.Type.ID,
      primary_key?: true,
      allow_nil?: false,
      default: &AshTigerBeetle.ID.generate/0,
      public?: true

    attribute :ledger, :integer, allow_nil?: false, public?: true
    attribute :code, :integer, allow_nil?: false, public?: true
  end

  actions do
    defaults [:read]

    create :open do
      accept [:ledger, :code]
      argument :flags, {:array, :atom}, default: []

      change {AshTigerBeetle.Changes.CreateAccounts,
              accounts: [
                [
                  id: {:attribute, :id},
                  ledger: {:attribute, :ledger},
                  code: {:attribute, :code},
                  flags: {:argument, :flags}
                ]
              ]}
    end
  end
end
