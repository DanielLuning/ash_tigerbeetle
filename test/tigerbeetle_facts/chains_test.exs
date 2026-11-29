defmodule AshTigerBeetle.Facts.ChainsTest do
  # Facts: design.md section 9, items 11 (linked chains) and 12 (amount 0 and AMOUNT_MAX),
  # first probed in research-o7a.28 and research-o7a.29 against 0.17.9. Last checked on
  # 0.17.9 (research-6je.5.1).
  use ExUnit.Case, async: true

  alias AshTigerBeetle.Test.Facts
  alias TigerBeetlex.{Account, AccountFlags, Connection, ID, Transfer, TransferFlags}

  @moduletag tigerbeetle_version: "0.17.9"

  setup do
    conn = Facts.connection!()
    {a, b, ledger} = Facts.two_accounts!(conn)
    %{conn: conn, a: a, b: b, ledger: ledger}
  end

  defp t(ctx, fields) do
    struct!(
      Transfer,
      Keyword.merge(
        [
          id: ID.generate(),
          debit_account_id: ctx.a,
          credit_account_id: ctx.b,
          amount: 7,
          ledger: ctx.ledger,
          code: 1
        ],
        fields
      )
    )
  end

  defp linked(transfer), do: %{transfer | flags: %{transfer.flags | linked: true}}

  defp statuses(conn, transfers) do
    {:ok, results} = Connection.create_transfers(conn, transfers)
    Enum.map(results, & &1.status)
  end

  defp stored?(conn, id), do: match?({:ok, [_]}, Connection.lookup_transfers(conn, [id]))

  test "a chain that reuses a stored first event gets the reply of a true retry", ctx do
    [x, y, z] = [t(ctx, []), t(ctx, []), t(ctx, [])]
    assert statuses(ctx.conn, [linked(x), y]) == [:created, :created]

    # A true retry and an id reuse with another second event: the same reply.
    assert statuses(ctx.conn, [linked(x), y]) == [:exists, :linked_event_failed]
    assert statuses(ctx.conn, [linked(x), z]) == [:exists, :linked_event_failed]
    refute stored?(ctx.conn, z.id)
  end

  test "exists breaks a chain at any position; a difference after the cause is not reported",
       ctx do
    # Stored as the linked first event of a chain, as in the probe [13L, 10L, 14].
    [stored, tail] = [t(ctx, []), t(ctx, [])]
    assert statuses(ctx.conn, [linked(stored), tail]) == [:created, :created]
    [before, later] = [t(ctx, []), t(ctx, [])]

    assert statuses(ctx.conn, [linked(before), linked(stored), later]) ==
             [:linked_event_failed, :exists, :linked_event_failed]

    refute stored?(ctx.conn, before.id)
    refute stored?(ctx.conn, later.id)

    y = t(ctx, [])
    assert statuses(ctx.conn, [linked(t(ctx, id: ID.generate())), y]) == [:created, :created]
    chain_first = t(ctx, [])
    chain_second = t(ctx, [])
    assert statuses(ctx.conn, [linked(chain_first), chain_second]) == [:created, :created]

    assert statuses(ctx.conn, [linked(chain_first), %{chain_second | amount: 99}]) ==
             [:exists, :linked_event_failed]
  end

  test "exists carries the original timestamp; linked_event_failed does not", ctx do
    [x, y] = [t(ctx, []), t(ctx, [])]

    {:ok, [%{timestamp: tx}, %{timestamp: ty}]} =
      Connection.create_transfers(ctx.conn, [linked(x), y])

    {:ok, [%{status: :exists, timestamp: rx}, %{timestamp: ry}]} =
      Connection.create_transfers(ctx.conn, [linked(x), y])

    assert rx == tx
    assert ry != ty
  end

  test "the linked flag is a compared field", ctx do
    [x, y] = [t(ctx, []), t(ctx, [])]
    assert statuses(ctx.conn, [linked(x), y]) == [:created, :created]
    assert statuses(ctx.conn, [x]) == [:exists_with_different_flags]
  end

  test "Account chains act the same way", ctx do
    a1 = %Account{
      id: ID.generate(),
      ledger: ctx.ledger,
      code: 1,
      flags: %AccountFlags{linked: true}
    }

    a2 = %Account{id: ID.generate(), ledger: ctx.ledger, code: 1}
    a3 = %Account{id: ID.generate(), ledger: ctx.ledger, code: 1}

    {:ok, [%{status: :created}, %{status: :created}]} =
      Connection.create_accounts(ctx.conn, [a1, a2])

    {:ok, results} = Connection.create_accounts(ctx.conn, [a1, a3])
    assert Enum.map(results, & &1.status) == [:exists, :linked_event_failed]
    assert {:ok, []} = Connection.lookup_accounts(ctx.conn, [a3.id])
  end

  test "a transient status burns only its own id; a validation status burns none", ctx do
    first = t(ctx, [])
    failing = t(ctx, debit_account_id: ID.generate())

    assert statuses(ctx.conn, [linked(first), failing]) ==
             [:linked_event_failed, :debit_account_not_found]

    assert statuses(ctx.conn, [linked(first), failing]) ==
             [:linked_event_failed, :id_already_failed]

    assert statuses(ctx.conn, [linked(first), t(ctx, [])]) == [:created, :created]

    invalid = t(ctx, ledger: 0)
    assert statuses(ctx.conn, [invalid]) == [:ledger_must_not_be_zero]
    assert statuses(ctx.conn, [%{invalid | ledger: ctx.ledger}]) == [:created]
  end

  test "a true retry gets exists after the state changed", ctx do
    # After a balance change that would now refuse the Transfer.
    d = ID.generate()

    {:ok, [%{status: :created}]} =
      Connection.create_accounts(ctx.conn, [
        %Account{
          id: d,
          ledger: ctx.ledger,
          code: 1,
          flags: %AccountFlags{debits_must_not_exceed_credits: true}
        }
      ])

    assert statuses(ctx.conn, [t(ctx, debit_account_id: ctx.a, credit_account_id: d, amount: 5)]) ==
             [:created]

    spend = t(ctx, debit_account_id: d, amount: 5)
    assert statuses(ctx.conn, [spend]) == [:created]
    assert statuses(ctx.conn, [spend]) == [:exists]

    # After its pending Transfer was posted.
    pending = t(ctx, flags: %TransferFlags{pending: true})
    assert statuses(ctx.conn, [pending]) == [:created]

    post =
      t(ctx,
        pending_id: pending.id,
        amount: 7,
        flags: %TransferFlags{post_pending_transfer: true}
      )

    assert statuses(ctx.conn, [post]) == [:created]
    assert statuses(ctx.conn, [pending]) == [:exists]

    # After a closing Transfer closed the debit Account.
    e = ID.generate()

    {:ok, [%{status: :created}]} =
      Connection.create_accounts(ctx.conn, [%Account{id: e, ledger: ctx.ledger, code: 1}])

    before = t(ctx, debit_account_id: e, amount: 1)
    assert statuses(ctx.conn, [before]) == [:created]

    closing =
      t(ctx,
        debit_account_id: e,
        amount: 0,
        flags: %TransferFlags{pending: true, closing_debit: true}
      )

    assert statuses(ctx.conn, [closing]) == [:created]
    assert statuses(ctx.conn, [before]) == [:exists]
  end

  test "a post of amount 0 stores 0 and resolves the hold; AMOUNT_MAX posts all", ctx do
    hold = t(ctx, amount: 100, flags: %TransferFlags{pending: true})
    assert statuses(ctx.conn, [hold]) == [:created]

    zero_post =
      t(ctx, pending_id: hold.id, amount: 0, flags: %TransferFlags{post_pending_transfer: true})

    assert statuses(ctx.conn, [zero_post]) == [:created]
    {:ok, [stored]} = Connection.lookup_transfers(ctx.conn, [zero_post.id])
    assert stored.amount == 0

    again =
      t(ctx, pending_id: hold.id, amount: 1, flags: %TransferFlags{post_pending_transfer: true})

    assert statuses(ctx.conn, [again]) == [:pending_transfer_already_posted]

    hold2 = t(ctx, amount: 100, flags: %TransferFlags{pending: true})
    assert statuses(ctx.conn, [hold2]) == [:created]

    all =
      t(ctx,
        pending_id: hold2.id,
        amount: Transfer.amount_max(),
        flags: %TransferFlags{post_pending_transfer: true}
      )

    assert statuses(ctx.conn, [all]) == [:created]
    {:ok, [posted]} = Connection.lookup_transfers(ctx.conn, [all.id])
    assert posted.amount == 100
  end
end
