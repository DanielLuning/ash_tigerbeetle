defmodule AshTigerBeetle.Resource.Compile.Calculations do
  @moduledoc false
  # The values that a load reads from TigerBeetle through a calculation: the Account
  # calculation (`AshTigerBeetle.Calculations.LookupAccount`) and the `tigerbeetle_*`
  # aggregates. This part of the compile step
  #
  #   * checks that the Account calculation names an attribute with the id type, and makes
  #     the calculation not filterable and not sortable;
  #   * changes each `tigerbeetle_sum` (and the other kinds) into a calculation with the
  #     same name, which computes the value in memory.
  #
  # The transformer `Transformers.Compile` calls it, and the verifier of the same name checks
  # the declarations after the compile.

  alias AshTigerBeetle.Resource.{DslState, Values}
  alias Spark.Dsl.Transformer
  alias Spark.Error.DslError

  # An aggregate that reads a value from TigerBeetle cannot run as SQL: the database does
  # not have the value. The app declares such an aggregate with `tigerbeetle_sum` (and the
  # other kinds), which builds an Ash aggregate marked by its `implementation`. Each marked
  # aggregate becomes the aggregate calculation, with the same name, kind and options, which
  # computes the value in memory. The declaration gives the type, so the transformer does
  # not wait for the related resource to compile. The Fields verifier checks the
  # declarations after the compile.
  @doc "Changes each marked aggregate into a calculation: `{:ok, dsl}` or `{:error, error}`."
  def compile_aggregates(dsl, resource) do
    dsl
    |> Transformer.get_entities([:aggregates])
    |> Enum.filter(&(&1.implementation == AshTigerBeetle.Calculations.Aggregate))
    |> Enum.reduce_while({:ok, dsl}, fn aggregate, {:ok, dsl} ->
      case aggregate_calculation(resource, aggregate) do
        {:ok, calculation} ->
          {:cont,
           {:ok,
            dsl
            |> Transformer.remove_entity([:aggregates], &(&1.name == aggregate.name))
            |> Transformer.add_entity([:calculations], calculation)}}

        {:error, message} ->
          {:halt,
           {:error,
            DslError.exception(
              module: resource,
              path: [:aggregates, aggregate.name],
              message: message
            )}}
      end
    end)
  end

  defp aggregate_calculation(_resource, %{related?: false}),
    do:
      {:error,
       "an aggregate over a resource with no relationship is not supported in memory: " <>
         "aggregate over a relationship"}

  defp aggregate_calculation(resource, aggregate) do
    # An avg is a float whatever the field type, but Ash asks for a field type.
    field_type = if aggregate.kind == :avg, do: :float, else: aggregate.type

    with {:ok, type, constraints} <-
           Ash.Query.Aggregate.kind_to_type(
             aggregate.kind,
             field_type,
             aggregate.constraints || []
           ) do
      Transformer.build_entity(
        Ash.Resource.Dsl,
        [:calculations],
        :calculate,
        Enum.reject(
          [
            name: aggregate.name,
            type: type,
            constraints: constraints,
            description: aggregate.description,
            public?: aggregate.public?,
            sensitive?: aggregate.sensitive?,
            # A calculation loads its relationships without the related read policies
            # unless it has authorize? true; an aggregate applies them unless it has
            # authorize? false.
            authorize?: aggregate.authorize?,
            filterable?: false,
            sortable?: false,
            calculation:
              {AshTigerBeetle.Calculations.Aggregate,
               name: aggregate.name,
               resource: resource,
               kind: aggregate.kind,
               relationship_path: aggregate.relationship_path,
               field: aggregate.field,
               filter: Values.empty_to_nil(aggregate.filter),
               sort: aggregate.sort,
               uniq?: aggregate.uniq?,
               include_nil?: aggregate.include_nil?,
               default: aggregate.default,
               read_action: aggregate.read_action,
               authorize?: aggregate.authorize?,
               multitenancy: aggregate.multitenancy,
               join_filters: Values.join_filters(aggregate.join_filters)}
          ],
          &is_nil(elem(&1, 1))
        )
      )
      |> case do
        {:ok, calculation} -> {:ok, calculation}
        {:error, error} -> {:error, Exception.message(error)}
      end
    end
  end

  # Each LookupAccount calculation names an attribute of this resource with the id type.
  # Its value comes from TigerBeetle, so no data layer can filter or sort by it: the
  # calculation is made not filterable and not sortable, and Ash refuses a filter or a
  # sort with a clear error. Without this, AshPostgres fails with an unclear error.
  @doc "Checks each Account calculation and makes it not filterable and not sortable."
  def compile_calculations(dsl, resource) do
    dsl
    |> Transformer.get_entities([:calculations])
    |> Enum.reduce_while({:ok, dsl}, fn
      %{name: name, calculation: {AshTigerBeetle.Calculations.LookupAccount, opts}} = calc,
      {:ok, dsl} ->
        case check_account_id(dsl, opts[:account_id]) do
          :ok ->
            new = %{calc | filterable?: false, sortable?: false}

            {:cont,
             {:ok, Transformer.replace_entity(dsl, [:calculations], new, &(&1.name == name))}}

          {:error, message} ->
            {:halt,
             {:error,
              DslError.exception(
                module: resource,
                path: [:calculations, name],
                message: "AshTigerBeetle.Calculations.LookupAccount: #{message}"
              )}}
        end

      _other, acc ->
        {:cont, acc}
    end)
  end

  defp check_account_id(_dsl, name) when not is_atom(name) or is_nil(name),
    do: {:error, "the option :account_id must name the attribute that holds the Account id"}

  defp check_account_id(dsl, name) do
    case DslState.type(dsl, nil, {:attribute, name}) do
      {:ok, AshTigerBeetle.Type.ID} ->
        :ok

      {:ok, type} ->
        {:error,
         "account_id: the attribute #{inspect(name)} has the type #{inspect(type)}; an Account " <>
           "id needs AshTigerBeetle.Type.ID (for example `tigerbeetle_id #{inspect(name)}`)"}

      :error ->
        {:error, "account_id: the resource has no attribute #{inspect(name)}"}
    end
  end
end
