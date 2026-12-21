defmodule AshTigerBeetle.Changes.RollbackSettingsTest do
  # Two facts about Ash that the documentation states and that no other test holds
  # (documentation/creating-events.md, "The rollback needs the transaction of the action").
  # A test fails here when a later Ash version changes one of them:
  #
  #   * the call option `rollback_on_error?: false` makes Ash commit the row of a refused
  #     action. The guide tells the caller what they get, so the guide must stay true;
  #   * the public calls do not let a call option `transaction?` through. Ash reads an
  #     internal option of that name when it runs a create or an update, so the option is
  #     real. The forms measured here: a call with a changeset (Ash refuses the option), a
  #     code interface function (Ash raises), the changeset builder and a call with
  #     parameters (Ash drops the option). The extension refuses `transaction? false` on
  #     the action at compile time, and it has no check for a call. When one of these forms
  #     starts to obey the option, a row stays here, a test fails, and the extension needs
  #     a run-time check.
  use AshTigerBeetle.Test.DataCase, async: true

  alias AshTigerBeetle.Error
  alias AshTigerBeetle.Test.Ledger.Wallet

  defp open_changeset(ledger, from) do
    Ash.Changeset.for_create(Wallet, :open, %{ledger: ledger, deposit: 10, from_account_id: from})
  end

  # Each result is the refusal of the Transfer for its missing debit Account.
  defp assert_debit_account_not_found(results) do
    for result <- results do
      assert {:error, %Ash.Error.Invalid{errors: [error]}} = result
      assert %Error.CreateTransfer{status: :debit_account_not_found} = error
    end
  end

  describe "a refused Transfer on a create" do
    test "by default the row rolls back" do
      ledger = fresh_ledger()
      missing = AshTigerBeetle.ID.generate()

      assert {:error, %Ash.Error.Invalid{errors: [error]}} =
               ledger |> open_changeset(missing) |> Ash.create()

      assert %Error.CreateTransfer{status: :debit_account_not_found} = error
      assert Ash.read!(Wallet) == []
    end

    test "with rollback_on_error?: false the row stays, with no Transfer behind it" do
      ledger = fresh_ledger()
      missing = AshTigerBeetle.ID.generate()

      assert {:error, %Ash.Error.Invalid{errors: [error]}} =
               ledger |> open_changeset(missing) |> Ash.create(rollback_on_error?: false)

      assert %Error.CreateTransfer{status: :debit_account_not_found} = error

      # Ash committed: the row of the refused action is there.
      assert [wallet] = Ash.read!(Wallet)
      assert wallet.ledger == ledger

      # The Account change ran first, so its Account is stored. The Transfer is not.
      assert %TigerBeetlex.Account{credits_posted: 0} = lookup(:account, wallet.account_id)
      assert lookup(:transfer, wallet.id) == nil
    end
  end

  describe "the call option transaction?" do
    @unknown_option ~r/unknown options \[:transaction\?\]/

    defp top_up_args(from),
      do: %{transfer_id: AshTigerBeetle.ID.generate(), from_account_id: from, amount: 5}

    test "a create with a changeset: Ash refuses the option, and the action does not run" do
      ledger = fresh_ledger()
      from = account!(ledger)

      assert {:error, %Ash.Error.Unknown{} = error} =
               ledger |> open_changeset(from) |> Ash.create(transaction?: false)

      assert Exception.message(error) =~ @unknown_option
      assert Ash.read!(Wallet) == []
      assert lookup(:account, from).debits_posted == 0
    end

    test "a create with the option on the builder or with parameters: Ash drops it, and the row rolls back" do
      ledger = fresh_ledger()
      params = %{ledger: ledger, deposit: 10, from_account_id: AshTigerBeetle.ID.generate()}

      on_the_changeset =
        Wallet |> Ash.Changeset.for_create(:open, params, transaction?: false) |> Ash.create()

      with_params = Ash.create(Wallet, params, action: :open, transaction?: false)

      assert_debit_account_not_found([on_the_changeset, with_params])

      assert Ash.read!(Wallet) == []
    end

    test "a create with a code interface function: Ash raises, and the action does not run" do
      ledger = fresh_ledger()
      from = account!(ledger)
      params = %{ledger: ledger, deposit: 10, from_account_id: from}

      assert_raise Spark.Options.ValidationError, @unknown_option, fn ->
        Ledger.open_wallet(params, transaction?: false)
      end

      assert Ash.read!(Wallet) == []
      assert lookup(:account, from).debits_posted == 0
    end

    test "an update: refused with a changeset, dropped in the two other forms; the row keeps its value" do
      ledger = fresh_ledger()
      from = account!(ledger)
      {:ok, wallet} = ledger |> open_changeset(from) |> Ash.create()
      missing = AshTigerBeetle.ID.generate()

      assert {:error, %Ash.Error.Unknown{} = error} =
               wallet
               |> Ash.Changeset.for_update(:top_up, top_up_args(from))
               |> Ash.update(transaction?: false)

      assert Exception.message(error) =~ @unknown_option

      on_the_changeset =
        wallet
        |> Ash.Changeset.for_update(:top_up, top_up_args(missing), transaction?: false)
        |> Ash.update()

      with_params = Ash.update(wallet, top_up_args(missing), action: :top_up, transaction?: false)

      assert_debit_account_not_found([on_the_changeset, with_params])

      # No top-up changed the row or moved an amount.
      assert Ash.get!(Wallet, wallet.id).deposit == 10
      assert lookup(:account, from).debits_posted == 10
    end
  end
end
