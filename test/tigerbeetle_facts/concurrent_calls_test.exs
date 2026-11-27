defmodule AshTigerBeetle.Facts.ConcurrentCallsTest do
  # Fact: design.md section 7, items 1 and 3 (research-o7a.2, research-o7a.20). Concurrent
  # calls on one client: tb_client merges pending calls of the same operation, and each
  # caller still gets the results of its own events only, in its own order, with its own
  # linked chain kept apart. The extension relies on this instead of a batcher of its own
  # (ADR 0006). Last checked on 0.17.9.
  #
  # The merge is visible in the timestamps: TigerBeetle gives the events of one request
  # consecutive timestamps (a gap of 1 ns), while two requests get wall-clock timestamps
  # milliseconds apart. A probe on 2026-11-27 (macOS arm64) gave 0 gaps of 1 for 64
  # sequential calls and 62 of 63 for 64 concurrent calls: about 2 requests.
  use ExUnit.Case, async: true

  alias AshTigerBeetle.Test.Facts
  alias TigerBeetlex.{Connection, ID, Transfer, TransferFlags}

  @moduletag tigerbeetle_version: "0.17.9"

  test "each concurrent caller gets its own results and its own chain outcome" do
    conn = Facts.connection!()
    {a, b, ledger} = Facts.two_accounts!(conn)

    transfer = fn opts ->
      struct!(
        %Transfer{
          id: ID.generate(),
          debit_account_id: a,
          credit_account_id: b,
          ledger: ledger,
          code: 1,
          amount: 1
        },
        opts
      )
    end

    linked = %TransferFlags{linked: true}

    # Even callers send a good chain; odd callers send a chain whose second event fails
    # (amount 0 is allowed, a zero code is not), and a single event after it.
    calls =
      for i <- 1..64 do
        if rem(i, 2) == 0 do
          {:good, [transfer.(flags: linked), transfer.([])]}
        else
          {:bad, [transfer.(flags: linked), transfer.(code: 0), transfer.([])]}
        end
      end

    replies =
      calls
      |> Enum.map(fn {kind, events} ->
        Task.async(fn -> {kind, Connection.create_transfers(conn, events)} end)
      end)
      |> Task.await_many(30_000)

    for {kind, {:ok, results}} <- replies do
      statuses = Enum.map(results, & &1.status)

      case kind do
        :good -> assert statuses == [:created, :created]
        :bad -> assert statuses == [:linked_event_failed, :code_must_not_be_zero, :created]
      end
    end

    assert length(replies) == 64

    # 32 good chains of 2 and 32 single events after the bad chains: 96 units on each side.
    {:ok, [account_a]} = Connection.lookup_accounts(conn, [a])
    assert account_a.debits_posted == 96
  end

  test "tb_client merges concurrent calls into fewer requests; sequential calls are not merged" do
    conn = Facts.connection!()
    {a, b, ledger} = Facts.two_accounts!(conn)

    one = fn ->
      t = %Transfer{
        id: ID.generate(),
        debit_account_id: a,
        credit_account_id: b,
        ledger: ledger,
        code: 1,
        amount: 1
      }

      {:ok, [%{status: :created}]} = Connection.create_transfers(conn, [t])
      t.id
    end

    sequential = for _ <- 1..64, do: one.()

    concurrent =
      for(_ <- 1..64, do: Task.async(one))
      |> Task.await_many(30_000)

    assert requests(conn, sequential) == 64
    assert requests(conn, concurrent) <= 32
  end

  # The number of requests that stored these single-event calls: runs of timestamps 1 ns apart.
  defp requests(conn, ids) do
    {:ok, transfers} = Connection.lookup_transfers(conn, ids)
    stamps = transfers |> Enum.map(& &1.timestamp) |> Enum.sort()
    gaps = Enum.zip_with(stamps, tl(stamps), &(&2 - &1))
    Enum.count(gaps, &(&1 != 1)) + 1
  end
end
