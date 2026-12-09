defmodule AshTigerBeetle.Resource.Required do
  @moduledoc false
  # The one rule for each building block (a change, a generic action, the Account
  # calculation): its resource lists the AshTigerBeetle.Resource extension. The extension
  # checks the building block when the resource compiles, so a building block on a resource
  # without it would run unchecked. Each building block calls check!/2 before it sends.

  @doc """
  Raises unless `resource` lists the extension. `block` says what the resource uses, for
  the message: "an AshTigerBeetle change", "the generic action ...".
  """
  def check!(resource, block) do
    if AshTigerBeetle.Resource in Spark.extensions(resource),
      do: :ok,
      else: raise(ArgumentError, message(resource, block))
  end

  @doc "The text of the error."
  def message(resource, block) do
    """
    #{inspect(resource)} uses #{block}, but the resource does not list the \
    AshTigerBeetle.Resource extension. Each AshTigerBeetle building block needs it: the \
    extension checks and compiles the building block when the resource compiles. Add it:

        use Ash.Resource,
          extensions: [AshTigerBeetle.Resource]
    """
  end
end
