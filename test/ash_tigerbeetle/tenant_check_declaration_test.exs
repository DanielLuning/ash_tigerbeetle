defmodule AshTigerBeetle.TenantCheckDeclarationTest do
  # The declaration of the tenant check in the `tigerbeetle` section of a resource. The
  # section takes the name of a module, not a function: a remote capture in the body of a
  # resource is a compile-time dependency on its module (the resource waits for the module
  # when it compiles, and compiles again each time the module changes), a module name is a
  # runtime reference.
  #
  # The `tracers` option of the compiler is global, so this module is not async.
  use ExUnit.Case, async: false

  alias AshTigerBeetle.Tenant
  alias AshTigerBeetle.Test.Ledger.{TenantLedgers, TenantWallet, Wallet}

  defmodule Tracer do
    @moduledoc false
    # Sends each remote reference that a module body makes (not a function body) to the
    # process that started the compile.
    def trace({:remote_function, _meta, module, name, arity}, %{function: nil} = env) do
      case :persistent_term.get({__MODULE__, :target}, nil) do
        nil -> :ok
        pid -> send(pid, {:compile_call, env.module, module, name, arity})
      end

      :ok
    end

    def trace(_event, _env), do: :ok
  end

  # Compiles the quoted module `name` with the tracer on, and returns the remote references
  # that its body made.
  defp traced(name, quoted) do
    :persistent_term.put({Tracer, :target}, self())
    previous = Code.get_compiler_option(:tracers)
    Code.put_compiler_option(:tracers, [Tracer | previous])

    try do
      # Code.compile_quoted/1 applies the `tracers` option; Code.eval_quoted/3 does not.
      Code.compile_quoted(quoted)
      collect(name, [])
    after
      Code.put_compiler_option(:tracers, previous)
      :persistent_term.erase({Tracer, :target})
    end
  end

  defp unique_name, do: Module.concat(__MODULE__, "R#{System.unique_integer([:positive])}")

  # Compiles a resource whose `tigerbeetle` section holds `declaration` (quoted), and returns
  # the module and the remote references that its body made.
  defp compile(declaration) do
    name = unique_name()

    calls =
      traced(
        name,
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

            tigerbeetle do
              tenant_check unquote(declaration)
            end

            attributes do
              uuid_primary_key :id
            end
          end
        end
      )

    {name, calls}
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

  defp transfer_event(ledger, code),
    do:
      {%TigerBeetlex.Transfer{ledger: ledger, code: code, flags: %TigerBeetlex.TransferFlags{}},
       %{}, []}

  test "a module name is no dependency of the resource at compile time" do
    {resource, calls} = compile(quote(do: Some.Module.That.Does.Not.Exist))

    # The module does not exist, and the resource compiles: it needs no module to compile.
    assert Tenant.hook(resource) == Some.Module.That.Does.Not.Exist

    refute Enum.any?(calls, fn {module, _name, _arity} ->
             module == Some.Module.That.Does.Not.Exist
           end)
  end

  test "control: the tracer sees a remote capture in a module body" do
    name = unique_name()

    calls =
      traced(
        name,
        quote do
          defmodule unquote(name) do
            @capture &Some.Other.Module.check/2
            def capture, do: @capture
          end
        end
      )

    # So the test above can fail: a capture in a module body is a reference that the
    # compiler traces (a compile-time dependency), and a module name is not.
    assert {Some.Other.Module, :check, 2} in calls
  end

  test "a function or a capture is refused, with the reason" do
    for declaration <- [
          quote(do: &Some.Other.Module.check/2),
          quote(do: fn _t, _p -> :ok end),
          quote(do: :not_a_module),
          quote(do: nil)
        ] do
      error =
        assert_raise Spark.Error.DslError, fn -> compile(declaration) end

      assert Exception.message(error) =~ "tenant_check"
      assert Exception.message(error) =~ "module"
    end
  end

  test "the module of a resource is read; a resource with no section has none" do
    assert Tenant.hook(TenantWallet) == TenantLedgers
    assert Tenant.hook(Wallet) == nil
  end

  test "a module with no check/2 fails the call, with the behaviour named" do
    {resource, _calls} = compile(quote(do: Enum))

    error =
      assert_raise ArgumentError, fn ->
        Tenant.check(resource, "acme", :transfer, [transfer_event(1, 1)])
      end

    assert Exception.message(error) =~ "AshTigerBeetle.TenantCheck"
  end

  test "no event, no call; a resource with no section, no call" do
    {resource, _calls} = compile(quote(do: Enum))

    assert Tenant.check(resource, "acme", :transfer, []) == :ok
    assert Tenant.check(Wallet, "acme", :transfer, [transfer_event(1, 1)]) == :ok
  end
end
