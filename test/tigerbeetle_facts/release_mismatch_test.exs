defmodule AshTigerBeetle.Facts.ReleaseMismatchTest do
  # Fact: tigerbeetlex 0.18.1 reports client release 0.18.1. A 0.16.77 cluster refuses it,
  # and every request answers :client_release_too_high (up to 0.17.9 only the first one
  # did, and every later one :client_closed). A new client gets the same refusal, so a
  # restart would loop. Last checked on 0.18.1 (client) against 0.16.77 (cluster).
  use ExUnit.Case, async: true

  alias AshTigerBeetle.Test.{Facts, Replica}
  alias TigerBeetlex.{Connection, ID}

  @moduletag tigerbeetle_version: "0.18.1"
  @moduletag timeout: 120_000

  test "an older cluster answers :client_release_too_high for good" do
    replica = Replica.start!(version: "0.16.77")
    on_exit(fn -> Replica.stop!(replica) end)

    conn = Facts.connection!(addresses: [Replica.address(replica)])
    lookup = fn -> Connection.lookup_accounts(conn, [ID.generate()]) end

    for _ <- 1..3 do
      assert Facts.reply_within(lookup, 10_000) == {:reply, {:error, :client_release_too_high}}
    end

    fresh = Facts.connection!(addresses: [Replica.address(replica)])

    assert Facts.reply_within(
             fn -> Connection.lookup_accounts(fresh, [ID.generate()]) end,
             10_000
           ) ==
             {:reply, {:error, :client_release_too_high}}
  end
end
