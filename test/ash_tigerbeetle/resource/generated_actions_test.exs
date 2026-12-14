defmodule AshTigerBeetle.Resource.GeneratedActionsTest.Domain do
  @moduledoc false
  # A domain for the inline resources of the test, so an action input can be built.
  use Ash.Domain, validate_config_inclusion?: false

  resources do
    allow_unregistered? true
  end
end

defmodule AshTigerBeetle.Resource.GeneratedActionsTest do
  # The entities tigerbeetle_create_accounts .. tigerbeetle_query_transfers in Ash's actions
  # section. Each is the short form of a generic action of one TigerBeetle operation: it
  # builds the same action as the long form below, which is written out by hand from the
  # arguments that the operation takes.
  use ExUnit.Case, async: true

  alias AshTigerBeetle.Type.{ID, Unsigned32, Unsigned64}

  defp compile(actions) do
    name = Module.concat(__MODULE__, "R#{System.unique_integer([:positive])}")

    Code.eval_quoted(
      quote do
        defmodule unquote(name) do
          use Ash.Resource,
            domain: nil,
            data_layer: AshPostgres.DataLayer,
            extensions: [AshTigerBeetle.Resource]

          postgres do
            table "never_created"
            repo AshTigerBeetle.Test.Repo
          end

          attributes do
            tigerbeetle_id :id, primary_key?: true
          end

          actions do
            unquote(actions)
          end
        end
      end
    )

    name
  end

  # The account filter: account_id, limit and flags are needed; nil on the others is no
  # filter. The u32 and u64 fields have the types Unsigned32 and Unsigned64, which GraphQL writes as strings.
  @account_filter [
    account_id: {ID, false},
    user_data_128: {ID, true},
    user_data_64: {Unsigned64, true},
    user_data_32: {Unsigned32, true},
    code: {:integer, true},
    timestamp_min: {Unsigned64, true},
    timestamp_max: {Unsigned64, true},
    limit: {:integer, false},
    flags: {{:array, :atom}, false}
  ]

  # The query filter: only limit is needed.
  @query_filter [
    user_data_128: {ID, true},
    user_data_64: {Unsigned64, true},
    user_data_32: {Unsigned32, true},
    ledger: {Unsigned32, true},
    code: {:integer, true},
    timestamp_min: {Unsigned64, true},
    timestamp_max: {Unsigned64, true},
    limit: {:integer, false},
    flags: {{:array, :atom}, true}
  ]

  @operations [
    {:tigerbeetle_create_accounts, AshTigerBeetle.Actions.CreateAccounts,
     {:array, AshTigerBeetle.CreateAccountResult},
     [accounts: {{:array, AshTigerBeetle.Account}, false}]},
    {:tigerbeetle_create_transfers, AshTigerBeetle.Actions.CreateTransfers,
     {:array, AshTigerBeetle.CreateTransferResult},
     [transfers: {{:array, AshTigerBeetle.Transfer}, false}]},
    {:tigerbeetle_lookup_accounts, AshTigerBeetle.Actions.LookupAccounts,
     {:array, AshTigerBeetle.Account}, [ids: {{:array, ID}, false}]},
    {:tigerbeetle_lookup_transfers, AshTigerBeetle.Actions.LookupTransfers,
     {:array, AshTigerBeetle.Transfer}, [ids: {{:array, ID}, false}]},
    {:tigerbeetle_get_account_transfers, AshTigerBeetle.Actions.GetAccountTransfers,
     {:array, AshTigerBeetle.Transfer}, @account_filter},
    {:tigerbeetle_get_account_balances, AshTigerBeetle.Actions.GetAccountBalances,
     {:array, AshTigerBeetle.AccountBalance}, @account_filter},
    {:tigerbeetle_query_accounts, AshTigerBeetle.Actions.QueryAccounts,
     {:array, AshTigerBeetle.Account}, @query_filter},
    {:tigerbeetle_query_transfers, AshTigerBeetle.Actions.QueryTransfers,
     {:array, AshTigerBeetle.Transfer}, @query_filter}
  ]

  defp comparable(action) do
    arguments =
      Enum.map(action.arguments, &(&1 |> Map.from_struct() |> Map.delete(:__spark_metadata__)))

    action
    |> Map.from_struct()
    |> Map.drop([:name, :__spark_metadata__])
    |> Map.put(:arguments, arguments)
  end

  test "each entity builds the same action as the long form" do
    for {entity, module, returns, arguments} <- @operations do
      # A lookup can give nil for an id: its list allows nil items, which AshGraphql needs.
      constraints =
        if module in [
             AshTigerBeetle.Actions.LookupAccounts,
             AshTigerBeetle.Actions.LookupTransfers
           ],
           do: [nil_items?: true],
           else: []

      long_arguments =
        for {name, {type, allow_nil?}} <- arguments do
          quote do
            argument unquote(name), unquote(Macro.escape(type)), allow_nil?: unquote(allow_nil?)
          end
        end

      resource =
        compile(
          quote do
            unquote(entity)(:short)

            action :long, unquote(Macro.escape(returns)) do
              unquote_splicing(long_arguments)
              constraints unquote(constraints)
              run unquote(module)
            end
          end
        )

      short = Ash.Resource.Info.action(resource, :short)
      long = Ash.Resource.Info.action(resource, :long)

      assert short.run == {module, []}, inspect(entity)
      assert comparable(short) == comparable(long), inspect(entity)
    end
  end

  test "the do block takes Ash's action options and entities" do
    resource =
      compile(
        quote do
          tigerbeetle_create_transfers :pay_out do
            description "Pays out."
            public? false
            argument :batch_id, :uuid
            prepare fn input, _context -> input end
          end
        end
      )

    action = Ash.Resource.Info.action(resource, :pay_out)
    assert action.description == "Pays out."
    assert action.public? == false
    assert Enum.map(action.arguments, & &1.name) == [:transfers, :batch_id]
    assert length(action.preparations) == 1
  end

  test "an argument declared again replaces the generated one in its place" do
    resource =
      compile(
        quote do
          tigerbeetle_query_transfers :recent do
            argument :limit, :integer, allow_nil?: false, default: 10
            argument :code, AshTigerBeetle.Test.Ledger.TransferCode
          end
        end
      )

    action = Ash.Resource.Info.action(resource, :recent)
    assert Enum.map(action.arguments, & &1.name) == Keyword.keys(@query_filter)

    limit = Enum.find(action.arguments, &(&1.name == :limit))
    assert limit.default == 10

    code = Enum.find(action.arguments, &(&1.name == :code))
    assert code.type == AshTigerBeetle.Test.Ledger.TransferCode
  end

  test "a preparation can set a needed argument that is declared again as nullable" do
    resource =
      compile(
        quote do
          tigerbeetle_get_account_transfers :wallet_transfers do
            argument :wallet_id, AshTigerBeetle.Type.ID, allow_nil?: false
            argument :account_id, AshTigerBeetle.Type.ID

            prepare fn input, _context ->
              Ash.ActionInput.set_argument(input, :account_id, input.arguments.wallet_id)
            end
          end
        end
      )

    input =
      Ash.ActionInput.for_action(
        resource,
        :wallet_transfers,
        %{wallet_id: 42, limit: 10, flags: [:debits]},
        domain: __MODULE__.Domain
      )

    assert input.valid?
    assert input.arguments.account_id == input.arguments.wallet_id
  end

  test "an argument declared again with a wrong type does not compile" do
    for {entity, argument, type, pattern} <- [
          {:tigerbeetle_query_accounts, :code, :string, ~r/the argument :code has the type/},
          {:tigerbeetle_create_transfers, :transfers, {:array, :map}, ~r/:transfers/}
        ] do
      assert_raise Spark.Error.DslError, pattern, fn ->
        compile(
          quote do
            unquote(entity)(:wrong) do
              argument unquote(argument), unquote(type)
            end
          end
        )
      end
    end
  end

  test "get_account_balances takes check_empty, the option of its run module" do
    resource =
      compile(
        quote do
          tigerbeetle_get_account_balances :history
          tigerbeetle_get_account_balances :poll, check_empty: false
          tigerbeetle_get_account_balances :checked, check_empty: true
        end
      )

    module = AshTigerBeetle.Actions.GetAccountBalances
    assert Ash.Resource.Info.action(resource, :history).run == {module, []}
    assert Ash.Resource.Info.action(resource, :poll).run == {module, [check_empty: false]}
    assert Ash.Resource.Info.action(resource, :checked).run == {module, []}

    assert_raise Spark.Error.DslError, fn ->
      compile(
        quote do
          tigerbeetle_get_account_transfers :other, check_empty: false
        end
      )
    end
  end

  test "returns and run are fixed" do
    for option <- [
          quote(do: [returns: :map]),
          quote(do: [run: AshTigerBeetle.Actions.CreateAccounts])
        ] do
      assert_raise Spark.Error.DslError, fn ->
        compile(
          quote do
            tigerbeetle_create_transfers :fixed, unquote(option)
          end
        )
      end
    end
  end
end
