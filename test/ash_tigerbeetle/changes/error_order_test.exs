defmodule AshTigerBeetle.Changes.ErrorOrderTest do
  # research-6je.48: an action returns the errors of all failed events in index order,
  # inside one Ash Invalid error (design.md section 6, item 7), on a row action as on the
  # generic action. Found by the S6 property suite: a row action returned [2, 1].
  use AshTigerBeetle.Test.DataCase, async: true

  alias AshTigerBeetle.ID
  alias AshTigerBeetle.Test.Ledger.Wallet

  setup do
    ledger = fresh_ledger()
    %{ledger: ledger, a: account!(ledger), b: account!(ledger)}
  end

  defp t(ctx, extra \\ []) do
    Map.merge(
      %{
        id: ID.generate(),
        debit_account_id: ctx.a,
        credit_account_id: ctx.b,
        amount: 1,
        ledger: ctx.ledger,
        code: 1
      },
      Map.new(extra)
    )
  end

  # A stored chain of three, then the same first id with two new events: the lookup
  # settles it, and both new events get linked_event_failed (indexes 1 and 2).
  defp reused_chain(ctx) do
    [first, second, third] = [t(ctx, flags: [:linked]), t(ctx, flags: [:linked]), t(ctx)]

    {:ok, _} =
      Wallet
      |> Ash.ActionInput.for_action(:create_transfers, %{transfers: [first, second, third]})
      |> Ash.run_action()

    [first, t(ctx, flags: [:linked]), t(ctx)]
  end

  test "a row action returns its errors in index order", ctx do
    retry = reused_chain(ctx)

    assert {:error, %Ash.Error.Invalid{errors: errors}} =
             Wallet
             |> Ash.Changeset.for_create(:fund_many, %{
               ledger: ctx.ledger,
               deposit: 0,
               transfers: retry
             })
             |> Ash.create()

    assert Enum.map(errors, & &1.index) == [1, 2]
  end

  test "the generic action returns its refusals in index order", ctx do
    retry = reused_chain(ctx)

    # One result for each event (research-6je.46), in list order.
    assert {:ok, results} =
             Wallet
             |> Ash.ActionInput.for_action(:create_transfers, %{transfers: retry})
             |> Ash.run_action()

    assert Enum.map(refusals(results), & &1.index) == [1, 2]
  end
end
