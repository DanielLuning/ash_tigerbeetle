defmodule AshTigerBeetle.Error.DatedWrite do
  @moduledoc """
  An AshTigerBeetle change ran in a write to a temporal resource that has an `as_of` of
  its own: an instant more than 5 seconds in the past, an instant in the future, or a
  period.

  TigerBeetle stores each event at the time of its cluster, when the request arrives. A
  write with its own `as_of` makes the row valid from that time, and the event would have
  another time. The change refuses such a write, before any TigerBeetle request: the row
  rolls back.

  A write with no `as_of` works. Ash then gives the write the time of now, and the row and
  the event have the same time, to within the duration of the request. An `as_of` at most
  5 seconds before now works too: a write nested in an action at now gets the instant of
  that action as its `as_of`.

  Fields: `:change`, the change module that refused, and `:as_of`, the `as_of` of the
  write. The error class is `:invalid`.

  The error implements no protocol of AshJsonApi, AshGraphql or AshPhoenix: a client of
  these packages does not set `as_of`, so the write comes from the application's code, and
  the client cannot correct it.
  """

  use Splode.Error, fields: [:change, :as_of], class: :invalid

  @impl true
  def message(%{change: change, as_of: as_of}) do
    "#{inspect(change)} sends its TigerBeetle events now, and this write has the as_of " <>
      "#{inspect(as_of)}. TigerBeetle stores an event at the time of its cluster, so the " <>
      "row and the event would have different times. Write without as_of."
  end
end
