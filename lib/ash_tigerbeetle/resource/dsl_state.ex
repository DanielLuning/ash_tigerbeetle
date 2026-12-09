defmodule AshTigerBeetle.Resource.DslState do
  @moduledoc false
  # What the transformers share when they read and change the DSL state of a resource: the
  # type of a field source, the loop over the actions, and the error of an action.

  alias Spark.Dsl.Transformer
  alias Spark.Error.DslError

  @doc """
  The Ash type of a field source, as `{:ok, type}` or `:error`: an attribute of the resource
  (`{:attribute, name}`) or an argument of the action (`{:argument, name}`).
  """
  def type(dsl, _action, {:attribute, name}) do
    dsl
    |> Transformer.get_entities([:attributes])
    |> Enum.find(&(&1.name == name))
    |> case do
      nil -> :error
      attribute -> {:ok, attribute.type}
    end
  end

  def type(_dsl, action, {:argument, name}) do
    case Enum.find(action.arguments, &(&1.name == name)) do
      nil -> :error
      argument -> {:ok, argument.type}
    end
  end

  @doc """
  Calls `fun.(dsl, action)` for each action, in the order of the DSL. `fun` returns
  `{:ok, action}` (the action replaces the old one when it is not the same) or
  `{:error, error}`, which stops the loop. Each call gets the DSL state that the earlier
  calls changed.
  """
  def update_actions(dsl, fun) do
    dsl
    |> Transformer.get_entities([:actions])
    |> Enum.reduce_while({:ok, dsl}, fn action, {:ok, dsl} ->
      case fun.(dsl, action) do
        {:ok, ^action} ->
          {:cont, {:ok, dsl}}

        {:ok, new} ->
          {:cont,
           {:ok, Transformer.replace_entity(dsl, [:actions], new, &(&1.name == action.name))}}

        {:error, error} ->
          {:halt, {:error, error}}
      end
    end)
  end

  @doc "The error of an action: the resource, the path of the action and the message."
  def action_error(resource, action, message) do
    DslError.exception(module: resource, path: [:actions, action.name], message: message)
  end
end
