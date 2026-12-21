defmodule AshTigerBeetle.Facts.ReleaseMismatchTest do
  # Fact: tigerbeetlex 0.18.1 reports client release 0.18.1. A 0.16.77 cluster refuses it,
  # and every request answers :client_release_too_high (up to 0.17.9 only the first one
  # did, and every later one :client_closed). A new client gets the same refusal, so a
  # restart would loop. Last checked on 0.18.1 (client) against 0.16.77 (cluster).
  use ExUnit.Case, async: true

  alias AshTigerBeetle.Test.{Facts, Replica, StderrPeer}
  alias TigerBeetlex.{Connection, ID}

  @moduletag tigerbeetle_version: "0.18.1"
  @moduletag timeout: 120_000

  # The clients run in a peer BEAM: each one writes the refusal to standard error, and the
  # peer puts those lines in a file.
  @tag :tmp_dir
  test "an older cluster answers :client_release_too_high for good", %{tmp_dir: dir} do
    replica = Replica.start!(version: "0.16.77")
    on_exit(fn -> Replica.stop!(replica) end)

    log = Path.join(dir, "stderr.log")
    peer = StderrPeer.start!(log)

    connection = fn name ->
      StderrPeer.start_process(peer, Connection, :start_link, [
        [name: name, cluster_id: Facts.cluster_id(), addresses: [Replica.address(replica)]]
      ])

      name
    end

    lookup = fn conn ->
      StderrPeer.call(peer, Connection, :lookup_accounts, [conn, [ID.generate()]], 10_000)
    end

    conn = connection.(:facts_release_first)

    for _ <- 1..3 do
      assert lookup.(conn) == {:error, :client_release_too_high}
    end

    fresh = connection.(:facts_release_fresh)
    assert lookup.(fresh) == {:error, :client_release_too_high}

    # Each client writes the refusal once, with both releases.
    lines = StderrPeer.stop_and_read!(peer, log)

    assert [_, _] = lines, "standard error of the clients:\n" <> Enum.join(lines, "\n")

    for line <- lines do
      assert line =~
               ~r/^error\(client\): \d+: session evicted: reason=client_release_too_high \(cluster_release=0\.16\.77, client_release=0\.18\.1\)/
    end
  end
end
