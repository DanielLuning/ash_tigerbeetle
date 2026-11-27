defmodule AshTigerBeetle.Test.Facts.Eviction do
  @moduledoc false
  # Registers `n` new client sessions, one after another, each with one request. With more
  # than 64 (TigerBeetle's clients_max), the least recently used older sessions are evicted.

  alias AshTigerBeetle.Test.Facts
  alias TigerBeetlex.{Connection, ID}

  def register_sessions(n) do
    for i <- 1..n do
      name = :"facts_evict_#{System.unique_integer([:positive])}"

      {:ok, sup} =
        Connection.start_link(
          name: name,
          cluster_id: Facts.cluster_id(),
          addresses: Facts.addresses()
        )

      Process.unlink(sup)

      reply =
        Facts.reply_within(fn -> Connection.lookup_accounts(name, [ID.generate()]) end, 10_000)

      Supervisor.stop(sup)

      unless match?({:reply, {:ok, _}}, reply),
        do: raise("session #{i} of the eviction got no reply: #{inspect(reply)}")
    end

    :ok
  end
end
