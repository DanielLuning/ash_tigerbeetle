defmodule AshTigerBeetle.CreateTransferResult do
  @moduledoc """
  The result of one stored Transfer, as an Ash typed struct, with TigerBeetle's field names
  (TigerBeetle's `CreateTransferResult`, plus the event's id).

    * `id`: the Transfer's id, as an `AshTigerBeetle.Type.ID` value.
    * `timestamp`: the timestamp TigerBeetle stored the Transfer with, an
      `AshTigerBeetle.Type.Unsigned64` value. The extension never builds a result without it. The field
      allows `nil` because an API reads the refused Transfers of the same list through this type
      (an `AshTigerBeetle.Error.CreateTransfer` has no timestamp), and GraphQL fails a response
      when a non-null field is `nil`.
    * `status`: `:created`, or `:exists` when the Transfer was already stored with the
      same fields (a retry). The type has no list of values: an API reads a refused event of
      the same list through this type (see `timestamp`), and its status is the TigerBeetle
      status, for example `:exceeds_credits`. The OpenAPI document of AshJsonApi then says
      `string`, which is true for both.

  `AshTigerBeetle.Changes.CreateTransfers` puts a list of them, in list order, in the record
  metadata `:tigerbeetle_transfers`, and the resource declares that metadata on the action.
  `AshTigerBeetle.Actions.CreateTransfers` returns one for each stored Transfer; a Transfer
  that was not stored gives its `AshTigerBeetle.Error.CreateTransfer` in its place.
  """

  use Ash.TypedStruct

  typed_struct do
    field :id, AshTigerBeetle.Type.ID, allow_nil?: false
    field :timestamp, AshTigerBeetle.Type.Unsigned64
    field :status, :atom, allow_nil?: false
  end

  # The names of the GraphQL types, as plain functions that AshGraphql calls by name: the
  # struct needs no package. AshGraphql builds the object type from the fields.
  @doc false
  def graphql_type(_constraints), do: :tiger_beetle_create_transfer_result
end
