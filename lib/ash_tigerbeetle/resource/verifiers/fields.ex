defmodule AshTigerBeetle.Resource.Verifiers.Fields do
  @moduledoc false
  # Warnings only: a verifier error is a warning unless --warnings-as-errors. The checks:
  #   * a static flag list that TigerBeetle must refuse;
  #   * two static specs with the same id source;
  #   * a Transfer whose debit and credit accounts have the same source;
  #   * a pending Transfer with no timeout source;
  #   * a resource-level change that runs after the Transfer change of an action;
  #   * an expression calculation over a field that runs in memory that is still filterable
  #     or sortable, or that holds an inline aggregate over one;
  #   * a `tigerbeetle_sum` (or other kind) declaration that reads no value from
  #     TigerBeetle, or whose `type` is not the type of its field.
  # One error, which Spark prints as a warning too: an Ash aggregate over a value that runs
  # in memory, which fails as SQL.

  use Spark.Dsl.Verifier

  alias AshTigerBeetle.Changes.CreateTransfers
  alias AshTigerBeetle.Plan
  alias AshTigerBeetle.Plan.Fields
  alias AshTigerBeetle.Resource.Values
  alias Spark.Dsl.Verifier
  alias Spark.Error.DslError

  # TigerBeetle 0.17.9: create_transfers flags_are_mutually_exclusive and
  # closing_transfer_must_be_pending; create_accounts flags_are_mutually_exclusive.
  @post_or_void [:post_pending_transfer, :void_pending_transfer]
  @excluded_by_post_or_void [
    :pending,
    :post_pending_transfer,
    :void_pending_transfer,
    :balancing_debit,
    :balancing_credit,
    :closing_debit,
    :closing_credit
  ]

  @impl true
  def verify(dsl) do
    resource = Verifier.get_persisted(dsl, :module)
    global_changes = Verifier.get_entities(dsl, [:changes])

    for action <- Verifier.get_entities(dsl, [:actions]) do
      changes = Map.get(action, :changes, [])

      for %Ash.Resource.Change{change: {_module, opts}} <- changes,
          {:ok, plan} <- [Plan.fetch(opts)],
          # A list argument (plan.list) has no static events to check.
          {index, warning} <- event_warnings(plan.kind, plan.events || []) do
        IO.warn(
          "#{inspect(resource)} action #{inspect(action.name)}, " <>
            "#{Fields.option(plan.kind)}[#{index}]: #{warning}",
          []
        )
      end

      for warning <- global_change_warnings(action, changes, global_changes) do
        IO.warn("#{inspect(resource)} action #{inspect(action.name)}: #{warning}", [])
      end
    end

    for action <- Verifier.get_entities(dsl, [:actions]),
        warning <- read_argument_warnings(action) do
      IO.warn("#{inspect(resource)} action #{inspect(action.name)}: #{warning}", [])
    end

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

  @doc false
  # The warnings for the expression calculations of this resource that run in memory, as
  # {name, message}. Such a calculation refers to a LookupAccount calculation or a
  # `tigerbeetle_sum` (or other kind) declaration, directly, through other expression
  # calculations, or through relationships to other resources. No data layer can filter or
  # sort by it: without `filterable? false` and `sortable? false`, a filter or a sort fails
  # with an unclear error. The CompilePlans transformer sets both on the calculations that
  # it builds; the user's own calculations stay as the user wrote them. A calculation with
  # an inline aggregate or exists over such a value fails on any load, so it gets that
  # warning instead.
  def calculation_warnings(dsl) do
    resource = Verifier.get_persisted(dsl, :module)
    graph = Values.graph(resource, dsl)
    in_memory = Values.in_memory(graph)

    for %{name: name, calculation: {Ash.Resource.Calculation.Expression, _}} = calc <-
          Ash.Resource.Info.calculations(dsl),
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
          Ash.Resource.Info.calculations(dsl),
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
         %{} = entity <- Ash.Resource.Info.field(source, field) do
      case entity do
        %Ash.Resource.Aggregate{} ->
          case Ash.Resource.Info.aggregate_type(destination, entity) do
            {:ok, type} -> {:ok, type, entity.constraints || []}
            _ -> nil
          end

        %{type: type} ->
          {:ok, type, Map.get(entity, :constraints) || []}
      end
    else
      _ -> nil
    end
  end

  @doc false
  # The errors for the Ash aggregates of this resource that read a value that runs in
  # memory. Such an aggregate runs as SQL, and the database does not have the value, so
  # each load fails with an unclear error. Spark prints a verifier error as a warning, so
  # the build stops only with --warnings-as-errors.
  def aggregate_errors(dsl) do
    resource = Verifier.get_persisted(dsl, :module)
    in_memory = resource |> Values.graph(dsl) |> Values.in_memory()

    for %{name: name, kind: kind} = aggregate <- Ash.Resource.Info.aggregates(dsl),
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

  @doc """
  The fields of a static spec as a map, field => source. Defaults for the specs
  need no change here: the CompilePlans transformer merges the defaults into the specs
  before the plan is built, so the verifier already sees full
  specs.
  """
  def spec_fields(event), do: Map.new(event)

  @doc false
  # The warnings of the static events of one change, as {index, message}.
  def event_warnings(kind, events) do
    specs = Enum.map(events, &spec_fields/1)

    per_spec =
      for {event, index} <- Enum.with_index(events),
          warning <- warnings(kind, event, Enum.drop(specs, index + 1)),
          do: {index, warning}

    per_spec ++ same_id_warnings(kind, specs)
  end

  @doc false
  # The warnings of one spec (a plan event, the fields in the order the spec writes them);
  # `later` are the specs after it in the same list, as maps.
  def warnings(kind, event, later \\ []) do
    spec = spec_fields(event)

    flags =
      case spec[:flags] do
        {:constant, flags} when is_list(flags) -> flag_warnings(kind, flags)
        _ -> []
      end

    flags ++ same_accounts_warnings(kind, spec) ++ timeout_warnings(kind, spec, later)
  end

  @doc false
  def flag_warnings(:transfer, flags) do
    exclusive =
      for flag <- @post_or_void,
          flag in flags,
          other <- @excluded_by_post_or_void,
          other != flag,
          other in flags,
          not (other in @post_or_void and other < flag) do
        "TigerBeetle refuses #{flag} with #{other} (flags_are_mutually_exclusive)"
      end

    closing =
      if Enum.any?([:closing_debit, :closing_credit], &(&1 in flags)) and :pending not in flags,
        do: [
          "TigerBeetle refuses closing_debit or closing_credit without pending " <>
            "(closing_transfer_must_be_pending)"
        ],
        else: []

    exclusive ++ closing
  end

  def flag_warnings(:account, flags) do
    if :debits_must_not_exceed_credits in flags and :credits_must_not_exceed_debits in flags,
      do: [
        "TigerBeetle refuses debits_must_not_exceed_credits with " <>
          "credits_must_not_exceed_debits (flags_are_mutually_exclusive)"
      ],
      else: []
  end

  # An id is one event in TigerBeetle, so a second spec with the same id source
  # does not create a second event.
  defp same_id_warnings(kind, specs) do
    specs
    |> Enum.with_index()
    |> Enum.group_by(fn {spec, _index} -> same_source(kind, :id, spec[:id]) end)
    |> Enum.filter(fn {_source, group} -> length(group) > 1 end)
    |> Enum.flat_map(fn {_source, [{first, first_index} | rest]} ->
      for {_spec, index} <- rest do
        {index,
         "id has the same source as #{Fields.option(kind)}[#{first_index}] " <>
           "(#{inspect(first[:id])}); one id is one #{kind} in TigerBeetle, so this spec " <>
           "does not create a second one. Give each spec its own id source"}
      end
    end)
    |> Enum.sort()
  end

  # TigerBeetle refuses a Transfer whose two accounts are the same. Both missing, or
  # both a constant 0, is the form of a post or a void (the accounts come from the pending
  # Transfer).
  defp same_accounts_warnings(:transfer, spec) do
    with {:ok, debit} <- Map.fetch(spec, :debit_account_id),
         {:ok, credit} <- Map.fetch(spec, :credit_account_id),
         same when same != {:constant, {:ok, <<0::128>>}} <-
           same_source(:transfer, :debit_account_id, debit),
         ^same <- same_source(:transfer, :credit_account_id, credit) do
      [
        "debit_account_id and credit_account_id have the same source (#{inspect(debit)}); " <>
          "TigerBeetle refuses a Transfer whose accounts are the same " <>
          "(accounts_must_be_different)"
      ]
    else
      _ -> []
    end
  end

  defp same_accounts_warnings(:account, _spec), do: []

  # A pending Transfer is held until it is posted or voided; if the row rolls back
  # after TigerBeetle stored it, nothing posts or voids it, and the timeout is
  # the backstop (documentation/ledger-patterns.md). Not for a closing Transfer (it closes
  # an Account), an imported Transfer (TigerBeetle refuses a timeout on it), or a pending
  # Transfer that a later spec of the same list posts or voids.
  defp timeout_warnings(:transfer, spec, later) do
    with {:constant, flags} when is_list(flags) <- spec[:flags],
         true <- :pending in flags,
         false <- Map.has_key?(spec, :timeout),
         false <- Enum.any?([:closing_debit, :closing_credit, :imported], &(&1 in flags)),
         false <- resolved_later?(spec, later) do
      [
        "a pending Transfer with no timeout source: if the row rolls back after TigerBeetle " <>
          "stored it, nothing posts or voids it, and the timeout is the backstop. Give " <>
          "timeout a source, or write timeout: 0 for a pending Transfer with no timeout"
      ]
    else
      _ -> []
    end
  end

  defp timeout_warnings(:account, _spec, _later), do: []

  defp resolved_later?(spec, later) do
    id = same_source(:transfer, :id, spec[:id])

    Enum.any?(later, fn other ->
      Map.has_key?(other, :pending_id) and
        same_source(:transfer, :pending_id, other[:pending_id]) == id
    end)
  end

  # A source in the form that compares: a constant as its wire value, so 1 and its UUID
  # string are the same id.
  defp same_source(kind, field, {:constant, value} = source) do
    if Fields.template?(value),
      do: source,
      else: {:constant, Fields.convert(kind, Fields.fields(kind)[field], value)}
  end

  defp same_source(_kind, _field, source), do: source

  # Ash runs the resource-level changes after the action's own
  # changes (Ash.Changeset run_action_changes/6), so each one whose `on` covers the action
  # runs after the Transfer change. A warning, not an error. Silent when the change's `where`
  # holds `negate(action_is(...))` that names this action: Ash then never runs it there.
  defp global_change_warnings(action, changes, global_changes) do
    transfers? =
      Enum.any?(changes, &match?(%Ash.Resource.Change{change: {CreateTransfers, _}}, &1))

    for %Ash.Resource.Change{change: {module, _opts}} = change <- global_changes,
        transfers?,
        action.type in List.wrap(change.on),
        not left_out_by_where?(change.where, action.name) do
      "the resource-level change #{inspect(module)} runs after " <>
        "AshTigerBeetle.Changes.CreateTransfers: Ash runs the resource-level changes after " <>
        "the action's changes. When it fails, the row rolls back while the Transfers stay. " <>
        "Move it into the action, before the Transfer change, or leave " <>
        "#{action.type} out of its on: option, or add where: [negate(action_is(:#{action.name}))]"
    end
  end

  # A change runs only when every `where` validation passes, so one
  # `negate(action_is(...))` that names the action keeps it out of that action.
  defp left_out_by_where?(where, action_name) do
    Enum.any?(List.wrap(where), fn
      {Ash.Resource.Validation.Negate, opts} ->
        match?({Ash.Resource.Validation.ActionIs, _}, opts[:validation]) and
          action_name in List.wrap(elem(opts[:validation], 1)[:action])

      _other ->
        false
    end)
  end
end
