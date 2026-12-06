defmodule AshTigerBeetle.Resource.Builtins do
  @moduledoc """
  The functions that write the AshTigerBeetle changes in an action, and the Account
  calculation (`lookup_account/1`).

      create :open do
        accept [:account_id, :deposit]
        argument :from_account_id, AshTigerBeetle.Type.ID, allow_nil?: false

        change create_accounts(accounts: [[id: {:attribute, :account_id}, ledger: 1, code: 10]])

        change create_transfers(
                 transfers: [
                   [
                     id: {:attribute, :id},
                     debit_account_id: {:argument, :from_account_id},
                     credit_account_id: {:attribute, :account_id},
                     amount: {:attribute, :deposit},
                     ledger: 1,
                     code: 1
                   ]
                 ]
               )
      end

  The names are TigerBeetle's operation names. Each function returns the change tuple, so
  `change create_transfers(opts)` is the same change as
  `change {AshTigerBeetle.Changes.CreateTransfers, opts}`. The tuple form stays valid.

  Both take the `:defaults` option of their change: fields that every static spec takes
  when it does not set them, for example
  `create_transfers(transfers: [...], defaults: [ledger: {:attribute, :ledger}, code: 1])`.

  ## Import

  The `AshTigerBeetle.Resource` extension imports this module into every resource that
  lists it. Spark imports it into the whole resource module, not only into `actions`.

  So a resource that defines its own `create_transfers/1` or `create_accounts/1` and calls
  it without a module name in a function body does not compile:

      imported AshTigerBeetle.Resource.Builtins.create_transfers/1 conflicts with local function

  A code interface on the resource defines such a function too, for example
  `define :create_transfers` for a generic action `:create_transfers`. A code interface on
  the domain does not. The `change` call in an action always means the function of this
  module, also when the resource defines one of the same name.

  An import of a module with the same names clashes too. `AshTigerBeetle.Client` has
  `create_transfers/1` and `create_accounts/1` (the options have a default), so a resource
  that imports it cannot call either name without a module name, also not in `change`:

      conflicting create_transfers/1 import from modules AshTigerBeetle.Client and AshTigerBeetle.Resource.Builtins

  Call the Client with its module name: `AshTigerBeetle.Client.create_transfers(list)`.

  For a local function or a code interface, fix it in one of these ways:

    * call the local function with the module name: `__MODULE__.create_transfers(list)`;
    * give the code interface another name:
      `define :send_transfers, action: :create_transfers`;
    * drop the import after the `actions` block:
      `import AshTigerBeetle.Resource.Builtins, only: []`.
  """

  @doc """
  The `AshTigerBeetle.Changes.CreateTransfers` change with `opts`.

  The options are those of `AshTigerBeetle.Changes.CreateTransfers`. The resource checks
  them when it compiles.
  """
  @spec create_transfers(keyword()) :: Ash.Resource.Change.ref()
  def create_transfers(opts), do: {AshTigerBeetle.Changes.CreateTransfers, opts}

  @doc """
  The `AshTigerBeetle.Changes.CreateAccounts` change with `opts`.

  The options are those of `AshTigerBeetle.Changes.CreateAccounts`. The resource checks
  them when it compiles.
  """
  @spec create_accounts(keyword()) :: Ash.Resource.Change.ref()
  def create_accounts(opts), do: {AshTigerBeetle.Changes.CreateAccounts, opts}

  @doc """
  The `AshTigerBeetle.Calculations.LookupAccount` calculation with `opts`:

      calculate :account, AshTigerBeetle.Account, lookup_account(account_id: :account_id)

  The options are those of `AshTigerBeetle.Calculations.LookupAccount`. The resource checks
  them when it compiles.
  """
  @spec lookup_account(keyword()) :: {module(), keyword()}
  def lookup_account(opts), do: {AshTigerBeetle.Calculations.LookupAccount, opts}
end
