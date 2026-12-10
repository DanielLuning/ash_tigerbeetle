defmodule AshTigerBeetle.FieldPoliciesTest do
  # What an actor sees of a TigerBeetle value, through the three entry points that the
  # application declares: the Account calculation, the formulas over it, and the
  # `tigerbeetle_*` aggregates. The extension adds no check of its own (the policies are the
  # application's), and these tests pin what Ash does with them, because a value that is read
  # from TigerBeetle is not a field of the row: Ash does not authorise what a calculation
  # reads.
  use AshTigerBeetle.Test.DataCase, async: true

  import AshTigerBeetle.Test, only: [assert_tigerbeetle_calls: 2]

  require Ash.Query

  alias AshTigerBeetle.Test.Ledger.{AuditedGroup, AuditedHolder, AuditedWallet}

  @auditor %{role: :auditor}
  @clerk %{role: :clerk}
  @partial %{role: :partial}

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

  # A wallet row with its own Account that has `credits` credited.
  defp wallet!(holder, ledger, funding, credits, opts \\ []) do
    account = account!(ledger)
    transfer!(funding, account, ledger, credits)

    Ash.Seed.seed!(AuditedWallet, %{
      id: AshTigerBeetle.ID.generate(),
      account_id: account,
      ledger: ledger,
      deposit: Keyword.get(opts, :deposit, credits - 2),
      closed: Keyword.get(opts, :closed, false),
      holder_id: holder && holder.id
    })
  end

  # A holder with two wallets that have 7 and 3 credits (deposits 5 and 1).
  defp holder_with_wallets!(group \\ nil) do
    ledger = fresh_ledger()
    funding = account!(ledger)
    holder = Ash.Seed.seed!(AuditedHolder, %{name: "holder", group_id: group && group.id})
    rich = wallet!(holder, ledger, funding, 7, deposit: 5)
    poor = wallet!(holder, ledger, funding, 3, deposit: 1)
    %{holder: holder, rich: rich, poor: poor, ledger: ledger, funding: funding}
  end

  defp forbidden?(value), do: match?(%Ash.ForbiddenField{}, value)

  describe "the Account calculation" do
    test "a field policy hides it from an actor that may not see it, and no lookup runs" do
      %{rich: wallet} = holder_with_wallets!()

      assert %{account: %AshTigerBeetle.Account{credits_posted: 7}} =
               assert_tigerbeetle_calls([lookup_accounts: 1], fn ->
                 read_wallet!(wallet, @auditor, [:account])
               end)

      for actor <- [@clerk, nil] do
        assert %{account: hidden} =
                 assert_tigerbeetle_calls([], fn -> read_wallet!(wallet, actor, [:account]) end)

        assert %Ash.ForbiddenField{field: :account, type: :calculation} = hidden
      end
    end

    test "a field policy with a filter check shows the value for a row and hides it for another" do
      holder = Ash.Seed.seed!(AuditedHolder, %{name: "holder"})
      ledger = fresh_ledger()
      funding = account!(ledger)
      open = wallet!(holder, ledger, funding, 4)
      closed = wallet!(holder, ledger, funding, 6, closed: true)

      assert %{credits_posted: 4} = read_wallet!(open, @partial, [:credits_posted])
      assert %{credits_posted: hidden} = read_wallet!(closed, @partial, [:credits_posted])
      assert forbidden?(hidden)
    end
  end

  describe "a formula over the Account calculation" do
    test "needs a field policy of its own: Ash does not apply the policy of a dependency" do
      %{rich: wallet} = holder_with_wallets!()

      # `credits_posted` has a field policy, and it is hidden. `spendable` has none: it shows
      # the value that the clerk may not see in the field that has the policy. A calculation
      # does not authorise its dependencies (Ash's rule, for a formula over any field).
      row = read_wallet!(wallet, @clerk, [:account, :credits_posted, :spendable])
      assert forbidden?(row.account)
      assert forbidden?(row.credits_posted)
      assert row.spendable == 7
    end
  end

  describe "an aggregate over a value that the actor may not see" do
    setup do: holder_with_wallets!()

    test "an auditor sees every value", %{holder: holder} do
      row = read_holder!(holder, @auditor)

      assert row.tb_sum == 10
      assert row.tb_avg == 5.0
      assert row.tb_min == 3
      assert row.tb_max == 7
      assert Enum.sort(row.tb_list) == [3, 7]
      assert row.tb_count_field == 2
      assert row.tb_count_positive == 2
      assert row.tb_exists_positive == true
      assert row.tb_deposit_of_richest == 5
      assert row.tb_sum_joined == 10
      assert row.tb_deposit_joined == 6
    end

    test "a clerk gets a hidden value for each kind, and no crash and no wrong value", %{
      holder: holder
    } do
      row = read_holder!(holder, @clerk)

      for field <- [
            :tb_sum,
            :tb_avg,
            :tb_min,
            :tb_max,
            :tb_list,
            :tb_count_field,
            :tb_count_positive,
            :tb_exists_positive,
            :tb_deposit_of_richest,
            :tb_sum_joined,
            :tb_deposit_joined
          ] do
        value = Map.fetch!(row, field)

        assert %Ash.ForbiddenField{field: ^field, type: :calculation} = value,
               "#{field} for a clerk: #{inspect(value)}"
      end
    end

    test "an Ash count of rows runs as SQL and shows its number, whatever the field policy",
         %{holder: holder} do
      assert read_holder!(holder, @clerk).wallet_count == 2
    end

    test "the aggregate is hidden when one row of a parent is hidden", %{
      holder: holder,
      ledger: ledger,
      funding: funding
    } do
      # A closed wallet: its credits are hidden from a `:partial` actor, and those of the
      # two open wallets are not. One hidden row hides the aggregate of the parent.
      assert wallet!(holder, ledger, funding, 9, closed: true).closed
      row = read_holder!(holder, @partial)
      assert %Ash.ForbiddenField{} = row.tb_sum
      assert %Ash.ForbiddenField{} = row.tb_max
    end

    test "a partial actor sees the aggregate when every row is visible to it" do
      %{holder: holder} = holder_with_wallets!()
      assert read_holder!(holder, @partial).tb_sum == 10
    end

    test "authorize? false on the aggregate gives the value to every actor", %{holder: holder} do
      for actor <- [@auditor, @clerk, nil] do
        assert read_holder!(holder, actor).tb_sum_unauthorized == 10
      end
    end
  end

  describe "the limits of the hidden aggregate (documented in the policies guide)" do
    setup do: holder_with_wallets!()

    test "a row that the filter drops still hides the aggregate", %{
      holder: holder,
      ledger: ledger,
      funding: funding
    } do
      # The closed wallet is dropped by the filter `closed == false`, but a `:partial` actor
      # cannot see its credits, and the check runs before the filter.
      wallet!(holder, ledger, funding, 9, closed: true)

      assert Ash.get!(AuditedHolder, holder.id, actor: @auditor, load: [:tb_sum_open]).tb_sum_open ==
               10

      assert %Ash.ForbiddenField{} =
               Ash.get!(AuditedHolder, holder.id, actor: @partial, load: [:tb_sum_open]).tb_sum_open
    end

    test "a formula over a hidden aggregate gets the marker as an input and is nil", %{
      holder: holder
    } do
      auditor = Ash.get!(AuditedHolder, holder.id, actor: @auditor, load: [:tb_sum_plus_one])
      assert auditor.tb_sum_plus_one == 11

      # Ash hides its own fields after a calculation has run, so the formula sees the marker.
      clerk = Ash.get!(AuditedHolder, holder.id, actor: @clerk, load: [:tb_sum_plus_one])
      assert clerk.tb_sum_plus_one == nil
    end

    test "a filter through a relationship path is read over the real value", %{holder: holder} do
      names = [:tb_spendable_of_named, :tb_spendable_of_other]

      auditor = Ash.get!(AuditedHolder, holder.id, actor: @auditor, load: names)
      assert auditor.name == "holder"
      assert auditor.tb_spendable_of_named == 10
      assert auditor.tb_spendable_of_other == nil

      # The clerk cannot see `name`, and the two aggregates still tell whether it is "holder":
      # Ash reads `holder.name` of a filter over the real value, as for its own aggregates.
      clerk = Ash.get!(AuditedHolder, holder.id, actor: @clerk, load: names)
      assert forbidden?(clerk.name)
      assert clerk.tb_spendable_of_named == 10
      assert clerk.tb_spendable_of_other == nil
    end
  end

  describe "an aggregate over an aggregate, and over a path of two relationships" do
    setup do
      group = Ash.Seed.seed!(AuditedGroup, %{})
      Map.put(holder_with_wallets!(group), :group, group)
    end

    defp read_group!(group, actor, name),
      do: Map.fetch!(Ash.get!(AuditedGroup, group.id, actor: actor, load: [name]), name)

    test "an auditor sees the values", %{group: group} do
      assert read_group!(group, @auditor, :tb_sum_of_sums) == 10
      assert read_group!(group, @auditor, :tb_sum_two_steps) == 10
      assert read_group!(group, @auditor, :tb_spendable_of_named_holders) == 10
    end

    test "a clerk gets a hidden value: the inner aggregate, the path and the join filter", %{
      group: group
    } do
      for name <- [:tb_sum_of_sums, :tb_sum_two_steps, :tb_spendable_of_named_holders] do
        assert %Ash.ForbiddenField{field: ^name} = read_group!(group, @clerk, name)
      end
    end
  end

  describe "a read action with a simple check" do
    test "a refused actor sends no request, and an allowed actor reads" do
      %{rich: wallet} = holder_with_wallets!()
      id = wallet.account_id

      assert [%AshTigerBeetle.Account{credits_posted: 7}] =
               assert_tigerbeetle_calls([lookup_accounts: 1], fn ->
                 run_lookup(@auditor, [id])
               end)

      for actor <- [@clerk, nil] do
        assert_tigerbeetle_calls([], fn ->
          assert {:error, %Ash.Error.Forbidden{}} = lookup_result(actor, [id])
        end)
      end
    end
  end

  defp read_wallet!(wallet, actor, load) do
    AuditedWallet
    |> Ash.Query.filter(id == ^wallet.id)
    |> Ash.Query.load(load)
    |> Ash.read_one!(actor: actor)
  end

  defp read_holder!(holder, actor) do
    names = [
      :tb_sum,
      :tb_avg,
      :tb_min,
      :tb_max,
      :tb_list,
      :tb_count_field,
      :wallet_count,
      :tb_count_positive,
      :tb_exists_positive,
      :tb_deposit_of_richest,
      :tb_sum_joined,
      :tb_deposit_joined,
      :tb_sum_unauthorized
    ]

    Ash.get!(AuditedHolder, holder.id, actor: actor, load: names)
  end

  defp lookup_result(actor, ids) do
    AuditedWallet
    |> Ash.ActionInput.for_action(:lookup_accounts, %{ids: ids}, actor: actor)
    |> Ash.run_action()
  end

  defp run_lookup(actor, ids), do: actor |> lookup_result(ids) |> then(fn {:ok, list} -> list end)
end
