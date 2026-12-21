defmodule AshTigerBeetle.Resource.Values do
  @moduledoc false

  alias Ash.Resource.Info

  # The fields that no data layer can compute, so that they run in memory. The Fields
  # verifier uses this graph after the compile, when each related resource is compiled.
  #
  # A node is a field, as {resource, name}. A field runs in memory when it is:
  #   * a LookupAccount calculation (its value comes from TigerBeetle);
  #   * an aggregate calculation, which a `tigerbeetle_sum` (or other kind) declaration
  #     becomes;
  #   * an expression calculation that refers to such a field, through other fields and
  #     relationships, or that holds an inline aggregate (`sum(rel, field: :f)`) or an
  #     `exists(rel, expr)` over one;
  #   * an Ash aggregate whose field, filter, join filters or sort refer to such a field on
  #     the related resource (it fails as SQL; the verifier reports it).
  #
  # The graph holds the fields of the start resource and of each resource that a reference
  # reaches through relationships, so a cycle of relationships ends. A related resource
  # that does not compile is left out, as are its fields.

  @aggregate_kinds [:count, :sum, :min, :max, :avg, :exists, :first, :list]

  @doc false
  def aggregate_kinds, do: @aggregate_kinds

  @doc """
  The graph of `resource`, as node => kind. `source` is the DSL state of `resource` in a
  verifier, or the module itself. A kind is `:lookup`, `{:expr, targets, inline}` (inline is
  one list of targets for each inline aggregate or exists), `{:aggregate, targets}` (an Ash
  aggregate) or `{:memory_aggregate, targets}` (an aggregate calculation).
  """
  def graph(resource, source) do
    ctx = %{start: resource, source: source}
    explore([{resource, source}], %{}, MapSet.new([resource]), ctx)
  end

  @doc "The nodes of `graph` that run in memory."
  def in_memory(graph) do
    seeds =
      for {node, kind} <- graph,
          kind == :lookup or match?({:memory_aggregate, _}, kind),
          into: MapSet.new(),
          do: node

    edges =
      for {node, kind} <- graph, kind != :lookup, do: {node, targets(kind)}

    grow(seeds, edges)
  end

  @doc "The targets of each inline aggregate or exists of an expression node."
  def inline({:expr, _targets, inline}), do: inline
  def inline(_kind), do: []

  @doc "The fields that an aggregate node reads on the related resources."
  def aggregate_reads({:aggregate, targets}), do: targets
  def aggregate_reads({:memory_aggregate, targets}), do: targets

  @doc """
  The resource at the end of `path` from `module`, as {resource, source}, or nil. The start
  resource maps to its source.
  """
  def follow(module, source, path, ctx)
  def follow(module, source, [], _ctx), do: {module, source}

  def follow(_module, source, [name | rest], ctx) do
    case Info.relationship(source, name) do
      %{destination: destination} when destination == ctx.start ->
        follow(destination, ctx.source, rest, ctx)

      %{destination: destination} ->
        case Code.ensure_compiled(destination) do
          {:module, _} -> follow(destination, destination, rest, ctx)
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp targets({:expr, targets, inline}), do: targets ++ List.flatten(inline)
  defp targets({:aggregate, targets}), do: targets
  defp targets({:memory_aggregate, targets}), do: targets

  defp explore([], graph, _seen, _ctx), do: graph

  defp explore([{module, source} | queue], graph, seen, ctx) do
    calculations =
      for calc <- Info.calculations(source),
          kind = calculation_node({module, source}, calc, ctx),
          do: {{module, calc.name}, kind}

    aggregates =
      for agg <- Info.aggregates(source),
          do: {{module, agg.name}, {:aggregate, aggregate_targets({module, source}, agg, ctx)}}

    nodes = Map.new(calculations ++ aggregates)

    new =
      for {_node, kind} <- nodes,
          kind != :lookup,
          {destination, _name} <- targets(kind),
          destination not in seen,
          uniq: true,
          do: destination

    explore(
      queue ++ Enum.map(new, &{&1, &1}),
      Map.merge(graph, nodes),
      MapSet.union(seen, MapSet.new(new)),
      ctx
    )
  end

  defp calculation_node(_at, %{calculation: {AshTigerBeetle.Calculations.LookupAccount, _}}, _),
    do: :lookup

  defp calculation_node(at, %{calculation: {Ash.Resource.Calculation.Expression, opts}}, ctx) do
    {targets, inline} = walk(at, opts[:expr], ctx)
    {:expr, Enum.uniq(targets), inline}
  end

  defp calculation_node(at, %{calculation: {AshTigerBeetle.Calculations.Aggregate, opts}}, ctx),
    do: {:memory_aggregate, aggregate_targets(at, Map.new(opts), ctx)}

  defp calculation_node(_at, _calc, _ctx), do: nil

  # The fields that an aggregate reads on the related resources. A count or an exists with
  # no field, filter, join filter or sort reads none.
  defp aggregate_targets({module, source}, agg, ctx) do
    filter = empty_to_nil(Map.get(agg, :filter))
    sort = List.wrap(Map.get(agg, :sort))
    join_filters = join_filters(Map.get(agg, :join_filters))
    field = Map.get(agg, :field)

    reads? = not (is_nil(field) and is_nil(filter) and sort == [] and join_filters == [])

    # Not related, nothing read, or a path that does not resolve: no targets.
    with true <- Map.get(agg, :related?, true) != false and reads?,
         {destination, _} = at <- follow(module, source, agg.relationship_path, ctx) do
      field_targets = if is_atom(field) and field, do: [{destination, field}], else: []

      sort_targets =
        for entry <- sort, name = sort_name(entry), is_atom(name), do: {destination, name}

      join_targets =
        for {join_path, join_filter} <- join_filters,
            join_at = follow(module, source, join_path, ctx),
            target <- flat_walk(join_at, join_filter, ctx),
            do: target

      Enum.uniq(field_targets ++ flat_walk(at, filter, ctx) ++ sort_targets ++ join_targets)
    else
      _none -> []
    end
  end

  @doc false
  def join_filters(nil), do: []
  def join_filters(map) when is_map(map), do: Enum.to_list(map)

  def join_filters(list) when is_list(list) do
    Enum.map(list, fn
      %{relationship_path: path, filter: filter} -> {path, filter}
      {path, filter} -> {path, filter}
    end)
  end

  @doc false
  def empty_to_nil(filter) when filter in [nil, [], true], do: nil
  def empty_to_nil(filter), do: filter

  @doc false
  def sort_name({name, _order}), do: name
  def sort_name(name), do: name

  defp flat_walk(_at, nil, _ctx), do: []

  defp flat_walk(at, expr, ctx) do
    {targets, inline} = walk(at, expr, ctx)
    targets ++ List.flatten(inline)
  end

  # The plain refs of an expression, as targets, and the targets of each inline aggregate
  # and exists in it. A `parent(...)` expression refers to the outer resource, which the
  # walk does not know here, so it is left out.
  defp walk(at, expr, ctx) do
    {targets, inline} = do_walk(at, expr, {[], []}, ctx)
    {Enum.reverse(targets), Enum.reverse(inline)}
  end

  defp do_walk(
         {module, source},
         %Ash.Query.Ref{relationship_path: path, attribute: attribute},
         {targets, inline},
         ctx
       ) do
    case follow(module, source, path, ctx) do
      nil -> {targets, inline}
      {destination, _} -> {[{destination, ref_name(attribute)} | targets], inline}
    end
  end

  defp do_walk(
         {module, source} = at,
         %Ash.Query.Call{
           name: kind,
           relationship_path: call_path,
           args: [%Ash.Query.Ref{attribute: relationship, relationship_path: path} | rest]
         } = call,
         acc,
         ctx
       )
       when kind in @aggregate_kinds and is_atom(relationship) do
    full = (call_path || []) ++ path ++ [relationship]

    case follow(module, source, full, ctx) do
      nil ->
        do_walk_children(at, call, acc, ctx)

      {destination, _} = related ->
        opts = keyword(List.first(rest))
        query = keyword(Keyword.get(opts, :query))
        field = Keyword.get(opts, :field)

        group =
          if(is_atom(field) and field, do: [{destination, field}], else: []) ++
            flat_walk(related, query[:filter], ctx) ++
            for(
              entry <- List.wrap(query[:sort]),
              name = sort_name(entry),
              is_atom(name),
              do: {destination, name}
            )

        {targets, inline} = acc
        {targets, [Enum.uniq(group) | inline]}
    end
  end

  defp do_walk({module, source}, %Ash.Query.Exists{path: path, expr: expr}, acc, ctx) do
    {targets, inline} = acc

    case follow(module, source, path, ctx) do
      nil -> acc
      related -> {targets, [Enum.uniq(flat_walk(related, expr, ctx)) | inline]}
    end
  end

  defp do_walk(_at, %Ash.Query.Parent{}, acc, _w), do: acc
  defp do_walk(at, %_{} = struct, acc, w), do: do_walk_children(at, struct, acc, w)

  defp do_walk(at, map, acc, w) when is_map(map),
    do: Enum.reduce(Map.values(map), acc, &do_walk(at, &1, &2, w))

  defp do_walk(at, list, acc, w) when is_list(list),
    do: Enum.reduce(list, acc, &do_walk(at, &1, &2, w))

  defp do_walk(at, tuple, acc, w) when is_tuple(tuple),
    do: do_walk(at, Tuple.to_list(tuple), acc, w)

  defp do_walk(_at, _other, acc, _w), do: acc

  defp do_walk_children(at, struct, acc, w),
    do: do_walk(at, struct |> Map.from_struct() |> Map.values(), acc, w)

  defp keyword(list) when is_list(list), do: if(Keyword.keyword?(list), do: list, else: [])
  defp keyword(_other), do: []

  defp grow(known, edges) do
    more =
      for {node, targets} <- edges,
          node not in known,
          Enum.any?(targets, &(&1 in known)),
          into: MapSet.new(),
          do: node

    if Enum.empty?(more), do: known, else: grow(MapSet.union(known, more), edges)
  end

  defp ref_name(name) when is_atom(name), do: name
  defp ref_name(%{name: name}), do: name
  defp ref_name(_other), do: nil
end
