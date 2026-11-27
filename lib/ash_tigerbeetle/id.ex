defmodule AshTigerBeetle.ID do
  @moduledoc """
  Generates TigerBeetle ids.

  The extension never generates an id on its own: the implementer supplies every id
  (ADR 0004). `generate/0` is the building block for that.
  """

  @doc """
  A TigerBeetle time-based id, as an `AshTigerBeetle.Type.ID` value.

  It wraps `TigerBeetlex.ID.generate/0`. Ids are unique and ordered by millisecond. Under
  concurrency they are not strictly increasing inside one millisecond, not even for one
  process (research-o7a.30 measured 68 to 121 inversions in 3,200,000 ids with 16
  processes).
  """
  def generate, do: AshTigerBeetle.Type.ID.from_wire(TigerBeetlex.ID.generate())
end
