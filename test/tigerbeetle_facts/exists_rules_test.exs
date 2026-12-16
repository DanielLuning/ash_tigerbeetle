defmodule AshTigerBeetle.Facts.ExistsRulesTest do
  # Fact: TigerBeetle's exists rules at 0.18.1 (src/state_machine.zig, create_account_exists,
  # create_transfer_exists, post_or_void_pending_transfer_exists), which the lookup of a
  # chain answered `exists` copies. Each case stores an event, sends a changed retry as a
  # single event, and checks that TigerBeetle's status is the expected one AND that
  # AshTigerBeetle.Exists gives the same status from the stored values.
  use ExUnit.Case, async: true

  alias AshTigerBeetle.Exists
  alias AshTigerBeetle.Test.Facts
  alias TigerBeetlex.{Account, AccountFlags, Connection, ID, Transfer, TransferFlags}

  @moduletag tigerbeetle_version: "0.18.1"
  @amount_max Bitwise.bsl(1, 128) - 1

  setup do
    conn = Facts.connection!()
    {a, b, ledger} = Facts.two_accounts!(conn)
    c = ID.generate()
    {:ok, [%{status: :created}]} = Connection.create_accounts(conn, [acct(c, ledger)])
    %{conn: conn, a: a, b: b, c: c, ledger: ledger}
  end

  defp acct(id, ledger, fields \\ []),
    do: struct!(Account, [id: id, ledger: ledger, code: 1] ++ fields)

  defp transfer(fields), do: struct!(Transfer, Keyword.put_new(fields, :id, ID.generate()))

  defp create_t!(conn, t) do
    {:ok, [%{status: :created}]} = Connection.create_transfers(conn, [t])
    t
  end

  # Sends `retry` alone and checks TigerBeetle's status and the comparator's.
  defp check_transfer(conn, retry, expected) do
    {:ok, [%{status: tb}]} = Connection.create_transfers(conn, [retry])
    {:ok, [stored]} = Connection.lookup_transfers(conn, [retry.id])

    pending =
      if retry.flags.post_pending_transfer or retry.flags.void_pending_transfer do
        {:ok, [p]} = Connection.lookup_transfers(conn, [stored.pending_id])
        p
      end

    assert {tb, Exists.transfer(retry, stored, pending)} == {expected, expected},
           "retry #{inspect(retry, limit: 4)}"
  end

  defp check_account(conn, retry, expected) do
    {:ok, [%{status: tb}]} = Connection.create_accounts(conn, [retry])
    {:ok, [stored]} = Connection.lookup_accounts(conn, [retry.id])
    assert {tb, Exists.account(retry, stored)} == {expected, expected}
  end

  describe "Account" do
    test "flags, user data, ledger and code are compared in order; balances are not",
         ctx do
      id = ID.generate()

      stored =
        acct(id, ctx.ledger, user_data_128: ID.generate(), user_data_64: 3, user_data_32: 4)

      {:ok, [%{status: :created}]} = Connection.create_accounts(ctx.conn, [stored])

      for {change, expected} <- [
            {[], :exists},
            {[flags: %AccountFlags{history: true}], :exists_with_different_flags},
            {[user_data_128: ID.generate()], :exists_with_different_user_data_128},
            {[user_data_64: 9], :exists_with_different_user_data_64},
            {[user_data_32: 9], :exists_with_different_user_data_32},
            {[ledger: ctx.ledger + 1], :exists_with_different_ledger},
            {[code: 2], :exists_with_different_code},
            # Checked before the balance rules of a new Account.
            {[debits_posted: 5], :exists},
            # A timestamp without imported is refused before exists (batch loop).
            {[timestamp: 99], :timestamp_must_be_zero},
            # Flags first: two differences give the flags status.
            {[flags: %AccountFlags{history: true}, code: 2], :exists_with_different_flags}
          ] do
        check_account(ctx.conn, struct!(stored, change), expected)
      end
    end

    test "an Account closed by a closing Transfer: an identical retry differs in flags", ctx do
      d = ID.generate()
      stored = acct(d, ctx.ledger)
      {:ok, [%{status: :created}]} = Connection.create_accounts(ctx.conn, [stored])

      create_t!(
        ctx.conn,
        transfer(
          debit_account_id: d,
          credit_account_id: ctx.a,
          amount: 0,
          ledger: ctx.ledger,
          code: 1,
          flags: %TransferFlags{pending: true, closing_debit: true}
        )
      )

      check_account(ctx.conn, stored, :exists_with_different_flags)
    end
  end

  describe "Transfer" do
    test "every field is compared in TigerBeetle's order; a timestamp is refused first", ctx do
      stored =
        create_t!(
          ctx.conn,
          transfer(
            debit_account_id: ctx.a,
            credit_account_id: ctx.b,
            amount: 10,
            ledger: ctx.ledger,
            code: 1,
            user_data_128: ID.generate(),
            user_data_64: 3,
            user_data_32: 4
          )
        )

      for {change, expected} <- [
            {[], :exists},
            {[flags: %TransferFlags{pending: true}], :exists_with_different_flags},
            {[pending_id: ID.generate()], :exists_with_different_pending_id},
            {[timeout: 5], :exists_with_different_timeout},
            {[debit_account_id: ctx.c], :exists_with_different_debit_account_id},
            {[credit_account_id: ctx.c], :exists_with_different_credit_account_id},
            {[amount: 11], :exists_with_different_amount},
            {[user_data_128: ID.generate()], :exists_with_different_user_data_128},
            {[user_data_64: 9], :exists_with_different_user_data_64},
            {[user_data_32: 9], :exists_with_different_user_data_32},
            {[ledger: ctx.ledger + 1], :exists_with_different_ledger},
            {[code: 2], :exists_with_different_code},
            {[timestamp: 99], :timestamp_must_be_zero},
            {[amount: 11, code: 2], :exists_with_different_amount}
          ] do
        check_transfer(ctx.conn, struct!(stored, change), expected)
      end
    end

    test "balancing_debit: only a retry amount below the moved amount differs", ctx do
      d = ID.generate()

      {:ok, [%{status: :created}]} =
        Connection.create_accounts(ctx.conn, [
          acct(d, ctx.ledger, flags: %AccountFlags{debits_must_not_exceed_credits: true})
        ])

      create_t!(
        ctx.conn,
        transfer(
          debit_account_id: ctx.a,
          credit_account_id: d,
          amount: 5,
          ledger: ctx.ledger,
          code: 1
        )
      )

      stored =
        create_t!(
          ctx.conn,
          transfer(
            debit_account_id: d,
            credit_account_id: ctx.b,
            amount: 100,
            ledger: ctx.ledger,
            code: 1,
            flags: %TransferFlags{balancing_debit: true}
          )
        )

      {:ok, [moved]} = Connection.lookup_transfers(ctx.conn, [stored.id])
      assert moved.amount == 5

      for {amount, expected} <- [
            {100, :exists},
            {5, :exists},
            {@amount_max, :exists},
            {3, :exists_with_different_amount},
            {0, :exists_with_different_amount}
          ] do
        check_transfer(ctx.conn, %{stored | amount: amount}, expected)
      end
    end

    test "a pending Transfer with a timeout: a retry is exists", ctx do
      stored =
        create_t!(
          ctx.conn,
          transfer(
            debit_account_id: ctx.a,
            credit_account_id: ctx.b,
            amount: 10,
            ledger: ctx.ledger,
            code: 1,
            timeout: 60,
            flags: %TransferFlags{pending: true}
          )
        )

      check_transfer(ctx.conn, stored, :exists)
    end
  end

  describe "post and void" do
    setup ctx do
      pending =
        create_t!(
          ctx.conn,
          transfer(
            debit_account_id: ctx.a,
            credit_account_id: ctx.b,
            amount: 10,
            ledger: ctx.ledger,
            code: 1,
            user_data_64: 7,
            flags: %TransferFlags{pending: true}
          )
        )

      %{pending: pending}
    end

    test "a full post: zeros inherit, AMOUNT_MAX means all, user data 0 means the pending's",
         ctx do
      post =
        create_t!(
          ctx.conn,
          transfer(
            pending_id: ctx.pending.id,
            amount: @amount_max,
            flags: %TransferFlags{post_pending_transfer: true}
          )
        )

      for {change, expected} <- [
            {[], :exists},
            {[debit_account_id: ctx.a, credit_account_id: ctx.b, ledger: ctx.ledger, code: 1],
             :exists},
            {[debit_account_id: ctx.c], :exists_with_different_debit_account_id},
            {[credit_account_id: ctx.c], :exists_with_different_credit_account_id},
            {[code: 5], :exists_with_different_code},
            {[ledger: ctx.ledger + 1], :exists_with_different_ledger},
            {[amount: 10], :exists},
            {[amount: 0], :exists_with_different_amount},
            {[user_data_64: 7], :exists},
            {[user_data_64: 8], :exists_with_different_user_data_64},
            {[user_data_32: 1], :exists_with_different_user_data_32}
          ] do
        check_transfer(ctx.conn, struct!(post, change), expected)
      end
    end

    test "a partial post: AMOUNT_MAX differs, the posted amount is exists", ctx do
      post =
        create_t!(
          ctx.conn,
          transfer(
            pending_id: ctx.pending.id,
            amount: 4,
            flags: %TransferFlags{post_pending_transfer: true}
          )
        )

      check_transfer(ctx.conn, %{post | amount: @amount_max}, :exists_with_different_amount)
      check_transfer(ctx.conn, %{post | amount: 4}, :exists)
    end

    test "a void: amount 0 means the pending amount", ctx do
      void =
        create_t!(
          ctx.conn,
          transfer(
            pending_id: ctx.pending.id,
            amount: 0,
            flags: %TransferFlags{void_pending_transfer: true}
          )
        )

      check_transfer(ctx.conn, void, :exists)
      check_transfer(ctx.conn, %{void | amount: 10}, :exists)
      check_transfer(ctx.conn, %{void | amount: 7}, :exists_with_different_amount)
    end
  end
end
