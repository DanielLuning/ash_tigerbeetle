defmodule AshTigerBeetle.Changes.TracerTest do
  # The S1 done checks (build-plan.md section 4, S1).
  use AshTigerBeetle.Test.DataCase, async: true

  import AshTigerBeetle.Test, only: [assert_tigerbeetle_calls: 2]

  alias AshTigerBeetle.Error
  alias AshTigerBeetle.Test.Ledger.{Organization, Payment, Wallet}
  alias AshTigerBeetle.Type.ID

  defp open(action, input) do
    Wallet
    |> Ash.Changeset.for_create(action, input)
    |> Ash.create()
  end

  test "a create stores its row, one Account and one Transfer, with one request each" do
    ledger = fresh_ledger()
    from = account!(ledger)

    result =
      assert_tigerbeetle_calls([create_accounts: 1, create_transfers: 1], fn ->
        open(:open, %{ledger: ledger, deposit: 250, from_account_id: from})
      end)

    assert {:ok, wallet} = result

    assert [stored] = Ash.read!(Wallet)
    assert stored.id == wallet.id

    account = lookup(:account, wallet.account_id)
    assert account.ledger == ledger
    assert account.code == 10
    assert account.credits_posted == 250

    transfer = lookup(:transfer, wallet.id)
    assert ID.from_wire(transfer.debit_account_id) == from
    assert ID.from_wire(transfer.credit_account_id) == wallet.account_id
    assert transfer.amount == 250
    assert transfer.user_data_64 == 42

    assert [%{id: account_id, status: :created, timestamp: ts1}] =
             wallet.__metadata__.tigerbeetle_accounts

    assert account_id == wallet.account_id
    assert ts1 == account.timestamp

    assert [%{id: transfer_id, status: :created, timestamp: ts2}] =
             wallet.__metadata__.tigerbeetle_transfers

    assert transfer_id == wallet.id
    assert ts2 == transfer.timestamp
  end

  test "a refused Transfer rolls back the row and names the status, index and field" do
    ledger = fresh_ledger()
    missing = AshTigerBeetle.ID.generate()

    assert {:error, %Ash.Error.Invalid{errors: [error]}} =
             open(:open, %{ledger: ledger, deposit: 5, from_account_id: missing})

    assert %Error.CreateTransfer{
             status: :debit_account_not_found,
             index: 0,
             fields: [:from_account_id]
           } =
             error

    assert error.vars[:status] == :debit_account_not_found
    assert Exception.message(error) =~ "debit_account_not_found"

    # The row rolled back; the Account created before the Transfer stays (unreferenced).
    assert Ash.read!(Wallet) == []
    assert lookup(:transfer, error.id) == nil
  end

  test "the after_action hooks run in change order: a Transfer before its Account fails" do
    ledger = fresh_ledger()
    from = account!(ledger)

    assert {:error,
            %Ash.Error.Invalid{
              errors: [
                %Error.CreateTransfer{status: :credit_account_not_found, fields: [:account_id]}
              ]
            }} =
             open(:open_transfer_first, %{ledger: ledger, deposit: 5, from_account_id: from})

    assert Ash.read!(Wallet) == []
  end

  test "every field source reaches TigerBeetle: attribute, argument, constant, function, flags" do
    ledger = fresh_ledger()

    assert {:ok, wallet} =
             open(:open_with_sources, %{
               ledger: ledger,
               deposit: 21,
               code: 77,
               flags: [:history, :debits_must_not_exceed_credits]
             })

    account = lookup(:account, wallet.account_id)
    assert account.code == 77
    assert account.ledger == ledger
    assert account.flags.history
    assert account.flags.debits_must_not_exceed_credits
    refute account.flags.closed
    assert ID.from_wire(account.user_data_128) == wallet.id
    assert account.user_data_64 == 42
    assert account.user_data_32 == 7
  end

  test "an argument that is not a valid value for its field fails before any call" do
    ledger = fresh_ledger()

    result =
      assert_tigerbeetle_calls([], fn ->
        open(:open_with_sources, %{ledger: ledger, deposit: 1, code: 70_000})
      end)

    assert {:error,
            %Ash.Error.Invalid{errors: [%Ash.Error.Changes.InvalidArgument{field: :code}]}} =
             result

    assert Ash.read!(Wallet) == []
  end

  test "TigerBeetle answers a mutually exclusive flag list; the client keeps no copy of the rule" do
    ledger = fresh_ledger()

    assert {:error,
            %Ash.Error.Invalid{
              errors: [
                %Error.CreateAccount{status: :flags_are_mutually_exclusive, fields: [:flags]}
              ]
            }} =
             open(:open_with_sources, %{
               ledger: ledger,
               deposit: 1,
               code: 1,
               flags: [:debits_must_not_exceed_credits, :credits_must_not_exceed_debits]
             })
  end

  describe "policies (design.md section 4.8, ADR 0005)" do
    setup do
      owner = Ash.UUID.generate()
      org = Ash.Seed.seed!(Organization, %{owner_id: owner})
      ledger = fresh_ledger()
      %{org: org, owner: owner, ledger: ledger, debit: account!(ledger), credit: account!(ledger)}
    end

    defp pay(action, ctx, actor) do
      Payment
      |> Ash.Changeset.for_create(
        action,
        %{
          amount: 3,
          ledger: ctx.ledger,
          organization_id: ctx.org.id,
          debit_account_id: ctx.debit,
          credit_account_id: ctx.credit
        },
        actor: actor
      )
      |> Ash.create()
    end

    test "a policy that needs the inserted row is refused before any write", ctx do
      # Fact (Ash 3.38.1): Ash.create/2 raises this refusal instead of returning it.
      # It refuses the action, not the actor: the owner is refused too (probe case D2).
      for actor <- [%{id: ctx.owner}, %{id: Ash.UUID.generate()}] do
        error =
          assert_tigerbeetle_calls([], fn ->
            assert_raise(Ash.Error.Forbidden, fn -> pay(:pay, ctx, actor) end)
          end)

        assert [%Ash.Error.Forbidden.CannotFilterCreates{}] = error.errors
      end

      assert Ash.read!(Payment) == []
    end

    test "with allow_post_action_authorization? the Transfer is written, the row rolls back",
         ctx do
      result =
        assert_tigerbeetle_calls([create_transfers: 1], fn ->
          pay(:pay_after_write, ctx, %{id: Ash.UUID.generate()})
        end)

      assert {:error, %Ash.Error.Forbidden{}} = result
      assert Ash.read!(Payment) == []

      # The gap the opt-in brings back: the Transfer stays in TigerBeetle.
      assert lookup(:account, ctx.debit).debits_posted == 3
    end

    test "an allowed actor on the opt-in action writes both", ctx do
      assert {:ok, payment} = pay(:pay_after_write, ctx, %{id: ctx.owner})
      assert lookup(:transfer, payment.id).amount == 3
    end
  end
end
