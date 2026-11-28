defmodule AshTigerBeetle.Changes.BulkBlockTest do
  # S2.2: Ash bulk create is refused until it is researched (research-6je.26). In a bulk
  # create Ash rolls back the rows of the whole batch on one record's error, while
  # TigerBeetle keeps the events it stored for the other records.
  use AshTigerBeetle.Test.DataCase, async: true

  import AshTigerBeetle.Test, only: [assert_tigerbeetle_calls: 2]

  alias AshTigerBeetle.Error
  alias AshTigerBeetle.Test.Ledger
  alias AshTigerBeetle.Test.Ledger.Wallet

  defp inputs(n) do
    ledger = fresh_ledger()
    from = account!(ledger)
    for _ <- 1..n, do: %{ledger: ledger, deposit: 1, from_account_id: from}
  end

  defp bulk_open(inputs) do
    Ash.bulk_create(inputs, Wallet, :open, return_errors?: true, return_records?: true)
  end

  test "a bulk create is refused for every record before any TigerBeetle call" do
    inputs = inputs(3)
    result = assert_tigerbeetle_calls([], fn -> bulk_open(inputs) end)

    assert %Ash.BulkResult{status: :error, records: []} = result
    assert length(result.errors) == 3
    assert Enum.all?(result.errors, &refused?/1)
    assert Ash.read!(Wallet) == []
  end

  test "a bulk create of one input is refused too" do
    inputs = inputs(1)
    result = assert_tigerbeetle_calls([], fn -> bulk_open(inputs) end)

    assert %Ash.BulkResult{status: :error, records: []} = result
    assert Enum.all?(result.errors, &refused?/1)
    assert Ash.read!(Wallet) == []
  end

  test "a code interface called with a list uses bulk create and is refused" do
    inputs = inputs(2)

    result =
      assert_tigerbeetle_calls([], fn ->
        Ledger.open_wallet(inputs, bulk_options: [return_errors?: true])
      end)

    assert %Ash.BulkResult{status: :error} = result
    assert Enum.all?(result.errors, &refused?/1)
    assert Ash.read!(Wallet) == []
  end

  test "each change refuses with its name and both alternatives" do
    %{errors: [error | _]} = bulk_open(inputs(1))
    refusals = Enum.filter(error.errors, &match?(%Error.BulkNotSupported{}, &1))

    assert refusals |> Enum.map(& &1.change) |> Enum.sort() == [
             AshTigerBeetle.Changes.CreateAccounts,
             AshTigerBeetle.Changes.CreateTransfers
           ]

    message = Exception.message(hd(refusals))
    assert message =~ "bulk"
    assert message =~ "Ash.create"
    assert message =~ "linked"
  end

  test "a single create of the same action still works" do
    [input] = inputs(1)
    assert {:ok, _} = Wallet |> Ash.Changeset.for_create(:open, input) |> Ash.create()
  end

  defp refused?(%Ash.Error.Invalid{errors: errors}),
    do: Enum.any?(errors, &match?(%Error.BulkNotSupported{}, &1))

  defp refused?(_), do: false
end
