defmodule AshTigerBeetle.PolicyRewritesTest do
  # The ways out of a policy that Ash cannot decide before the write, and a check that limits
  # which Accounts an actor may debit. Each case is the code of the policies guide.
  #
  # A policy that needs the saved row (a filter, also one on the record's own attribute) is
  # deferred by Ash to after the insert. The Transfer change is a side effect that cannot be
  # undone, so Ash refuses the action before any write, for every actor. The rewrites give Ash
  # a check that it can decide before the write.
  use AshTigerBeetle.Test.DataCase, async: true

  import AshTigerBeetle.Test, only: [assert_tigerbeetle_calls: 2]

  alias AshTigerBeetle.Test.Ledger.{Organization, Payment}

  setup do
    org = Ash.Seed.seed!(Organization, %{owner_id: Ash.UUID.generate()})
    ledger = fresh_ledger()
    %{org: org, ledger: ledger, debit: account!(ledger), credit: account!(ledger)}
  end

  defp pay(action, ctx, amount, actor) do
    Payment
    |> Ash.Changeset.for_create(
      action,
      %{
        amount: amount,
        ledger: ctx.ledger,
        organization_id: ctx.org.id,
        debit_account_id: ctx.debit,
        credit_account_id: ctx.credit
      },
      actor: actor
    )
    |> Ash.create()
  end

  describe "a policy on the record's own attribute" do
    test "as a filter, it needs the saved row: refused for every actor, with no request", ctx do
      # The filter does not name the actor, so a missing actor is refused in the same way as
      # an actor: Ash defers the check to after the insert, and the Transfer change makes it
      # refuse before any write. (A filter that names the actor, as `:pay` does, gives
      # `Forbidden.Policy` for a missing actor: the tracer test pins that case.)
      for actor <- [%{id: Ash.UUID.generate()}, nil] do
        error =
          assert_tigerbeetle_calls([], fn ->
            assert_raise(Ash.Error.Forbidden, fn -> pay(:pay_capped, ctx, 3, actor) end)
          end)

        assert [%Ash.Error.Forbidden.CannotFilterCreates{}] = error.errors
      end

      assert Ash.read!(Payment) == []
    end

    test "as a check on the changeset, Ash decides it before the write", ctx do
      actor = %{id: Ash.UUID.generate()}

      # A small amount is written, and the Transfer is stored.
      assert {:ok, payment} = pay(:pay_capped_checked, ctx, 3, actor)
      assert lookup(:transfer, payment.id).amount == 3

      # A large amount is refused before any request, and no row is written.
      assert_tigerbeetle_calls([], fn ->
        assert {:error, %Ash.Error.Forbidden{}} = pay(:pay_capped_checked, ctx, 5000, actor)
      end)

      assert Ash.read!(Payment) |> Enum.map(& &1.amount) == [3]
    end
  end

  describe "a check on which Accounts an actor may debit" do
    defp pay_from(actor, transfers) do
      Payment
      |> Ash.ActionInput.for_action(:pay_from_own_accounts, %{transfers: transfers}, actor: actor)
      |> Ash.run_action()
    end

    defp transfer(ctx, debit, credit),
      do: %{
        id: AshTigerBeetle.ID.generate(),
        debit_account_id: debit,
        credit_account_id: credit,
        amount: 2,
        ledger: ctx.ledger,
        code: 1
      }

    test "an actor writes from its own Accounts, and other actors send no request", ctx do
      mine = %{account_ids: [ctx.debit]}
      other = %{account_ids: [ctx.credit]}

      assert {:ok, [%{status: :created}]} =
               assert_tigerbeetle_calls([create_transfers: 1], fn ->
                 pay_from(mine, [transfer(ctx, ctx.debit, ctx.credit)])
               end)

      for actor <- [other, %{account_ids: []}, nil] do
        assert_tigerbeetle_calls([], fn ->
          assert {:error, %Ash.Error.Forbidden{}} =
                   pay_from(actor, [transfer(ctx, ctx.debit, ctx.credit)])
        end)
      end
    end

    test "one Transfer from an Account of another actor refuses the whole call", ctx do
      mine = %{account_ids: [ctx.debit]}

      assert_tigerbeetle_calls([], fn ->
        assert {:error, %Ash.Error.Forbidden{}} =
                 pay_from(mine, [
                   transfer(ctx, ctx.debit, ctx.credit),
                   transfer(ctx, ctx.credit, ctx.debit)
                 ])
      end)
    end
  end
end
