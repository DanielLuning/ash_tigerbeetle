defmodule AshTigerBeetle.Resource.Compile.GenericActions do
  @moduledoc false
  # The generic actions of the TigerBeetle operations, in the long form and in the short
  # form: the two creates (`AshTigerBeetle.Actions.CreateAccounts` and `CreateTransfers`) and
  # the six reads (`AshTigerBeetle.Actions.Reads`). This part of the compile step checks the
  # options, the return type and the arguments of each one, so that an error stops the build
  # and not the first call. A create also compiles its list argument as a plan, to find an
  # unknown field. It changes no action.
  #
  # The transformer `Transformers.Compile` calls it, and the verifier of the same name warns
  # about an argument of a read that looks like a field with a typo.

  alias Ash.Type.NewType
  alias AshTigerBeetle.Actions.Reads
  alias AshTigerBeetle.{Changes, Plan}
  alias AshTigerBeetle.Resource.DslState

  @actions %{
    AshTigerBeetle.Actions.CreateAccounts => :account,
    AshTigerBeetle.Actions.CreateTransfers => :transfer
  }
  @reads AshTigerBeetle.Actions.Reads.operations()

  @doc "True for an action that runs one of the eight modules of the TigerBeetle operations."
  def generic?(%{type: :action, run: {module, _opts}}),
    do: is_map_key(@actions, module) or is_map_key(@reads, module)

  def generic?(_action), do: false

  @doc "Checks a generic action: `{:ok, action}` (never changed) or `{:error, error}`."
  def compile_action(dsl, resource, %{type: :action, run: {module, opts}} = action)
      when is_map_key(@actions, module) do
    kind = Map.fetch!(@actions, module)
    name = Keyword.get(opts, :argument, Plan.Fields.option(kind))

    result =
      cond do
        (unknown = Keyword.keys(opts) -- Changes.Run.generic_options()) != [] ->
          {:error,
           "unknown options #{inspect(unknown)}; the options are " <>
             inspect(Changes.Run.generic_options())}

        action.returns == nil ->
          {:error,
           "the action must declare a return type, for example " <>
             "{:array, AshTigerBeetle.CreateTransferResult}"}

        true ->
          Plan.Compile.compile(kind, {:argument, name}, &DslState.type(dsl, action, &1))
      end

    case result do
      {:ok, _plan} ->
        {:ok, action}

      {:error, message} ->
        {:error, DslState.action_error(resource, action, "#{inspect(module)}: #{message}")}
    end
  end

  def compile_action(_dsl, resource, %{type: :action, run: {module, opts}} = action)
      when is_map_key(@reads, module) do
    op = Map.fetch!(@reads, module)

    case check_read(op, opts, action) do
      :ok ->
        {:ok, action}

      {:error, message} ->
        {:error, DslState.action_error(resource, action, "#{inspect(module)}: #{message}")}
    end
  end

  # A read action: its options, a return type, every argument that TigerBeetle needs for
  # any result, and the type of each argument that has the name of a field. An argument
  # with another name is the app's own (for a preparation or a policy, for example): the
  # run step does not read it, and the Fields verifier warns when its name looks like a
  # field with a typo.
  defp check_read(op, opts, action) do
    {allowed, required} = Reads.arguments(op)
    names = Enum.map(action.arguments, & &1.name)

    with :ok <- check_read_options(op, opts) do
      cond do
        action.returns == nil ->
          {:error, "the action must declare a return type, for example #{example(op)}"}

        (missing = required -- names) != [] ->
          {:error,
           "the action needs the arguments #{inspect(missing)}: without them TigerBeetle " <>
             "returns nothing"}

        true ->
          Enum.find_value(action.arguments, :ok, &argument_type_error(&1, allowed))
      end
    end
  end

  defp check_read_options(op, opts) do
    options = Reads.options(op)

    cond do
      (unknown = Keyword.keys(opts) -- options) != [] ->
        {:error, "unknown options #{inspect(unknown)}; " <> options_text(options)}

      Keyword.has_key?(opts, :check_empty) and not is_boolean(opts[:check_empty]) ->
        {:error, "the option :check_empty must be true or false"}

      true ->
        :ok
    end
  end

  defp options_text([]), do: "the action takes no options"
  defp options_text(options), do: "the options are #{inspect(options)}"

  # `{:error, message}` when an argument with the name of a field has a type that does not
  # fit the field, else nil.
  defp argument_type_error(argument, allowed) do
    expected = Keyword.get(allowed, argument.name)

    if expected != nil and not fits?(argument.type, expected),
      do:
        {:error,
         "the argument #{inspect(argument.name)} has the type #{inspect(argument.type)}; " <>
           "it needs #{inspect(expected)}, an Ash.Type.NewType of it" <>
           if(expected == {:array, Ash.Type.Atom},
             do: ", or an array of an Ash.Type.Enum",
             else: ""
           )}
  end

  # The argument type is the field's type, a NewType of it (a typed code, for example), or
  # for an atom an Ash.Type.Enum (a flags enum, for example). The run step still checks
  # each value before the send.
  defp fits?(type, type), do: true
  defp fits?({:array, type}, {:array, expected}), do: fits?(type, expected)

  defp fits?(type, expected) when is_atom(type) do
    case Code.ensure_compiled(type) do
      {:module, type} ->
        cond do
          NewType.new_type?(type) ->
            type |> NewType.subtype_of() |> Ash.Type.get_type() |> fits?(expected)

          expected == Ash.Type.Atom ->
            Spark.implements_behaviour?(type, Ash.Type.Enum)

          true ->
            false
        end

      _ ->
        false
    end
  end

  defp fits?(_type, _expected), do: false

  defp example(op) when op in [:lookup_accounts, :query_accounts],
    do: "{:array, AshTigerBeetle.Account}"

  defp example(op) when op in [:lookup_transfers, :query_transfers, :get_account_transfers],
    do: "{:array, AshTigerBeetle.Transfer}"

  defp example(:get_account_balances), do: "{:array, AshTigerBeetle.AccountBalance}"
end
