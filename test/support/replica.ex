defmodule AshTigerBeetle.Test.Replica do
  @moduledoc false
  # A replica of its own, on a free port and a temporary data directory, for tests that must
  # not touch the shared test replica (another release, a stop in the middle of a test).

  alias AshTigerBeetle.DevCluster

  # TigerBeetle 0.16.77: the cluster release below the client release tigerbeetlex 0.17.9
  # reports (0.16.78), so its replica answers client_release_too_high. Hashes taken from
  # the release assets on 2026-11-27.
  @releases %{
    "0.16.77" => %{
      "x86_64-linux" => "90a64d093c737415c8e83388e1342ff7a39b9a743bf6f7585e745e37fc7faf46",
      "aarch64-linux" => "143453303432dde29a36fd2583802ed3a97d54b9a9f9a04bb8c20a34b7f1eaee",
      "universal-macos" => "25632a1c9b317b6c6d2d3c22cddaa504b74c342958c19ccc67d12eac4d0ce7ef"
    }
  }

  def free_port do
    {:ok, socket} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, port} = :inet.port(socket)
    :gen_tcp.close(socket)
    port
  end

  @doc "Starts a detached replica. Options: `:port`, `:version` (default the pinned one)."
  def start!(opts \\ []) do
    port = Keyword.get_lazy(opts, :port, &free_port/0)

    dir =
      Path.join(
        System.tmp_dir!(),
        "ash_tigerbeetle_replica_#{System.unique_integer([:positive])}"
      )

    version_opts =
      case Keyword.get(opts, :version) do
        nil -> []
        version -> [version: version, checksums: Map.fetch!(@releases, version)]
      end

    settings =
      DevCluster.settings([env: :replica, data_dir: dir, addresses: [port]] ++ version_opts)

    {:ok, _pid} = DevCluster.start!(settings, detach: true)
    settings
  end

  def stop!(settings) do
    DevCluster.stop!(settings)
    File.rm_rf!(settings.data_dir)
    :ok
  end

  def address(settings), do: "127.0.0.1:#{settings.port}"
end
