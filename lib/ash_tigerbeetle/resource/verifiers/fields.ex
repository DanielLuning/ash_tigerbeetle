defmodule AshTigerBeetle.Resource.Verifiers.Fields do
  @moduledoc false
  # Warnings only (a verifier error is a warning unless --warnings-as-errors, design.md
  # section 9, item 2):
  #   * a static flag list that TigerBeetle must refuse (section 5, item 1);
  #   * a field that uses an Ash template, which stops Ash from batching (section 4.2, item 3).

  use Spark.Dsl.Verifier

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

    for action <- Verifier.get_entities(dsl, [:actions]),
        %Ash.Resource.Change{change: {_module, opts}} <- Map.get(action, :changes, []),
        plan = opts[:__plan__],
        plan != nil,
        # A list argument (plan[:list]) has no static events to check.
        {event, index} <- Enum.with_index(plan[:events] || []),
        warning <- warnings(plan[:kind], event) do
      IO.warn(
        "#{inspect(resource)} action #{inspect(action.name)}, " <>
          "#{AshTigerBeetle.Plan.option(plan[:kind])}[#{index}]: #{warning}",
        []
      )
    end

    :ok
  end

  @doc false
  def warnings(kind, event) do
    templates =
      for {field, {:constant, value}} <- event, AshTigerBeetle.Plan.template?(value) do
        "#{field} uses an Ash template (#{inspect(value)}); in a bulk action this makes Ash " <>
          "run the change once for each record. Use {:argument, name} or {:attribute, name}."
      end

    flags =
      case event[:flags] do
        {:constant, flags} when is_list(flags) -> flag_warnings(kind, flags)
        _ -> []
      end

    templates ++ flags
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
end
