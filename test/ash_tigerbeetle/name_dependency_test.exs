defmodule AshTigerBeetle.NameDependencyTest do
  # `Ledger.integer!(:eur)` in a spec runs when the resource compiles. A call in the module
  # body of a resource is a compile-time dependency, so the resource compiles again when the
  # integers of the type change, and the integer in its plan is never stale. A call from
  # library code, and a `require`, make no such dependency.
  #
  # The `tracers` option of the compiler is global, so this module is not async.
  use ExUnit.Case, async: false

  alias AshTigerBeetle.Test.Names

  defmodule Tracer do
    @moduledoc false
    # Sends each remote call that a module body makes (not a function body) to the process that
    # started the compile.
    def trace({:remote_function, _meta, module, name, arity}, %{function: nil} = env) do
      case :persistent_term.get({__MODULE__, :target}, nil) do
        nil -> :ok
        pid -> send(pid, {:compile_call, env.module, module, name, arity})
      end

      :ok
    end

    def trace(_event, _env), do: :ok
  end

  # The remote calls that the module body of a resource makes when it compiles.
  defp compile_calls(spec) do
    name = Module.concat(__MODULE__, "R#{System.unique_integer([:positive])}")
    :persistent_term.put({Tracer, :target}, self())
    previous = Code.get_compiler_option(:tracers)
    Code.put_compiler_option(:tracers, [Tracer | previous])

    try do
      # Code.compile_quoted/1 applies the `tracers` option; Code.eval_quoted/3 does not.
      Code.compile_quoted(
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
              create :make do
                change create_accounts(accounts: [[{:id, {:attribute, :id}} | unquote(spec)]])
              end
            end
          end
        end
      )

      collect(name, [])
    after
      Code.put_compiler_option(:tracers, previous)
      :persistent_term.erase({Tracer, :target})
    end
  end

  defp collect(module, acc) do
    receive do
      {:compile_call, ^module, called, name, arity} ->
        collect(module, [{called, name, arity} | acc])

      {:compile_call, _other, _called, _name, _arity} ->
        collect(module, acc)
    after
      0 -> acc
    end
  end

  test "a resource that calls integer!/1 in its spec calls the type when it compiles" do
    calls =
      compile_calls(
        ledger: quote(do: AshTigerBeetle.Test.Names.Ledger.integer!(:eur)),
        code: quote(do: AshTigerBeetle.Test.Names.AccountCode.integer!(:customer))
      )

    assert {Names.Ledger, :integer!, 1} in calls
    assert {Names.AccountCode, :integer!, 1} in calls
    # The Transfer code type is not used.
    refute {Names.TransferCode, :integer!, 1} in calls
  end

  test "a resource that writes integers does not call a type (control)" do
    calls = compile_calls(ledger: 901, code: 601)

    refute Enum.any?(calls, fn {module, _name, _arity} ->
             module in [Names.Ledger, Names.AccountCode, Names.TransferCode]
           end)
  end
end
