defmodule AshTigerBeetle.Facts.NoReplyTest do
  # Fact: design.md section 13 (facts of research-o7a.27). A request waits with no error and
  # no end when no replica listens or the cluster id is wrong. Last checked on 0.17.9.
  use ExUnit.Case, async: true

  alias AshTigerBeetle.Test.Facts
  alias TigerBeetlex.{Connection, ID}

  @moduletag tigerbeetle_version: "0.17.9"

  test "start_link succeeds and a request does not answer when no replica listens" do
    {:ok, socket} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, port} = :inet.port(socket)
    :gen_tcp.close(socket)

    conn = Facts.connection!(addresses: ["127.0.0.1:#{port}"])

    assert Facts.reply_within(fn -> Connection.lookup_accounts(conn, [ID.generate()]) end, 2_000) ==
             :no_reply
  end

  test "a request does not answer when the cluster id is wrong" do
    wrong = ID.from_int(Application.fetch_env!(:ash_tigerbeetle, :cluster_id) + 1)
    conn = Facts.connection!(cluster_id: wrong)

    assert Facts.reply_within(fn -> Connection.lookup_accounts(conn, [ID.generate()]) end, 2_000) ==
             :no_reply
  end
end
