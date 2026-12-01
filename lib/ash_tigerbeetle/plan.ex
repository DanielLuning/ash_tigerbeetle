defmodule AshTigerBeetle.Plan do
  @moduledoc false
  # The field plan of an Account or Transfer change (design.md section 4.2; section 9,
  # item 13). `compile/3` runs in the extension's transformer, once, when the resource
  # compiles: it validates every field source and stores the plan in the change's options in
  # the DSL state. `build/3` runs for each action call and only reads the plan.
  #
  # A plan is a keyword list (not a struct), so Ash's template filling walks into it:
  #
  #     [kind: :transfer, events: [[{field, source}, ...], ...]]  (static specs)
  #     [kind: :transfer, list: argument_name]                    (a list argument)
  #
  # with source one of `{:argument, name}`, `{:attribute, name}`, `{:constant, value}`,
  # `{:function, fun}`. A constant can be an Ash template (`arg/1`, `context/1`); Ash fills
  # it before the change runs.

  alias AshTigerBeetle.Type

  @u16 Bitwise.bsl(1, 16) - 1
  @u32 Bitwise.bsl(1, 32) - 1
  @u64 Bitwise.bsl(1, 64) - 1

  @account_fields [
    id: :id,
    debits_pending: :amount,
    debits_posted: :amount,
    credits_pending: :amount,
    credits_posted: :amount,
    user_data_128: :id,
    user_data_64: {:uint, @u64},
    user_data_32: {:uint, @u32},
    ledger: {:uint, @u32},
    code: {:uint, @u16},
    flags: :flags,
    timestamp: {:uint, @u64}
  ]

  @transfer_fields [
    id: :id,
    debit_account_id: :id,
    credit_account_id: :id,
    amount: :amount,
    pending_id: :id,
    user_data_128: :id,
    user_data_64: {:uint, @u64},
    user_data_32: {:uint, @u32},
    timeout: {:uint, @u32},
    ledger: {:uint, @u32},
    code: {:uint, @u16},
    flags: :flags,
    timestamp: {:uint, @u64}
  ]

  @account_flags [
    :linked,
    :debits_must_not_exceed_credits,
    :credits_must_not_exceed_debits,
    :history,
    :imported,
    :closed
  ]

  @transfer_flags [
    :linked,
    :pending,
    :post_pending_transfer,
    :void_pending_transfer,
    :balancing_debit,
    :balancing_credit,
    :closing_debit,
    :closing_credit,
    :imported
  ]

  def fields(:account), do: @account_fields
  def fields(:transfer), do: @transfer_fields

  def flag_names(:account), do: @account_flags
  def flag_names(:transfer), do: @transfer_flags

  @doc "The change option that holds the event list."
  def option(:account), do: :accounts
  def option(:transfer), do: :transfers

  ## Compile time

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
      {:ok, events} -> {:ok, [kind: kind, events: Enum.reverse(events)]}
      error -> error
    end
  end

  # A list argument of typed structs (design.md section 4.1, item 4). It is the whole option:
  # static specs and a list argument do not mix in one change (Daniel, research-6je.2.1).
  def compile(kind, {:argument, name}, lookup) when is_atom(name) do
    expected = {:array, struct_type(kind)}

    case lookup.({:argument, name}) do
      :error ->
        {:error, "the action has no argument #{inspect(name)}"}

      {:ok, ^expected} ->
        {:ok, [kind: kind, list: name]}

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

  # The fields a `defaults` option may set (research-6je.33, Daniel 2026-12-01): ledger,
  # code, the two account ids and the user data. id, amount, flags, pending_id and timeout
  # stay on each spec. Fields named in neither list (timestamp, the Account balances) are
  # refused too: a later change can allow them, a later refusal would break resources.
  @default_fields [
    account: [:ledger, :code, :user_data_128, :user_data_64, :user_data_32],
    transfer: [
      :debit_account_id,
      :credit_account_id,
      :ledger,
      :code,
      :user_data_128,
      :user_data_64,
      :user_data_32
    ]
  ]

  @doc "The fields a `defaults` option may set."
  def default_fields(kind), do: Keyword.fetch!(@default_fields, kind)

  @doc """
  Applies the `defaults` option of a change to its static specs, before `compile/3`
  (research-6je.33). Each spec keeps its own fields, in its order, and takes the defaults it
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

  @doc "The typed struct of a kind."
  def struct_type(:account), do: AshTigerBeetle.Account
  def struct_type(:transfer), do: AshTigerBeetle.Transfer

  defp compile_event(kind, spec, lookup) do
    known = fields(kind)

    cond do
      match?({:argument, _}, spec) ->
        {:error,
         "a list argument is the whole option (#{option(kind)}: {:argument, name}); " <>
           "it does not mix with static specs, and an action takes one Transfer change. Put the static events in the list, or send them from another action."}

      not Keyword.keyword?(spec) ->
        {:error, "expected a keyword list of #{kind} fields, got: #{inspect(spec)}"}

      (unknown = Keyword.keys(spec) -- Keyword.keys(known)) != [] ->
        {:error,
         "unknown #{kind} field(s) #{inspect(unknown)}; the fields are " <>
           inspect(Keyword.keys(known))}

      not Keyword.has_key?(spec, :id) ->
        {:error, "the id field needs a source; the extension never generates an id (ADR 0004)"}

      # TigerBeetle accepts amount 0, so a missing amount would move no money silently
      # (Daniel, research-6je.2.5).
      kind == :transfer and Keyword.get(spec, :amount) == nil ->
        {:error, "the amount field needs a source; write amount: 0 to send an amount of 0"}

      true ->
        Enum.reduce_while(spec, {:ok, []}, fn {field, value}, {:ok, acc} ->
          case compile_source(kind, field, known[field], value, lookup) do
            {:ok, source} -> {:cont, {:ok, [{field, source} | acc]}}
            {:error, message} -> {:halt, {:error, "#{field}: #{message}"}}
          end
        end)
        |> case do
          {:ok, event} -> {:ok, Enum.reverse(event)}
          error -> error
        end
    end
  end

  defp compile_source(_kind, field, type, {:attribute, name} = source, lookup)
       when is_atom(name) do
    case lookup.(source) do
      :error ->
        {:error, "the resource has no attribute #{inspect(name)}"}

      {:ok, ash_type} ->
        if type == :id and ash_type != Type.ID,
          do:
            {:error,
             "attribute #{inspect(name)} must have the type AshTigerBeetle.Type.ID " <>
               "to supply #{field}, got: #{inspect(ash_type)}"},
          else: {:ok, source}
    end
  end

  defp compile_source(_kind, _field, _type, {:argument, name} = source, lookup)
       when is_atom(name) do
    case lookup.(source) do
      :error -> {:error, "the action has no argument #{inspect(name)}"}
      {:ok, _type} -> {:ok, source}
    end
  end

  defp compile_source(_kind, _field, _type, fun, _lookup) when is_function(fun, 2),
    do: {:ok, {:function, fun}}

  defp compile_source(_kind, _field, _type, fun, _lookup) when is_function(fun),
    do: {:error, "a function source takes two arguments, the changeset and the record"}

  defp compile_source(kind, _field, type, value, _lookup) do
    if template?(value) do
      {:ok, {:constant, value}}
    else
      case convert(kind, type, value) do
        {:ok, _} -> {:ok, {:constant, value}}
        {:error, message} -> {:error, message}
      end
    end
  end

  @doc "True for an Ash template value (`arg/1`, `context/1`, `actor/1`, `tenant/0`)."
  def template?(value) do
    case value do
      {:_arg, _} -> true
      {:_context, _} -> true
      {:_actor, _} -> true
      {:_tenant} -> true
      :_tenant -> true
      _ -> false
    end
  end

  ## Run time

  @doc """
  Builds the tigerbeetlex structs of one action call. Returns `{:ok, events}`, where each
  event is `{struct, sources, path}`, or `{:error, errors}`. `sources` maps a TigerBeetle
  field to its Ash field name or nil; `path` is `[]` for a static spec and
  `[argument, index]` for an element of a list argument.
  """
  def build([kind: kind, list: name], changeset, _record),
    do: build_list(kind, name, Ash.Changeset.get_argument(changeset, name))

  def build([kind: kind, events: plan_events], changeset, record),
    do: build_static(kind, plan_events, changeset, record)

  @doc """
  Builds the events of a list argument `name` (a changeset's or a generic action's). Each
  element must be the kind's typed struct, so the struct's checks ran (unknown keys, the
  required `id` and `amount`). `nil` is an empty list.
  """
  def build_list(kind, name, items) do
    known = fields(kind)
    struct_type = struct_type(kind)
    # The same for every element: built once, shared by all events (S3.5: one map per
    # event was garbage at large N).
    sources = Map.new(known, fn {field, _type} -> {field, field} end)

    {events, errors} =
      (items || [])
      |> Enum.with_index()
      |> Enum.reduce({[], []}, fn {item, index}, {events, errors} ->
        path = [name, index]

        {values, errs} =
          if is_struct(item, struct_type),
            do: convert_item(kind, known, item, path),
            else: {%{}, [not_a_struct_error(struct_type, item, path)]}

        event = {struct!(struct_module(kind), values), sources, path}
        {[event | events], Enum.reverse(errs) ++ errors}
      end)

    case errors do
      [] -> {:ok, Enum.reverse(events)}
      errors -> {:error, Enum.reverse(errors)}
    end
  end

  defp not_a_struct_error(struct_type, item, [name, _index] = path) do
    Ash.Error.Changes.InvalidArgument.exception(
      field: name,
      path: path,
      message:
        "each element must be #{inspect(struct_type)}, got: #{inspect(item)}; give the " <>
          "argument the type {:array, #{inspect(struct_type)}}"
    )
  end

  defp convert_item(kind, known, item, path) do
    Enum.reduce(known, {%{}, []}, fn {field, type}, {values, errs} ->
      raw = Map.get(item, field)

      # The struct requires amount; code that skips Ash's cast still gets no silent 0
      # (research-6je.2.5).
      converted =
        if kind == :transfer and field == :amount and raw == nil,
          do: {:error, "has no value; give 0 to send an amount of 0"},
          else: convert(kind, type, raw)

      case converted do
        {:ok, converted} ->
          {Map.put(values, field, converted), errs}

        {:error, message} ->
          error =
            Ash.Error.Changes.InvalidAttribute.exception(
              field: field,
              path: path,
              message: "cannot supply the TigerBeetle field #{field}: #{message}"
            )

          {values, [error | errs]}
      end
    end)
  end

  defp build_static(kind, plan_events, changeset, record) do
    known = fields(kind)

    {events, errors} =
      Enum.reduce(plan_events, {[], []}, fn event, {events, errors} ->
        {values, sources, errs} =
          Enum.reduce(event, {%{}, %{}, []}, fn {field, source}, {values, sources, errs} ->
            case value(source, changeset, record, field) do
              # An amount source that gives nil is an error, not 0 (research-6je.2.5).
              {:ok, nil} when kind == :transfer and field == :amount ->
                message = "has no value; give 0 to send an amount of 0"
                {values, sources, [input_error(source, field, message) | errs]}

              {:ok, raw} ->
                case convert(kind, known[field], raw) do
                  {:ok, converted} ->
                    {Map.put(values, field, converted), Map.put(sources, field, input(source)),
                     errs}

                  {:error, message} ->
                    {values, sources, [input_error(source, field, message) | errs]}
                end

              {:error, error} ->
                {values, sources, [error | errs]}
            end
          end)

        struct = struct!(struct_module(kind), values)
        {[{struct, sources, []} | events], Enum.reverse(errs) ++ errors}
      end)

    case errors do
      [] -> {:ok, Enum.reverse(events)}
      errors -> {:error, Enum.reverse(errors)}
    end
  end

  defp struct_module(:account), do: TigerBeetlex.Account
  defp struct_module(:transfer), do: TigerBeetlex.Transfer

  defp input({:argument, name}), do: name
  defp input({:attribute, name}), do: name
  defp input(_), do: nil

  defp value({:argument, name}, changeset, _record, _field),
    do: {:ok, Ash.Changeset.get_argument(changeset, name)}

  # An attribute with no value is an explicit error, never a silent zero (section 4.2, item 4).
  defp value({:attribute, name}, _changeset, record, field) do
    case Map.get(record, name) do
      nil ->
        {:error,
         Ash.Error.Changes.InvalidAttribute.exception(
           field: name,
           message: "has no value, but supplies the TigerBeetle field #{field}"
         )}

      value ->
        {:ok, value}
    end
  end

  defp value({:constant, value}, _changeset, _record, _field), do: {:ok, value}

  defp value({:function, fun}, changeset, record, _field), do: {:ok, fun.(changeset, record)}

  defp input_error({:argument, name}, field, message),
    do:
      Ash.Error.Changes.InvalidArgument.exception(
        field: name,
        message: "cannot supply the TigerBeetle field #{field}: #{message}"
      )

  defp input_error({:attribute, name}, field, message),
    do:
      Ash.Error.Changes.InvalidAttribute.exception(
        field: name,
        message: "cannot supply the TigerBeetle field #{field}: #{message}"
      )

  defp input_error(_source, field, message),
    do:
      Ash.Error.Changes.InvalidChanges.exception(
        message: "the TigerBeetle field #{field}: #{message}"
      )

  @doc false
  # nil is 0 (no flags for flags), as TigerBeetle reads a missing field (section 4.3.1, item 6).
  def convert(_kind, :id, nil), do: {:ok, <<0::128>>}

  # A UUID string decodes straight to wire bytes; the check is the same as the cast's
  # (S3.5: the cast, then a second parse in to_wire, was part of the per-event cost).
  def convert(_kind, :id, <<_::binary-size(36)>> = value) do
    case Type.ID.string_to_wire(value) do
      {:ok, wire} -> {:ok, wire}
      :error -> {:error, "expected an id (a UUID string or an integer), got: #{inspect(value)}"}
    end
  end

  def convert(_kind, :id, value) do
    case Ash.Type.cast_input(Type.ID, value, []) do
      {:ok, id} when is_binary(id) -> {:ok, Type.ID.to_wire(id)}
      _ -> {:error, "expected an id (a UUID string or an integer), got: #{inspect(value)}"}
    end
  end

  def convert(_kind, :amount, nil), do: {:ok, 0}

  def convert(_kind, :amount, value) do
    case Ash.Type.cast_input(Type.Amount, value, []) do
      {:ok, int} when is_integer(int) -> {:ok, int}
      _ -> {:error, "expected an amount from 0 to 2^128 - 1, got: #{inspect(value)}"}
    end
  end

  def convert(_kind, {:uint, _max}, nil), do: {:ok, 0}

  def convert(_kind, {:uint, max}, value) when is_integer(value) and value >= 0 and value <= max,
    do: {:ok, value}

  def convert(_kind, {:uint, max}, value),
    do: {:error, "expected an integer from 0 to #{max}, got: #{inspect(value)}"}

  def convert(kind, :flags, nil), do: convert(kind, :flags, [])

  def convert(kind, :flags, flags) when is_list(flags) do
    names = flag_names(kind)

    case Enum.reject(flags, &(&1 in names)) do
      [] ->
        module =
          if kind == :account, do: TigerBeetlex.AccountFlags, else: TigerBeetlex.TransferFlags

        {:ok, struct!(module, Map.new(flags, &{&1, true}))}

      unknown ->
        {:error, "unknown #{kind} flag(s) #{inspect(unknown)}; the flags are #{inspect(names)}"}
    end
  end

  def convert(_kind, :flags, other),
    do: {:error, "expected a list of flag atoms, got: #{inspect(other)}"}
end
