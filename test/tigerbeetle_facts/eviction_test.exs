defmodule AshTigerBeetle.Facts.EvictionTest do
  # Fact: TigerBeetle keeps at most 64 client sessions and evicts the least recently used
  # one. tigerbeetlex keeps an evicted client, and every request on it answers
  # :client_evicted: a request in flight when the eviction arrives, and every later one,
  # which tb_client cancels before it is sent (tb_client keeps the eviction reason; only a
  # close by the app gives :client_closed). So :client_evicted does not say whether the
  # request reached TigerBeetle. An idle client learns of its eviction from its own ping
  # (every 30 s; the replica answers a ping from an unknown session with an eviction), and
  # its next request also answers :client_evicted. AshTigerBeetle.Client stops a
  # connection that answers :client_evicted or :client_closed, and a new session takes its
  # place. Last checked on 0.18.1. (Up to 0.17.9 a request after the eviction answered
  # :client_closed.)
  #
  # async: false, so it runs after every async test. The eviction run keeps the shared
  # default client alive (test/support/eviction.ex), so it evicts no session in use.
  use ExUnit.Case, async: false

  alias AshTigerBeetle.Test.Facts
  alias AshTigerBeetle.Test.Facts.Eviction
  alias TigerBeetlex.{Account, Connection, ID}

  @moduletag tigerbeetle_version: "0.18.1"
  @moduletag timeout: 120_000

  test "an evicted client answers :client_evicted for good" do
    victim = Facts.connection!()
    assert {:ok, []} = Connection.lookup_accounts(victim, [ID.generate()])

    :ok = Eviction.register_sessions(70)

    # The same answer whether the eviction arrives with this request or with the victim's
    # own ping before it.
    assert Connection.lookup_accounts(victim, [ID.generate()]) == {:error, :client_evicted}
    assert Connection.lookup_accounts(victim, [ID.generate()]) == {:error, :client_evicted}

    assert Connection.create_accounts(victim, [%Account{id: ID.generate(), ledger: 1, code: 1}]) ==
             {:error, :client_evicted}

    # A new client gets a new session and works.
    fresh = Facts.connection!()
    assert {:ok, []} = Connection.lookup_accounts(fresh, [ID.generate()])
  end
end
