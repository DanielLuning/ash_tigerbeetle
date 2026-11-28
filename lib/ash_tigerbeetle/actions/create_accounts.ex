defmodule AshTigerBeetle.Actions.CreateAccounts do
  @moduledoc """
  A generic action that creates TigerBeetle Accounts and writes no row.

      action :create_accounts, {:array, :map} do
        argument :accounts, {:array, AshTigerBeetle.Account}, allow_nil?: false

        run AshTigerBeetle.Actions.CreateAccounts
      end

  ## Options

    * `:argument` - the list argument that holds the Accounts. Defaults to `:accounts`.
      Its type must be `{:array, AshTigerBeetle.Account}`.

  ## Behaviour

  The action sends one `create_accounts` request with the elements in list order, and
  opens no database transaction. A `nil` or empty list sends no request.

  When every Account answers `created` or `exists`, the action returns
  `%{id: id, timestamp: timestamp, status: status}` for each Account, in list order: the
  same entries that `AshTigerBeetle.Changes.CreateAccounts` puts in the record metadata.
  Otherwise it fails with one `AshTigerBeetle.Error.CreateAccount` for each Account that
  was not created, with `index` and `path: [argument, index]`. The other Accounts are
  stored, unless they are linked to a failed one, and nothing undoes them. So an error
  does not mean that nothing happened. Retry with the same ids: a stored Account answers
  `exists`, which is success. A retry with new ids creates the stored Accounts a second
  time. The errors name the failed events by `index`; for events that are not linked,
  every other index was stored.

  Declare `returns` on the action, for example `{:array, :map}`. With the
  `AshTigerBeetle.Resource` extension, the resource checks the argument, its type and the
  options at compile time; without it, the checks run when the action runs.
  """

  use Ash.Resource.Actions.Implementation

  @impl true
  def run(input, opts, _context), do: AshTigerBeetle.Changes.Run.generic(:account, input, opts)
end
