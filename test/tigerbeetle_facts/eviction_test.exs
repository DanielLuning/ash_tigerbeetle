defmodule AshTigerBeetle.Facts.EvictionTest do
  # Fact: TigerBeetle keeps at most 64 client sessions and evicts the least recently used
  # one. tigerbeetlex keeps an evicted client: a request in flight when the eviction arrives
  # answers :client_evicted, every later one :client_closed, with nothing sent. An idle
  # client learns of its eviction from its own ping (every 30 s; the replica answers a ping
  # from an unknown session with an eviction since 0.17.6), so no request gets
  # :client_evicted and its first request answers :client_closed. So AshTigerBeetle.Client
  # stops a connection that answers either one, and a new session takes its place. Last
  # checked on 0.17.9.
  #
  # async: false, so it runs after every async test. The eviction run keeps the shared
  # default client alive (test/support/eviction.ex), so it evicts no session in use.
  use ExUnit.Case, async: false

  alias AshTigerBeetle.Test.Facts
  alias TigerBeetlex.{Account, Connection, ID}

  @moduletag tigerbeetle_version: "0.17.9"
  @moduletag timeout: 120_000

  test "an evicted client answers :client_evicted or :client_closed, then :client_closed for good" do
    victim = Facts.connection!()
    assert {:ok, []} = Connection.lookup_accounts(victim, [ID.generate()])

    :ok = AshTigerBeetle.Test.Facts.Eviction.register_sessions(70)

    # The first answer depends on the victim's own ping, which fires 30 s after it starts
    # and every 30 s after that (vsr/client.zig; a request does not reset it). The run
    # evicts the victim after about 64 of the 70 sessions. If no ping falls between the
    # eviction and this call, the eviction arrives with the request: :client_evicted. If
    # a ping falls there, the eviction arrives first: :client_closed. Today the run takes
    # about 48 s, so the 60 s ping comes after the call.
    assert Connection.lookup_accounts(victim, [ID.generate()]) in [
             {:error, :client_evicted},
             {:error, :client_closed}
           ]

    assert Connection.lookup_accounts(victim, [ID.generate()]) == {:error, :client_closed}

    assert Connection.create_accounts(victim, [%Account{id: ID.generate(), ledger: 1, code: 1}]) ==
             {:error, :client_closed}

    # A new client gets a new session and works.
    fresh = Facts.connection!()
    assert {:ok, []} = Connection.lookup_accounts(fresh, [ID.generate()])
  end
end
