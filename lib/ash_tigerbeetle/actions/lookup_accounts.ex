defmodule AshTigerBeetle.Actions.LookupAccounts do
  @moduledoc """
  A generic action that reads TigerBeetle Accounts by id.

      action :lookup_accounts, {:array, AshTigerBeetle.Account} do
        argument :ids, {:array, AshTigerBeetle.Type.ID}, allow_nil?: false
        constraints nil_items?: true

        run AshTigerBeetle.Actions.LookupAccounts
      end

  The entity `tigerbeetle_lookup_accounts` in the `actions` section is the short form of this
  action (see `AshTigerBeetle.Resource`).

  The action takes one argument, `ids`, with the type `{:array, AshTigerBeetle.Type.ID}`.
  It returns one entry for each id, in the order of the ids:

    * an `AshTigerBeetle.Account` for an id that TigerBeetle knows (a zero
      `user_data_128`, `ledger` or `code` is `nil`; see `AshTigerBeetle.Account`);
    * `nil` for an id that TigerBeetle does not know.

  An id that is in the list twice gets its Account twice. Make "only the found Accounts"
  with `Enum.reject(accounts, &is_nil/1)`. For a read that must fail when an Account is
  missing, check for `nil`, or use `AshTigerBeetle.Calculations.LookupAccount`, which gives
  `AshTigerBeetle.Error.AccountNotFound`.

  The action sends `lookup_accounts` requests of at most
  `config :ash_tigerbeetle, :request_events_max` ids, one after another
  (see `AshTigerBeetle.Client`). A `nil` or empty list sends no request.

  Declare `nil_items?: true` in the `constraints` of the action, as above: the list can hold
  `nil`, and AshGraphql makes the items of the list non-null without it, so one missing id
  would fail the whole response. The entity declares it.

  Declare `returns` on the action, for example `{:array, AshTigerBeetle.Account}`. The type
  is not checked.

  The resource must list the `AshTigerBeetle.Resource` extension, which checks the argument
  and its type when the resource compiles. Without the extension, the action raises when it
  runs.
  """

  use Ash.Resource.Actions.Implementation

  alias AshTigerBeetle.Actions.Reads

  @impl true
  def run(input, opts, context),
    do: Reads.run(:lookup_accounts, input, opts, context.tracer)
end
