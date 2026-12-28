defmodule AshTigerBeetle.Calculations.Aggregate do
  @moduledoc false
  # The calculation that a `tigerbeetle_sum` (or other kind) declaration becomes: an
  # aggregate that reads a value from TigerBeetle. The data layer runs an aggregate as SQL,
  # and the database does not have the value, so the compile step (`Compile.Calculations`)
  # changes each declaration into this calculation, with the same name, kind and options.
  #
  # It loads the related rows with the value (one lookup for all rows of a read), then
  # applies the join filters, the filter and the sort in memory, and computes the value as
  # Ash computes an aggregate. The filter can use a value from TigerBeetle. Each load reads
  # every related row into memory: the cost grows with the number of related rows.
  #
  # Options: :name, :kind, :relationship_path, :field, :filter, :sort, :uniq?, :include_nil?,
  # :default, :read_action, :authorize?, :multitenancy, :join_filters (a list of
  # {path, filter}).
  #
  # Rows that Ash did not load. Two aggregates of one record that go through the same first
  # relationship step can have their loads merged by Ash, and the merge can drop the nested
  # rows of one of them: the load of the second step of `[:holders, :wallets]` is lost when
  # another aggregate reads an aggregate of the holders, which needs `wallets` as its own
  # dependency (Ash hides a dependency after use). The relationship then holds `nil`, and
  # which of the two aggregates is hit depends on the order of atoms in the VM, so the same
  # code can give another number after a restart. `calculate/3` checks that the rows that it
  # needs are loaded (`loaded?/6`), loads them itself for the records that lack them
  # (`complete/5`), and returns an error when they are still missing: a to-many step with no
  # value is never zero rows.
  #
  # A value that the actor cannot see. The related rows are read with the field policies of
  # their resource, and a field that the actor cannot see is an `Ash.ForbiddenField` in the
  # row. A sum over such values raises, a filter with `>` over them gives a wrong answer (a
  # struct is above every number in term order), and a list holds them. So when a value
  # that the aggregate reads is forbidden (the field, a field of the filter or of the sort,
  # or a field of a join filter) in any row of a parent, the aggregate of that parent is an
  # `Ash.ForbiddenField` too. The rows are the ones that the read policies of the related
  # resource let the actor read, as for an Ash aggregate; Ash does not apply the field
  # policies to the field of its own aggregates, and this module does not copy that, because
  # the real value is not in the row (`original_value` is nil).

  use Ash.Resource.Calculation

  alias Ash.Error.Query.InvalidQuery
  alias Ash.Filter.Runtime
  alias Ash.Resource.Info
  alias AshTigerBeetle.Resource.Values

  @impl true
  def init(opts), do: {:ok, opts}

  # An aggregate with `multitenancy :bypass` asks for no load: Ash merges the loads of one
  # relationship into one, so the rows of every tenant would reach an aggregate of the same
  # relationship without the option, or the reverse. `complete/5` loads its rows instead.
  @impl true
  def load(_query, opts, context) do
    if opts[:multitenancy] == :bypass do
      []
    else
      [first | _] = path = opts[:relationship_path]
      [{first, related_query(opts[:resource], path, [], opts, context)}]
    end
  end

  # The query for the rows at the end of `prefix ++ [name]`, with the loads that the join
  # filter of that step, and at the end the field, the filter and the sort, need.
  defp related_query(resource, [name | rest], prefix, opts, context) do
    step = prefix ++ [name]
    destination = Info.related(resource, [name])

    query =
      if rest == [] and opts[:read_action] do
        Ash.Query.for_read(destination, opts[:read_action], %{},
          actor: context.actor,
          tenant: context.tenant,
          authorize?: if(opts[:authorize?] == false, do: false, else: context.authorize?)
        )
      else
        Ash.Query.new(destination)
      end
      |> bypass(opts)

    join_filter = join_filter(opts, step)

    names =
      if rest == [] do
        [opts[:field]] ++
          expression_names(destination, opts[:filter]) ++
          Enum.map(List.wrap(opts[:sort]), &Values.sort_name/1)
      else
        []
      end

    query =
      select_or_load(query, destination, names ++ expression_names(destination, join_filter))

    case rest do
      [] ->
        query

      [next | _] ->
        Ash.Query.load(query, [{next, related_query(destination, rest, step, opts, context)}])
    end
  end

  # `multitenancy :bypass` reads the related rows of every tenant, as Ash does for its own
  # aggregate: the query keeps the tenant, and the shared context tells the read (and each
  # nested read) to add no tenant filter.
  defp bypass(query, opts) do
    if opts[:multitenancy] == :bypass,
      do: Ash.Query.set_context(query, %{shared: %{private: %{multitenancy: :bypass_all}}}),
      else: query
  end

  # A dependency query can select only some attributes, so each attribute that the
  # calculation reads is selected, and each other field (a calculation, an aggregate, or a
  # relationship path) is loaded.
  defp select_or_load(query, resource, names) do
    {attributes, loads} =
      names
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()
      |> Enum.split_with(&(is_atom(&1) and Info.attribute(resource, &1) != nil))

    query |> Ash.Query.ensure_selected(attributes) |> Ash.Query.load(loads)
  end

  # The fields that an expression reads on `resource`: a field of `resource` by its name,
  # and a field through relationships as a nested load.
  defp expression_names(_resource, nil), do: []

  defp expression_names(resource, expr) do
    expr
    |> Ash.Filter.list_refs()
    |> Enum.flat_map(fn %Ash.Query.Ref{relationship_path: path, attribute: attribute} ->
      name =
        case attribute do
          %{name: name} -> name
          name -> name
        end

      case {path, Info.related(resource, path)} do
        {_, nil} ->
          []

        {[], _} ->
          [name]

        {path, related} ->
          [nest(path, if(Info.attribute(related, name), do: [], else: [name]))]
      end
    end)
  end

  defp nest([name], loads), do: {name, loads}
  defp nest([name | rest], loads), do: {name, [nest(rest, loads)]}

  defp join_filter(opts, step) do
    Enum.find_value(opts[:join_filters] || [], fn {path, filter} -> path == step && filter end)
  end

  @impl true
  def calculate(records, opts, context) do
    fill = fn expr ->
      Ash.Expr.fill_template(expr,
        actor: context.actor,
        tenant: context.tenant,
        args: %{},
        context: context.source_context
      )
    end

    filter = opts[:filter] && fill.(opts[:filter])
    join_filters = for {path, filter} <- opts[:join_filters] || [], do: {path, fill.(filter)}
    domain = context.domain

    # The fields that the aggregate reads, found once for all records. A field of the rows at
    # the end of the path: the aggregated field, the fields of the filter and of the sort. A
    # field of the rows at a step: the fields of its join filter.
    resource = opts[:resource]
    destination = Info.related(resource, opts[:relationship_path])

    read_names =
      Enum.uniq(
        Enum.reject([opts[:field]], &is_nil/1) ++
          expression_names(destination, filter) ++
          Enum.map(List.wrap(opts[:sort]), &Values.sort_name/1)
      )

    join_names =
      Map.new(join_filters, fn {path, filter} ->
        {path, expression_names(Info.related(resource, path), filter)}
      end)

    walk = %{
      opts: opts,
      filter: filter,
      join_filters: join_filters,
      join_names: join_names,
      read_names: read_names,
      domain: domain,
      context: context,
      hidden: %Ash.ForbiddenField{field: opts[:name], type: :calculation}
    }

    with :ok <- bypass_strategies(opts),
         {:ok, records} <- complete(records, opts, context, read_names, join_names) do
      map_ok(records, &record_value(&1, walk))
    end
  end

  # Ash refuses `multitenancy :bypass` on its own aggregate when the resource, or a resource
  # on the path, has the `:context` strategy: the tenant of such a resource is a schema, and
  # one read cannot reach the rows of every schema. The same refusal, with Ash's error.
  defp bypass_strategies(opts) do
    if opts[:multitenancy] == :bypass,
      do: bypass_strategies(opts[:resource], opts[:relationship_path], nil, opts[:name]),
      else: :ok
  end

  defp bypass_strategies(resource, path, relationship, name) do
    if Info.multitenancy_strategy(resource) == :context do
      location = relationship && " in relationship `#{relationship}`"

      {:error,
       InvalidQuery.exception(
         field: name,
         message:
           "Aggregate `#{name}` uses `multitenancy: :bypass` but resource " <>
             "`#{inspect(resource)}`#{location} uses `:context` multitenancy strategy. " <>
             "Multitenancy bypass only supports `:attribute` strategy."
       )}
    else
      case path do
        [] -> :ok
        [next | rest] -> bypass_strategies(Info.related(resource, [next]), rest, next, name)
      end
    end
  end

  # The value of the aggregate for one record, or the forbidden field when a row that the
  # aggregate reads is hidden from the actor.
  defp record_value(record, walk) do
    %{opts: opts, domain: domain, context: context} = walk

    with {:ok, related} <-
           related(
             record,
             opts[:relationship_path],
             [],
             walk.join_filters,
             walk.join_names,
             domain,
             context
           ),
         :ok <- visible(related, walk.read_names),
         {:ok, related} <- matches(domain, related, walk.filter, record, context) do
      {:ok, value(sort(related, List.wrap(opts[:sort])), opts)}
    else
      :hidden -> {:ok, walk.hidden}
      {:error, error} -> {:error, error}
    end
  end

  # `{:ok, results}` of `fun` on each item, in order, or the first answer that is not
  # `{:ok, result}`.
  defp map_ok(list, fun) do
    list
    |> Enum.reduce_while({:ok, []}, fn item, {:ok, acc} ->
      case fun.(item) do
        {:ok, result} -> {:cont, {:ok, [result | acc]}}
        other -> {:halt, other}
      end
    end)
    |> then(fn
      {:ok, acc} -> {:ok, :lists.reverse(acc)}
      other -> other
    end)
  end

  # The records, with the related rows loaded for each of them. A record that lacks rows that
  # the aggregate needs gets them from a load of its own, with the actor, the tenant and the
  # authorisation of this calculation (the query is the one `load/3` gives). Records that are
  # complete stay as they are, so the usual case costs one walk over the rows. With
  # `multitenancy :bypass` every record gets the load of its own: the rows that it holds are
  # those of another load (`load/3`).
  defp complete(records, opts, context, read_names, join_names) do
    resource = opts[:resource]
    path = opts[:relationship_path]
    check = &loaded?(&1, resource, path, [], read_names, join_names)

    flags =
      if opts[:multitenancy] == :bypass,
        do: Enum.map(records, fn _record -> false end),
        else: Enum.map(records, check)

    if Enum.all?(flags) do
      {:ok, records}
    else
      missing = for {record, false} <- Enum.zip(records, flags), do: record
      [first | _] = path

      load_opts = [
        domain: context.domain,
        actor: context.actor,
        tenant: context.tenant,
        authorize?: if(opts[:authorize?] == false, do: false, else: context.authorize?)
      ]

      query = related_query(resource, path, [], opts, context)

      with {:ok, loaded} <- Ash.load(missing, [{first, query}], load_opts),
           true <- Enum.all?(loaded, check) do
        {:ok, merge_loaded(records, flags, loaded)}
      else
        false ->
          {:error,
           "the related rows of the aggregate #{inspect(opts[:name])} are not loaded, and " <>
             "a load of its own did not give them (path #{inspect(path)})"}

        {:error, error} ->
          {:error, error}
      end
    end
  end

  # The records in their order, each record that was not complete replaced by its load.
  defp merge_loaded(records, flags, loaded) do
    {merged, []} =
      Enum.map_reduce(Enum.zip(records, flags), loaded, fn
        {record, true}, queue -> {record, queue}
        {_record, false}, [fresh | queue] -> {fresh, queue}
      end)

    merged
  end

  # True when the rows of every step of the path are loaded for `record`, and the fields that
  # the aggregate reads are loaded on them. A to-many step that holds `nil` is not loaded
  # (zero rows is `[]`); a to-one step with `nil` is no row.
  defp loaded?(record, resource, [name | rest], prefix, read_names, join_names) do
    relationship = Info.relationship(resource, name)
    step = prefix ++ [name]

    rows = loaded_rows(Map.get(record, name), relationship.cardinality)

    # The fields that the rows of this step need: those of its join filter, and at the end of
    # the path those of the aggregate.
    names = Map.get(join_names, step, []) ++ if(rest == [], do: read_names, else: [])

    rows != :missing and
      Enum.all?(rows, fn row ->
        fields_loaded?(row, relationship.destination, names) and
          (rest == [] or
             loaded?(row, relationship.destination, rest, step, read_names, join_names))
      end)
  end

  # The rows of one step, or :missing when they are not loaded.
  defp loaded_rows(%Ash.NotLoaded{}, _cardinality), do: :missing
  defp loaded_rows(nil, :one), do: []
  defp loaded_rows(nil, _cardinality), do: :missing
  defp loaded_rows(list, _cardinality) when is_list(list), do: list
  defp loaded_rows(one, _cardinality), do: [one]

  defp fields_loaded?(row, resource, names),
    do: Enum.all?(names, &field_loaded?(row, resource, &1))

  defp field_loaded?(row, resource, {name, nested}) do
    relationship = Info.relationship(resource, name)
    nested = List.wrap(nested)

    case Map.get(row, name) do
      %Ash.NotLoaded{} ->
        false

      %Ash.ForbiddenField{} ->
        true

      nil ->
        true

      list when is_list(list) ->
        Enum.all?(list, &fields_loaded?(&1, relationship.destination, nested))

      one ->
        fields_loaded?(one, relationship.destination, nested)
    end
  end

  defp field_loaded?(row, _resource, name), do: not match?(%Ash.NotLoaded{}, Map.get(row, name))

  # `:ok` when no row has a forbidden value in one of the `names`, else `:hidden`. A name is a
  # field of the row, or `{relationship, names}` for a field of a related row.
  defp visible(rows, names) do
    if Enum.any?(rows, fn row -> Enum.any?(names, &forbidden?(row, &1)) end),
      do: :hidden,
      else: :ok
  end

  defp forbidden?(row, {name, nested}) do
    case Map.get(row, name) do
      %Ash.ForbiddenField{} -> true
      %Ash.NotLoaded{} -> false
      nil -> false
      rows when is_list(rows) -> visible(rows, List.wrap(nested)) == :hidden
      one -> visible([one], List.wrap(nested)) == :hidden
    end
  end

  defp forbidden?(row, name), do: match?(%Ash.ForbiddenField{}, Map.get(row, name))

  # The rows at the end of the path, with each join filter applied at its step.
  defp related(record, [], _prefix, _join_filters, _join_names, _domain, _context),
    do: {:ok, [record]}

  defp related(record, [name | rest], prefix, join_filters, join_names, domain, context) do
    step = prefix ++ [name]

    rows = rows(Map.get(record, name))

    join_filter = Enum.find_value(join_filters, fn {path, f} -> path == step && f end)

    # The rows of each step are collected as a list of lists and joined once at the end.
    # Appending each row to the result copied the result every time: one parent with 50000
    # related rows took 27 s instead of 2 s.
    with :ok <- visible(rows, Map.get(join_names, step, [])),
         {:ok, rows} <- matches(domain, rows, join_filter, record, context),
         {:ok, nested} <-
           map_ok(rows, &related(&1, rest, step, join_filters, join_names, domain, context)) do
      {:ok, :lists.append(nested)}
    end
  end

  # The related rows of one step; a step that is not loaded or has no row gives none.
  defp rows(%Ash.NotLoaded{}), do: []
  defp rows(nil), do: []
  defp rows(list) when is_list(list), do: list
  defp rows(one), do: [one]

  defp matches(_domain, rows, nil, _parent, _context), do: {:ok, rows}
  defp matches(_domain, [], _filter, _parent, _context), do: {:ok, []}

  defp matches(domain, rows, filter, parent, context) do
    Runtime.filter_matches(domain, rows, filter,
      parent: parent,
      actor: context.actor,
      tenant: context.tenant
    )
  end

  # Sorts by fields that are loaded, with the sort that Ash uses for records in memory, so
  # each value is compared by its type (a DateTime by its instant, not by the order of its
  # struct fields). :asc puts nil last and :desc puts nil first, as Postgres does. The call
  # has no :domain option, so the sort loads nothing: it reads the values on the rows.
  defp sort(rows, []), do: rows
  defp sort(rows, sort), do: Ash.Sort.runtime_sort(rows, Enum.map(sort, &normalize_sort/1))

  # A declaration can give a field with no order (`sort :opened_at`), which means :asc.
  defp normalize_sort({name, order}), do: {name, order}
  defp normalize_sort(name), do: {name, :asc}

  # The value of one aggregate over `rows`, as Ash computes it.
  defp value(rows, opts) do
    case kind_value(opts[:kind], rows, opts) do
      nil -> opts[:default]
      result -> result
    end
  end

  defp kind_value(:count, rows, opts) do
    if opts[:field],
      do: rows |> values(opts) |> Enum.reject(&is_nil/1) |> uniq(opts) |> length(),
      else: length(rows)
  end

  defp kind_value(:exists, rows, _opts), do: rows != []

  defp kind_value(:first, rows, opts) do
    values = values(rows, opts)

    if opts[:include_nil?],
      do: List.first(values),
      else: Enum.find(values, &(not is_nil(&1)))
  end

  defp kind_value(:list, rows, opts) do
    values = values(rows, opts)
    values = if opts[:include_nil?], do: values, else: Enum.reject(values, &is_nil/1)
    uniq(values, opts)
  end

  defp kind_value(kind, rows, opts) when kind in [:avg, :sum, :min, :max] do
    case rows |> values(opts) |> Enum.reject(&is_nil/1) |> uniq(opts) do
      [] -> nil
      list -> reduce_values(kind, list)
    end
  end

  defp reduce_values(:avg, list), do: average(list)
  defp reduce_values(kind, list), do: fold(kind, list)

  defp values(rows, opts), do: Enum.map(rows, &field_value(&1, opts[:field]))

  defp field_value(row, nil), do: row
  defp field_value(row, field), do: Map.get(row, field)

  defp uniq(list, opts), do: if(opts[:uniq?], do: Enum.uniq(list), else: list)

  defp fold(:sum, [%Decimal{} | _] = list), do: Enum.reduce(list, &Decimal.add(&2, &1))
  defp fold(:sum, list), do: Enum.sum(list)
  # `Comp` is the comparison that Ash's sort uses. Erlang term order compares the fields of
  # a struct in the order of their names, which is wrong for a Date or a DateTime.
  defp fold(:min, list), do: Enum.min(list, Comp)
  defp fold(:max, list), do: Enum.max(list, Comp)

  defp average([%Decimal{} | _] = list),
    do: Decimal.div(fold(:sum, list), length(list)) |> Decimal.to_float()

  defp average(list), do: fold(:sum, list) / length(list)
end
