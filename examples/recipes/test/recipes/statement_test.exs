defmodule Recipes.StatementTest do
  # A statement: the Transfers of one Account, newest first, page by page, each with the
  # balance after it. No page of TigerBeetle's Coding section shows one; the reference pages
  # of get_account_transfers and get_account_balances give the two reads.
  use Recipes.DataCase, async: true

  # `count` Transfers on an Account with the flag `history`: the odd ones pay in 100, the
  # even ones pay out 30.
  defp account_with_transfers!(count, flags \\ [:history]) do
    ledger = fresh_ledger()
    bank = open!(ledger)
    account = open!(ledger, flags)

    for n <- 1..count do
      if rem(n, 2) == 1,
        do: fund!(bank, account, ledger, 100),
        else: fund!(account, bank, ledger, 30)
    end

    account
  end

  # Every page of the statement, from the newest.
  defp pages(account, limit, before \\ nil) do
    {:ok, page} = Recipes.statement_page(account, %{limit: limit, before: before})
    if page.next, do: [page | pages(account, limit, page.next)], else: [page]
  end

  defp amounts(pages), do: for(page <- pages, line <- page.lines, do: {line.amount, line.balance})

  test "12 Transfers in pages of 5: the newest first, each with the balance after it" do
    account = account_with_transfers!(12)

    pages =
      assert_tigerbeetle_calls([get_account_transfers: 3, get_account_balances: 3], fn ->
        pages(account, 5)
      end)

    assert Enum.map(pages, &length(&1.lines)) == [5, 5, 2]

    # Newest first: -30 then +100, six times. After the pair n the balance is n * 70, and
    # before its -30 it is n * 70 + 30.
    expected = Enum.flat_map(6..1//-1, fn n -> [{-30, n * 70}, {100, n * 70 + 30}] end)

    assert amounts(pages) == expected
    assert hd(amounts(pages)) == {-30, 420}
    assert List.last(amounts(pages)) == {100, 100}

    # The newest line holds the balance of now.
    assert %{credit_balance: 420} = Recipes.get_account!(account)
  end

  test "10 Transfers in pages of 5: the last page is empty and reads no balance" do
    account = account_with_transfers!(10)

    # The second page is full, so a third read finds no Transfer. The page reads no balance
    # for it: the balance read would answer [] and then send one lookup_accounts.
    pages =
      assert_tigerbeetle_calls([get_account_transfers: 3, get_account_balances: 2], fn ->
        pages(account, 5)
      end)

    assert Enum.map(pages, &length(&1.lines)) == [5, 5, 0]
    assert hd(amounts(pages)) == {-30, 350}
  end

  test "an empty balance read sends one lookup to tell its three cases apart" do
    account = account_with_transfers!(2)
    newest = hd(hd(pages(account, 5)).lines).transfer

    # A window after the newest Transfer: no Transfer matches.
    assert {:ok, []} =
             assert_tigerbeetle_calls([get_account_balances: 1, lookup_accounts: 1], fn ->
               Recipes.Statement
               |> Ash.ActionInput.for_action(:balances, %{
                 account_id: account,
                 limit: 5,
                 timestamp_min: newest.timestamp + 1
               })
               |> Ash.run_action()
             end)
  end

  test "a Transfer between the two reads: the bounds of the page keep the join" do
    ledger = fresh_ledger()
    bank = open!(ledger)
    account = open!(ledger, [:history])
    for _ <- 1..4, do: fund!(bank, account, ledger, 10)

    read = fn action, args ->
      Recipes.Statement |> Ash.ActionInput.for_action(action, args) |> Ash.run_action!()
    end

    newest = %{account_id: account, limit: 3}
    transfers = read.(:transfers, newest)
    fund!(bank, account, ledger, 10)
    timestamps = Enum.map(transfers, & &1.timestamp)

    # The same filter, read later: the new Transfer moves the page of balances by one.
    refute Enum.map(read.(:balances, newest), & &1.timestamp) == timestamps

    # Bounded by the page of Transfers, as `:page` reads them: the same timestamps.
    bounded =
      Map.merge(newest, %{
        timestamp_min: List.last(timestamps),
        timestamp_max: hd(timestamps)
      })

    assert Enum.map(read.(:balances, bounded), & &1.timestamp) == timestamps
  end

  test "an Account without the flag history has no balances: the page fails on account_id" do
    account = account_with_transfers!(2, [])

    assert {:error, %Ash.Error.Invalid{errors: [error]}} =
             Recipes.statement_page(account, %{limit: 5})

    assert %Ash.Error.Changes.InvalidArgument{field: :account_id} = error
  end
end
