defmodule AshTigerBeetle.Actions.ReadActionsCompileTest do
  # The compile checks of the read actions: options, a return type, the argument names,
  # the arguments that TigerBeetle needs for any result, and the argument types.
  use ExUnit.Case, async: true

  defp compile(action) do
    name = Module.concat(__MODULE__, "R#{System.unique_integer([:positive])}")

    {{:module, module, _, _}, _} =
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
              uuid_primary_key :id
            end

            actions do
              unquote(action)
            end
          end
        end
      )

    module
  end

  defp compile_error(action) do
    error = assert_raise Spark.Error.DslError, fn -> compile(action) end
    error.message
  end

  test "a read action with its arguments compiles" do
    compile(
      quote do
        action :history, {:array, AshTigerBeetle.AccountBalance} do
          argument :account_id, AshTigerBeetle.Type.ID
          argument :limit, :integer
          argument :flags, {:array, :atom}
          argument :user_data_64, :integer
          run {AshTigerBeetle.Actions.GetAccountBalances, check_empty: false}
        end

        action :lookup, {:array, AshTigerBeetle.Transfer} do
          argument :ids, {:array, AshTigerBeetle.Type.ID}
          run AshTigerBeetle.Actions.LookupTransfers
        end
      end
    )
  end

  test "an argument of the app's own compiles; one that looks like a field is a warning" do
    warnings =
      ExUnit.CaptureIO.capture_io(:stderr, fn ->
        compile(
          quote do
            action :find, {:array, AshTigerBeetle.Account} do
              argument :limit, :integer
              argument :wallet_id, :uuid
              argument :user_data128, :integer
              argument :Ledger, :string
              run AshTigerBeetle.Actions.QueryAccounts
            end
          end
        )
      end)

    assert warnings =~
             "action :find: the argument :user_data128 is not a field of " <>
               "AshTigerBeetle.Actions.QueryAccounts, so the action does not use it. " <>
               "Did you mean :user_data_128?"

    assert warnings =~ "the argument :Ledger is not a field"
    assert warnings =~ "Did you mean :ledger?"
    refute warnings =~ ":wallet_id"
  end

  test "an argument that TigerBeetle needs for any result is required" do
    message =
      compile_error(
        quote do
          action :transfers, {:array, AshTigerBeetle.Transfer} do
            argument :account_id, AshTigerBeetle.Type.ID
            argument :limit, :integer
            run AshTigerBeetle.Actions.GetAccountTransfers
          end
        end
      )

    assert message =~ "needs the arguments [:flags]"

    assert compile_error(
             quote do
               action :find, {:array, AshTigerBeetle.Transfer} do
                 argument :ledger, :integer
                 run AshTigerBeetle.Actions.QueryTransfers
               end
             end
           ) =~ "needs the arguments [:limit]"

    assert compile_error(
             quote do
               action :lookup, {:array, AshTigerBeetle.Account} do
                 run AshTigerBeetle.Actions.LookupAccounts
               end
             end
           ) =~ "needs the arguments [:ids]"
  end

  test "an argument with another type is an error" do
    message =
      compile_error(
        quote do
          action :find, {:array, AshTigerBeetle.Account} do
            argument :limit, :integer
            argument :user_data_128, :uuid
            run AshTigerBeetle.Actions.QueryAccounts
          end
        end
      )

    assert message =~ "the argument :user_data_128 has the type Ash.Type.UUID"
    assert message =~ "it needs AshTigerBeetle.Type.ID"

    assert compile_error(
             quote do
               action :lookup, {:array, AshTigerBeetle.Account} do
                 argument :ids, {:array, :uuid}
                 run AshTigerBeetle.Actions.LookupAccounts
               end
             end
           ) =~ "the argument :ids has the type {:array, Ash.Type.UUID}"
  end

  test "a NewType of the field's type and an enum for the flags are accepted" do
    compile(
      quote do
        action :transfers, {:array, AshTigerBeetle.Transfer} do
          argument :account_id, AshTigerBeetle.Type.ID
          argument :code, AshTigerBeetle.Test.Ledger.TransferCode
          argument :limit, :integer
          argument :flags, {:array, AshTigerBeetle.Test.Ledger.FilterFlag}
          run AshTigerBeetle.Actions.GetAccountTransfers
        end
      end
    )

    message =
      compile_error(
        quote do
          action :find, {:array, AshTigerBeetle.Account} do
            argument :limit, :integer
            argument :ledger, AshTigerBeetle.Test.Ledger.FilterFlag
            run AshTigerBeetle.Actions.QueryAccounts
          end
        end
      )

    assert message =~ "the argument :ledger has the type AshTigerBeetle.Test.Ledger.FilterFlag"
    assert message =~ "it needs Ash.Type.Integer, an Ash.Type.NewType of it"
  end

  test "the options and the return type are checked" do
    assert compile_error(
             quote do
               action :find, {:array, AshTigerBeetle.Account} do
                 argument :limit, :integer
                 run {AshTigerBeetle.Actions.QueryAccounts, check_empty: false}
               end
             end
           ) =~ "unknown options [:check_empty]; the action takes no options"

    assert compile_error(
             quote do
               action :history, {:array, AshTigerBeetle.AccountBalance} do
                 argument :account_id, AshTigerBeetle.Type.ID
                 argument :limit, :integer
                 argument :flags, {:array, :atom}
                 run {AshTigerBeetle.Actions.GetAccountBalances, check_empty: :yes}
               end
             end
           ) =~ "the option :check_empty must be true or false"

    assert compile_error(
             quote do
               action :lookup do
                 argument :ids, {:array, AshTigerBeetle.Type.ID}
                 run AshTigerBeetle.Actions.LookupAccounts
               end
             end
           ) =~ "must declare a return type, for example {:array, AshTigerBeetle.Account}"
  end
end
