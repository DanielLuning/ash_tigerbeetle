defmodule AshTigerBeetle.Resource.Transformers.Compile do
  @moduledoc false
  # The one transformer of the extension. It runs the three parts of the compile step, one
  # for each concern, in a fixed order:
  #
  #   1. `Compile.RowChanges`: the change in the resource-level `changes` section;
  #   2. `Compile.Calculations`: the Account calculations, then the aggregates;
  #   3. each action in the order of the DSL: a generic action goes to
  #      `Compile.GenericActions`, every other action to `Compile.RowChanges`.
  #
  # This is the order in which the checks report their errors, so a resource with errors
  # in several concerns at once reports the same error first as before the split. The
  # transformer is one, so one rule orders it: it runs after Ash's own transformers.

  use Spark.Dsl.Transformer

  alias AshTigerBeetle.Resource.Compile.{Calculations, GenericActions, RowChanges}
  alias AshTigerBeetle.Resource.DslState
  alias Spark.Dsl.Transformer

  # Spark asks about every transformer of every extension of the resource. A module whose name
  # is not an Elixir name (an Erlang module) is not one of Ash's.
  @impl true
  def after?(module),
    do: String.starts_with?(Atom.to_string(module), "Elixir.Ash.Resource.Transformers.")

  @impl true
  def transform(dsl) do
    resource = Transformer.get_persisted(dsl, :module)

    with :ok <- RowChanges.refuse_global_changes(dsl, resource),
         {:ok, dsl} <- Calculations.compile_calculations(dsl, resource),
         {:ok, dsl} <- Calculations.compile_aggregates(dsl, resource) do
      DslState.update_actions(dsl, &compile_action(&1, resource, &2))
    end
  end

  defp compile_action(dsl, resource, action) do
    if GenericActions.generic?(action),
      do: GenericActions.compile_action(dsl, resource, action),
      else: RowChanges.compile_action(dsl, resource, action)
  end
end
