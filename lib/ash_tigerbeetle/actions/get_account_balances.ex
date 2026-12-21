defmodule AshTigerBeetle.Actions.GetAccountBalances do
  @moduledoc """
  A generic action that reads the balances of one TigerBeetle Account after each of its
  Transfers, with TigerBeetle's `get_account_balances`.

      action :balance_history, {:array, AshTigerBeetle.AccountBalance} do
        argument :account_id, AshTigerBeetle.Type.ID, allow_nil?: false
        argument :limit, :integer, default: 100
        argument :flags, {:array, :atom}, default: [:debits, :credits]

        run AshTigerBeetle.Actions.GetAccountBalances
      end

  The entity `tigerbeetle_get_account_balances` in the `actions` section declares such an action
  with an argument for every filter field (see `AshTigerBeetle.Resource`).

  The action returns one `AshTigerBeetle.AccountBalance` for each matching Transfer,
  oldest first (newest first with `:reversed`). TigerBeetle keeps these balances only
  for an Account with the `history` flag.

  ## An empty result

  TigerBeetle gives an empty list in three cases: no Transfer matched the filter, the
  Account has no `history` flag, or the Account does not exist. On an empty list, the
  action sends one `lookup_accounts` request to tell them apart:

    * the Account does not exist: `AshTigerBeetle.Error.AccountNotFound`;
    * the Account has no `history` flag: an `Ash.Error.Changes.InvalidArgument` on
      `account_id` that names the flag;
    * else: the empty list.

  ## Options

    * `:check_empty` - `true` (the default) sends the lookup above. With `false`, the
      action sends no lookup, and an empty list can mean each of the three cases. Use
      `false` for a call that often matches nothing, such as a poll for new Transfers.
      The short form takes it too:
      `tigerbeetle_get_account_balances :poll, check_empty: false`.

  ## Arguments

  Declare one argument for each filter field that the action uses, with the name of the
  field. The type is the type of the field or an `Ash.Type.NewType` of it (a typed `code`,
  for example); `flags` can also be an array of an `Ash.Type.Enum`. Each value is checked
  before the send. Set a fixed value with the argument's `default`. The extension sets no
  defaults.

  The entity `tigerbeetle_get_account_balances` gives `user_data_64`, `timestamp_min` and
  `timestamp_max` the type `AshTigerBeetle.Type.Unsigned64`, and `user_data_32` the type
  `AshTigerBeetle.Type.Unsigned32`: a client of AshGraphql sends them as strings. A plain
  `:integer` also fits, but GraphQL shows it as `Int`, which has 32 signed bits and cannot
  hold a `timestamp` or a ledger above 2^31 - 1. See the guide "JSON:API and GraphQL".

    * `account_id` (`AshTigerBeetle.Type.ID`), required.
    * `limit` (`:integer`), required: the most results, from 1 to 8189. One reply holds at
      most 8189 results. Read the next page with `timestamp_min` set to the last
      `timestamp` + 1 (with `:reversed`, `timestamp_max` set to the last `timestamp` - 1).
    * `flags` (`{:array, :atom}`), required: `:debits`, `:credits` or both, and
      optionally `:reversed` (newest first).
    * `user_data_128` (`AshTigerBeetle.Type.ID`), `user_data_64`
      (`AshTigerBeetle.Type.Unsigned64`), `user_data_32` (`AshTigerBeetle.Type.Unsigned32`),
      `code` (`:integer`): only the Transfers with this value.
    * `timestamp_min`, `timestamp_max` (`AshTigerBeetle.Type.Unsigned64`): only the Transfers in this range of
      timestamps, inclusive, each from 0 to 2^63 - 1. TigerBeetle timestamps are below
      2^63. A `timestamp_max` of 0 is no upper bound.

  A field that the action does not declare, or that is `nil` or 0, does not filter. This
  is TigerBeetle's rule: it cannot filter for the value 0.

  The action can also have arguments of its own, for example for a preparation that sets
  `account_id` from another value, or for a policy. The action does not read them. The
  resource warns at compile time when such a name looks like a field with a typo (such as
  `user_data128`).

  Before the send, the action refuses a filter for which TigerBeetle returns nothing, with
  an `Ash.Error.Changes.InvalidArgument` on the argument: no `account_id`, an `account_id`
  of 0 or of 2^128 - 1 (no Account can have either id), a `limit` outside 1..8189, no
  `:debits` or `:credits` flag, a `timestamp_min` after a `timestamp_max` that is not 0, or
  a timestamp above 2^63 - 1. A value out of the range of its TigerBeetle field is refused
  in the same way. The error has the value that the caller gave (`value`).

  Declare `returns` on the action. The type is not checked.

  The resource must list the `AshTigerBeetle.Resource` extension, which checks the argument
  names, their types and the required arguments when the resource compiles. Without the
  extension, the action raises when it runs.
  """

  use Ash.Resource.Actions.Implementation

  alias AshTigerBeetle.Actions.Reads

  @impl true
  def run(input, opts, context),
    do: Reads.run(:get_account_balances, input, opts, context.tracer)
end
