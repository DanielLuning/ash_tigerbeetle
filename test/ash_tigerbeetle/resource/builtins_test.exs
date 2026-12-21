defmodule AshTigerBeetle.Resource.BuiltinsTest do
  # `change create_transfers(...)` and `change create_accounts(...)` in a resource with the
  # AshTigerBeetle.Resource extension.
  use ExUnit.Case, async: true

  alias Ash.Resource.Info
  alias AshTigerBeetle.Changes.CreateAccounts
  alias AshTigerBeetle.Changes.CreateTransfers
  alias AshTigerBeetle.Resource.Builtins

  defmodule Domain do
    @moduledoc false
    # Takes the resources the tests compile, for a code interface on the resource.
    use Ash.Domain, validate_config_inclusion?: false

    resources do
      allow_unregistered? true
    end
  end

  defp compile(body) do
    name = Module.concat(__MODULE__, "R#{System.unique_integer([:positive])}")

    {{:module, module, _, _}, _} =
      Code.eval_quoted(
        quote do
          defmodule unquote(name) do
            unquote(body)
          end
        end
      )

    module
  end

  # Returns the compile error and the diagnostics the compiler printed, for a body that
  # must not compile.
  defp compile_error(body) do
    {result, diagnostics} =
      Code.with_diagnostics(fn ->
        try do
          compile(body)
        rescue
          error -> {:error, error}
        end
      end)

    assert {:error, error} = result
    {error, Enum.map_join(diagnostics, "\n", & &1.message)}
  end

  # A code interface on the resource needs a domain.
  defp resource(actions, rest \\ nil, domain \\ nil) do
    quote do
      use Ash.Resource,
        domain: unquote(domain),
        validate_domain_inclusion?: false,
        data_layer: AshPostgres.DataLayer,
        extensions: [AshTigerBeetle.Resource]

      postgres do
        table "never_created"
        repo AshTigerBeetle.Test.Repo
      end

      attributes do
        attribute :id, AshTigerBeetle.Type.ID, primary_key?: true, allow_nil?: false
        attribute :account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      end

      actions do
        defaults [:read]
        unquote(actions)
      end

      unquote(rest)
    end
  end

  @open (quote do
           create :open do
             change create_accounts(
                      accounts: [[id: {:attribute, :account_id}, ledger: 1, code: 1]]
                    )

             change create_transfers(
                      transfers: [
                        [
                          id: {:attribute, :id},
                          debit_account_id: 1,
                          credit_account_id: {:attribute, :account_id},
                          amount: 1,
                          ledger: 1,
                          code: 1
                        ]
                      ]
                    )
           end
         end)

  defp changes(module, action) do
    for %Ash.Resource.Change{change: {change, opts}} <-
          Info.action(module, action).changes,
        change in [CreateAccounts, CreateTransfers],
        do: {change, Keyword.has_key?(opts, :__plan__)}
  end

  test "each function returns the change tuple" do
    assert Builtins.create_transfers(transfers: {:argument, :transfers}) ==
             {CreateTransfers, transfers: {:argument, :transfers}}

    assert Builtins.create_accounts(accounts: {:argument, :accounts}) ==
             {CreateAccounts, accounts: {:argument, :accounts}}
  end

  test "the function form compiles in an action, and both changes get their plan" do
    module = compile(resource(@open))
    assert changes(module, :open) == [{CreateAccounts, true}, {CreateTransfers, true}]
  end

  test "a function-form error is the same compile error as the tuple form" do
    function_form =
      quote(do: create(:c, do: change(create_transfers(transfers: [[amount: 1]]))))

    tuple_form =
      quote(do: create(:c, do: change({CreateTransfers, transfers: [[amount: 1]]})))

    function_error =
      assert_raise(Spark.Error.DslError, fn -> compile(resource(function_form)) end)

    tuple_error = assert_raise(Spark.Error.DslError, fn -> compile(resource(tuple_form)) end)

    # The first line names the resource module, which differs.
    [_, function_message] = String.split(Exception.message(function_error), "\n", parts: 2)
    [_, tuple_message] = String.split(Exception.message(tuple_error), "\n", parts: 2)

    assert function_message =~ "the id field needs a source"
    assert function_message == tuple_message
  end

  describe "a function of the same name in the resource module" do
    # The extension imports the functions into the whole resource module (Spark
    # module_imports), so an unqualified call to a local function of the same name is
    # ambiguous.
    for {name, call} <- [
          {"create_transfers", quote(do: create_transfers([]))},
          {"create_accounts", quote(do: create_accounts([]))}
        ] do
      test "a local #{name}/1 called unqualified in a def does not compile" do
        name = String.to_atom(unquote(name))
        call = unquote(Macro.escape(call))

        rest =
          quote do
            def unquote(name)(list), do: list
            def run, do: unquote(call)
          end

        {error, diagnostics} = compile_error(resource(@open, rest))
        assert %CompileError{} = error

        assert diagnostics =~
                 "imported AshTigerBeetle.Resource.Builtins.#{name}/1 conflicts with local function"
      end
    end

    for {name, type, implementation} <- [
          {"create_transfers", AshTigerBeetle.Transfer, AshTigerBeetle.Actions.CreateTransfers},
          {"create_accounts", AshTigerBeetle.Account, AshTigerBeetle.Actions.CreateAccounts}
        ] do
      test "a resource code interface :#{name} called unqualified in a def does not compile" do
        name = String.to_atom(unquote(name))
        argument = if name == :create_transfers, do: :transfers, else: :accounts
        type = unquote(type)
        implementation = unquote(implementation)

        actions =
          quote do
            unquote(@open)

            action unquote(name), {:array, :map} do
              argument unquote(argument), {:array, unquote(type)}, allow_nil?: false
              run unquote(implementation)
            end
          end

        rest =
          quote do
            code_interface do
              define unquote(name), args: [unquote(argument)]
            end

            def run(list), do: unquote(name)(list)
          end

        {error, diagnostics} = compile_error(resource(actions, rest, __MODULE__.Domain))
        assert %CompileError{} = error

        assert diagnostics =~
                 "imported AshTigerBeetle.Resource.Builtins.#{name}/1 conflicts with local function"
      end
    end

    test "a local function of the same name does not change the change in the action" do
      rest =
        quote do
          def create_transfers(list), do: list
          def create_accounts(list), do: list
        end

      module = compile(resource(@open, rest))
      assert changes(module, :open) == [{CreateAccounts, true}, {CreateTransfers, true}]
    end

    test "fix: call the local function qualified" do
      rest =
        quote do
          def create_transfers(list), do: list
          def run, do: __MODULE__.create_transfers([])
        end

      module = compile(resource(@open, rest))
      assert module.run() == []
      assert changes(module, :open) == [{CreateAccounts, true}, {CreateTransfers, true}]
    end

    test "fix: drop the import after the actions block" do
      rest =
        quote do
          import AshTigerBeetle.Resource.Builtins, only: []

          def create_transfers(list), do: list
          def run, do: create_transfers([])
        end

      module = compile(resource(@open, rest))
      assert module.run() == []
      assert changes(module, :open) == [{CreateAccounts, true}, {CreateTransfers, true}]
    end

    test "fix: a code interface with another name" do
      actions =
        quote do
          unquote(@open)

          action :create_transfers, {:array, :map} do
            argument :transfers, {:array, AshTigerBeetle.Transfer}, allow_nil?: false
            run AshTigerBeetle.Actions.CreateTransfers
          end
        end

      rest =
        quote do
          code_interface do
            define :send_transfers, action: :create_transfers, args: [:transfers]
          end

          def run(transfers), do: send_transfers(transfers)
        end

      module = compile(resource(actions, rest, __MODULE__.Domain))
      assert function_exported?(module, :run, 1)
      assert function_exported?(module, :send_transfers, 1)
    end
  end
end
