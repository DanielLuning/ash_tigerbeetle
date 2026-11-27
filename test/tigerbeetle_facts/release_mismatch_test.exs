defmodule AshTigerBeetle.Facts.ReleaseMismatchTest do
  # Fact: design.md section 7, item 7 (parked D31, probe P9). tigerbeetlex 0.17.9 reports
  # client release 0.16.78. A 0.16.77 cluster refuses it: the first request answers
  # :client_release_too_high and every later one :client_closed, so a restart would loop.
  # Last checked on 0.17.9 (client) against 0.16.77 (cluster).
  use ExUnit.Case, async: true

  alias AshTigerBeetle.Test.{Facts, Replica}
  alias TigerBeetlex.{Connection, ID}

  @moduletag tigerbeetle_version: "0.17.9"
  @moduletag timeout: 120_000

  test "an older cluster answers :client_release_too_high once, then :client_closed" do
    replica = Replica.start!(version: "0.16.77")
    on_exit(fn -> Replica.stop!(replica) end)

    conn = Facts.connection!(addresses: [Replica.address(replica)])
    lookup = fn -> Connection.lookup_accounts(conn, [ID.generate()]) end

    assert Facts.reply_within(lookup, 10_000) == {:reply, {:error, :client_release_too_high}}
    assert Facts.reply_within(lookup, 10_000) == {:reply, {:error, :client_closed}}
    assert Facts.reply_within(lookup, 10_000) == {:reply, {:error, :client_closed}}
  end
end
