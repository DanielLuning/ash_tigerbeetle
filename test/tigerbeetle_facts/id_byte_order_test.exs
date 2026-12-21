defmodule AshTigerBeetle.Facts.IdByteOrderTest do
  # Fact: the id type reverses the bytes of the u128 for tigerbeetlex, which takes
  # little-endian 16-byte binaries. Last checked on 0.18.1.
  use ExUnit.Case, async: true

  alias AshTigerBeetle.Test.Facts
  alias TigerBeetlex.{Account, Connection, ID}

  @moduletag tigerbeetle_version: "0.18.1"

  test "a tigerbeetlex id is the u128 in little-endian bytes, as TigerBeetle reads it" do
    conn = Facts.connection!()
    # A fresh u128 with a distinct byte at each position, so a reversal cannot match.
    n = :binary.decode_unsigned(<<Enum.random(1..255)>> <> :crypto.strong_rand_bytes(15))

    {:ok, [%{status: :created}]} =
      Connection.create_accounts(conn, [%Account{id: <<n::little-128>>, ledger: 7, code: 9}])

    # TigerBeetle's own repl takes the id as a decimal u128. It logs its connection on stderr,
    # which the test keeps out of the test output.
    binary = AshTigerBeetle.DevCluster.settings().binary
    [address | _] = Facts.addresses()

    {out, 0} =
      System.cmd(
        binary,
        [
          "repl",
          "--cluster=#{Application.fetch_env!(:ash_tigerbeetle, :cluster_id)}",
          "--addresses=#{address}",
          "--command=lookup_accounts id=#{n}"
        ],
        stderr_to_stdout: true
      )

    assert out =~ ~s("id": "#{n}")
    assert out =~ ~s("ledger": "7")
  end

  test "ID.generate/0 puts the millisecond in the high 48 bits of the u128" do
    before = System.system_time(:millisecond)
    <<u128::little-128>> = ID.generate()
    later = System.system_time(:millisecond)

    ms = Bitwise.bsr(u128, 80)
    assert ms in before..later
  end
end
