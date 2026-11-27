defmodule AshTigerBeetle.Test.Ledger.Organization do
  @moduledoc false
  use Ash.Resource,
    domain: AshTigerBeetle.Test.Ledger,
    data_layer: AshPostgres.DataLayer

  postgres do
    table "organizations"
    repo AshTigerBeetle.Test.Repo
  end

  attributes do
    uuid_primary_key :id
    attribute :owner_id, :uuid, allow_nil?: false, public?: true
  end

  actions do
    defaults [:read, create: [:owner_id]]
  end
end
