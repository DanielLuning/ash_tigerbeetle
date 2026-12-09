defmodule AshTigerBeetle.Test.Ledger.Bare do
  @moduledoc false
  # A resource with no data layer: it has no row, so it only sends and reads through the
  # generic actions in their short form.
  use Ash.Resource,
    domain: AshTigerBeetle.Test.Ledger,
    extensions: [AshTigerBeetle.Resource]

  actions do
    tigerbeetle_create_accounts :create_accounts
    tigerbeetle_create_transfers :create_transfers
    tigerbeetle_lookup_accounts :lookup_accounts
  end
end
