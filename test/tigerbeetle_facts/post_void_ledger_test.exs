defmodule AshTigerBeetle.Facts.PostVoidLedgerTest do
  # Fact: what TigerBeetle 0.18.1 does with the ledger and the code of a post or a void
  # Transfer. The tenant check of a resource (AshTigerBeetle.TenantCheck) rests on it:
  #
  #   * a post or void with ledger 0, code 0 and account ids 0 is created, and it takes
  #     them from the pending Transfer, which the caller names by id. So an event with 0 can
  #     reach a pending Transfer on any ledger, and the extension refuses 0 when a tenant
  #     check is declared;
  #   * a post or void with a non-zero ledger or code that differs from the pending
  #     Transfer's is rejected, so a check on the ledger and the code of the event is a
  #     check on the pending Transfer too;
  #   * equal values are created;
  #   * the stored post or void holds the ledger and the code of the pending Transfer, so a
  #     read of it shows real values, and the tenant check of a read sees them.
  #
  # If a new version of TigerBeetle changes one of these, the refusal of 0 and the guide
  # "Multitenancy" change with it.
  use ExUnit.Case, async: true

  alias AshTigerBeetle.Test.Facts
  alias TigerBeetlex.{Connection, ID, Transfer, TransferFlags}

  @moduletag tigerbeetle_version: "0.18.1"

  @code 7

  setup do
    conn = Facts.connection!()
    {a, b, ledger} = Facts.two_accounts!(conn)
    %{conn: conn, a: a, b: b, ledger: ledger}
  end

  defp transfer(fields), do: struct!(Transfer, Keyword.put_new(fields, :id, ID.generate()))

  defp pending!(ctx) do
    id = ID.generate()

    {:ok, [%{status: :created}]} =
      Connection.create_transfers(ctx.conn, [
        transfer(
          id: id,
          debit_account_id: ctx.a,
          credit_account_id: ctx.b,
          amount: 5,
          ledger: ctx.ledger,
          code: @code,
          timeout: 60,
          flags: struct!(TransferFlags, pending: true)
        )
      ])

    id
  end

  # Sends one void for a new pending Transfer, with `fields` over the defaults of a void.
  defp void(ctx, fields) do
    flags = struct!(TransferFlags, void_pending_transfer: true)
    event = transfer([pending_id: pending!(ctx), amount: 0, flags: flags] ++ fields)
    {:ok, [%{status: status}]} = Connection.create_transfers(ctx.conn, [event])
    status
  end

  test "a post or void with ledger 0, code 0 and account ids 0 is created", ctx do
    assert void(ctx, []) == :created

    post = struct!(TransferFlags, post_pending_transfer: true)

    {:ok, [%{status: :created}]} =
      Connection.create_transfers(ctx.conn, [
        transfer(pending_id: pending!(ctx), amount: 0, flags: post)
      ])
  end

  test "ledger 0 with the right code, and the right ledger with code 0, are created", ctx do
    assert void(ctx, ledger: 0, code: @code) == :created
    assert void(ctx, ledger: ctx.ledger, code: 0) == :created
  end

  test "equal ledger and code are created", ctx do
    assert void(ctx, ledger: ctx.ledger, code: @code) == :created
  end

  test "a different non-zero ledger is rejected", ctx do
    assert void(ctx,
             debit_account_id: ctx.a,
             credit_account_id: ctx.b,
             ledger: ctx.ledger + 1,
             code: @code
           ) == :pending_transfer_has_different_ledger
  end

  test "a different non-zero code is rejected", ctx do
    assert void(ctx, ledger: ctx.ledger, code: @code + 1) ==
             :pending_transfer_has_different_code
  end

  test "a stored post and a stored void hold the ledger and the code of the pending Transfer",
       ctx do
    flags = fn kind -> struct!(TransferFlags, [{kind, true}]) end

    ids =
      for kind <- [:post_pending_transfer, :void_pending_transfer] do
        id = ID.generate()

        {:ok, [%{status: :created}]} =
          Connection.create_transfers(ctx.conn, [
            transfer(id: id, pending_id: pending!(ctx), amount: 0, flags: flags.(kind))
          ])

        id
      end

    {:ok, stored} = Connection.lookup_transfers(ctx.conn, ids)

    assert Enum.map(stored, &{&1.ledger, &1.code}) == [{ctx.ledger, @code}, {ctx.ledger, @code}]
  end
end
