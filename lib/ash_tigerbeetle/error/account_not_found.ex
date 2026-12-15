defmodule AshTigerBeetle.Error.AccountNotFound do
  @moduledoc """
  A read that needs a TigerBeetle Account got an id that TigerBeetle does not know.

  Two reads give this error:

    * `AshTigerBeetle.Calculations.LookupAccount`, for a record whose attribute holds the id
      of no Account. One such record fails the whole read, with one error for each missing
      id;
    * `AshTigerBeetle.Actions.GetAccountBalances`, when the reply is empty and the lookup
      of the Account finds nothing.

  Fields:

    * `:account_id` - the id that TigerBeetle does not know, as an `AshTigerBeetle.Type.ID`
      value. It is the id of an Account, not the primary key of a row: the row that holds
      it exists.
    * `:field` - the attribute (the calculation) or the argument (the action) that gave
      the id.

  The message names both:

      TigerBeetle has no Account with the id 019b0d3e-7a52-7c11-9d6a-3f1c2a4b5e6f (the id is from account_id)

  The error class is `:invalid`.

  AshJsonApi, AshGraphql and an AshPhoenix form show this error when the application has the
  package: see the guide "JSON:API and GraphQL", section "Errors".
  """

  use Splode.Error, fields: [:account_id, :field], class: :invalid

  @impl true
  def message(%{account_id: account_id, field: nil}),
    do: "TigerBeetle has no Account with the id #{account_id}"

  def message(%{account_id: account_id, field: field}),
    do: "TigerBeetle has no Account with the id #{account_id} (the id is from #{field})"
end
