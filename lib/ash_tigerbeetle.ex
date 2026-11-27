defmodule AshTigerBeetle do
  @moduledoc """
  An Ash extension that writes TigerBeetle Accounts and Transfers from actions on
  AshPostgres resources.

  Work in progress (phase 1). What exists:

    * `AshTigerBeetle.Resource` - the extension a resource lists;
    * `AshTigerBeetle.Changes.CreateAccounts` and `AshTigerBeetle.Changes.CreateTransfers` -
      create Accounts and Transfers in a create action, inside its database transaction;
    * `AshTigerBeetle.Type.ID` and `AshTigerBeetle.Type.Amount` - the u128 types;
    * `AshTigerBeetle.Client` - the one shared TigerBeetle client;
    * `AshTigerBeetle.Test` - test helpers;
    * `mix ash_tigerbeetle.start`, `mix ash_tigerbeetle.stop`, `mix ash_tigerbeetle.reset` -
      a local TigerBeetle replica for development and tests.
  """
end
