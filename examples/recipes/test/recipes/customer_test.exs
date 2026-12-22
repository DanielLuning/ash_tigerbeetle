defmodule Recipes.CustomerTest do
  # The balances of a parent: a page of customers, each with the sum of the balances of its
  # Accounts. No page of TigerBeetle's Coding section shows one.
  use Recipes.DataCase, async: true

  require Ash.Query

  # Four customers: ann (100 and 50), bob (20 and -70), cy (no Account), dee (500).
  setup do
    ledger = fresh_ledger()
    bank = open!(ledger)

    for {name, balances} <- [ann: [100, 50], bob: [20, -70], cy: [], dee: [500]] do
      customer = Recipes.create_customer!(to_string(name))

      for balance <- balances do
        account = Recipes.open_customer_account!(customer.id, ledger)

        if balance > 0,
          do: fund!(bank, account.id, ledger, balance),
          else: fund!(account.id, bank, ledger, -balance)
      end
    end

    :ok
  end

  defp by_name, do: Recipes.Customer |> Ash.Query.sort(:name)

  defp totals(customers), do: Enum.map(customers, &{&1.name, &1.total_balance})

  test "a page of customers with their totals: one lookup for the page" do
    page =
      assert_tigerbeetle_calls([lookup_accounts: 1], fn ->
        by_name()
        |> Ash.Query.load([:account_count, :total_balance])
        |> Ash.read!(page: [limit: 3])
      end)

    # cy has no Account: the sum is 0 by its default, not nil.
    assert totals(page.results) == [{"ann", 150}, {"bob", -50}, {"cy", 0}]
    assert Enum.map(page.results, & &1.account_count) == [2, 2, 0]

    next = assert_tigerbeetle_calls([lookup_accounts: 1], fn -> Ash.page!(page, :next) end)
    assert totals(next.results) == [{"dee", 500}]
  end

  test "the totals and the balance of each Account in one load: two lookups" do
    query = Ash.Query.load(by_name(), [:total_balance, accounts: [:balance]])

    # Ash shares the relationship of the load with the aggregate only without
    # authorization. A read authorizes by default, also on a resource with no policies, so
    # the aggregate reads the rows and looks up their Accounts a second time.
    customers = assert_tigerbeetle_calls([lookup_accounts: 2], fn -> Ash.read!(query) end)

    assert totals(customers) == [{"ann", 150}, {"bob", -50}, {"cy", 0}, {"dee", 500}]

    assert Enum.map(customers, &Enum.sort(Enum.map(&1.accounts, fn a -> a.balance end))) ==
             [[50, 100], [-70, 20], [], [500]]

    # Where a read without authorization is allowed, the same load sends one lookup.
    assert_tigerbeetle_calls([lookup_accounts: 1], fn -> Ash.read!(query, authorize?: false) end)
  end

  test "the database cannot sort or filter by the total" do
    assert {:error, %Ash.Error.Invalid{}} =
             Recipes.Customer |> Ash.Query.sort(total_balance: :desc) |> Ash.read()

    assert {:error, %Ash.Error.Invalid{}} =
             Recipes.Customer |> Ash.Query.filter(total_balance > 100) |> Ash.read()

    # Sort the list in Elixir. With pages this orders one page only, so read every row.
    ordered =
      Recipes.Customer
      |> Ash.Query.load(:total_balance)
      |> Ash.read!()
      |> Enum.sort_by(& &1.total_balance, :desc)

    assert Enum.map(ordered, & &1.name) == ["dee", "ann", "cy", "bob"]
  end
end
