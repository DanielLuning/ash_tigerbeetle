defmodule AshTigerBeetle.TemporalTest do
  # A temporal resource (Ash `temporal` section, PostgreSQL 18 or later). Both changes
  # declare temporal_safe?/1, so Ash runs them there. They let a write at now through and
  # refuse a write with an `as_of` of its own, because TigerBeetle stores an event at the
  # time of its cluster.
  use AshTigerBeetle.Test.DataCase, async: true

  alias AshTigerBeetle.Changes.Run
  alias AshTigerBeetle.Error.DatedWrite
  alias AshTigerBeetle.Test.Ledger.TemporalWallet

  @past ~U[2020-01-01 00:00:00.000000Z]
  @future ~U[2100-01-01 00:00:00.000000Z]

  setup do
    ledger = fresh_ledger()
    %{ledger: ledger, source: account!(ledger)}
  end

  defp open(ledger, source, opts \\ []) do
    TemporalWallet
    |> Ash.Changeset.for_create(
      :open,
      %{ledger: ledger, from_account_id: source, amount: 5},
      opts
    )
  end

  defp pay(wallet, action, to, opts \\ []) do
    transfer_id = AshTigerBeetle.ID.generate()

    changeset =
      Ash.Changeset.for_update(
        wallet,
        action,
        %{transfer_id: transfer_id, to_account_id: to, amount: 2},
        opts
      )

    {transfer_id, changeset}
  end

  # The errors of a refused write: one for each change that refused.
  defp dated_writes!(result) do
    assert {:error, %Ash.Error.Invalid{errors: errors}} = result
    assert errors != [] and Enum.all?(errors, &match?(%DatedWrite{}, &1))
    errors
  end

  test "both changes declare themselves temporal safe" do
    assert Ash.Temporal.temporal_safe?(AshTigerBeetle.Changes.CreateAccounts, [])
    assert Ash.Temporal.temporal_safe?(AshTigerBeetle.Changes.CreateTransfers, [])
  end

  describe "a write at now" do
    test "a create with no as_of writes the row and its events", %{ledger: ledger, source: source} do
      wallet = ledger |> open(source) |> Ash.create!()

      assert %Ash.Range{upper: nil} = wallet.valid_at
      assert lookup(:account, wallet.account_id)
      assert lookup(:transfer, wallet.id).amount == 5
    end

    test "an update with no as_of sends its Transfer, on both paths", %{
      ledger: ledger,
      source: source
    } do
      wallet = ledger |> open(source) |> Ash.create!()

      for action <- [:pay, :pay_atomic] do
        {transfer_id, changeset} = pay(wallet, action, source)
        assert {:ok, _} = Ash.update(changeset)
        assert lookup(:transfer, transfer_id).amount == 2
      end
    end
  end

  describe "a write at now, through other calls" do
    test "Ash.create and Ash.update with params, not a changeset", %{
      ledger: ledger,
      source: source
    } do
      input = %{ledger: ledger, from_account_id: source, amount: 5}
      assert {:ok, wallet} = Ash.create(TemporalWallet, input, action: :open)
      assert lookup(:transfer, wallet.id).amount == 5

      transfer_id = AshTigerBeetle.ID.generate()
      input = %{transfer_id: transfer_id, to_account_id: source, amount: 2}
      assert {:ok, _} = Ash.update(wallet, input, action: :pay_atomic)
      assert lookup(:transfer, transfer_id).amount == 2
    end

    # A write nested in an action at now gets the instant of that action as its as_of, and
    # Ash does not mark it as now: the window of a few seconds lets it through.
    test "an explicit :now, and an as_of a moment ago, are writes at now", %{
      ledger: ledger,
      source: source
    } do
      # Each as_of is taken just before its create: on a loaded machine the first create can
      # take seconds, and a moment taken before it would fall out of the window.
      moment_ago = fn -> DateTime.add(DateTime.utc_now(), -1, :second) end

      for as_of <- [fn -> :now end, moment_ago] do
        assert {:ok, wallet} = ledger |> open(source, as_of: as_of.()) |> Ash.create()
        assert lookup(:transfer, wallet.id).amount == 5
      end
    end

    test "a nested create in the hook of a create at now", %{ledger: ledger, source: source} do
      input = %{ledger: ledger, from_account_id: source, amount: 5}
      result = Ash.create(TemporalWallet, input, action: :open_twin)

      assert {:ok, wallet} = result
      twin = wallet.__metadata__.twin
      assert lookup(:transfer, twin.id).amount == 5
    end
  end

  describe "a write with an as_of of its own is refused" do
    test "a back-dated create: no row and no events", %{ledger: ledger, source: source} do
      changeset = open(ledger, source, as_of: @past)
      # Both changes refuse before the row is written.
      errors = changeset |> Ash.create() |> dated_writes!()

      assert errors |> Enum.map(& &1.change) |> Enum.sort() ==
               [AshTigerBeetle.Changes.CreateAccounts, AshTigerBeetle.Changes.CreateTransfers]

      assert Enum.all?(errors, &(&1.as_of == @past))
      assert Exception.message(hd(errors)) =~ "Write without as_of"

      assert Ash.read!(TemporalWallet) |> Enum.filter(&(&1.ledger == ledger)) == []
      refute lookup(:account, Ash.Changeset.get_attribute(changeset, :account_id))
      refute lookup(:transfer, Ash.Changeset.get_attribute(changeset, :id))
    end

    test "a future-dated create, a period, and an instant just outside the window", %{
      ledger: ledger,
      source: source
    } do
      period = %Ash.Range{lower: @past, upper: @future, bounds: :"[)"}
      soon = DateTime.add(DateTime.utc_now(), 2, :second)
      outside = DateTime.add(DateTime.utc_now(), -(Run.now_window_ms() + 1_000), :millisecond)

      for as_of <- [@future, period, soon, outside] do
        ledger |> open(source, as_of: as_of) |> Ash.create() |> dated_writes!()
      end
    end

    test "an as_of set after the changeset is built: the hook refuses, the row rolls back",
         %{ledger: ledger, source: source} do
      changeset = ledger |> open(source) |> Ash.Changeset.as_of(@past)

      # The first hook refuses: the Account change, before its request.
      assert [error] = changeset |> Ash.create() |> dated_writes!()
      assert error.change == AshTigerBeetle.Changes.CreateAccounts

      assert Ash.read!(TemporalWallet) |> Enum.filter(&(&1.ledger == ledger)) == []
      refute lookup(:account, Ash.Changeset.get_attribute(changeset, :account_id))
    end

    test "a back-dated update, on both paths: no Transfer", %{ledger: ledger, source: source} do
      wallet = ledger |> open(source) |> Ash.create!()

      for action <- [:pay, :pay_atomic], as_of <- [@past, @future] do
        {transfer_id, changeset} = pay(wallet, action, source, as_of: as_of)
        changeset |> Ash.update() |> dated_writes!()
        refute lookup(:transfer, transfer_id)
      end
    end
  end

  test "the Account calculation reads the balance of now, whatever the as_of of the read",
       %{ledger: ledger, source: source} do
    wallet = ledger |> open(source) |> Ash.create!()
    {_transfer_id, changeset} = pay(wallet, :pay, source)
    Ash.update!(changeset)

    # The read is as of the instant of the create, before the payment.
    as_of = wallet.valid_at.lower
    read = Ash.get!(TemporalWallet, wallet.id, as_of: as_of, load: :account)

    assert read.account.credits_posted == 5
    assert read.account.debits_posted == 2
  end
end
