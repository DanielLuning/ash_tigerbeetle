defmodule AshTigerBeetle.Facts.RequestLimitTest do
  # Facts about the size of one request. Last checked on 0.18.1.
  #
  #   * The limit applies to one request from the application. A request with more events
  #     gets `too_much_data` from the client, and nothing is sent. The client does not
  #     split a request.
  #   * The limit is a setting of the replica. The test replica runs with `--development`
  #     and takes 253 events (`Facts.request_limit/0`); TigerBeetle's default is 8189.
  #   * Concurrent calls never meet the limit: the client merges them into requests that
  #     each stay under it. The extension relies on this and has no batching of its own.
  #   * A lookup is limited by the size of its request, not by the create limit: one lookup
  #     returns more records than one create request can hold. The client still splits a
  #     lookup at `request_events_max`, the one setting for every request (see
  #     reads_test.exs for the lookup limit of the test replica).
  use ExUnit.Case, async: true

  alias AshTigerBeetle.Test.Facts
  alias TigerBeetlex.{Account, Connection, ID, Transfer}

  @moduletag tigerbeetle_version: "0.18.1"

  @limit Facts.request_limit()

  defp transfer(a, b, ledger),
    do: %Transfer{
      id: ID.generate(),
      debit_account_id: a,
      credit_account_id: b,
      ledger: ledger,
      code: 1,
      amount: 1
    }

  test "one create_transfers request takes the limit; one event more gets too_much_data" do
    conn = Facts.connection!()
    {a, b, ledger} = Facts.two_accounts!(conn)

    assert {:ok, results} =
             Connection.create_transfers(conn, for(_ <- 1..@limit, do: transfer(a, b, ledger)))

    assert length(results) == @limit
    assert Enum.all?(results, &(&1.status == :created))

    assert {:error, :too_much_data} =
             Connection.create_transfers(
               conn,
               for(_ <- 1..(@limit + 1), do: transfer(a, b, ledger))
             )

    # Nothing of the refused request is stored.
    assert {:ok, [%{debits_posted: @limit}]} = Connection.lookup_accounts(conn, [a])
  end

  test "one create_accounts request takes the limit; one event more gets too_much_data" do
    conn = Facts.connection!()
    ledger = Enum.random(1_000..4_000_000_000)

    accounts = fn count ->
      for _ <- 1..count, do: %Account{id: ID.generate(), ledger: ledger, code: 1}
    end

    assert {:ok, results} = Connection.create_accounts(conn, accounts.(@limit))
    assert length(results) == @limit
    assert Enum.all?(results, &(&1.status == :created))

    over = accounts.(@limit + 1)
    assert {:error, :too_much_data} = Connection.create_accounts(conn, over)
    assert {:ok, []} = Connection.lookup_accounts(conn, [hd(over).id])
  end

  test "concurrent single calls above the limit all succeed, in requests under the limit" do
    conn = Facts.connection!()
    {a, b, ledger} = Facts.two_accounts!(conn)
    calls = 2 * @limit + 94

    replies =
      for(_ <- 1..calls, do: transfer(a, b, ledger))
      |> Enum.map(fn t ->
        Task.async(fn -> {t.id, Connection.create_transfers(conn, [t])} end)
      end)
      |> Task.await_many(60_000)

    assert Enum.all?(replies, &match?({_id, {:ok, [%{status: :created}]}}, &1))
    ids = Enum.map(replies, &elem(&1, 0))

    # One lookup returns every record, although they are more than one create request holds.
    assert {:ok, stored} = Connection.lookup_transfers(conn, ids)
    assert length(stored) == calls

    # TigerBeetle gives the events of one request timestamps 1 ns apart, so a run of such
    # timestamps is one request.
    sizes = stored |> Enum.map(& &1.timestamp) |> Enum.sort() |> request_sizes()
    assert Enum.sum(sizes) == calls
    assert Enum.max(sizes) <= @limit
    assert length(sizes) >= 3
  end

  defp request_sizes([first | rest]) do
    {sizes, last, _previous} =
      Enum.reduce(rest, {[], 1, first}, fn stamp, {sizes, run, previous} ->
        if stamp - previous == 1,
          do: {sizes, run + 1, stamp},
          else: {[run | sizes], 1, stamp}
      end)

    [last | sizes]
  end
end
