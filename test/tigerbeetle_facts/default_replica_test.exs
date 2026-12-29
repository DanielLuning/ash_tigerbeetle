defmodule AshTigerBeetle.Facts.DefaultReplicaTest do
  # Facts about a replica in TigerBeetle's default configuration, the configuration of a
  # production cluster. Last checked on 0.18.1. The test replica runs with `--development`
  # (request_limit_test.exs and reads_test.exs give its limits); this test starts a replica of
  # its own without it.
  #
  #   * One request takes 8189 events: a create of 8189 Accounts, and a lookup of 8189 ids.
  #     One event more gets `too_much_data` from the client. So the default
  #     `request_events_max` of 8189 is safe for a lookup too.
  #
  # Excluded by default: the replica takes about 3 GiB of memory and a 1.1 GB data file (the
  # test replica about 120 MiB; measured on macOS). CI runs it in a step of its own; run it
  # with `mix test --only default_replica`.
  use ExUnit.Case, async: false

  alias AshTigerBeetle.Test.{Facts, Replica}
  alias TigerBeetlex.{Account, Connection, ID}

  @moduletag :default_replica
  @moduletag tigerbeetle_version: "0.18.1"

  @limit 8189

  setup do
    {address, stop} = Replica.start_default!()
    on_exit(stop)
    %{conn: Facts.connection!(addresses: [address], cluster_id: ID.from_int(0))}
  end

  defp ids(count), do: for(_ <- 1..count, do: ID.generate())

  test "one lookup takes 8189 ids; one more gets too_much_data", %{conn: conn} do
    assert {:ok, []} = Connection.lookup_accounts(conn, ids(@limit))
    assert {:error, :too_much_data} = Connection.lookup_accounts(conn, ids(@limit + 1))
    assert {:ok, []} = Connection.lookup_transfers(conn, ids(@limit))
    assert {:error, :too_much_data} = Connection.lookup_transfers(conn, ids(@limit + 1))
  end

  test "one create request takes 8189 events; one more gets too_much_data", %{conn: conn} do
    accounts = for id <- ids(@limit + 1), do: %Account{id: id, ledger: 1, code: 1}

    assert {:error, :too_much_data} = Connection.create_accounts(conn, accounts)
    assert {:ok, results} = Connection.create_accounts(conn, tl(accounts))
    assert length(results) == @limit
    assert Enum.all?(results, &(&1.status == :created))
  end
end
