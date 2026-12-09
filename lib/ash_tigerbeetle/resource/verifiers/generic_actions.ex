defmodule AshTigerBeetle.Resource.Verifiers.GenericActions do
  @moduledoc false
  # The warnings for the generic actions of the TigerBeetle operations. Warnings only: a
  # verifier error is a warning unless --warnings-as-errors. The check: an argument of a
  # read action that is not a field but looks like one with a typo. The compile step
  # (`Compile.GenericActions`) checks the rest when the resource compiles.

  use Spark.Dsl.Verifier

  alias Spark.Dsl.Verifier

  @impl true
  def verify(dsl) do
    resource = Verifier.get_persisted(dsl, :module)

    for action <- Verifier.get_entities(dsl, [:actions]),
        warning <- read_argument_warnings(action) do
      IO.warn("#{inspect(resource)} action #{inspect(action.name)}: #{warning}", [])
    end

    :ok
  end

  @doc false
  # The warnings for the arguments of a read action that are not fields but look like one
  # with a typo: the same name when letter case and underscores are ignored. The run step
  # does not read such an argument, so the field stays 0, which is no filter.
  def read_argument_warnings(%{type: :action, run: {module, _opts}, arguments: arguments}) do
    case Map.fetch(AshTigerBeetle.Actions.Reads.operations(), module) do
      {:ok, op} ->
        {allowed, _required} = AshTigerBeetle.Actions.Reads.arguments(op)
        fields = Keyword.keys(allowed)

        for %{name: name} <- arguments,
            name not in fields,
            field <- fields,
            loose(name) == loose(field) do
          "the argument #{inspect(name)} is not a field of #{inspect(module)}, so the action " <>
            "does not use it. Did you mean #{inspect(field)}?"
        end

      :error ->
        []
    end
  end

  def read_argument_warnings(_action), do: []

  defp loose(name), do: name |> Atom.to_string() |> String.downcase() |> String.replace("_", "")
end
