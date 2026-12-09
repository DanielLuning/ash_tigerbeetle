defmodule AshTigerBeetle.Test.Ledger.NamedRow do
  @moduledoc false
  # A row with an attribute of each name type, on AshPostgres: no TigerBeetle change. The
  # tests of the name types check the database side with it (the column, filters, sorts and
  # atomic updates).
  use Ash.Resource,
    domain: AshTigerBeetle.Test.Ledger,
    data_layer: AshPostgres.DataLayer

  alias AshTigerBeetle.Test.Names

  postgres do
    table "named_rows"
    repo AshTigerBeetle.Test.Repo
  end

  attributes do
    uuid_primary_key :id
    attribute :ledger, Names.Ledger, public?: true
    attribute :account_code, Names.AccountCode, public?: true
    attribute :transfer_code, Names.TransferCode, public?: true
  end

  actions do
    defaults [:read, :destroy, create: :*, update: :*]

    update :raise_ledger do
      require_atomic? true
      argument :by, :integer, allow_nil?: false
      change atomic_update(:ledger, expr(ledger + ^arg(:by)))
    end
  end
end
