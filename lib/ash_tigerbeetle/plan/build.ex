defmodule AshTigerBeetle.Plan.Build do
  @moduledoc false
  # The run-time step of a plan. It runs for each action call: it reads the value of every
  # field from its source and builds the tigerbeetlex structs of the request.

  import AshTigerBeetle.Plan.Fields,
    only: [convert: 3, fields: 1, struct_module: 1, struct_type: 1]

  alias AshTigerBeetle.Plan
  alias AshTigerBeetle.Type.Named

  @doc """
  Builds the tigerbeetlex structs of one action call. Returns `{:ok, events}`, where each
  event is `{struct, sources, path}`, or `{:error, errors}`. `sources` maps a TigerBeetle
  field to its Ash field name or nil; `path` is `[]` for a static spec and
  `[argument, index]` for an element of a list argument.
  """
  def build(%Plan{kind: kind, events: nil, list: name}, changeset, _record),
    do: build_list(kind, name, Ash.Changeset.get_argument(changeset, name))

  def build(%Plan{kind: kind, events: plan_events}, changeset, record)
      when is_list(plan_events),
      do: build_static(kind, plan_events, changeset, record)

  @doc """
  Builds the events of a list argument `name` (a changeset's or a generic action's). Each
  element must be the kind's typed struct, so the struct's checks ran (unknown keys, the
  required `id` and `amount`). `nil` is an empty list.
  """
  def build_list(kind, name, items) do
    known = fields(kind)
    struct_type = struct_type(kind)
    # The same for every element: built once, shared by all events (one map for each
    # event was measured as garbage at a large count).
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

      # The struct requires amount; code that skips Ash's cast still gets no silent 0:
      # TigerBeetle accepts amount 0, so a missing amount would move no money silently.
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
              # An amount source that gives nil is an error, not 0: TigerBeetle accepts amount 0.
              {:ok, nil} when kind == :transfer and field == :amount ->
                message = "has no value; give 0 to send an amount of 0"
                {values, sources, [input_error(source, field, message) | errs]}

              {:ok, raw} ->
                with {:ok, raw} <- name_to_integer(raw, field, source, changeset),
                     {:ok, converted} <- convert(kind, known[field], raw) do
                  {Map.put(values, field, converted), Map.put(sources, field, input(source)),
                   errs}
                else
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

  # An attribute or an argument that has a name type holds a name (`:eur`), and the type gives
  # the integer. This runs only for an atom, so an integer costs nothing. A name from a
  # constant or a function has no type here: the constant is written with `integer!/1`
  # (it is an integer by now), and a function returns an integer.
  defp name_to_integer(name, field, source, changeset)
       when is_atom(name) and name != nil and field in [:ledger, :code] do
    case source_type(source, changeset) do
      type when type != nil ->
        if Named.name_type?(type) do
          case type.fetch_integer(name) do
            {:ok, integer} ->
              {:ok, integer}

            :error ->
              {:error, "unknown name #{inspect(name)}; the names are #{inspect(type.names())}"}
          end
        else
          {:ok, name}
        end

      nil ->
        {:error,
         "expected an integer, got: #{inspect(name)}. A name works as the value of an " <>
           "attribute or an argument that has a name type (AshTigerBeetle.Type.Ledger, " <>
           "AccountCode or TransferCode). In a constant or a function, write " <>
           "MyApp.Type.integer!(#{inspect(name)})"}
    end
  end

  defp name_to_integer(raw, _field, _source, _changeset), do: {:ok, raw}

  defp source_type({:attribute, name}, changeset) do
    case Ash.Resource.Info.attribute(changeset.resource, name) do
      nil -> nil
      attribute -> attribute.type
    end
  end

  defp source_type({:argument, name}, changeset) do
    case Enum.find(changeset.action.arguments, &(&1.name == name)) do
      nil -> nil
      argument -> argument.type
    end
  end

  defp source_type(_source, _changeset), do: nil

  defp input({:argument, name}), do: name
  defp input({:attribute, name}), do: name
  defp input(_), do: nil

  defp value({:argument, name}, changeset, _record, _field),
    do: {:ok, Ash.Changeset.get_argument(changeset, name)}

  # An attribute with no value is an explicit error, never a silent zero.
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
end
