defmodule AshTigerBeetle.TenantCheckRelatedTest do
  # Which tenant check a read follows when the Account is read through a relationship: a
  # `tigerbeetle_*` aggregate reads the Accounts through the Account calculation of the
  # related resource, so it follows the check of the related resource, and not the check of
  # the resource that holds the aggregate. The tenant is the tenant of the read.
  use AshTigerBeetle.Test.DataCase, async: true

  alias AshTigerBeetle.Error.TenantCheck

  alias AshTigerBeetle.Test.Ledger.{
    Holder,
    HookedHolder,
    PlainHolder,
    TenantLedgers,
    Wallet
  }

  setup do
    ledger = fresh_ledger()
    other = fresh_ledger()
    TenantLedgers.allow("acme", [ledger])

    %{
      ledger: ledger,
      other: other,
      funding: account!(ledger),
      foreign_funding: account!(other),
      holder: Ash.create!(Holder, %{name: "holder"})
    }
  end

  # A Wallet of the holder, with an Account on `ledger` that holds `amount`. The Wallet has
  # no tenant check, so any ledger is written.
  defp wallet!(holder, ledger, funding, amount) do
    Wallet
    |> Ash.Changeset.for_create(:open, %{
      ledger: ledger,
      deposit: amount,
      from_account_id: funding
    })
    |> Ash.Changeset.force_change_attribute(:holder_id, holder.id)
    |> Ash.create!()
  end

  defp flush_checks do
    receive do
      {:tenant_check, _tenant, _pairs} -> flush_checks()
    after
      0 -> :ok
    end
  end

  describe "a holder with no check, over wallets that have one" do
    test "the aggregate follows the check of the wallets, with the tenant of the read", ctx do
      wallet!(ctx.holder, ctx.ledger, ctx.funding, 5)
      flush_checks()

      assert %{hooked_total: 5} =
               Ash.get!(PlainHolder, ctx.holder.id, tenant: "acme", load: [:hooked_total])

      ledger = ctx.ledger
      assert_received {:tenant_check, "acme", [{:account, ^ledger, 10}]}
    end

    test "a wallet outside the tenant fails the load of the aggregate", ctx do
      wallet!(ctx.holder, ctx.ledger, ctx.funding, 5)
      wallet!(ctx.holder, ctx.other, ctx.foreign_funding, 7)

      assert {:error, error} =
               Ash.get(PlainHolder, ctx.holder.id, tenant: "acme", load: [:hooked_total])

      assert %Ash.Error.Forbidden{} = error
      assert Enum.any?(error.errors, &match?(%TenantCheck{}, &1))
    end
  end

  describe "a holder with a check, over wallets that have none" do
    test "the check of the holder does not reach the wallets: no call, no refusal", ctx do
      wallet!(ctx.holder, ctx.ledger, ctx.funding, 5)
      wallet!(ctx.holder, ctx.other, ctx.foreign_funding, 7)
      flush_checks()

      assert %{wallet_total: 12} =
               Ash.get!(HookedHolder, ctx.holder.id, tenant: "acme", load: [:wallet_total])

      refute_received {:tenant_check, _tenant, _pairs}
    end
  end
end
