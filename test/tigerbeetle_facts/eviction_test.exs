defmodule AshTigerBeetle.Facts.EvictionTest do
  # Fact: design.md section 7, item 6 (parked D30, checked again here). TigerBeetle keeps at
  # most 64 client sessions and evicts the least recently used one. tigerbeetlex keeps an
  # evicted client: its next request answers :client_evicted, every later one
  # :client_closed. Last checked on 0.17.9.
  #
  # async: false, so it runs after every async test and evicts no session in use.
  use ExUnit.Case, async: false

  alias AshTigerBeetle.Test.Facts
  alias TigerBeetlex.{Account, Connection, ID}

  @moduletag tigerbeetle_version: "0.17.9"
  @moduletag timeout: 120_000

  test "an evicted client answers :client_evicted once, then :client_closed for good" do
    victim = Facts.connection!()
    assert {:ok, []} = Connection.lookup_accounts(victim, [ID.generate()])

    :ok = AshTigerBeetle.Test.Facts.Eviction.register_sessions(70)

    assert Connection.lookup_accounts(victim, [ID.generate()]) == {:error, :client_evicted}
    assert Connection.lookup_accounts(victim, [ID.generate()]) == {:error, :client_closed}

    assert Connection.create_accounts(victim, [%Account{id: ID.generate(), ledger: 1, code: 1}]) ==
             {:error, :client_closed}

    # A new client gets a new session and works.
    fresh = Facts.connection!()
    assert {:ok, []} = Connection.lookup_accounts(fresh, [ID.generate()])
  end
end
