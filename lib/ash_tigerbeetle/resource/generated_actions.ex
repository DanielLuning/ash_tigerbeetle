defmodule AshTigerBeetle.Resource.GeneratedActions do
  @moduledoc false
  # The entities tigerbeetle_create_accounts .. tigerbeetle_query_transfers, added to Ash's
  # actions section by AshTigerBeetle.Resource. Each is the short form of a generic action
  # of one TigerBeetle operation: a copy of Ash's `action` entity whose return type and run
  # module are fixed, so it takes every option and nested entity of `action` (description,
  # options, arguments and preparations) and builds the same Ash.Resource.Actions.Action
  # struct as the long form.
  #
  # The transform adds the arguments that the operation takes, with TigerBeetle's names: the
  # list (transfers, accounts or ids), or each filter field. An argument that TigerBeetle
  # needs is never nil and has no default; the extension invents no value. An argument
  # that the do block declares again replaces the generated one in its place, so an app
  # sets its own type or default; the other arguments of the do block come after. The
  # compile-time check of the long form then checks the result.

  alias Ash.Resource.Actions.Action
  alias Ash.Resource.Builder
  alias Ash.Resource.Dsl
  alias AshTigerBeetle.Actions
  alias AshTigerBeetle.Actions.Reads
  alias AshTigerBeetle.Plan.Fields

  [ash_action] =
    for section <- Dsl.sections(),
        section.name == :actions,
        entity <- section.entities,
        entity.name == :action,
        do: entity

  @ash_action ash_action

  # {operation, run module, return type, what the action does}
  @operations [
    {:create_accounts, Actions.CreateAccounts, {:array, AshTigerBeetle.CreateAccountResult},
     "creates the Accounts of the argument `accounts`, a list of `AshTigerBeetle.Account`"},
    {:create_transfers, Actions.CreateTransfers, {:array, AshTigerBeetle.CreateTransferResult},
     "creates the Transfers of the argument `transfers`, a list of `AshTigerBeetle.Transfer`"},
    {:lookup_accounts, Actions.LookupAccounts, {:array, AshTigerBeetle.Account},
     "looks up the Accounts of the argument `ids`"},
    {:lookup_transfers, Actions.LookupTransfers, {:array, AshTigerBeetle.Transfer},
     "looks up the Transfers of the argument `ids`"},
    {:get_account_transfers, Actions.GetAccountTransfers, {:array, AshTigerBeetle.Transfer},
     "reads the Transfers of one Account, with one argument for each filter field"},
    {:get_account_balances, Actions.GetAccountBalances, {:array, AshTigerBeetle.AccountBalance},
     "reads the balance history of one Account, with one argument for each filter field"},
    {:query_accounts, Actions.QueryAccounts, {:array, AshTigerBeetle.Account},
     "reads the Accounts that match a filter, with one argument for each filter field"},
    {:query_transfers, Actions.QueryTransfers, {:array, AshTigerBeetle.Transfer},
     "reads the Transfers that match a filter, with one argument for each filter field"}
  ]

  @doc "The entities, one for each TigerBeetle operation."
  def entities do
    ash_action = link_to_hexdocs(@ash_action)

    for {op, module, returns, what} <- @operations do
      name = :"tigerbeetle_#{op}"

      %{
        ash_action
        | name: name,
          args: [:name],
          describe: """
          A generic action that #{what}: the short form of an `action` that declares
          `#{inspect(returns)}` and `run #{inspect(module)}`. See `#{inspect(module)}`.

          It takes the options and the nested entities of `d:Ash.Resource.Dsl.actions.action`,
          except `returns`, `constraints` and `run`. #{arguments_doc(op)}
          """,
          examples: examples(name, op),
          schema: Keyword.drop(@ash_action.schema, [:returns, :constraints, :run]) ++ options(op),
          auto_set_fields: [returns: returns, constraints: constraints(op)] ++ run(op, module),
          transform: {__MODULE__, :transform, [op]}
      }
    end
  end

  # Ash's texts link to Ash's guides by their path in Ash's repository (for example the
  # `sensitive?` option of an argument). On the reference page of this package that path does
  # not exist, so each such link goes to the guide on hexdocs.pm instead.
  defp link_to_hexdocs(%Spark.Dsl.Entity{} = entity) do
    %{
      entity
      | describe: hexdocs_links(entity.describe),
        schema: Enum.map(entity.schema, &option_link_to_hexdocs/1),
        entities:
          Enum.map(entity.entities, fn {key, nested} ->
            {key, Enum.map(nested, &link_to_hexdocs/1)}
          end)
    }
  end

  defp option_link_to_hexdocs({name, opts}) do
    case Keyword.fetch(opts, :doc) do
      {:ok, doc} -> {name, Keyword.put(opts, :doc, hexdocs_links(doc))}
      :error -> {name, opts}
    end
  end

  defp hexdocs_links(text) when is_binary(text),
    do:
      Regex.replace(
        ~r{\]\(/documentation/(?:[^)#]*/)?([^/)#]+)\.md(#[^)]*)?\)},
        text,
        "](https://hexdocs.pm/ash/\\1.html\\2)"
      )

  defp hexdocs_links(other), do: other

  defp examples(name, :get_account_balances),
    do: ["#{name} :get_account_balances", "#{name} :poll_balances, check_empty: false"]

  defp examples(name, op), do: ["#{name} :#{op}"]

  # A lookup gives nil for an id that no record has, so its list can hold nil. AshGraphql types
  # the items of the list from this constraint, and a non-null item makes the whole response
  # fail for one missing id.
  defp constraints(op) when op in [:lookup_accounts, :lookup_transfers], do: [nil_items?: true]
  defp constraints(_op), do: []

  # The options of the run module. get_account_balances has `check_empty`; the option is
  # written into the `run` field (Spark's `as:`), and the transform turns it into the run
  # module's options, so the struct stays Ash's Action struct.
  defp options(:get_account_balances) do
    [
      check_empty: [
        type: :boolean,
        default: true,
        as: :run,
        doc:
          "On an empty result, one lookup tells a missing Account from an Account without " <>
            "the `history` flag. `false` turns the lookup off, for a call that often matches " <>
            "nothing, such as a poll. See `AshTigerBeetle.Actions.GetAccountBalances`."
      ]
    ]
  end

  defp options(_op), do: []

  defp run(:get_account_balances, _module), do: []
  defp run(_op, module), do: [run: {module, []}]

  defp run_options(:get_account_balances, true), do: []
  defp run_options(:get_account_balances, false), do: [check_empty: false]

  @doc false
  def transform(action, op) do
    declared = Map.new(action.arguments, &{&1.name, &1})

    generated =
      for {name, type, allow_nil?} <- arguments(op) do
        case Map.fetch(declared, name) do
          {:ok, argument} ->
            argument

          :error ->
            {:ok, argument} =
              Builder.build_action_argument(name, type, allow_nil?: allow_nil?)

            argument
        end
      end

    names = Enum.map(generated, & &1.name)
    others = Enum.reject(action.arguments, &(&1.name in names))

    action =
      case action.run do
        check_empty when is_boolean(check_empty) ->
          %{action | run: {Actions.GetAccountBalances, run_options(op, check_empty)}}

        _run ->
          action
      end

    Action.transform(%{action | arguments: generated ++ others})
  end

  # {name, type, allow_nil?} for each argument of an operation.
  defp arguments(op) when op in [:create_accounts, :create_transfers] do
    kind = if op == :create_accounts, do: :account, else: :transfer
    [{Fields.option(kind), {:array, Fields.struct_type(kind)}, false}]
  end

  defp arguments(op) do
    {fields, required} = Reads.generated_arguments(op)
    for {name, type} <- fields, do: {name, type, name not in required}
  end

  defp arguments_doc(op) do
    case arguments(op) do
      [{name, type, false}] ->
        "It adds the argument `#{name}` of type `#{inspect(type)}`, never nil (an empty " <>
          "list sends no request)."

      arguments ->
        needed = for {name, _type, false} <- arguments, do: name
        optional = for {name, _type, true} <- arguments, do: name

        needed_doc =
          case needed do
            [one] ->
              "`#{one}` is never nil and has no default: TigerBeetle returns nothing without it."

            many ->
              "#{names_doc(many)} are never nil and have no default: TigerBeetle returns " <>
                "nothing without them."
          end

        "It adds an argument for each filter field, with TigerBeetle's name and its type (the " <>
          "types `AshTigerBeetle.Type.Unsigned32` and `AshTigerBeetle.Type.Unsigned64` for the u32 and u64 " <>
          "fields). " <>
          "#{needed_doc} #{names_doc(optional)} may be nil, which is no " <>
          "filter on that field. Declare an argument again in the do block to give it " <>
          "another type (an `Ash.Type.NewType` of the base type, or an `Ash.Type.Enum` for " <>
          "`flags`), a default or `allow_nil?`; it replaces the generated one."
    end
  end

  defp names_doc(names), do: Enum.map_join(names, ", ", &"`#{&1}`")
end
