defmodule AshTigerBeetle.PlanTest do
  use ExUnit.Case, async: true

  alias Ash.Resource.Info
  alias AshTigerBeetle.Plan
  alias AshTigerBeetle.Test.Ledger.Wallet

  @events [[id: {:attribute, :id}, amount: {:constant, 1}]]

  describe "the stored form" do
    test "a plan of static specs and a plan of a list argument survive the stored form" do
      for plan <- [Plan.static(:transfer, @events), Plan.list(:account, :accounts)] do
        assert {:ok, ^plan} = [] |> Plan.put(plan) |> Plan.fetch()
      end
    end

    # Ash fills the templates in the options of a change before the change runs. It fills
    # them in a plain map and leaves a struct as it is, so a struct in the options would
    # keep a template such as arg(:amount) unfilled.
    test "is a plain map, not a struct" do
      for plan <- [Plan.static(:transfer, @events), Plan.list(:transfer, :transfers)] do
        stored = Plan.to_stored(plan)
        assert is_map(stored)
        refute Map.has_key?(stored, :__struct__)
      end
    end

    test "every action of a resource stores a plain map for each change" do
      stored =
        for action <- Info.actions(Wallet),
            %Ash.Resource.Change{change: {_module, opts}} <- Map.get(action, :changes, []),
            Keyword.has_key?(opts, Plan.key()),
            do: opts[Plan.key()]

      assert stored != []
      assert Enum.all?(stored, &(is_map(&1) and not is_struct(&1)))
      assert Enum.all?(stored, &match?({:ok, %Plan{}}, Plan.from_stored(&1)))
    end

    test "Ash fills a template in the stored form" do
      plan = Plan.static(:transfer, [[id: {:attribute, :id}, amount: {:constant, {:_arg, :by}}]])

      filled =
        Ash.Expr.fill_template(Plan.to_stored(plan), args: %{by: 7})

      assert {:ok, %Plan{events: [[id: {:attribute, :id}, amount: {:constant, 7}]]}} =
               Plan.from_stored(filled)
    end

    test "another value is not a plan" do
      assert Plan.fetch([]) == :error
      assert Plan.from_stored(kind: :transfer, events: []) == :error
      assert Plan.from_stored(%{kind: :transfer}) == :error
      assert Plan.from_stored(Plan.static(:transfer, [])) == :error
    end
  end
end
