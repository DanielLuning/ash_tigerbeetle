defmodule AshTigerBeetle.Plan.Compile do
  @moduledoc false
  # The compile-time step of a plan. It runs in the transformer of the extension, one time
  # for each change, when the resource compiles: it checks every field source and returns
  # the plan. The run step only reads the plan.

  import AshTigerBeetle.Plan.Fields,
    only: [
      convert: 3,
      default_fields: 1,
      fields: 1,
      option: 1,
      struct_type: 1,
      template?: 1
    ]

  alias AshTigerBeetle.{Plan, Type}
  alias AshTigerBeetle.Type.Named

  @doc """
  Validates the event specs of one change and returns `{:ok, plan}` or `{:error, message}`.
  `lookup` answers `{:attribute, name}` and `{:argument, name}` with the Ash type, or
  `:error` when the resource or action has no such input.
  """
  def compile(kind, specs, lookup) when is_list(specs) and specs != [] do
    specs
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, []}, fn {spec, index}, {:ok, acc} ->
      case compile_event(kind, spec, lookup) do
        {:ok, event} -> {:cont, {:ok, [event | acc]}}
        {:error, message} -> {:halt, {:error, "#{option(kind)}[#{index}]: #{message}"}}
      end
    end)
    |> case do
      {:ok, events} -> {:ok, Plan.static(kind, Enum.reverse(events))}
      error -> error
    end
  end

  # A list argument of typed structs. It is the whole option: static specs and a list
  # argument do not mix in one change, so each change has one source for its events.
  def compile(kind, {:argument, name}, lookup) when is_atom(name) do
    expected = {:array, struct_type(kind)}

    case lookup.({:argument, name}) do
      :error ->
        {:error, "the action has no argument #{inspect(name)}"}

      {:ok, ^expected} ->
        {:ok, Plan.list(kind, name)}

      {:ok, other} ->
        {:error,
         "argument #{inspect(name)} must have the type #{inspect(expected)}, got: #{inspect(other)}"}
    end
  end

  def compile(kind, _specs, _lookup),
    do:
      {:error,
       "#{inspect(option(kind))} must be a non-empty list of #{kind} specs, or " <>
         "{:argument, name} for an argument of type {:array, #{inspect(struct_type(kind))}}"}

  @doc """
  Applies the `defaults` option of a change to its static specs, before `compile/3`.
  Each spec keeps its own fields, in its order, and takes the defaults it
  does not set. `nil` and `[]` are no defaults. Returns `{:ok, specs}` or
  `{:error, message}`. A spec that is not a keyword list stays as it is, for `compile/3` to
  refuse.
  """
  def apply_defaults(_kind, specs, defaults, _lookup) when defaults in [nil, []],
    do: {:ok, specs}

  def apply_defaults(kind, {:argument, _name}, _defaults, _lookup),
    do:
      {:error,
       "defaults: a list argument (#{option(kind)}: {:argument, name}) takes no defaults; " <>
         "set the fields on each element of the list"}

  def apply_defaults(kind, specs, defaults, lookup) do
    with :ok <- check_defaults(kind, defaults),
         :ok <- check_default_sources(kind, defaults, lookup) do
      {:ok, if(is_list(specs), do: Enum.map(specs, &merge_defaults(&1, defaults)), else: specs)}
    end
  end

  defp check_defaults(kind, defaults) do
    known = Keyword.keys(fields(kind))
    allowed = default_fields(kind)

    cond do
      not Keyword.keyword?(defaults) ->
        {:error, "defaults: expected a keyword list of #{kind} fields, got: #{inspect(defaults)}"}

      (unknown = defaults |> Keyword.keys() |> Enum.reject(&(&1 in known))) != [] ->
        {:error,
         "defaults: unknown #{kind} field(s) #{inspect(unknown)}; the fields that take a " <>
           "default are #{inspect(allowed)}"}

      (refused = Enum.find(Keyword.keys(defaults), &(&1 not in allowed))) != nil ->
        {:error,
         "defaults: #{refused} cannot have a default; set it on each spec. The fields that " <>
           "take a default are #{inspect(allowed)}"}

      (twice = Keyword.keys(defaults) -- Enum.uniq(Keyword.keys(defaults))) != [] ->
        {:error, "defaults: #{hd(twice)} is given more than once"}

      true ->
        :ok
    end
  end

  # The same source checks as a spec's fields, with errors that name defaults, not the
  # first spec that takes the value.
  defp check_default_sources(kind, defaults, lookup) do
    known = fields(kind)

    Enum.reduce_while(defaults, :ok, fn {field, value}, :ok ->
      case compile_source(kind, field, known[field], value, lookup) do
        {:ok, _source} -> {:cont, :ok}
        {:error, message} -> {:halt, {:error, "defaults: #{field}: #{message}"}}
      end
    end)
  end

  defp merge_defaults(spec, defaults) do
    if Keyword.keyword?(spec),
      do: spec ++ Keyword.drop(defaults, Keyword.keys(spec)),
      else: spec
  end

  # An attribute or an argument that has a name type (AshTigerBeetle.Type.Ledger, AccountCode
  # or TransferCode) holds a name, and the type gives the integer. The type must be the one of
  # the field: a Transfer code type for `ledger`, or for the `code` of an Account, is a mistake
  # that no integer check can see.
  defp name_type_error(kind, field, ash_type) when field in [:ledger, :code] do
    if Named.name_type?(ash_type) do
      expected = if field == :ledger, do: :ledger, else: code_kind(kind)

      if ash_type.kind() != expected,
        do:
          "has the type #{inspect(ash_type)}, a type of #{Named.label(ash_type.kind())} " <>
            "names; the field #{field} of #{kind_label(kind)} needs a type of " <>
            "#{Named.label(expected)} names, or an integer"
    end
  end

  defp name_type_error(_kind, _field, _ash_type), do: nil

  # `{:error, message}` when the attribute's type cannot supply the field, else nil.
  defp attribute_type_error(_kind, field, :id, name, ash_type) when ash_type != Type.ID do
    {:error,
     "attribute #{inspect(name)} must have the type AshTigerBeetle.Type.ID " <>
       "to supply #{field}, got: #{inspect(ash_type)}"}
  end

  defp attribute_type_error(kind, field, _type, name, ash_type) do
    case name_type_error(kind, field, ash_type) do
      nil -> nil
      message -> {:error, "attribute #{inspect(name)} #{message}"}
    end
  end

  defp code_kind(:account), do: :account_code
  defp code_kind(:transfer), do: :transfer_code

  defp kind_label(:account), do: "an Account"
  defp kind_label(:transfer), do: "a Transfer"

  defp compile_event(kind, spec, lookup) do
    known = fields(kind)

    with :ok <- check_spec(kind, spec, known),
         do: compile_fields(kind, spec, known, lookup)
  end

  # `:ok`, or `{:error, message}` for a spec that is not a keyword list of known fields with
  # the sources that every event needs.
  defp check_spec(kind, spec, known) do
    known_names = Keyword.keys(known)

    cond do
      match?({:argument, _}, spec) ->
        {:error,
         "a list argument is the whole option (#{option(kind)}: {:argument, name}); " <>
           "it does not mix with static specs, and an action takes one Transfer change. Put the static events in the list, or send them from another action."}

      not Keyword.keyword?(spec) ->
        {:error, "expected a keyword list of #{kind} fields, got: #{inspect(spec)}"}

      (unknown = Keyword.keys(spec) -- known_names) != [] ->
        {:error,
         "unknown #{kind} field(s) #{inspect(unknown)}; the fields are #{inspect(known_names)}"}

      not Keyword.has_key?(spec, :id) ->
        {:error,
         "the id field needs a source; the extension never generates an id, " <>
           "because a retry must send the same id"}

      # TigerBeetle accepts amount 0, so a missing amount would move no money silently.
      kind == :transfer and Keyword.get(spec, :amount) == nil ->
        {:error, "the amount field needs a source; write amount: 0 to send an amount of 0"}

      true ->
        :ok
    end
  end

  defp compile_fields(kind, spec, known, lookup) do
    spec
    |> Enum.reduce_while({:ok, []}, fn {field, value}, {:ok, acc} ->
      case compile_source(kind, field, known[field], value, lookup) do
        {:ok, source} -> {:cont, {:ok, [{field, source} | acc]}}
        {:error, message} -> {:halt, {:error, "#{field}: #{message}"}}
      end
    end)
    |> then(fn
      {:ok, event} -> {:ok, Enum.reverse(event)}
      error -> error
    end)
  end

  defp compile_source(kind, field, type, {:attribute, name} = source, lookup)
       when is_atom(name) do
    case lookup.(source) do
      :error ->
        {:error, "the resource has no attribute #{inspect(name)}"}

      {:ok, ash_type} ->
        attribute_type_error(kind, field, type, name, ash_type) || {:ok, source}
    end
  end

  defp compile_source(kind, field, _type, {:argument, name} = source, lookup)
       when is_atom(name) do
    case lookup.(source) do
      :error ->
        {:error, "the action has no argument #{inspect(name)}"}

      {:ok, ash_type} ->
        case name_type_error(kind, field, ash_type) do
          nil -> {:ok, source}
          message -> {:error, "argument #{inspect(name)} #{message}"}
        end
    end
  end

  defp compile_source(_kind, _field, _type, fun, _lookup) when is_function(fun, 2),
    do: {:ok, {:function, fun}}

  defp compile_source(_kind, _field, _type, fun, _lookup) when is_function(fun),
    do: {:error, "a function source takes two arguments, the changeset and the record"}

  # An argument has one form. The Ash template `arg/1` gives the same value as
  # `{:argument, name}`, so it is refused, and a reader finds every argument source in one
  # form. A refusal can become an acceptance later with no break; the opposite cannot.
  defp compile_source(_kind, _field, _type, {:_arg, name}, _lookup) do
    {:error,
     "arg(#{inspect(name)}) is an Ash template for an argument; " <>
       "write {:argument, #{inspect(name)}}"}
  end

  # The template `tenant/0` is refused for every field. Ash fills it with the tenant after
  # it converts the tenant for this resource (`Ash.ToTenant`), so one tenant can give
  # different values on different resources. A function reads the tenant that the caller
  # gave.
  defp compile_source(_kind, _field, _type, tenant, _lookup)
       when tenant in [:_tenant, {:_tenant}] do
    {:error,
     "tenant() is an Ash template, and it is not a source of a field; to read the tenant, " <>
       "write a function of the changeset and the record that returns changeset.tenant"}
  end

  # The other Ash templates (`actor/1`, `context/1`) have no second form. Ash fills them
  # before the change runs, so the value is checked at run time.
  defp compile_source(kind, field, type, value, _lookup) do
    cond do
      template?(value) ->
        {:ok, {:constant, value}}

      # A name written as an atom: the constant has no type to give its integer.
      field in [:ledger, :code] and is_atom(value) and value != nil ->
        {:error,
         "expected an integer, got: #{inspect(value)}. To use a name, write the call of its " <>
           "type: YourType.integer!(#{inspect(value)}), where YourType is your module made by " <>
           "AshTigerBeetle.Type.Ledger, AccountCode or TransferCode"}

      true ->
        case convert(kind, type, value) do
          {:ok, _} -> {:ok, {:constant, value}}
          {:error, message} -> {:error, message}
        end
    end
  end
end
