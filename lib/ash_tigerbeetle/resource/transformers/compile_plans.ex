defmodule AshTigerBeetle.Resource.Transformers.CompilePlans do
  @moduledoc false
  # Refuses a create or update action with an Account change or a Transfer change on every
  # data layer but AshPostgres (a resource with no such change takes any data layer, also
  # none), compiles the field plan of each Account and Transfer change into its options, so that an error in a spec stops the build and the run
  # step reads a finished plan, and declares the record metadata the changes put on each
  # action with a change. It also checks the generic read actions and the Account
  # calculations.

  use Spark.Dsl.Transformer

  alias AshTigerBeetle.{Chain, Changes, Plan}
  alias AshTigerBeetle.Actions.Reads
  alias AshTigerBeetle.Resource.Values
  alias Spark.Dsl.Transformer
  alias Spark.Error.DslError

  @changes %{Changes.CreateAccounts => :account, Changes.CreateTransfers => :transfer}
  @actions %{
    AshTigerBeetle.Actions.CreateAccounts => :account,
    AshTigerBeetle.Actions.CreateTransfers => :transfer
  }
  @reads AshTigerBeetle.Actions.Reads.operations()

  # The typed results the changes put in the record metadata.
  @results %{
    account: AshTigerBeetle.CreateAccountResult,
    transfer: AshTigerBeetle.CreateTransferResult
  }
  @metadata_descriptions %{
    account:
      "The AshTigerBeetle.CreateAccountResult of each Account that " <>
        "AshTigerBeetle.Changes.CreateAccounts sent, in list order.",
    transfer:
      "The AshTigerBeetle.CreateTransferResult of each Transfer that " <>
        "AshTigerBeetle.Changes.CreateTransfers sent, in list order."
  }

  # See the opt-in clause in check_transfer_changes/3.
  @post_action_message """
  allow_post_action_authorization? true is refused on an action with \
  AshTigerBeetle.Changes.CreateTransfers: Ash would run the policy check after the Transfer \
  is written, and when the check fails, the row rolls back while the Transfer stays. Use a \
  check on the changeset, or a simple check that looks up related data before the action.\
  """

  # The ledger is immutable, and a destroy action deletes the row that holds
  # the ids of its events. A soft destroy (soft?: true) keeps the row, but is refused too: one
  # rule.
  @destroy_message """
  AshTigerBeetle changes go in create and update actions, not in destroy actions. A stored \
  event is immutable, and a destroy action deletes the row that holds the ids of its events. \
  To close a row, use an update action that marks it closed.\
  """

  # The changes call TigerBeetle inside the database transaction of the action, so that a
  # refused event rolls back the row. With `transaction? false` nothing rolls back: the row
  # stays, with no Transfer or no Account behind it.
  @no_transaction_message """
  transaction? false is refused on an action with an AshTigerBeetle change. With no \
  transaction, the row stays when TigerBeetle refuses an event, so the row has no Transfer \
  or no Account behind it. To record a failure on a row, use a second action or an \
  after_transaction hook.\
  """

  @impl true
  def after?(module), do: String.starts_with?(inspect(module), "Ash.Resource.Transformers.")

  @impl true
  def transform(dsl) do
    resource = Transformer.get_persisted(dsl, :module)

    with :ok <- refuse_global_changes(dsl, resource),
         {:ok, dsl} <- compile_calculations(dsl, resource),
         {:ok, dsl} <- compile_aggregates(dsl, resource) do
      dsl
      |> Transformer.get_entities([:actions])
      |> Enum.reduce_while({:ok, dsl}, fn action, {:ok, dsl} ->
        case compile_action(dsl, resource, action) do
          {:ok, ^action} ->
            {:cont, {:ok, dsl}}

          {:ok, new} ->
            {:cont,
             {:ok, Transformer.replace_entity(dsl, [:actions], new, &(&1.name == action.name))}}

          {:error, error} ->
            {:halt, {:error, error}}
        end
      end)
    end
  end

  # A change in the resource-level `changes` section runs for every action and would get no
  # compiled plan: a plan belongs to one create action or one update action.
  defp refuse_global_changes(dsl, resource) do
    if dsl |> Transformer.get_entities([:changes]) |> Enum.any?(&ours?/1) do
      {:error,
       DslError.exception(
         module: resource,
         path: [:changes],
         message:
           "AshTigerBeetle changes go inside a create action or an update action, not in the " <>
             "resource-level changes section"
       )}
    else
      :ok
    end
  end

  # An aggregate that reads a value from TigerBeetle cannot run as SQL: the database does
  # not have the value. The app declares such an aggregate with `tigerbeetle_sum` (and the
  # other kinds), which builds an Ash aggregate marked by its `implementation`. Each marked
  # aggregate becomes the aggregate calculation, with the same name, kind and options, which
  # computes the value in memory. The declaration gives the type, so the transformer does
  # not wait for the related resource to compile. The Fields verifier checks the
  # declarations after the compile.
  defp compile_aggregates(dsl, resource) do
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
  defp compile_calculations(dsl, resource) do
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
    case lookup(dsl, nil, {:attribute, name}) do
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

  # Only a database transaction can roll back the row when TigerBeetle refuses an event, so
  # the actions that write a row need AshPostgres. The generic actions write no row, and
  # the calculations and aggregates read: they take any data layer.
  defp data_layer_message(dsl) do
    got =
      case Transformer.get_persisted(dsl, :data_layer) do
        Ash.DataLayer.Simple -> "no data layer"
        other -> inspect(other)
      end

    """
    this action saves a row and creates Accounts or Transfers in TigerBeetle (it calls \
    `create_accounts` or `create_transfers`). Such an action needs the AshPostgres data \
    layer, got: #{got}. Only a database transaction can roll back the row when TigerBeetle \
    refuses an event, and other data layers are not supported yet. An action that saves no \
    row (a generic action, for example) takes any data layer, also none.\
    """
  end

  defp compile_action(dsl, resource, %{type: :action, run: {module, opts}} = action)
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
          Plan.Compile.compile(kind, {:argument, name}, &lookup(dsl, action, &1))
      end

    case result do
      {:ok, _plan} -> {:ok, action}
      {:error, message} -> {:error, error(resource, action, "#{inspect(module)}: #{message}")}
    end
  end

  defp compile_action(_dsl, resource, %{type: :action, run: {module, opts}} = action)
       when is_map_key(@reads, module) do
    op = Map.fetch!(@reads, module)

    case check_read(op, opts, action) do
      :ok -> {:ok, action}
      {:error, message} -> {:error, error(resource, action, "#{inspect(module)}: #{message}")}
    end
  end

  defp compile_action(dsl, resource, action) do
    changes = Map.get(action, :changes, [])

    cond do
      not Enum.any?(changes, &ours?/1) ->
        {:ok, action}

      # First: the data layer decides whether the action can write a row at all.
      Transformer.get_persisted(dsl, :data_layer) != AshPostgres.DataLayer ->
        {:error, error(resource, action, data_layer_message(dsl))}

      action.type == :destroy ->
        {:error, error(resource, action, @destroy_message)}

      action.type not in [:create, :update] ->
        {:error,
         error(
           resource,
           action,
           "AshTigerBeetle changes go in create and update actions, not in #{action.type} actions"
         )}

      Map.get(action, :transaction?) == false ->
        {:error, error(resource, action, @no_transaction_message)}

      true ->
        changes
        |> Enum.reduce_while({:ok, []}, fn change, {:ok, acc} ->
          case compile_change(dsl, action, change) do
            {:ok, change} -> {:cont, {:ok, [change | acc]}}
            {:error, message} -> {:halt, {:error, error(resource, action, message)}}
          end
        end)
        |> case do
          {:ok, compiled} -> check_transfer_changes(resource, action, Enum.reverse(compiled))
          error -> error
        end
    end
  end

  # No hidden partial state (AshTigerBeetle.Chain): one Transfer change for each action,
  # because two changes send two requests, which cannot be one linked chain; and a static
  # list whose flags are literal must already be one chain.
  defp check_transfer_changes(resource, action, changes) do
    plans =
      for %Ash.Resource.Change{change: {Changes.CreateTransfers, opts}} <- changes,
          {:ok, plan} <- [Plan.fetch(opts)],
          do: plan

    account_changes =
      Enum.count(changes, &match?(%Ash.Resource.Change{change: {Changes.CreateAccounts, _}}, &1))

    cond do
      length(plans) > 1 ->
        {:error,
         error(
           resource,
           action,
           "an action takes one AshTigerBeetle.Changes.CreateTransfers change: two changes send " <>
             "two requests, and two requests cannot be one linked chain, so a refusal of the " <>
             "second would leave the first stored behind a rolled-back row. Put all " <>
             "Transfers in one change as one linked chain"
         )}

      # One Account change for each action, as for Transfers.
      account_changes > 1 ->
        {:error,
         error(
           resource,
           action,
           "an action takes one AshTigerBeetle.Changes.CreateAccounts change: two changes send " <>
             "two requests. Put all Accounts in one change"
         )}

      (later = change_after_transfers(changes)) != nil ->
        {:error, error(resource, action, after_transfers_message(later))}

      Enum.any?(plans, &static_not_one_chain?/1) ->
        {:error,
         error(resource, action, "AshTigerBeetle.Changes.CreateTransfers: " <> Chain.message())}

      # With the opt-in, Ash runs a deferred policy check after
      # the after_action hooks, so a Transfer would stay while the row rolls back. The
      # Account change keeps the opt-in: an unreferenced Account is normal.
      plans != [] and Map.get(action, :allow_post_action_authorization?, false) ->
        {:error, error(resource, action, @post_action_message)}

      true ->
        declare_metadata(%{action | changes: changes})
    end
  end

  # The Transfer change runs last. A change
  # after it adds its after_action hook after the Transfer change's hook, so it runs after
  # TigerBeetle stored the Transfers, and when it fails the row rolls back while the
  # Transfers stay: TigerBeetle has no rollback. No exemptions: a reorder
  # always works. A validation after it is allowed. An Account change is not checked: an
  # unreferenced Account is normal.
  #
  # An emit (Ash signals) is a change here: Ash.Resource.Transformers.ResolveEmits replaces
  # each non-dynamic emit in place by an Ash.Resource.Change.EmitSignal change, whose opts
  # carry the emit's phase. Only an emit in phase
  # :after_action (Ash's default) is refused after the Transfer change. Its listener runs in
  # an after_action hook after the Transfer change's hook, and a failed listener rolls back
  # the row (a probe on b9d51d4). A :before_action emit runs before any after_action hook,
  # and an :after_transaction emit runs after the commit, so both compile in any position.
  # A dynamic?: true emit is not in the change list, so it is not seen.
  defp change_after_transfers(changes) do
    changes
    |> Enum.drop_while(
      &(not match?(%Ash.Resource.Change{change: {Changes.CreateTransfers, _}}, &1))
    )
    |> Enum.drop(1)
    |> Enum.find(&(match?(%Ash.Resource.Change{}, &1) and not outside_after_action?(&1)))
  end

  # A missing phase counts as :after_action, the default of an emit.
  defp outside_after_action?(%Ash.Resource.Change{
         change: {Ash.Resource.Change.EmitSignal, opts}
       }),
       do: opts[:phase] in [:before_action, :after_transaction]

  defp outside_after_action?(_change), do: false

  defp after_transfers_message(%Ash.Resource.Change{
         change: {Ash.Resource.Change.EmitSignal, opts}
       }) do
    "AshTigerBeetle.Changes.CreateTransfers must be the last change of the action, but the " <>
      "emit of #{inspect(opts[:signal_module])} #{inspect(opts[:signal])} comes after it in " <>
      "phase :after_action. Its listener runs after TigerBeetle stored the Transfers, and " <>
      "when it fails, the row rolls back while the Transfers stay. Move the emit " <>
      "before the Transfer change; an emit in phase :before_action or :after_transaction may " <>
      "stay after it"
  end

  defp after_transfers_message(%Ash.Resource.Change{change: {module, _opts}}) do
    "AshTigerBeetle.Changes.CreateTransfers must be the last change of the action, but " <>
      "#{inspect(module)} comes after it. A later change runs after TigerBeetle stored the " <>
      "Transfers, and when it fails, the row rolls back while the Transfers stay. " <>
      "Move #{inspect(module)} before the Transfer change; a validation may stay after it"
  end

  # Each action with a change declares the record
  # metadata the change puts (AshTigerBeetle.Changes.Run.metadata_key/1), with the typed
  # results, so Ash.Resource.Info and API extensions see it. A declaration the user wrote
  # with the same name stays as written.
  defp declare_metadata(action) do
    declared = Enum.map(action.metadata, & &1.name)

    kinds =
      for %Ash.Resource.Change{change: {module, _}} <- action.changes,
          kind = Map.get(@changes, module),
          kind != nil,
          do: kind

    metadata =
      for kind <- kinds, Changes.Run.metadata_key(kind) not in declared do
        # Fixed arguments: the build cannot fail.
        {:ok, metadata} =
          Ash.Resource.Builder.build_action_metadata(
            Changes.Run.metadata_key(kind),
            {:array, @results[kind]},
            description: @metadata_descriptions[kind]
          )

        metadata
      end

    {:ok, %{action | metadata: action.metadata ++ metadata}}
  end

  defp static_not_one_chain?(%Plan{kind: :transfer, events: events}) when is_list(events) do
    case Chain.static_links(events) do
      {:ok, links} -> not Chain.one_chain?(links)
      :unknown -> false
    end
  end

  defp static_not_one_chain?(_list_plan), do: false

  defp ours?(%Ash.Resource.Change{change: {module, _opts}}), do: Map.has_key?(@changes, module)
  defp ours?(_), do: false

  defp compile_change(dsl, action, %Ash.Resource.Change{change: {module, opts}} = change) do
    case Map.fetch(@changes, module) do
      {:ok, kind} ->
        option = Plan.Fields.option(kind)

        lookup = &lookup(dsl, action, &1)

        # The defaults go into the specs first, so every later check (the
        # plan, one linked chain, the verifier's warnings) and the run step see full specs.
        with :ok <- known_options(opts, option),
             {:ok, specs} <-
               Plan.Compile.apply_defaults(kind, opts[option], opts[:defaults], lookup),
             {:ok, plan} <- Plan.Compile.compile(kind, specs, lookup) do
          {:ok, %{change | change: {module, Plan.put(opts, plan)}}}
        else
          {:error, message} -> {:error, "#{inspect(module)}: #{message}"}
        end

      :error ->
        {:ok, change}
    end
  end

  defp compile_change(_dsl, _action, other), do: {:ok, other}

  defp known_options(opts, option) do
    case Keyword.keys(opts) -- [option, :defaults, Plan.key()] do
      [] ->
        :ok

      unknown ->
        {:error,
         "unknown options #{inspect(unknown)}; the options are #{inspect([option, :defaults])}"}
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

    cond do
      (unknown = Keyword.keys(opts) -- Reads.options(op)) != [] ->
        {:error,
         "unknown options #{inspect(unknown)}; " <>
           case Reads.options(op) do
             [] -> "the action takes no options"
             options -> "the options are #{inspect(options)}"
           end}

      Keyword.has_key?(opts, :check_empty) and not is_boolean(opts[:check_empty]) ->
        {:error, "the option :check_empty must be true or false"}

      action.returns == nil ->
        {:error, "the action must declare a return type, for example #{example(op)}"}

      (missing = required -- names) != [] ->
        {:error,
         "the action needs the arguments #{inspect(missing)}: without them TigerBeetle " <>
           "returns nothing"}

      true ->
        Enum.find_value(action.arguments, :ok, fn argument ->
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
        end)
    end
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
          Ash.Type.NewType.new_type?(type) ->
            type |> Ash.Type.NewType.subtype_of() |> Ash.Type.get_type() |> fits?(expected)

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

  defp lookup(dsl, _action, {:attribute, name}) do
    dsl
    |> Transformer.get_entities([:attributes])
    |> Enum.find(&(&1.name == name))
    |> case do
      nil -> :error
      attribute -> {:ok, attribute.type}
    end
  end

  defp lookup(_dsl, action, {:argument, name}) do
    case Enum.find(action.arguments, &(&1.name == name)) do
      nil -> :error
      argument -> {:ok, argument.type}
    end
  end

  defp error(resource, action, message) do
    DslError.exception(module: resource, path: [:actions, action.name], message: message)
  end
end
