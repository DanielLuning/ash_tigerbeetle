defmodule AshTigerBeetle.Changes.BulkBlockTest do
  # Ash bulk create is refused until it is researched. In a bulk create Ash rolls back the rows of
  # the whole batch on one record's error, while TigerBeetle keeps the events it stored for the
  # other records.
  use AshTigerBeetle.Test.DataCase, async: true

  require Ash.Query

  alias AshTigerBeetle.Error
  alias AshTigerBeetle.Test.Ledger
  alias AshTigerBeetle.Test.Ledger.Wallet

  defmodule Domain do
    @moduledoc false
    use Ash.Domain, validate_config_inclusion?: false

    resources do
      allow_unregistered? true
    end
  end

  # A parent that creates its Wallets with `manage_relationship`, once with Ash's default
  # (each Wallet is its own create) and once with `bulk?: true` (one bulk create).
  defmodule Parent do
    @moduledoc false
    use Ash.Resource,
      domain: Domain,
      data_layer: AshPostgres.DataLayer,
      extensions: [AshTigerBeetle.Resource]

    postgres do
      table "holders"
      repo AshTigerBeetle.Test.Repo
    end

    attributes do
      uuid_primary_key :id
      attribute :name, :string, public?: true
    end

    relationships do
      has_many :wallets, Wallet,
        destination_attribute: :holder_id,
        domain: Ledger,
        public?: true
    end

    actions do
      defaults [:read]

      create :one_by_one do
        accept [:name]
        argument :wallets, {:array, :map}
        change manage_relationship(:wallets, type: :create, on_no_match: {:create, :open})
      end

      create :in_bulk do
        accept [:name]
        argument :wallets, {:array, :map}

        change manage_relationship(:wallets,
                 type: :create,
                 on_no_match: {:create, :open},
                 bulk?: true
               )
      end
    end
  end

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
    assert [_, _, _] = result.errors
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

  describe "manage_relationship" do
    test "creates each related record with its own create by default, which is not refused" do
      [first | _] = inputs = inputs(2)

      assert {:ok, parent} =
               Parent
               |> Ash.Changeset.for_create(:one_by_one, %{name: "p", wallets: inputs})
               |> Ash.create(load: [:wallets])

      assert [_, _] = parent.wallets
      assert {:ok, [_, _]} = transfers(first.ledger)
    end

    # The creates share the parent's transaction: a refusal of a later record rolls back
    # every row, and the Transfer of an earlier record stays (several creates in one
    # transaction, which no check can see).
    test "by default leaves the Transfer of an earlier record when a later one is refused" do
      [first, second] = inputs(2)
      missing = %{second | from_account_id: AshTigerBeetle.ID.generate()}
      name = "p-#{System.unique_integer([:positive])}"

      assert {:error, error} =
               Parent
               |> Ash.Changeset.for_create(:one_by_one, %{name: name, wallets: [first, missing]})
               |> Ash.create()

      assert [%Error.CreateTransfer{status: :debit_account_not_found}] =
               error |> Ash.Error.to_error_class() |> Map.fetch!(:errors)

      assert Parent |> Ash.Query.filter(name == ^name) |> Ash.read!() == []
      assert Wallet |> Ash.Query.filter(ledger == ^first.ledger) |> Ash.read!() == []
      assert {:ok, [_stored]} = transfers(first.ledger)
    end

    test "with bulk?: true uses a bulk create, which is refused, and stores nothing" do
      [first | _] = inputs = inputs(2)
      name = "p-#{System.unique_integer([:positive])}"

      assert {:error, %Ash.Error.Invalid{errors: errors}} =
               assert_tigerbeetle_calls([], fn ->
                 Parent
                 |> Ash.Changeset.for_create(:in_bulk, %{name: name, wallets: inputs})
                 |> Ash.create()
               end)

      assert Enum.any?(errors, &match?(%Error.BulkNotSupported{}, &1))
      assert Parent |> Ash.Query.filter(name == ^name) |> Ash.read!() == []
      assert {:ok, []} = transfers(first.ledger)
    end
  end

  defp transfers(ledger),
    do:
      AshTigerBeetle.Client.query_transfers(%TigerBeetlex.QueryFilter{ledger: ledger, limit: 10})

  defp refused?(%Ash.Error.Invalid{errors: errors}),
    do: Enum.any?(errors, &match?(%Error.BulkNotSupported{}, &1))

  defp refused?(_), do: false
end
