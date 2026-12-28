defmodule AshTigerBeetle.AggregateBypassTest do
  # A `tigerbeetle_*` aggregate with `multitenancy :bypass` reads the related rows of every
  # tenant, as Ash's own aggregate does; without the option, the rows of the tenant of the
  # query. A read that Ash marks as reading every tenant (`:bypass_all`) does not run the
  # tenant check on the Accounts that it reads. Ash refuses the option for the `:context`
  # strategy, and so does the extension.
  use AshTigerBeetle.Test.DataCase, async: true

  require Ash.Query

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

  defmodule Link do
    @moduledoc false
    # The join rows of `Region.linked`.
    use Ash.Resource, domain: ContextDomain, data_layer: Ash.DataLayer.Ets

    attributes do
      uuid_primary_key :id
      attribute :region_id, :uuid, public?: true
      attribute :wallet_id, AshTigerBeetle.Type.ID, public?: true
    end

    actions do
      defaults [:read, create: [:region_id, :wallet_id]]
    end
  end

  defmodule Zone do
    @moduledoc false
    use Ash.Resource, domain: ContextDomain, data_layer: Ash.DataLayer.Ets

    attributes do
      uuid_primary_key :id
      attribute :region_id, :uuid, public?: true
      attribute :ledger, :integer, public?: true
    end

    relationships do
      has_many :wallets, TenantWallet,
        source_attribute: :ledger,
        destination_attribute: :ledger,
        domain: AshTigerBeetle.Test.Ledger
    end

    actions do
      defaults [:read, create: [:region_id, :ledger]]
    end
  end

  defmodule Region do
    @moduledoc false
    # A resource with no multitenancy over the wallets of every tenant: by a foreign key, by
    # two steps, and through a join resource. Each pair is the aggregate without and with
    # the bypass.
    use Ash.Resource,
      domain: ContextDomain,
      data_layer: Ash.DataLayer.Ets,
      extensions: [AshTigerBeetle.Resource]

    attributes do
      uuid_primary_key :id
      attribute :ledger, :integer, public?: true
    end

    relationships do
      has_many :wallets, TenantWallet,
        source_attribute: :ledger,
        destination_attribute: :ledger,
        domain: AshTigerBeetle.Test.Ledger

      has_many :zones, Zone, destination_attribute: :region_id, domain: ContextDomain

      many_to_many :linked, TenantWallet,
        through: Link,
        source_attribute_on_join_resource: :region_id,
        destination_attribute_on_join_resource: :wallet_id,
        domain: AshTigerBeetle.Test.Ledger
    end

    aggregates do
      for {name, path} <- [key: :wallets, steps: [:zones, :wallets], join: :linked] do
        tigerbeetle_sum :"#{name}_tenant", path, :credits_posted,
          type: AshTigerBeetle.Type.Amount,
          default: 0

        tigerbeetle_sum :"#{name}_all", path, :credits_posted,
          type: AshTigerBeetle.Type.Amount,
          default: 0,
          multitenancy: :bypass
      end
    end

    actions do
      defaults [:read, create: [:ledger]]
    end
  end

  defmodule PolicyWallet do
    @moduledoc false
    # The rows of `TenantWallet`, with a read policy that hides the rows of the tenant
    # "hidden": a bypass aggregate reads its rows in a load of its own, with the policies.
    use Ash.Resource,
      domain: ContextDomain,
      data_layer: AshPostgres.DataLayer,
      extensions: [AshTigerBeetle.Resource],
      authorizers: [Ash.Policy.Authorizer]

    postgres do
      table "tenant_wallets"
      repo AshTigerBeetle.Test.Repo
    end

    multitenancy do
      strategy :attribute
      attribute :org_id
    end

    attributes do
      tigerbeetle_id :id, primary_key?: true
      tigerbeetle_id :account_id
      attribute :org_id, :string, public?: true
      attribute :ledger, :integer, allow_nil?: false, public?: true
      attribute :deposit, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
    end

    relationships do
      has_many :all_wallets, __MODULE__, no_attributes?: true, domain: ContextDomain
    end

    aggregates do
      tigerbeetle_sum :all_credits, :all_wallets, :credits_posted,
        type: AshTigerBeetle.Type.Amount,
        default: 0,
        multitenancy: :bypass
    end

    calculations do
      calculate :account, AshTigerBeetle.Account, lookup_account(account_id: :account_id)

      calculate :credits_posted, AshTigerBeetle.Type.Amount, expr(account[:credits_posted]),
        filterable?: false,
        sortable?: false
    end

    actions do
      defaults [:read]
    end

    policies do
      policy action_type(:read) do
        authorize_if expr(org_id != "hidden")
      end
    end
  end

  setup do
    acme_ledger = fresh_ledger()
    globex_ledger = fresh_ledger()

    acme = wallet!("acme", acme_ledger, 5)
    globex = wallet!("globex", globex_ledger, 7)

    # Each tenant owns its own ledger only, so a check of an Account of the other tenant
    # refuses.
    %{acme: acme, globex: globex, acme_ledger: acme_ledger, globex_ledger: globex_ledger}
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

    test "reads every tenant by a foreign key, by two steps and through a join resource" do
      # Two wallets of two tenants on one ledger, both linked to the region.
      ledger = fresh_ledger()
      TenantLedgers.allow("acme", [ledger])
      TenantLedgers.allow("globex", [ledger])
      wallets = [wallet!("acme", ledger, 5), wallet!("globex", ledger, 7)]

      region = Region |> Ash.Changeset.for_create(:create, %{ledger: ledger}) |> Ash.create!()

      Zone
      |> Ash.Changeset.for_create(:create, %{region_id: region.id, ledger: ledger})
      |> Ash.create!()

      for wallet <- wallets do
        Link
        |> Ash.Changeset.for_create(:create, %{region_id: region.id, wallet_id: wallet.id})
        |> Ash.create!()
      end

      names =
        for name <- [:key, :steps, :join], suffix <- [:tenant, :all], do: :"#{name}_#{suffix}"

      assert region |> Ash.load!(names, tenant: "acme") |> Map.take(names) ==
               %{
                 key_tenant: 5,
                 key_all: 12,
                 steps_tenant: 5,
                 steps_all: 12,
                 join_tenant: 5,
                 join_all: 12
               }
    end

    # The load of its own of a bypass aggregate gives each parent row its value, in the order
    # of the rows. Ash's `:bypass` scopes the loads to the tenant of the caller, and
    # `:bypass_all` scopes no load, so the aggregate without the option reads every tenant too.
    test "gives each parent row of a read of every tenant its value", ctx do
      TenantLedgers.allow("acme", [ctx.acme_ledger, ctx.globex_ledger])

      for {action, tenant_credits} <- [every_tenant: 5, every_tenant_all: 12] do
        rows =
          TenantWallet
          |> Ash.Query.for_read(action, %{}, tenant: "acme")
          |> Ash.Query.load([:all_credits, :tenant_credits])
          |> Ash.read!()

        assert rows |> Enum.map(&{&1.id, &1.tenant_credits, &1.all_credits}) |> Enum.sort() ==
                 Enum.sort([
                   {ctx.acme.id, tenant_credits, 12},
                   {ctx.globex.id, tenant_credits, 12}
                 ])
      end
    end

    test "reads with the read policies of the related resource when the read is authorized",
         ctx do
      wallet!("hidden", fresh_ledger(), 3)

      load = fn opts ->
        PolicyWallet
        |> Ash.Query.filter(id == ^ctx.globex.id)
        |> Ash.Query.load(:all_credits)
        |> Ash.read!([tenant: "globex"] ++ opts)
        |> Enum.map(& &1.all_credits)
      end

      assert load.(actor: %{id: 1}, authorize?: true) == [12]
      assert load.(authorize?: false) == [15]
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

    # Ash writes its mark for a calculation with `multitenancy :bypass` into the calculation's
    # own context, which does not reach the Account calculation: the check still runs.
    test "runs for an Account calculation declared with multitenancy :bypass", ctx do
      assert {:error, %Ash.Error.Forbidden{errors: [%TenantCheck{}]}} =
               Ash.load(ctx.globex, :bypass_account, tenant: "acme")

      TenantLedgers.allow("acme", [])

      assert {:error, %Ash.Error.Forbidden{errors: [%TenantCheck{}]}} =
               TenantWallet |> Ash.Query.load(:bypass_account) |> Ash.read(tenant: "acme")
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
