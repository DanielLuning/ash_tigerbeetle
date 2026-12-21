defmodule AshTigerBeetle.Test.Facts.Eviction do
  @moduledoc false
  # Registers `n` new client sessions, each with one request. With more than 64
  # (TigerBeetle's clients_max), the least recently used older sessions are evicted. The
  # first request of a session takes about 0.7 s (its registration), so the sessions of one
  # batch register at the same time: every one of them is newer than the victim.
  #
  # The shared default client of test_helper.exs is idle while the sync eviction tests run,
  # so a plain run would evict it too, and the next sync test that uses it (ImportedTest)
  # would fail. The helper therefore calls the shared client before the run and after every
  # batch of 35 new sessions: TigerBeetle evicts the session with the oldest reply, so the
  # shared client stays among the newest 64. The victim of each eviction test is still evicted,
  # because it is older than the 70 new sessions and the shared client together.

  alias AshTigerBeetle.Test.Facts
  alias TigerBeetlex.{Connection, ID}

  @batch 35

  def register_sessions(n) do
    keep_shared_client_alive!()

    1..n
    |> Enum.chunk_every(@batch)
    |> Enum.each(fn batch ->
      batch
      |> Task.async_stream(&register_session/1, max_concurrency: @batch, timeout: 20_000)
      |> Stream.run()

      keep_shared_client_alive!()
    end)
  end

  defp register_session(i) do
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

  defp keep_shared_client_alive! do
    case AshTigerBeetle.Client.lookup_accounts([ID.generate()]) do
      {:ok, _} ->
        :ok

      other ->
        raise "the shared client did not answer during the eviction run: #{inspect(other)}"
    end
  end
end
