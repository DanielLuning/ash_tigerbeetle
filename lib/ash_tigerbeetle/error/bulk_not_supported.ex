defmodule AshTigerBeetle.Error.BulkNotSupported do
  @moduledoc """
  An AshTigerBeetle change ran in an Ash bulk action, which is not supported yet.

  In a bulk create, Ash rolls back the rows of the whole batch when one record fails,
  while TigerBeetle keeps the events it stored for the other records. Until this is
  researched, the changes refuse every bulk call, before any TigerBeetle request. This covers
  bulk update and bulk destroy too, with any strategy. Ash also
  uses bulk create internally: a code interface called with a list of inputs is refused
  too, even for one input, and so are the `manage_relationship` paths that Ash runs as a
  bulk create.

  The alternatives:

    * for throughput, run single `Ash.create` calls concurrently, for example with
      `Task.async_stream/3`. TigerBeetle's client merges calls that wait at the same time
      into one request. Each create holds a database connection while it waits for
      TigerBeetle, so the pool size limits how many calls can be merged. The throughput
      of this path is not measured yet.
    * for all-or-nothing, create the events in one record and set `linked` on every event
      except the last.

  Fields: `:change`, the change module that refused. The error class is `:invalid`.
  """

  use Splode.Error, fields: [:change], class: :invalid

  @impl true
  def message(%{change: change}) do
    "#{inspect(change)} does not support Ash bulk actions yet. " <>
      "Use Ash.create for each record (concurrent calls can share one TigerBeetle request), " <>
      "or create the events in one record, linked, for all-or-nothing."
  end
end
