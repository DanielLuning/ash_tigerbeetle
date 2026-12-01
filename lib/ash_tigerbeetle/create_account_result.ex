defmodule AshTigerBeetle.CreateAccountResult do
  @moduledoc """
  The result of one stored Account, as an Ash typed struct, with TigerBeetle's field names
  (TigerBeetle's `CreateAccountResult`, plus the event's id; research-6je.35).

    * `id`: the Account's id, as an `AshTigerBeetle.Type.ID` value.
    * `timestamp`: the timestamp TigerBeetle stored the Account with.
    * `status`: `:created`, or `:exists` when the Account was already stored with the
      same fields (a retry).

  `AshTigerBeetle.Changes.CreateAccounts` puts a list of them, in list order, in the record
  metadata `:tigerbeetle_accounts`, and the resource declares that metadata on the action.
  `AshTigerBeetle.Actions.CreateAccounts` returns one for each stored Account; an Account
  that was not stored gives its `AshTigerBeetle.Error.CreateAccount` in its place.
  """

  use Ash.TypedStruct

  @u64 Bitwise.bsl(1, 64) - 1

  typed_struct do
    field :id, AshTigerBeetle.Type.ID, allow_nil?: false
    field :timestamp, :integer, allow_nil?: false, constraints: [min: 0, max: @u64]
    field :status, :atom, allow_nil?: false, constraints: [one_of: [:created, :exists]]
  end
end
