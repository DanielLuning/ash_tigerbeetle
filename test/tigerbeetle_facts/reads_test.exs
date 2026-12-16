defmodule AshTigerBeetle.Facts.ReadsTest do
  # Facts about the read operations. Last checked on 0.18.1.
  #
  #   * A read never fails because nothing matched: it answers an empty list. This is also
  #     the answer for an Account that does not exist, for an Account without the `history`
  #     flag (`get_account_balances`), and for a filter that can match nothing by
  #     TigerBeetle's own rules (`limit` 0, no `debits` or `credits` flag,
  #     `timestamp_min` after `timestamp_max`). The read actions check these rules before
  #     they send, so that such a filter is an error and not "no matches".
  #   * The timestamp bounds of a filter are inclusive, and a timestamp_max of 0 is no upper
  #     bound. A bound above 2^63 - 1 matches nothing, because every timestamp is below
  #     2^63. So the next page of a read starts at the last timestamp + 1 (with `reversed`,
  #     it ends at the last timestamp - 1), and the read actions refuse a larger bound.
  #   * No Account has the id 0 or the id 2^128 - 1: a create answers `id_must_not_be_zero`
  #     and `id_must_not_be_int_max`. A lookup and an Account read with either id answer an
  #     empty list, with no error. The read actions refuse both ids for `account_id`.
  #   * A query filter with only a `limit` returns records: no other field is needed.
  #   * A lookup skips an id that does not exist, and answers a duplicate id twice. The
  #     extension cannot match results to ids by position.
  #   * One reply holds up to 8189 results, also on a replica with `--development`: that
  #     flag makes a request smaller, not a reply. A `limit` above 8189 gets
  #     `too_much_data` from the client, and nothing is sent.
  #   * On the test replica, one lookup takes 2031 ids, and 2032 get `too_much_data`. The
  #     client splits a lookup at `request_events_max` (253 for this replica), which is
  #     below that. A replica in the default configuration takes 8189 ids in one lookup, and
  #     8190 get `too_much_data` (measured on 2026-12-04 with a native replica without
  #     `--development`; not in this suite, which runs only the test replica). So the value
  #     of `request_events_max` for each replica is also safe for its lookups.
  #   * A read record sent again as a create: TigerBeetle checks `timestamp` before it looks
  #     for the id, so the stored timestamp gets `timestamp_must_be_zero`, not `exists`. It
  #     checks the balances of an Account after it finds the id, so the stored balances
  #     pass with `exists`. The docs of AshTigerBeetle.Account and Transfer rely on this.
  use ExUnit.Case, async: true

  alias AshTigerBeetle.Test.Facts
  alias TigerBeetlex.{Account, AccountFilter, AccountFilterFlags, AccountFlags, Connection}
  alias TigerBeetlex.{ID, QueryFilter, Transfer}

  @moduletag tigerbeetle_version: "0.18.1"

  @both %AccountFilterFlags{debits: true, credits: true}

  defp transfer(a, b, ledger),
    do: %Transfer{
      id: ID.generate(),
      debit_account_id: a,
      credit_account_id: b,
      ledger: ledger,
      code: 1,
      amount: 1
    }

  defp count({:ok, list}), do: length(list)

  setup do
    conn = Facts.connection!()
    ledger = Enum.random(1_000..4_000_000_000)
    [a, b, h] = for _ <- 1..3, do: ID.generate()

    {:ok, results} =
      Connection.create_accounts(conn, [
        %Account{id: a, ledger: ledger, code: 1},
        %Account{id: b, ledger: ledger, code: 1},
        %Account{id: h, ledger: ledger, code: 1, flags: %AccountFlags{history: true}}
      ])

    assert Enum.all?(results, &(&1.status == :created))

    {:ok, results} =
      Connection.create_transfers(conn, [
        transfer(a, b, ledger),
        transfer(a, h, ledger),
        transfer(h, b, ledger)
      ])

    assert Enum.all?(results, &(&1.status == :created))
    %{conn: conn, ledger: ledger, a: a, b: b, h: h}
  end

  test "no Account has the id 0 or the largest id; a read with either id is empty", ctx do
    zero = <<0::128>>
    max = <<2 ** 128 - 1::128>>

    assert {:ok, [%{status: :id_must_not_be_zero}, %{status: :id_must_not_be_int_max}]} =
             Connection.create_accounts(ctx.conn, [
               %Account{id: zero, ledger: ctx.ledger, code: 1},
               %Account{id: max, ledger: ctx.ledger, code: 1}
             ])

    for id <- [zero, max] do
      filter = %AccountFilter{account_id: id, limit: 10, flags: @both}
      assert {:ok, []} = Connection.lookup_accounts(ctx.conn, [id])
      assert {:ok, []} = Connection.get_account_transfers(ctx.conn, filter)
      assert {:ok, []} = Connection.get_account_balances(ctx.conn, filter)
    end
  end

  test "get_account_balances answers the same empty list for no history and no Account",
       %{conn: conn, a: a, h: h} do
    filter = &%AccountFilter{account_id: &1, limit: 10, flags: @both}

    assert count(Connection.get_account_balances(conn, filter.(h))) == 2
    assert {:ok, []} = Connection.get_account_balances(conn, filter.(a))
    assert {:ok, []} = Connection.get_account_balances(conn, filter.(ID.generate()))
  end

  test "get_account_transfers answers an empty list for an Account that does not exist",
       %{conn: conn, a: a} do
    assert count(
             Connection.get_account_transfers(conn, %AccountFilter{
               account_id: a,
               limit: 10,
               flags: @both
             })
           ) == 2

    assert {:ok, []} =
             Connection.get_account_transfers(conn, %AccountFilter{
               account_id: ID.generate(),
               limit: 10,
               flags: @both
             })
  end

  test "a filter that breaks TigerBeetle's rules answers an empty list, not an error",
       %{conn: conn, a: a, ledger: ledger} do
    for filter <- [
          %AccountFilter{account_id: a, limit: 10},
          %AccountFilter{account_id: a, limit: 0, flags: @both},
          %AccountFilter{
            account_id: a,
            limit: 10,
            flags: @both,
            timestamp_min: 10,
            timestamp_max: 5
          },
          %AccountFilter{account_id: <<0::128>>, limit: 10, flags: @both}
        ] do
      assert {:ok, []} = Connection.get_account_transfers(conn, filter)
    end

    assert count(Connection.query_accounts(conn, %QueryFilter{ledger: ledger, limit: 10})) == 3

    for filter <- [
          %QueryFilter{ledger: ledger, limit: 0},
          %QueryFilter{ledger: ledger, limit: 10, timestamp_min: 10, timestamp_max: 5}
        ] do
      assert {:ok, []} = Connection.query_accounts(conn, filter)
    end
  end

  test "the timestamp bounds are inclusive and a bound above 2^63 - 1 matches nothing",
       %{conn: conn, a: a, ledger: ledger} do
    read = fn fields ->
      {:ok, list} =
        Connection.get_account_transfers(
          conn,
          struct(%AccountFilter{account_id: a, limit: 10, flags: @both}, fields)
        )

      Enum.map(list, & &1.timestamp)
    end

    [t1, t2] = read.([])
    top = Bitwise.bsl(1, 63) - 1

    assert read.(timestamp_min: t2) == [t2]
    assert read.(timestamp_max: t1) == [t1]
    assert read.(timestamp_min: t1, timestamp_max: t1) == [t1]
    assert read.(timestamp_max: top) == [t1, t2]

    for fields <- [[timestamp_max: top + 1], [timestamp_min: top + 1], [timestamp_min: top]] do
      assert read.(fields) == []
    end

    assert count(Connection.query_accounts(conn, %QueryFilter{limit: 3})) == 3
    assert count(Connection.query_transfers(conn, %QueryFilter{ledger: ledger, limit: 10})) == 3
  end

  test "a lookup skips an id that does not exist and answers a duplicate id twice",
       %{conn: conn, a: a, b: b} do
    assert {:ok, [%{id: ^a}, %{id: ^b}]} =
             Connection.lookup_accounts(conn, [a, ID.generate(), b])

    assert count(Connection.lookup_accounts(conn, [a, a, b])) == 3
    assert {:ok, []} = Connection.lookup_transfers(conn, [ID.generate()])
  end

  test "one reply holds 8189 results; a higher limit gets too_much_data",
       %{conn: conn, a: a, b: b, ledger: ledger} do
    for _ <- 1..33 do
      {:ok, _} = Connection.create_transfers(conn, for(_ <- 1..250, do: transfer(a, b, ledger)))
    end

    filter = &%AccountFilter{account_id: a, limit: &1, flags: @both}
    assert count(Connection.get_account_transfers(conn, filter.(8189))) == 8189
    assert {:error, :too_much_data} = Connection.get_account_transfers(conn, filter.(8190))
  end

  test "a read record sent again: the timestamp is refused, the balances pass", %{
    conn: conn,
    a: a,
    b: b
  } do
    {:ok, [account]} = Connection.lookup_accounts(conn, [a])
    assert account.debits_posted > 0

    assert {:ok, [%{status: :timestamp_must_be_zero}]} =
             Connection.create_accounts(conn, [account])

    assert {:ok, [%{status: :exists}]} =
             Connection.create_accounts(conn, [%{account | timestamp: 0}])

    {:ok, [transfer | _]} =
      Connection.get_account_transfers(conn, %AccountFilter{
        account_id: b,
        limit: 1,
        flags: @both
      })

    assert {:ok, [%{status: :timestamp_must_be_zero}]} =
             Connection.create_transfers(conn, [transfer])

    assert {:ok, [%{status: :exists}]} =
             Connection.create_transfers(conn, [%{transfer | timestamp: 0}])
  end

  test "one lookup takes 2031 ids on the test replica", %{conn: conn} do
    ids = fn n -> for _ <- 1..n, do: ID.generate() end

    assert {:ok, []} = Connection.lookup_accounts(conn, ids.(2031))
    assert {:error, :too_much_data} = Connection.lookup_accounts(conn, ids.(2032))
  end
end
