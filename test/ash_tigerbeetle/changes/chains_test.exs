defmodule AshTigerBeetle.Changes.ChainsTest do
  # S5.2: one error for each failed chain (design.md section 6, item 6).
  # S5.3: a chain whose cause is exists is settled by one lookup (section 6, item 10;
  # ADR 0007). Through the generic actions, which share the mapping with the changes.
  use AshTigerBeetle.Test.DataCase, async: true

  import AshTigerBeetle.Test, only: [assert_tigerbeetle_calls: 2, refute_transfer: 1]

  alias AshTigerBeetle.Error
  alias AshTigerBeetle.{CreateAccountResult, CreateTransferResult}
  alias AshTigerBeetle.ID
  alias AshTigerBeetle.Test.Ledger.Wallet

  @amount_max Bitwise.bsl(1, 128) - 1

  defp run(action, args) do
    Wallet |> Ash.ActionInput.for_action(action, args) |> Ash.run_action()
  end

  defp transfers(list), do: run(:create_transfers, %{transfers: list})

  defp t(ctx, fields \\ []) do
    Map.merge(
      %{
        id: ID.generate(),
        debit_account_id: ctx.a,
        credit_account_id: ctx.b,
        amount: 7,
        ledger: ctx.ledger,
        code: 1
      },
      Map.new(fields)
    )
  end

  defp linked(t), do: Map.update(t, :flags, [:linked], &[:linked | &1])

  setup do
    ledger = fresh_ledger()
    %{ledger: ledger, a: account!(ledger), b: account!(ledger)}
  end

  # The generic action gives one result for each event (research-6je.46): every event of a
  # failed chain is refused with its own error and TigerBeetle's status for it.
  describe "failed chains (S5.2)" do
    test "a failed chain: the cause has its status, the others linked_event_failed", ctx do
      first = linked(t(ctx))
      bad = t(ctx, debit_account_id: ID.generate())

      assert {:ok, results} = transfers([first, bad])

      assert [
               %Error.CreateTransfer{status: :linked_event_failed, index: 0, chain: 0..1},
               %Error.CreateTransfer{
                 status: :debit_account_not_found,
                 index: 1,
                 chain: 0..1,
                 path: [:transfers, 1],
                 fields: [:debit_account_id]
               }
             ] = refusals(results)

      refute_transfer(first.id)
    end

    test "an open chain is refused on its last event, field flags", ctx do
      alone = t(ctx)
      open = linked(t(ctx))

      assert {:ok, [%CreateTransferResult{status: :created}, error]} = transfers([alone, open])

      assert %Error.CreateTransfer{
               status: :linked_event_chain_open,
               index: 1,
               chain: 1..1,
               fields: [:flags]
             } = error

      # The event before it is not part of the chain and is stored.
      assert lookup(:transfer, alone.id).amount == 7
    end

    test "two chains: only the failed one is refused; the other is stored", ctx do
      ok = [linked(t(ctx)), t(ctx)]
      failing = [linked(t(ctx)), t(ctx, credit_account_id: ID.generate())]

      assert {:ok, [%{status: :created}, %{status: :created} | _] = results} =
               transfers(ok ++ failing)

      assert [
               %{index: 2, chain: 2..3},
               %{index: 3, chain: 2..3, status: :credit_account_not_found}
             ] =
               refusals(results)
    end
  end

  describe "a chain whose cause is exists (S5.3)" do
    test "a true retry of a stored chain is a success, with one create and one lookup", ctx do
      chain = [linked(t(ctx)), t(ctx)]

      assert {:ok,
              [
                %CreateTransferResult{status: :created},
                %CreateTransferResult{status: :created, timestamp: ts}
              ]} = transfers(chain)

      result =
        assert_tigerbeetle_calls([create_transfers: 1, lookup_transfers: 1], fn ->
          transfers(chain)
        end)

      assert {:ok,
              [
                %CreateTransferResult{status: :exists},
                %CreateTransferResult{status: :exists, timestamp: ^ts}
              ]} = result
    end

    test "an id reused with another second event: that event was not created", ctx do
      first = linked(t(ctx))
      assert {:ok, _} = transfers([first, t(ctx)])
      other = t(ctx)

      # The first event is stored (exists); the new second one was not created.
      assert {:ok, [%CreateTransferResult{status: :exists}, error]} = transfers([first, other])
      assert %Error.CreateTransfer{status: :linked_event_failed, index: 1, chain: 0..1} = error
      refute_transfer(other.id)
    end

    test "a changed event after the cause is named with TigerBeetle's status", ctx do
      [first, second] = [linked(t(ctx)), t(ctx)]
      assert {:ok, _} = transfers([first, second])

      assert {:ok, [%CreateTransferResult{status: :exists}, error]} =
               transfers([first, %{second | amount: 99}])

      assert %Error.CreateTransfer{
               status: :exists_with_different_amount,
               index: 1,
               fields: [:amount]
             } = error
    end

    test "a cause in the middle: the events before it were not created", ctx do
      [stored, tail] = [linked(t(ctx)), t(ctx)]
      assert {:ok, _} = transfers([stored, tail])
      before = linked(t(ctx))

      assert {:ok,
              [
                %Error.CreateTransfer{status: :linked_event_failed} = error,
                %CreateTransferResult{status: :exists},
                %CreateTransferResult{status: :exists}
              ]} = transfers([before, stored, tail])

      assert %Error.CreateTransfer{index: 0, chain: 0..2} = error
      refute_transfer(before.id)
    end

    test "a retry after the state changed is a success: a balance change", ctx do
      d = account!(ctx.ledger, %TigerBeetlex.AccountFlags{debits_must_not_exceed_credits: true})
      assert {:ok, _} = transfers([t(ctx, credit_account_id: d, amount: 5)])
      chain = [linked(t(ctx, debit_account_id: d, amount: 5)), t(ctx)]
      assert {:ok, _} = transfers(chain)

      # d has no credit left now: the chain would be refused if it were new.
      assert {:ok, [%{status: :exists}, %{status: :exists}]} = transfers(chain)
    end

    test "a retry after the state changed is a success: a posted pending Transfer", ctx do
      pending = linked(t(ctx, flags: [:pending]))
      chain = [pending, t(ctx)]
      assert {:ok, _} = transfers(chain)

      assert {:ok, _} =
               transfers([
                 t(ctx, pending_id: pending.id, amount: 7, flags: [:post_pending_transfer])
               ])

      assert {:ok, [%{status: :exists}, %{status: :exists}]} = transfers(chain)
    end

    test "a post sent with AMOUNT_MAX after the cause: its pending Transfer is in the same lookup",
         ctx do
      hold = t(ctx, amount: 10, flags: [:pending])
      assert {:ok, _} = transfers([hold])

      chain = [
        linked(t(ctx)),
        %{
          id: ID.generate(),
          pending_id: hold.id,
          amount: @amount_max,
          flags: [:post_pending_transfer]
        }
      ]

      assert {:ok, _} = transfers(chain)

      result =
        assert_tigerbeetle_calls([create_transfers: 1, lookup_transfers: 1], fn ->
          transfers(chain)
        end)

      assert {:ok, [%{status: :exists}, %{status: :exists}]} = result
    end

    test "many chains whose cause is exists share one lookup", ctx do
      chains = for _ <- 1..5, do: [linked(t(ctx)), t(ctx)]
      assert {:ok, _} = transfers(List.flatten(chains))

      result =
        assert_tigerbeetle_calls([create_transfers: 1, lookup_transfers: 1], fn ->
          transfers(List.flatten(chains))
        end)

      assert {:ok, entries} = result
      assert length(entries) == 10
      assert Enum.all?(entries, &(&1.status == :exists))
    end

    test "Account chains are settled the same way", ctx do
      chain = [
        %{id: ID.generate(), ledger: ctx.ledger, code: 1, flags: [:linked]},
        %{id: ID.generate(), ledger: ctx.ledger, code: 1}
      ]

      assert {:ok, _} = run(:create_accounts, %{accounts: chain})

      result =
        assert_tigerbeetle_calls([create_accounts: 1, lookup_accounts: 1], fn ->
          run(:create_accounts, %{accounts: chain})
        end)

      assert {:ok,
              [
                %CreateAccountResult{status: :exists},
                %CreateAccountResult{status: :exists}
              ]} = result
    end
  end
end
