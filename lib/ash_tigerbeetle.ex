defmodule AshTigerBeetle do
  @moduledoc """
  An Ash extension that writes TigerBeetle Accounts and Transfers from actions on Ash
  resources.

  An action that saves a row and, in the same action, creates Accounts or Transfers (it
  calls `create_accounts` or `create_transfers`) needs the AshPostgres data layer: only a
  database transaction can undo the row when TigerBeetle refuses an event. It limits what
  you can do, and the extension does work for you: the rollback, the ids saved with the
  row, the checks at compile time.

  An action that saves no row, for example one that sends Transfers from a list or reads
  from TigerBeetle, takes any data layer, also none. It is open, and you record what it
  creates: the ids, and any row of your own.

  Ash bulk actions are not supported yet (`AshTigerBeetle.Error.BulkNotSupported`).

  Work in progress (phase 1). What exists:

    * `AshTigerBeetle.Resource` - the extension a resource lists;
    * `tigerbeetle_id` - an id attribute in the `attributes` section, added by the extension;
    * `AshTigerBeetle.Resource.Builtins` - `create_accounts/1` and `create_transfers/1`, which
      the extension imports for `change` in an action, and `lookup_account/1` for a
      calculation;
    * `AshTigerBeetle.Changes.CreateAccounts` and `AshTigerBeetle.Changes.CreateTransfers` -
      create Accounts and Transfers in a create or update action, inside its
      database transaction;
    * `AshTigerBeetle.Actions.CreateAccounts` and `AshTigerBeetle.Actions.CreateTransfers` -
      generic actions that create Accounts and Transfers from a list, with no row;
    * `AshTigerBeetle.Calculations.LookupAccount` - a calculation that gives the TigerBeetle
      Account of each record; a balance is a formula over it;
    * `tigerbeetle_count`, `tigerbeetle_sum` and the other `tigerbeetle_*` entities in the
      `aggregates` section - aggregates over a value from TigerBeetle;
    * `AshTigerBeetle.Actions.LookupAccounts`, `AshTigerBeetle.Actions.LookupTransfers`,
      `AshTigerBeetle.Actions.GetAccountTransfers`, `AshTigerBeetle.Actions.GetAccountBalances`,
      `AshTigerBeetle.Actions.QueryAccounts` and `AshTigerBeetle.Actions.QueryTransfers` -
      generic actions that read from TigerBeetle;
    * `tigerbeetle_create_transfers`, `tigerbeetle_lookup_accounts` and the other entities in
      the `actions` section - the short form of each generic action;
    * `AshTigerBeetle.Account` and `AshTigerBeetle.Transfer` - typed structs for list
      arguments and for the records that a read returns; `AshTigerBeetle.AccountBalance` -
      one entry of the balance history of an Account;
    * `AshTigerBeetle.CreateAccountResult` and `AshTigerBeetle.CreateTransferResult` - the
      result of each created event;
    * `AshTigerBeetle.Error.CreateAccount`, `AshTigerBeetle.Error.CreateTransfer`,
      `AshTigerBeetle.Error.AccountNotFound`, `AshTigerBeetle.Error.Client` and
      `AshTigerBeetle.Error.BulkNotSupported` - the errors;
    * `AshTigerBeetle.Type.ID` and `AshTigerBeetle.Type.Amount` - the u128 types;
    * `AshTigerBeetle.Client` - the one shared TigerBeetle client;
    * `AshTigerBeetle.Test` - test helpers;
    * `mix ash_tigerbeetle.start`, `mix ash_tigerbeetle.stop`, `mix ash_tigerbeetle.reset` -
      a local TigerBeetle replica for development and tests.
  """
end
