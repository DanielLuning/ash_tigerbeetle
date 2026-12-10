defmodule AshTigerBeetle.TenantCheckDeclarationTest do
  # The declaration of the tenant check in the `tigerbeetle` section of a resource. The
  # section takes the name of a module, not a function. A remote capture in the body of a
  # resource is a compile-time dependency on its module, and so is a module name in a Spark
  # option, unless the section lists the option in `no_depend_modules` (`mix xref graph`
  # labelled the edge from a resource to its check module `compile` without the option, and
  # showed no edge with it). A compile-time dependency makes the resource compile again
  # each time the check module changes.
  #
  # The tests compile modules at run time, so the module is not async.
  use ExUnit.Case, async: false

  alias AshTigerBeetle.Tenant
  alias AshTigerBeetle.Test.Ledger.{TenantLedgers, TenantWallet, Wallet}

  defp unique_name(prefix),
    do: Module.concat(__MODULE__, "#{prefix}#{System.unique_integer([:positive])}")

  # The source of a resource whose `tigerbeetle` section holds `declaration` (a string).
  defp resource_source(name, declaration) do
    """
    defmodule #{inspect(name)} do
      use Ash.Resource,
        domain: nil,
        data_layer: AshPostgres.DataLayer,
        extensions: [AshTigerBeetle.Resource]

      postgres do
        table "never_created"
        repo AshTigerBeetle.Test.Repo
      end

      tigerbeetle do
        tenant_check #{declaration}
      end

      attributes do
        uuid_primary_key :id
      end
    end
    """
  end

  # Compiles a resource whose `tigerbeetle` section holds `declaration`, and returns it.
  defp compile(declaration) do
    name = unique_name("R")
    Code.compile_string(resource_source(name, declaration))
    name
  end

  defp transfer_event(ledger, code) do
    {%TigerBeetlex.Transfer{
       ledger: ledger,
       code: code,
       flags: %TigerBeetlex.TransferFlags{}
     }, %{}, []}
  end

  test "the section lists the option in no_depend_modules, so the module is no dependency" do
    # A pin on the declaration: without it a resource depends on its check module at
    # compile time. The edge was measured with `mix xref graph --sink` (see the header).
    section = Enum.find(AshTigerBeetle.Resource.sections(), &(&1.name == :tigerbeetle))

    assert :tenant_check in section.no_depend_modules
  end

  test "a function, a capture and a value that is no module are refused, with the reason" do
    for declaration <- [
          "&Some.Other.Module.check/2",
          "fn _tenant, _pairs -> :ok end",
          ":not_a_module",
          "nil"
        ] do
      error = assert_raise Spark.Error.DslError, fn -> compile(declaration) end

      assert Exception.message(error) =~ "tenant_check"
      assert Exception.message(error) =~ "module"
    end
  end

  test "the module of a resource is read; a resource with no section has none" do
    assert Tenant.hook(TenantWallet) == TenantLedgers
    assert Tenant.hook(Wallet) == nil
  end

  test "a module with no check/2 fails the call, with the behaviour named" do
    resource = compile("Enum")

    error =
      assert_raise ArgumentError, fn ->
        Tenant.check(resource, "acme", :transfer, [transfer_event(1, 1)])
      end

    assert Exception.message(error) =~ "AshTigerBeetle.TenantCheck"
  end

  test "no event, no call; a resource with no section, no call" do
    resource = compile("Enum")

    assert Tenant.check(resource, "acme", :transfer, []) == :ok
    assert Tenant.check(Wallet, "acme", :transfer, [transfer_event(1, 1)]) == :ok
  end
end
