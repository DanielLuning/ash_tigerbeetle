defmodule AshTigerBeetle.Resource.Compile.RowChanges do
  @moduledoc false
  # The row changes: a create or update action that saves a row and calls the Account change
  # or the Transfer change. This part of the compile step
  #
  #   * refuses such an action on every data layer but AshPostgres (a resource with no such
  #     change takes any data layer, also none), in a destroy action, with
  #     `transaction? false`, and as the action of a signal listener;
  #   * refuses a change in the resource-level `changes` section, which would get no plan;
  #   * compiles the field plan of each change into the options of the change, so that an
  #     error in a spec stops the build and the run step reads a finished plan;
  #   * checks that the Transfer change is the last change and that the events are one
  #     chain, and declares the record metadata that the changes put on the action.
  #
  # The transformer `Transformers.Compile` calls it, and the verifier of the same name
  # warns about the specs that it accepts.

  alias Ash.Resource.Builder
  alias AshTigerBeetle.{Chain, Changes, Plan}
  alias AshTigerBeetle.Resource.DslState
  alias Spark.Dsl.Transformer
  alias Spark.Error.DslError

  @changes %{Changes.CreateAccounts => :account, Changes.CreateTransfers => :transfer}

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

  # A change in the resource-level `changes` section runs for every action and would get no
  # compiled plan: a plan belongs to one create action or one update action.
  @doc "`:ok`, or `{:error, error}` when a change of the extension is in the `changes` section."
  def refuse_global_changes(dsl, resource) do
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

  @doc """
  Checks a row action, compiles its plans and declares its metadata: `{:ok, action}` or
  `{:error, error}`. An action with no change of the extension comes back as it is.
  """
  def compile_action(dsl, resource, action) do
    changes = Map.get(action, :changes, [])

    if Enum.any?(changes, &ours?/1) do
      with :ok <- check_row_action(dsl, action),
           :ok <- check_listeners(dsl, action),
           {:ok, compiled} <- compile_changes(dsl, action, changes) do
        check_transfer_changes(resource, action, compiled)
      else
        {:error, message} -> {:error, DslState.action_error(resource, action, message)}
      end
    else
      {:ok, action}
    end
  end

  # `:ok` when the action can hold changes of the extension, else `{:error, message}`.
  defp check_row_action(dsl, action) do
    cond do
      # First: the data layer decides whether the action can write a row at all.
      Transformer.get_persisted(dsl, :data_layer) != AshPostgres.DataLayer ->
        {:error, data_layer_message(dsl)}

      action.type == :destroy ->
        {:error, @destroy_message}

      action.type not in [:create, :update] ->
        {:error,
         "AshTigerBeetle changes go in create and update actions, not in #{action.type} actions"}

      Map.get(action, :transaction?) == false ->
        {:error, @no_transaction_message}

      true ->
        :ok
    end
  end

  # Ash runs a create or update listener of a signal as a bulk action
  # (`Ash.Signals.run_listener/3`), and the changes refuse every bulk action. Such a listener
  # could never run: each emit would fail. The inline delivery calls that function, and Ash
  # documents it as the function that a delivery which runs listeners later calls, so the
  # check refuses the listener whatever its delivery is. A destroy action cannot hold a
  # change, and a generic action listener runs with `Ash.run_action`, so it can write events.
  #
  # The listeners are read from the `signals_in` entities, as Ash's `DefineSignalListeners`
  # reads them. That module is a persister, and Spark runs every persister after all
  # transformers, this one included, so `Ash.Resource.Info.signal_listeners/1` is still empty
  # here (Ash 3.42.1). A listener's action is its name unless it sets `action`.
  defp check_listeners(dsl, action) do
    listeners =
      for source <- Transformer.get_entities(dsl, [:signals_in]),
          listener <- source.listeners,
          (listener.action || listener.name) == action.name,
          do: %{listener | signal_module: source.signal_module}

    case listeners do
      [] -> :ok
      [listener | _] -> {:error, listener_message(listener, action)}
    end
  end

  defp listener_message(listener, action) do
    """
    the listener #{inspect(listener.name)} of #{inspect(listener.signal_module)} \
    #{inspect(listener.signal)} runs this #{action.type} action, which holds an AshTigerBeetle \
    change. Ash runs a #{action.type} listener as a bulk action, and the changes refuse bulk \
    actions (AshTigerBeetle.Error.BulkNotSupported), so every emit of the signal would fail. \
    Listen with a generic action instead. It can call this action with Ash.#{action.type} \
    once for each signal, or send the events with a generic create action \
    (tigerbeetle_create_transfers). A generic create action gives a refused event as a \
    result, not as an error, so the listener must check the results and return an error.\
    """
  end

  defp compile_changes(dsl, action, changes) do
    changes
    |> Enum.reduce_while({:ok, []}, fn change, {:ok, acc} ->
      case compile_change(dsl, action, change) do
        {:ok, change} -> {:cont, {:ok, [change | acc]}}
        {:error, message} -> {:halt, {:error, message}}
      end
    end)
    |> then(fn
      {:ok, compiled} -> {:ok, Enum.reverse(compiled)}
      error -> error
    end)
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
      match?([_, _ | _], plans) ->
        {:error,
         DslState.action_error(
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
         DslState.action_error(
           resource,
           action,
           "an action takes one AshTigerBeetle.Changes.CreateAccounts change: two changes send " <>
             "two requests. Put all Accounts in one change"
         )}

      (later = change_after_transfers(changes)) != nil ->
        {:error, DslState.action_error(resource, action, after_transfers_message(later))}

      Enum.any?(plans, &static_not_one_chain?/1) ->
        {:error,
         DslState.action_error(
           resource,
           action,
           "AshTigerBeetle.Changes.CreateTransfers: " <> Chain.message()
         )}

      # With the opt-in, Ash runs a deferred policy check after
      # the after_action hooks, so a Transfer would stay while the row rolls back. The
      # Account change keeps the opt-in: an unreferenced Account is normal.
      plans != [] and Map.get(action, :allow_post_action_authorization?, false) ->
        {:error, DslState.action_error(resource, action, @post_action_message)}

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
          Builder.build_action_metadata(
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

        lookup = &DslState.type(dsl, action, &1)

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
end
