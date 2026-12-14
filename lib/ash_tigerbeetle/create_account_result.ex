defmodule AshTigerBeetle.CreateAccountResult do
  @moduledoc """
  The result of one stored Account, as an Ash typed struct, with TigerBeetle's field names
  (TigerBeetle's `CreateAccountResult`, plus the event's id).

    * `id`: the Account's id, as an `AshTigerBeetle.Type.ID` value.
    * `timestamp`: the timestamp TigerBeetle stored the Account with, an
      `AshTigerBeetle.Type.Unsigned64` value. The extension never builds a result without it. The field
      allows `nil` because an API reads the refused Accounts of the same list through this type
      (an `AshTigerBeetle.Error.CreateAccount` has no timestamp), and GraphQL fails a response
      when a non-null field is `nil`.
    * `status`: `:created`, or `:exists` when the Account was already stored with the
      same fields (a retry). The type has no list of values: an API reads a refused event of
      the same list through this type (see `timestamp`), and its status is the TigerBeetle
      status, for example `:exceeds_credits`. The OpenAPI document of AshJsonApi then says
      `string`, which is true for both.

  `AshTigerBeetle.Changes.CreateAccounts` puts a list of them, in list order, in the record
  metadata `:tigerbeetle_accounts`, and the resource declares that metadata on the action.
  `AshTigerBeetle.Actions.CreateAccounts` returns one for each stored Account; an Account
  that was not stored gives its `AshTigerBeetle.Error.CreateAccount` in its place.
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
  def graphql_type(_constraints), do: :tiger_beetle_create_account_result
end
