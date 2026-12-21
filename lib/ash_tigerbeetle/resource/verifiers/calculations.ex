defmodule AshTigerBeetle.Resource.Verifiers.Calculations do
  @moduledoc false
  # The warnings for the values that a load reads from TigerBeetle through a calculation.
  # Warnings only: a verifier error is a warning unless --warnings-as-errors. The checks:
  #   * an expression calculation over a field that runs in memory that is still filterable
  #     or sortable, or that holds an inline aggregate over one;
  #   * a `tigerbeetle_sum` (or other kind) declaration that reads no value from
  #     TigerBeetle, or whose `type` is not the type of its field.
  # One error, which Spark prints as a warning too: an Ash aggregate over a value that runs
  # in memory, which fails as SQL.

  use Spark.Dsl.Verifier

  alias Ash.Resource.Info
  alias AshTigerBeetle.Resource.Values
  alias Spark.Dsl.Verifier
  alias Spark.Error.DslError

  @impl true
  def verify(dsl) do
    resource = Verifier.get_persisted(dsl, :module)

    for {name, warning} <- calculation_warnings(dsl) do
      IO.warn("#{inspect(resource)} calculation #{inspect(name)}: #{warning}", [])
    end

    for {name, warning} <- aggregate_warnings(dsl) do
      IO.warn("#{inspect(resource)} aggregate #{inspect(name)}: #{warning}", [])
    end

    case aggregate_errors(dsl) do
      [] -> :ok
      errors -> {:error, errors}
    end
  end

  @doc false
  # The warnings for the expression calculations of this resource that run in memory, as
  # {name, message}. Such a calculation refers to a LookupAccount calculation or a
  # `tigerbeetle_sum` (or other kind) declaration, directly, through other expression
  # calculations, or through relationships to other resources. No data layer can filter or
  # sort by it: without `filterable? false` and `sortable? false`, a filter or a sort fails
  # with an unclear error. The compile step (`Compile.Calculations`) sets both on the calculations that
  # it builds; the user's own calculations stay as the user wrote them. A calculation with
  # an inline aggregate or exists over such a value fails on any load, so it gets that
  # warning instead.
  def calculation_warnings(dsl) do
    resource = Verifier.get_persisted(dsl, :module)
    graph = Values.graph(resource, dsl)
    in_memory = Values.in_memory(graph)

    for %{name: name, calculation: {Ash.Resource.Calculation.Expression, _}} = calc <-
          Info.calculations(dsl),
        {resource, name} in in_memory,
        warning = calculation_warning(calc, graph[{resource, name}], in_memory),
        do: {name, warning}
  end

  defp calculation_warning(calc, kind, in_memory) do
    inline =
      kind
      |> Values.inline()
      |> Enum.find(fn targets -> Enum.any?(targets, &(&1 in in_memory)) end)

    options = Enum.reject([:filterable?, :sortable?], &(Map.get(calc, &1) == false))

    cond do
      inline ->
        "an inline aggregate or exists in the expression reads a value that no data layer " <>
          "has (it comes from TigerBeetle), so it cannot run as SQL, and each load fails " <>
          "with an unclear error. Declare it in the aggregates section with " <>
          "`tigerbeetle_count`, `tigerbeetle_sum` (or the other kinds) and refer to that " <>
          "aggregate: it runs in memory"

      options != [] ->
        "the value comes from TigerBeetle, or from an aggregate that runs in memory, so no " <>
          "data layer can filter or sort by it, and a filter or a sort fails with an unclear " <>
          "error. Set #{Enum.map_join(options, " and ", &"`#{&1} false`")}, so that Ash " <>
          "refuses them with a clear error"

      true ->
        nil
    end
  end

  @doc false
  # The warnings for the `tigerbeetle_sum` (and other kind) declarations of this resource,
  # as {name, message}: a declaration that reads no value from TigerBeetle (a plain Ash
  # aggregate runs as SQL and can be filtered and sorted), and a declaration whose type is
  # not the type that Ash gives the aggregate of its field.
  def aggregate_warnings(dsl) do
    resource = Verifier.get_persisted(dsl, :module)
    graph = Values.graph(resource, dsl)
    in_memory = Values.in_memory(graph)

    for %{
          name: name,
          type: type,
          calculation: {AshTigerBeetle.Calculations.Aggregate, opts}
        } <-
          Info.calculations(dsl),
        warning <- [
          reads_no_value(resource, dsl, opts, graph[{resource, name}], in_memory),
          type_mismatch(resource, dsl, opts, type)
        ],
        warning != nil,
        do: {name, warning}
  end

  # A related resource that is not available gives no reads, so it gives no warning.
  defp reads_no_value(resource, dsl, opts, node, in_memory) do
    kind = opts[:kind]
    ctx = %{start: resource, source: dsl}

    if is_nil(Values.follow(resource, dsl, opts[:relationship_path], ctx)) or
         Enum.any?(Values.aggregate_reads(node), &(&1 in in_memory)) do
      nil
    else
      "the aggregate reads no value from TigerBeetle, so it can run as SQL. Write " <>
        "`#{kind}` instead of `tigerbeetle_#{kind}`: a SQL aggregate is faster and can be " <>
        "filtered and sorted"
    end
  end

  defp type_mismatch(resource, dsl, opts, type) do
    with {:ok, field_type, field_constraints} <- field_type(resource, dsl, opts),
         {:ok, expected, _} <-
           Ash.Query.Aggregate.kind_to_type(opts[:kind], field_type, field_constraints),
         false <- Ash.Type.get_type(expected) == Ash.Type.get_type(type) do
      "the aggregate has the type #{inspect(type)}, " <>
        "but Ash gives a #{opts[:kind]} of #{inspect(opts[:field])} the type " <>
        "#{inspect(expected)}. Set `type #{inspect(field_type)}`"
    else
      _ -> nil
    end
  end

  # The type of the field that an aggregate reads, as {:ok, type, constraints}, or nil.
  defp field_type(resource, dsl, opts) do
    with field when is_atom(field) and not is_nil(field) <- opts[:field],
         {destination, source} <-
           Values.follow(resource, dsl, opts[:relationship_path], %{
             start: resource,
             source: dsl
           }),
         %{} = entity <- Info.field(source, field) do
      entity_type(destination, entity)
    else
      _ -> nil
    end
  end

  defp entity_type(destination, %Ash.Resource.Aggregate{} = aggregate) do
    case Info.aggregate_type(destination, aggregate) do
      {:ok, type} -> {:ok, type, aggregate.constraints || []}
      _ -> nil
    end
  end

  defp entity_type(_destination, %{type: type} = entity),
    do: {:ok, type, Map.get(entity, :constraints) || []}

  @doc false
  # The errors for the Ash aggregates of this resource that read a value that runs in
  # memory. Such an aggregate runs as SQL, and the database does not have the value, so
  # each load fails with an unclear error. Spark prints a verifier error as a warning, so
  # the build stops only with --warnings-as-errors.
  def aggregate_errors(dsl) do
    resource = Verifier.get_persisted(dsl, :module)
    in_memory = resource |> Values.graph(dsl) |> Values.in_memory()

    for %{name: name, kind: kind} = aggregate <- Info.aggregates(dsl),
        {resource, name} in in_memory do
      type =
        case {kind in [:sum, :min, :max, :first, :list],
              field_type(resource, dsl, Map.from_struct(aggregate))} do
          {false, _} -> ""
          {true, {:ok, type, _}} -> ", with `type: #{inspect(type)}`"
          {true, nil} -> ", with the type of the field as `type`"
        end

      DslError.exception(
        module: resource,
        path: [:aggregates, name],
        message:
          "the aggregate reads a value that no data layer has (it comes from TigerBeetle), " <>
            "so it cannot run as SQL, and each load fails with an unclear error. Write " <>
            "`tigerbeetle_#{kind}` instead of `#{kind}`#{type}: it runs in memory"
      )
    end
  end
end
