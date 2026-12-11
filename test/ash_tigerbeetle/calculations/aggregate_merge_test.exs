# The two names come first, in this order: the order of their atoms is part of the defect (see
# MergeGroup), and this is the order that gave `nil`.
_ = [:merge_inner_total, :merge_deep_total]

defmodule AshTigerBeetle.Calculations.AggregateMergeTest do
  # Two aggregates of one record that go through the same first relationship step, one of them
  # over an aggregate of the middle resource, which has an authorizer. Ash merges their loads
  # and can lose the nested rows of one: the aggregate was `nil` (a wrong number with no
  # error), and which of the two was hit depended on the order of atoms in the VM. The
  # calculation now checks the rows and loads what is missing.
  use AshTigerBeetle.Test.DataCase, async: false

  alias AshTigerBeetle.Test.Ledger.{MergeGroup, MergeHolder, MergeWallet}

  require Ash.Query

  @actor %{role: :auditor}

  defp transfer!(debit, credit, ledger, amount) do
    {:ok, [%{status: :created}]} =
      AshTigerBeetle.Client.create_transfers([
        %TigerBeetlex.Transfer{
          id: AshTigerBeetle.Type.ID.to_wire(AshTigerBeetle.ID.generate()),
          debit_account_id: AshTigerBeetle.Type.ID.to_wire(debit),
          credit_account_id: AshTigerBeetle.Type.ID.to_wire(credit),
          amount: amount,
          ledger: ledger,
          code: 1
        }
      ])
  end

  # A group with two holders. The first has two wallets (credits 7 and 3), the second has one
  # (credits 5): 15 in all, 10 and 5 for each holder.
  setup do
    ledger = fresh_ledger()
    funding = account!(ledger)
    group = Ash.Seed.seed!(MergeGroup, %{})

    for credits <- [[7, 3], [5]] do
      holder = Ash.Seed.seed!(MergeHolder, %{name: "holder", group_id: group.id})

      for credit <- credits do
        account = account!(ledger)
        transfer!(funding, account, ledger, credit)

        Ash.Seed.seed!(MergeWallet, %{
          id: AshTigerBeetle.ID.generate(),
          account_id: account,
          ledger: ledger,
          deposit: credit,
          holder_id: holder.id
        })
      end
    end

    %{group: group}
  end

  defp totals(group, load) do
    row = Ash.get!(MergeGroup, group.id, actor: @actor, load: load)
    Map.new(load, &{&1, Map.fetch!(row, &1)})
  end

  test "each aggregate alone gives its total", %{group: group} do
    assert totals(group, [:merge_inner_total]) == %{merge_inner_total: 15}
    assert totals(group, [:merge_deep_total]) == %{merge_deep_total: 15}
  end

  test "the two aggregates loaded together give their totals, in either order", %{group: group} do
    both = %{merge_inner_total: 15, merge_deep_total: 15}
    assert totals(group, [:merge_inner_total, :merge_deep_total]) == both
    assert totals(group, [:merge_deep_total, :merge_inner_total]) == both
  end

  test "a plain load of the holders with the aggregate gives the same totals", %{group: group} do
    row =
      Ash.get!(MergeGroup, group.id,
        actor: @actor,
        load: [:merge_deep_total, :merge_inner_total, merge_holders: [:merge_holder_total]]
      )

    assert row.merge_deep_total == 15
    assert row.merge_inner_total == 15
    assert Enum.sort(Enum.map(row.merge_holders, & &1.merge_holder_total)) == [5, 10]
  end

  test "a read of several groups gives each its own totals" do
    ledger = fresh_ledger()
    funding = account!(ledger)

    groups =
      for credit <- [4, 6] do
        group = Ash.Seed.seed!(MergeGroup, %{})
        holder = Ash.Seed.seed!(MergeHolder, %{name: "h", group_id: group.id})
        account = account!(ledger)
        transfer!(funding, account, ledger, credit)

        Ash.Seed.seed!(MergeWallet, %{
          id: AshTigerBeetle.ID.generate(),
          account_id: account,
          ledger: ledger,
          deposit: credit,
          holder_id: holder.id
        })

        group
      end

    ids = Enum.map(groups, & &1.id)

    rows =
      MergeGroup
      |> Ash.Query.filter(id in ^ids)
      |> Ash.Query.load([:merge_inner_total, :merge_deep_total])
      |> Ash.read!(actor: @actor)

    assert rows |> Enum.map(&{&1.merge_inner_total, &1.merge_deep_total}) |> Enum.sort() ==
             [{4, 4}, {6, 6}]
  end

  test "the load that repairs missing rows gives the tenant check the tenant of the read",
       %{group: group} do
    # The group has none of its relationships loaded, so the calculation loads the rows
    # itself, with a load of its own. That load must carry the tenant: MergeWallet has a tenant
    # check that reports the tenant it got.
    {module, opts} = Ash.Resource.Info.calculation(MergeGroup, :merge_deep_total).calculation

    context = %{
      actor: @actor,
      tenant: "acme",
      authorize?: true,
      domain: AshTigerBeetle.Test.Ledger,
      source_context: %{},
      tracer: nil
    }

    assert {:ok, [15]} = module.calculate([group], opts, context)

    assert_received {:tenant_check, "acme", [{:account, _ledger, _code}]}
    refute_received {:tenant_check, nil, _pairs}
  end
end
