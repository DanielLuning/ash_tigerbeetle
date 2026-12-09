defmodule AshTigerBeetle do
  @moduledoc """
  An Ash extension that writes TigerBeetle Accounts and Transfers from actions on
  AshPostgres resources. A resource with no Transfer change and no Account change, for
  example one that only sends and reads through generic actions, takes any data layer, also
  none.

  Ash bulk actions are not supported yet (`AshTigerBeetle.Error.BulkNotSupported`).

  Work in progress (phase 1). What exists:

    * `AshTigerBeetle.Resource` - the extension a resource lists;
    * `tigerbeetle_id` - an id attribute in the `attributes` section, added by the extension;
    * `AshTigerBeetle.Resource.Builtins` - `create_accounts/1` and `create_transfers/1`, which
      the extension imports for `change` in an action;
    * `AshTigerBeetle.Changes.CreateAccounts` and `AshTigerBeetle.Changes.CreateTransfers` -
      create Accounts and Transfers in a create or update action, inside its
      database transaction;
    * `AshTigerBeetle.Actions.CreateAccounts` and `AshTigerBeetle.Actions.CreateTransfers` -
      generic actions that create Accounts and Transfers from a list, with no row;
    * `AshTigerBeetle.Account` and `AshTigerBeetle.Transfer` - typed structs for list
      arguments;
    * `AshTigerBeetle.Type.ID` and `AshTigerBeetle.Type.Amount` - the u128 types;
    * `AshTigerBeetle.Client` - the one shared TigerBeetle client;
    * `AshTigerBeetle.Test` - test helpers;
    * `mix ash_tigerbeetle.start`, `mix ash_tigerbeetle.stop`, `mix ash_tigerbeetle.reset` -
      a local TigerBeetle replica for development and tests.
  """
end
