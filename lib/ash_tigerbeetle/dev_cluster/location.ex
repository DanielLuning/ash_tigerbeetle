defmodule AshTigerBeetle.DevCluster.Location do
  @moduledoc false
  # Where the replica of the dev cluster lives, whatever runner runs it: its data file on
  # disk and its address on the network. `AshTigerBeetle.DevCluster` and both runners
  # (`DevCluster.Native` and `DevCluster.Container`) use it.

  @data_file "0_0.tigerbeetle"

  @doc "The data file in the data directory. Every runner uses the same file."
  def data_file(%{data_dir: dir}), do: Path.join(dir, @data_file)

  @doc "True when the replica's address accepts a connection."
  def port_open?(settings) do
    case :gen_tcp.connect(String.to_charlist(settings.host), settings.port, [], 500) do
      {:ok, socket} ->
        :gen_tcp.close(socket)
        true

      {:error, _} ->
        false
    end
  end

  # The bind that TigerBeetle does: it sets SO_REUSEADDR, so a socket in TIME_WAIT does not
  # stop it. A stop leaves one when a client was connected, on Linux and on macOS, because
  # the replica closes the connection first; that socket holds the port for up to a minute. A live
  # listener still fails this bind, except a listener on 0.0.0.0 on macOS, which
  # `port_open?` finds.
  @doc "True when TigerBeetle could bind the replica's address."
  def port_free?(settings) do
    {:ok, ip} = :inet.getaddr(String.to_charlist(settings.host), :inet)

    case :gen_tcp.listen(settings.port, ip: ip, reuseaddr: true) do
      {:ok, socket} ->
        :gen_tcp.close(socket)
        true

      {:error, _} ->
        false
    end
  end
end
