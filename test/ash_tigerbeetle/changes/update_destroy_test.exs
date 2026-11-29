defmodule AshTigerBeetle.Changes.UpdateDestroyTest do
  # S4: the changes on update and destroy actions. Atomic (research-6je.4): atomic/3 adds
  # the hook, and refuses the bulk marker Ash passes in a bulk update or destroy.
  use AshTigerBeetle.Test.DataCase, async: true

  import AshTigerBeetle.Test,
    only: [assert_tigerbeetle_calls: 2, refute_transfer: 1, assert_account: 2]

  alias AshTigerBeetle.Error
  alias AshTigerBeetle.ID
  alias AshTigerBeetle.Test.Ledger.{Organization, Payment, Wallet}

  defp wallet!(ledger, deposit \\ 10) do
    from = account!(ledger)

    {:ok, wallet} =
      Wallet
      |> Ash.Changeset.for_create(:open, %{
        ledger: ledger,
        deposit: deposit,
        from_account_id: from
      })
      |> Ash.create()

    {wallet, from}
  end

  defp top_up(wallet, args), do: wallet |> Ash.Changeset.for_update(:top_up, args) |> Ash.update()

  describe "update" do
    test "creates the Transfer with values read after the write, in one request" do
      ledger = fresh_ledger()
      {wallet, from} = wallet!(ledger, 10)
      t = ID.generate()

      result =
        assert_tigerbeetle_calls([create_transfers: 1], fn ->
          top_up(wallet, %{transfer_id: t, from_account_id: from, amount: 5})
        end)

      assert {:ok, updated} = result
      assert updated.deposit == 15
      assert [%{id: ^t, status: :created}] = updated.__metadata__.tigerbeetle_transfers

      transfer = lookup(:transfer, t)
      assert transfer.amount == 5
      # The atomic_update expression ran in the database before the change read the row.
      assert transfer.user_data_64 == 15
      assert lookup(:account, wallet.account_id).credits_posted == 15
    end

    test "top-ups add up: the deposit comes from the database, one Transfer each" do
      ledger = fresh_ledger()
      {wallet, from} = wallet!(ledger, 0)
      ids = for _ <- 1..3, do: ID.generate()

      for t <- ids do
        {:ok, _} =
          top_up(Ash.get!(Wallet, wallet.id), %{transfer_id: t, from_account_id: from, amount: 5})
      end

      # A stale struct (the deposit 0 it was read with): the expression still adds to the
      # stored value.
      {:ok, _} = top_up(wallet, %{transfer_id: ID.generate(), from_account_id: from, amount: 5})

      assert Ash.get!(Wallet, wallet.id).deposit == 20
      assert Enum.map(ids, &lookup(:transfer, &1).user_data_64) == [5, 10, 15]
    end

    test "a refused Transfer rolls back the update" do
      ledger = fresh_ledger()
      {wallet, _from} = wallet!(ledger, 10)
      t = ID.generate()

      assert {:error, %Ash.Error.Invalid{errors: [error]}} =
               top_up(wallet, %{transfer_id: t, from_account_id: ID.generate(), amount: 5})

      assert %Error.CreateTransfer{status: :debit_account_not_found} = error
      assert Ash.get!(Wallet, wallet.id).deposit == 10
      refute_transfer(t)
    end

    test "the Account change works on an update action" do
      ledger = fresh_ledger()
      {wallet, _from} = wallet!(ledger)
      new = ID.generate()

      assert {:ok, updated} =
               wallet
               |> Ash.Changeset.for_update(:add_account, %{new_account_id: new})
               |> Ash.update()

      assert [%{id: ^new, status: :created}] = updated.__metadata__.tigerbeetle_accounts
      assert_account(new, ledger: ledger, code: 11)
    end

    test "a bulk update is refused before any TigerBeetle call" do
      ledger = fresh_ledger()
      {wallet, from} = wallet!(ledger, 10)
      args = %{transfer_id: ID.generate(), from_account_id: from, amount: 5}

      # Atomic strategies: atomic/3 sees the bulk marker. Stream: change/3 sees bulk?: true.
      for strategy <- [[:atomic], [:atomic_batches], [:stream]] do
        result =
          assert_tigerbeetle_calls([], fn ->
            Ash.bulk_update(Wallet, :top_up, args, return_errors?: true, strategy: strategy)
          end)

        assert refused?(result), "not refused with strategy #{inspect(strategy)}"
      end

      assert Ash.get!(Wallet, wallet.id).deposit == 10
    end
  end

  describe "destroy" do
    test "creates the Transfer from the row as it was before the delete" do
      ledger = fresh_ledger()
      {wallet, from} = wallet!(ledger, 12)
      t = ID.generate()

      result =
        assert_tigerbeetle_calls([create_transfers: 1], fn ->
          wallet
          |> Ash.Changeset.for_destroy(:close, %{transfer_id: t, to_account_id: from})
          |> Ash.destroy(return_destroyed?: true)
        end)

      assert {:ok, destroyed} = result
      assert [%{id: ^t, status: :created}] = destroyed.__metadata__.tigerbeetle_transfers
      assert lookup(:transfer, t).amount == 12
      assert lookup(:account, wallet.account_id).debits_posted == 12
      assert Ash.read!(Wallet) == []
    end

    test "a refused Transfer keeps the row" do
      ledger = fresh_ledger()
      {wallet, _from} = wallet!(ledger, 12)

      assert {:error, %Ash.Error.Invalid{}} =
               wallet
               |> Ash.Changeset.for_destroy(:close, %{
                 transfer_id: ID.generate(),
                 to_account_id: ID.generate()
               })
               |> Ash.destroy()

      assert [%{id: id}] = Ash.read!(Wallet)
      assert id == wallet.id
    end

    test "a bulk destroy is refused before any TigerBeetle call" do
      ledger = fresh_ledger()
      {wallet, from} = wallet!(ledger, 12)
      args = %{transfer_id: ID.generate(), to_account_id: from}

      for strategy <- [[:atomic], [:atomic_batches], [:stream]] do
        result =
          assert_tigerbeetle_calls([], fn ->
            Ash.bulk_destroy(Wallet, :close, args, return_errors?: true, strategy: strategy)
          end)

        assert refused?(result), "not refused with strategy #{inspect(strategy)}"
      end

      assert [%{id: id}] = Ash.read!(Wallet)
      assert id == wallet.id
    end
  end

  describe "policies" do
    test "an update the policy refuses makes no TigerBeetle call" do
      owner = Ash.UUID.generate()
      org = Ash.Seed.seed!(Organization, %{owner_id: owner})
      ledger = fresh_ledger()
      [debit, credit] = [account!(ledger), account!(ledger)]

      payment =
        Ash.Seed.seed!(Payment, %{amount: 1, ledger: ledger, organization_id: org.id})

      args = %{
        amount: 2,
        transfer_id: ID.generate(),
        debit_account_id: debit,
        credit_account_id: credit
      }

      result =
        assert_tigerbeetle_calls([], fn ->
          payment
          |> Ash.Changeset.for_update(:adjust, args, actor: %{id: Ash.UUID.generate()})
          |> Ash.update()
        end)

      assert {:error, %Ash.Error.Forbidden{}} = result
      refute_transfer(args.transfer_id)

      assert {:ok, _} =
               payment
               |> Ash.Changeset.for_update(:adjust, args, actor: %{id: owner})
               |> Ash.update()

      assert lookup(:transfer, args.transfer_id).amount == 2
    end
  end

  defp refused?(%Ash.BulkResult{status: :error, errors: errors}) do
    Enum.any?(errors, fn e ->
      Enum.any?(List.wrap(e.errors), &match?(%Error.BulkNotSupported{}, &1))
    end)
  end

  defp refused?(_), do: false
end
