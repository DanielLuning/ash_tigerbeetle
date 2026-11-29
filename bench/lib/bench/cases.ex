defmodule Bench.Cases do
  @moduledoc false
  # The case list. S3.3 adds the cases of design.md section 8, item 6 (as changed by S2).

  alias Bench.Case

  @doc "The cases of a full run."
  def all(_ctx), do: []

  @doc """
  One smoke case that exercises the whole pipeline: a one-id lookup through the client
  ("with"), nothing ("without"), and the same lookup as "raw". Not a design case.
  """
  def smoke(_ctx) do
    id = AshTigerBeetle.Type.ID.to_wire(AshTigerBeetle.ID.generate())

    [
      %Case{
        name: "smoke: client lookup_accounts, 1 id",
        n: 1,
        notes: ["smoke case, not a design case"],
        setup: fn _variant -> [id] end,
        variants: %{
          with: &AshTigerBeetle.Client.lookup_accounts/1,
          without: fn _ -> :ok end,
          raw: &AshTigerBeetle.Client.lookup_accounts/1
        }
      }
    ]
  end
end
