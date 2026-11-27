defmodule AshTigerBeetle.Facts.ConcurrentCallsTest do
  # Fact: design.md section 7, items 1 and 3 (research-o7a.2, research-o7a.20). Concurrent
  # calls on one client: tb_client merges pending calls of the same operation, and each
  # caller still gets the results of its own events only, in its own order, with its own
  # linked chain kept apart. The extension relies on this instead of a batcher of its own
  # (ADR 0006). The merge itself is not visible to a client; this test checks what the
  # design depends on. Last checked on 0.17.9.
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
end
