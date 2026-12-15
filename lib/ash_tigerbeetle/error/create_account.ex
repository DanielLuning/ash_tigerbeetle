defmodule AshTigerBeetle.Error.CreateAccount do
  @moduledoc """
  A Account that TigerBeetle did not create, with the status it answered.

  Fields:

    * `:status` - the TigerBeetle status, for example `:exceeds_credits`.
    * `:index` - the position of the event in the list the action sent, from 0.
    * `:id` - the event's id, as an `AshTigerBeetle.Type.ID` value.
    * `:fields` - the Ash inputs (attributes or arguments) that supplied the TigerBeetle
      fields of the status (`AshTigerBeetle.Error.fields_for_status/2` gives the TigerBeetle
      fields). Empty when a constant or a function supplied them, or when the status names
      no field. For an element of a list argument, `fields` holds the struct field names
      and the error's `path` is `[argument, index]`.
    * `:chain` - the index range (`first..last`) of the linked chain the event belongs to,
      or `nil` for an event that is not linked. A failed chain gives one error, on its
      cause; a chain whose cause is `exists` is checked with one lookup, and then gives one
      error for each event that does not match.

  The message names the operation, the index and the status, for example
  `create_accounts[0]: ledger_must_not_be_zero`. For an event of a linked chain it also gives
  the range of the chain: `create_accounts[1] (chain 0..2): code_must_not_be_zero`. The
  message is for a developer. For a text for a person, translate `status`; `vars` hold the
  status, the index and the operation for that. The error class is `:invalid`.

  AshJsonApi, AshGraphql and an AshPhoenix form show this error when the application has the
  package: see the guide "JSON:API and GraphQL", section "Errors".
  """

  use Splode.Error,
    fields: [:status, :index, :id, :chain, fields: []],
    class: :invalid

  @impl true
  def message(%{status: status, index: index, chain: chain}),
    do: AshTigerBeetle.Error.status_message(:create_accounts, status, index, chain)
end
