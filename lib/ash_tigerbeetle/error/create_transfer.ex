defmodule AshTigerBeetle.Error.CreateTransfer do
  @moduledoc """
  A Transfer that TigerBeetle did not create, with the status it answered.

  Fields:

    * `:status` - the TigerBeetle status, for example `:exceeds_credits`.
    * `:index` - the position of the event in the list the action sent, from 0.
    * `:id` - the event's id, as an `AshTigerBeetle.Type.ID` value.
    * `:fields` - the Ash inputs (attributes or arguments) that supplied the TigerBeetle
      fields of the status (`AshTigerBeetle.Error.fields_for_status/2` gives the TigerBeetle
      fields). Empty when a constant or a function supplied them, or when the status names
      no field. For an element of a list argument, `fields` holds the struct field names
      and the error's `path` is `[argument, index]`.
    * `:chain` - the index range of the linked chain the event belongs to, or `nil`.

  The message is the status as text; `vars` hold the status, the index and the operation,
  for translation with Gettext. The error class is `:invalid`.
  """

  use Splode.Error,
    fields: [:status, :index, :id, :chain, fields: []],
    class: :invalid

  @impl true
  def message(%{status: status}), do: to_string(status)
end
