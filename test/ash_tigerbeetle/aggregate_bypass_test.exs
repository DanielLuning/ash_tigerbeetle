defmodule AshTigerBeetle.AggregateBypassTest do
  # A `tigerbeetle_*` aggregate with `multitenancy :bypass` reads the related rows of every
  # tenant, as Ash's own aggregate does; without the option, the rows of the tenant of the
  # query. A read that Ash marks as reading every tenant (`:bypass_all`) does not run the
  # tenant check on the Accounts that it reads. Ash refuses the option for the `:context`
  # strategy, and so does the extension.
  use AshTigerBeetle.Test.DataCase, async: true

  alias AshTigerBeetle.Error.TenantCheck
  alias AshTigerBeetle.Test.Ledger.{TenantLedgers, TenantWallet}

  defmodule ContextDomain do
    @moduledoc false
    use Ash.Domain, validate_config_inclusion?: false

    resources do
      allow_unregistered? true
    end
  end

  defmodule ContextWallet do
    @moduledoc false
    # A resource with the `:context` strategy: a tenant is a schema, so a bypass cannot reach
    # the rows of every tenant.
    use Ash.Resource,
      domain: ContextDomain,
      data_layer: Ash.DataLayer.Ets,
      extensions: [AshTigerBeetle.Resource]

    multitenancy do
      strategy :context
    end

    attributes do
      tigerbeetle_id :id, primary_key?: true, writable?: true, public?: true
      tigerbeetle_id :account_id, public?: true
    end

    relationships do
      has_many :all_wallets, __MODULE__, no_attributes?: true, domain: ContextDomain
    end

    calculations do
      calculate :account, AshTigerBeetle.Account, lookup_account(account_id: :account_id)

      calculate :credits_posted, AshTigerBeetle.Type.Amount, expr(account[:credits_posted]),
        filterable?: false,
        sortable?: false
    end

    aggregates do
      tigerbeetle_sum :all_credits, :all_wallets, :credits_posted,
        type: AshTigerBeetle.Type.Amount,
        default: 0,
        multitenancy: :bypass
    end

    actions do
      defaults [:read, create: [:id, :account_id]]
    end
  end

  setup do
    acme_ledger = fresh_ledger()
    globex_ledger = fresh_ledger()

    acme = wallet!("acme", acme_ledger, 5)
    globex = wallet!("globex", globex_ledger, 7)

    # Each tenant owns its own ledger only, so a check of an Account of the other tenant
    # refuses.
    %{acme: acme, globex: globex}
  end

  defp wallet!(tenant, ledger, deposit) do
    TenantLedgers.allow(tenant, [ledger])

    TenantWallet
    |> Ash.Changeset.for_create(
      :open,
      %{ledger: ledger, deposit: deposit, from_account_id: account!(ledger)},
      tenant: tenant
    )
    |> Ash.create!()
  end

  describe "an aggregate with multitenancy :bypass" do
    test "reads the rows of every tenant; without the option, those of the tenant", ctx do
      assert %{tenant_credits: 5, all_credits: 12} =
               Ash.load!(ctx.acme, [:tenant_credits, :all_credits], tenant: "acme")

      assert %{tenant_credits: 7, all_credits: 12} =
               Ash.load!(ctx.globex, [:all_credits, :tenant_credits], tenant: "globex")
    end

    # Ash merges the loads of one relationship into one: the two aggregates go through the
    # same relationship, and each must still get its own rows.
    test "gives each aggregate its own rows when one read loads both, in either order" do
      for loads <- [[:tenant_credits, :all_credits], [:all_credits, :tenant_credits]] do
        assert [%{tenant_credits: 5, all_credits: 12}] =
                 TenantWallet
                 |> Ash.Query.load(loads)
                 |> Ash.read!(tenant: "acme")
      end
    end

    test "gives the same values when each is loaded alone", ctx do
      assert %{all_credits: 12} = Ash.load!(ctx.acme, :all_credits, tenant: "acme")
      assert %{tenant_credits: 5} = Ash.load!(ctx.acme, :tenant_credits, tenant: "acme")
    end

    test "is refused when a resource on the path has the :context strategy" do
      wallet =
        ContextWallet
        |> Ash.Changeset.for_create(:create, %{id: ID.generate()}, tenant: "acme")
        |> Ash.create!()

      assert {:error, %Ash.Error.Invalid{errors: [%Ash.Error.Query.InvalidQuery{} = error]}} =
               Ash.load(wallet, :all_credits, tenant: "acme")

      assert Exception.message(error) =~ "uses `:context` multitenancy strategy"
    end
  end

  describe "the tenant check of the Account calculation" do
    test "does not run in a read action with multitenancy :bypass_all", ctx do
      wallets =
        TenantWallet
        |> Ash.Query.for_read(:every_tenant_all, %{}, tenant: "acme")
        |> Ash.Query.load(:credits_posted)
        |> Ash.read!()

      assert wallets |> Enum.map(&{&1.id, &1.credits_posted}) |> Enum.sort() ==
               Enum.sort([{ctx.acme.id, 5}, {ctx.globex.id, 7}])
    end

    # Ash sets no mark for `:bypass`: the rows of every tenant are read, the loads keep the
    # tenant, and the check refuses the Account of the other tenant.
    test "runs in a read action with multitenancy :bypass" do
      assert {:error, %Ash.Error.Forbidden{errors: [%TenantCheck{}]}} =
               TenantWallet
               |> Ash.Query.for_read(:every_tenant, %{}, tenant: "acme")
               |> Ash.Query.load(:credits_posted)
               |> Ash.read()
    end

    test "runs in a read with the tenant, which reads the rows of the tenant only", ctx do
      assert [%{credits_posted: 5}] =
               TenantWallet
               |> Ash.Query.load(:credits_posted)
               |> Ash.read!(tenant: "acme")

      assert {:error, %Ash.Error.Forbidden{errors: [%TenantCheck{}]}} =
               Ash.load(ctx.globex, :credits_posted, tenant: "acme")
    end
  end
end
