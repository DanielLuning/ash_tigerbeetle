defmodule AshTigerBeetle.Resource.Verifiers.Fields do
  @moduledoc false
  # Warnings only (a verifier error is a warning unless --warnings-as-errors, design.md
  # section 9, item 2):
  #   * a static flag list that TigerBeetle must refuse (section 5, item 1);
  #   * a field that uses an Ash template, which stops Ash from batching (section 4.2, item 3);
  #   * research-6je.34 (Daniel, 2026-12-01): two static specs with the same id source
  #     (item 4), a Transfer whose debit and credit accounts have the same source (item 5),
  #     a pending Transfer with no timeout source (item 7), and a resource-level change that
  #     runs after the Transfer change of an action (item 1).

  use Spark.Dsl.Verifier

  alias AshTigerBeetle.Changes.CreateTransfers
  alias AshTigerBeetle.Plan
  alias AshTigerBeetle.Plan.Fields
  alias Spark.Dsl.Verifier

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

    :ok
  end

  @doc """
  The fields of a static spec as a map, field => source. Defaults for the specs
  (research-6je.33) need no change here: that branch merges the defaults into the specs in
  the CompilePlans transformer before the plan is built, so the verifier already sees full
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

    templates =
      for {field, {:constant, value}} <- event, Fields.template?(value) do
        "#{field} uses an Ash template (#{inspect(value)}); in a bulk action this makes Ash " <>
          "run the change once for each record. Use {:argument, name} or {:attribute, name}."
      end

    flags =
      case spec[:flags] do
        {:constant, flags} when is_list(flags) -> flag_warnings(kind, flags)
        _ -> []
      end

    templates ++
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

  # Item 4: an id is one event in TigerBeetle, so a second spec with the same id source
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

  # Item 5: TigerBeetle refuses a Transfer whose two accounts are the same. Both missing, or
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

  # Item 7: a pending Transfer is held until it is posted or voided; if the row rolls back
  # after TigerBeetle stored it (ADR 0002), nothing posts or voids it, and the timeout is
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

  # Item 1 (Daniel, 2026-12-01): Ash runs the resource-level changes after the action's own
  # changes (Ash.Changeset run_action_changes/6), so each one whose `on` covers the action
  # runs after the Transfer change. A warning, not an error. Silent when the change's `where`
  # holds `negate(action_is(...))` that names this action: Ash then never runs it there
  # (Daniel, 2026-12-01).
  defp global_change_warnings(action, changes, global_changes) do
    transfers? =
      Enum.any?(changes, &match?(%Ash.Resource.Change{change: {CreateTransfers, _}}, &1))

    for %Ash.Resource.Change{change: {module, _opts}} = change <- global_changes,
        transfers?,
        action.type in List.wrap(change.on),
        not left_out_by_where?(change.where, action.name) do
      "the resource-level change #{inspect(module)} runs after " <>
        "AshTigerBeetle.Changes.CreateTransfers: Ash runs the resource-level changes after " <>
        "the action's changes. When it fails, the row rolls back while the Transfers stay " <>
        "(ADR 0002). Move it into the action, before the Transfer change, or leave " <>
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
