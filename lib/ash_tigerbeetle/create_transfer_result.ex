defmodule AshTigerBeetle.CreateTransferResult do
  @moduledoc """
  The result of one stored Transfer, as an Ash typed struct, with TigerBeetle's field names
  (TigerBeetle's `CreateTransferResult`, plus the event's id; research-6je.35).

    * `id`: the Transfer's id, as an `AshTigerBeetle.Type.ID` value.
    * `timestamp`: the timestamp TigerBeetle stored the Transfer with.
    * `status`: `:created`, or `:exists` when the Transfer was already stored with the
      same fields (a retry).

  `AshTigerBeetle.Changes.CreateTransfers` puts a list of them, in list order, in the record
  metadata `:tigerbeetle_transfers`, and the resource declares that metadata on the action.
  `AshTigerBeetle.Actions.CreateTransfers` returns one for each stored Transfer; a Transfer
  that was not stored gives its `AshTigerBeetle.Error.CreateTransfer` in its place.
  """

  use Ash.TypedStruct

  @u64 Bitwise.bsl(1, 64) - 1

  typed_struct do
    field :id, AshTigerBeetle.Type.ID, allow_nil?: false
    field :timestamp, :integer, allow_nil?: false, constraints: [min: 0, max: @u64]
    field :status, :atom, allow_nil?: false, constraints: [one_of: [:created, :exists]]
  end
end
