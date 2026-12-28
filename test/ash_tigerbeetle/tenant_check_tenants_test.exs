defmodule AshTigerBeetle.TenantCheckTenantsTest do
  # The tenant that the tenant check gets, in the forms that only a probe held: a struct that
  # implements `Ash.ToTenant` stays the struct on every path, the `:context` strategy gives the
  # tenant that the caller gave, and a create with Ash's `multitenancy :bypass` gives `nil` with
  # no tenant and the tenant when the caller gives one (Ash does not scope the row).
  use AshTigerBeetle.Test.DataCase, async: true

  alias AshTigerBeetle.Test.Ledger.{TenantLedgers, TenantWallet}

  defmodule Org do
    @moduledoc false
    defstruct [:name]
  end

  defimpl Ash.ToTenant, for: Org do
    def to_tenant(%{name: name}, _resource), do: name
  end

  defmodule Domain do
    @moduledoc false
    use Ash.Domain, validate_config_inclusion?: false

    resources do
      allow_unregistered? true
    end
  end

  defmodule ContextWallet do
    @moduledoc false
    use Ash.Resource,
      domain: Domain,
      data_layer: Ash.DataLayer.Ets,
      extensions: [AshTigerBeetle.Resource]

    tigerbeetle do
      tenant_check TenantLedgers
    end

    multitenancy do
      strategy :context
    end

    attributes do
      tigerbeetle_id :id, primary_key?: true, writable?: true, public?: true
    end

    actions do
      defaults [:read]
      tigerbeetle_lookup_accounts :lookup_accounts
    end
  end

  defmodule BypassWallet do
    @moduledoc false
    use Ash.Resource,
      domain: Domain,
      data_layer: AshPostgres.DataLayer,
      extensions: [AshTigerBeetle.Resource]

    postgres do
      table "tenant_wallets"
      repo AshTigerBeetle.Test.Repo
    end

    tigerbeetle do
      tenant_check TenantLedgers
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

    actions do
      defaults [:read]

      create :open_bypass do
        multitenancy :bypass
        accept [:ledger, :deposit, :org_id]

        change create_accounts(
                 accounts: [
                   [id: {:attribute, :account_id}, ledger: {:attribute, :ledger}, code: 10]
                 ]
               )
      end
    end
  end

  defp next_check do
    assert_received {:tenant_check, tenant, _pairs}
    tenant
  end

  test "a struct tenant reaches the check as the struct: a change, a read action, the calculation" do
    org = %Org{name: "acme"}
    ledger = fresh_ledger()
    TenantLedgers.allow(org, [ledger])

    wallet =
      TenantWallet
      |> Ash.Changeset.for_create(
        :open_account,
        %{ledger: ledger, deposit: 4},
        tenant: org
      )
      |> Ash.create!()

    # Ash writes the converted value to the row only.
    assert wallet.org_id == "acme"
    assert next_check() == org

    assert {:ok, [_account]} =
             TenantWallet
             |> Ash.ActionInput.for_action(:lookup_accounts, %{ids: [wallet.account_id]},
               tenant: org
             )
             |> Ash.run_action()

    assert next_check() == org

    assert %{credits_posted: 0} = Ash.load!(wallet, :credits_posted, tenant: org)
    assert next_check() == org
  end

  test "the :context strategy gives the tenant that the caller gave" do
    ledger = fresh_ledger()
    id = account!(ledger)

    for tenant <- ["acme", %Org{name: "acme"}] do
      TenantLedgers.allow(tenant, [ledger])

      assert {:ok, [_account]} =
               ContextWallet
               |> Ash.ActionInput.for_action(:lookup_accounts, %{ids: [id]}, tenant: tenant)
               |> Ash.run_action()

      assert next_check() == tenant
    end
  end

  test "a create with multitenancy :bypass gives nil with no tenant, and the tenant when given" do
    ledger = fresh_ledger()
    TenantLedgers.allow(nil, [ledger])
    TenantLedgers.allow("acme", [ledger])

    assert {:ok, _row} =
             BypassWallet
             |> Ash.Changeset.for_create(:open_bypass, %{
               ledger: ledger,
               deposit: 1,
               org_id: "zzz"
             })
             |> Ash.create()

    assert next_check() == nil

    assert {:ok, row} =
             BypassWallet
             |> Ash.Changeset.for_create(
               :open_bypass,
               %{ledger: ledger, deposit: 1, org_id: "zzz"},
               tenant: "acme"
             )
             |> Ash.create()

    assert next_check() == "acme"
    assert row.org_id == "zzz"
  end
end
