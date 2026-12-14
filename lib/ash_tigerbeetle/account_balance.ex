defmodule AshTigerBeetle.AccountBalance do
  @moduledoc """
  The balances of a TigerBeetle Account after one Transfer, as an Ash typed struct, with
  TigerBeetle's field names. `get_account_balances` returns one for each Transfer that
  changed the Account, for an Account with the `history` flag.

  Fields:

    * `debits_pending`, `debits_posted`, `credits_pending`, `credits_posted`:
      `AshTigerBeetle.Type.Amount`, the four balances after the Transfer.
    * `timestamp`: the timestamp of the Transfer, in nanoseconds.

  Every field is set: the struct is only a read result.
  """

  use Ash.TypedStruct

  typed_struct do
    field :debits_pending, AshTigerBeetle.Type.Amount, allow_nil?: false
    field :debits_posted, AshTigerBeetle.Type.Amount, allow_nil?: false
    field :credits_pending, AshTigerBeetle.Type.Amount, allow_nil?: false
    field :credits_posted, AshTigerBeetle.Type.Amount, allow_nil?: false
    field :timestamp, AshTigerBeetle.Type.Unsigned64, allow_nil?: false
  end

  # The names of the GraphQL types, as plain functions that AshGraphql calls by name: the
  # struct needs no package. AshGraphql builds the object type from the fields.
  @doc false
  def graphql_type(_constraints), do: :tiger_beetle_account_balance
end
