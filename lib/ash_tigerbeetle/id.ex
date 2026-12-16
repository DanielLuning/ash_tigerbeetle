defmodule AshTigerBeetle.ID do
  @moduledoc """
  Generates TigerBeetle ids.

  The extension never generates an id on its own: the implementer supplies every id.
  The id is TigerBeetle's idempotency key: a safe retry sends the same id again, and only the
  implementer knows where that id is stored. `generate/0` is the building block for that.
  """

  @doc """
  A TigerBeetle time-based id, as an `AshTigerBeetle.Type.ID` value.

  It wraps `TigerBeetlex.ID.generate/0`. Ids are unique and ordered by millisecond. Under
  concurrency they are not strictly increasing inside one millisecond, not even for one
  process (measured with tigerbeetlex 0.17.9 on 2026-11-26: 68 to 121 inversions in
  3,200,000 ids with 16 processes, and none with one process; the id code of tigerbeetlex
  0.18.1 is the same).
  """
  def generate, do: AshTigerBeetle.Type.ID.from_wire(TigerBeetlex.ID.generate())
end
