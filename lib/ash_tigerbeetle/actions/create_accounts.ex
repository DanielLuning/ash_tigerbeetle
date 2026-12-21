defmodule AshTigerBeetle.Actions.CreateAccounts do
  @moduledoc """
  A generic action that creates TigerBeetle Accounts and writes no row.

      action :send_accounts, {:array, AshTigerBeetle.CreateAccountResult} do
        argument :accounts, {:array, AshTigerBeetle.Account}, allow_nil?: false

        run AshTigerBeetle.Actions.CreateAccounts
      end

  The entity `tigerbeetle_create_accounts` in the `actions` section is the short form of this
  action (see `AshTigerBeetle.Resource`).

  ## Options

    * `:argument` - the list argument that holds the Accounts. Defaults to `:accounts`.
      Its type must be `{:array, AshTigerBeetle.Account}`.

  ## Behaviour

  The action sends the elements in list order, in `create_accounts` requests of at most
  `config :ash_tigerbeetle, :request_events_max` events (see `AshTigerBeetle.Client`), one
  request after another. It never cuts a linked chain over two requests: a chain longer
  than that value is an input error, and nothing is sent. It opens no database
  transaction. A `nil` or empty list sends no request.

  The action returns one result for each Account, in list order, so that a stored event
  is never hidden inside the error of another event:

    * a stored Account: an `AshTigerBeetle.CreateAccountResult` (`id`, `timestamp`,
      `status`), with status `:created` or `:exists`, the same entries that the change puts
      in the record metadata;
    * an Account that was not stored: the `AshTigerBeetle.Error.CreateAccount` that names it
      (`id`, `status`, `index`, `chain`, `path: [argument, index]`). Every
      event of a failed linked chain is refused: the cause with its status, the others
      with `:linked_event_failed`.

  The refusals of a call, in list order:

      for %AshTigerBeetle.Error.CreateAccount{} = error <- results, do: error

  A refusal is a result, not an action error: independent events may partly succeed, and
  a stored Account must not hide inside an error. Check each result's struct. The action
  returns `{:error, _}` only when nothing was sent or the outcome is unknown (an input
  error, a client error, a failed lookup); then retry with the same ids: a stored Account
  answers `exists`, which is success.

  A code interface `define :create_accounts` on the resource defines a `create_accounts/1`
  that clashes with the one the extension imports, when the resource calls it without a
  module name. `AshTigerBeetle.Resource.Builtins` gives the fixes. The example above uses
  another name.

  Declare `returns` on the action, for example `{:array, AshTigerBeetle.CreateAccountResult}`.
  The type is not checked, so a refusal in the list does not fail the action.

  The resource must list the `AshTigerBeetle.Resource` extension, which checks the argument,
  its type and the options when the resource compiles. Without the extension, the action
  raises when it runs.
  """

  use Ash.Resource.Actions.Implementation

  alias AshTigerBeetle.Changes.Run

  @impl true
  def run(input, opts, context),
    do: Run.generic(:account, input, opts, context.tracer)
end
