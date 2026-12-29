defmodule AshTigerBeetle.DevClusterTest do
  use ExUnit.Case, async: true

  alias AshTigerBeetle.DevCluster
  alias AshTigerBeetle.DevCluster.Container
  alias AshTigerBeetle.DevCluster.Native
  alias AshTigerBeetle.Test.Facts
  alias AshTigerBeetle.Test.Replica

  describe "parse_address/1" do
    test "reads a bare port, a host and port, and an integer" do
      assert DevCluster.parse_address("3001") == {"127.0.0.1", 3001}
      assert DevCluster.parse_address("10.0.0.5:3000") == {"10.0.0.5", 3000}
      assert DevCluster.parse_address(3002) == {"127.0.0.1", 3002}
    end

    test "refuses an address it cannot read" do
      for bad <- ["", "host:", "host:abc", "1:2:3", "70000", nil] do
        assert_raise Mix.Error, fn -> DevCluster.parse_address(bad) end
      end
    end
  end

  describe "target/2" do
    test "maps each supported host to its release asset" do
      assert DevCluster.target({:unix, :darwin}, "aarch64-apple-darwin25.6.0") ==
               "universal-macos"

      assert DevCluster.target({:unix, :linux}, "x86_64-pc-linux-gnu") == "x86_64-linux"

      assert DevCluster.target({:unix, :linux}, "aarch64-unknown-linux-gnu") ==
               "aarch64-linux"
    end

    test "every target has a pinned checksum" do
      for target <- ["universal-macos", "x86_64-linux", "aarch64-linux"] do
        assert DevCluster.assets()[target] =~ ~r/\A[0-9a-f]{64}\z/
      end
    end

    test "refuses Windows and unknown systems" do
      assert_raise Mix.Error, ~r/do not run on Windows/, fn ->
        DevCluster.target({:win32, :nt}, "x86_64")
      end

      assert_raise Mix.Error, fn -> DevCluster.target({:unix, :linux}, "riscv64-linux") end
      assert_raise Mix.Error, fn -> DevCluster.target({:unix, :freebsd}, "x86_64") end
    end
  end

  test "verify_checksum!/3 refuses a changed download" do
    good = :crypto.hash(:sha256, "zip") |> Base.encode16(case: :lower)
    assert DevCluster.verify_checksum!("zip", good, "a.zip") == :ok

    assert_raise Mix.Error, ~r/does not match/, fn ->
      DevCluster.verify_checksum!("other", good, "a.zip")
    end
  end

  test "no_arguments!/1 refuses an option and an argument" do
    assert DevCluster.no_arguments!([]) == :ok
    assert_raise OptionParser.ParseError, fn -> DevCluster.no_arguments!(["--force"]) end

    assert_raise Mix.Error, ~r/unexpected arguments \["now"\]/, fn ->
      DevCluster.no_arguments!(["now"])
    end
  end

  test "check_runner!/1 takes the three runners; a container runner needs its engine" do
    assert DevCluster.check_runner!(nil) == :native
    assert DevCluster.check_runner!("native") == :native

    for engine <- ["podman", "docker"] do
      if System.find_executable(engine) do
        assert DevCluster.check_runner!(engine) == String.to_existing_atom(engine)
      else
        assert_raise Mix.Error,
                     ~r/the #{engine} runner needs `#{engine}`, which is not on the PATH/,
                     fn ->
                       DevCluster.check_runner!(engine)
                     end
      end
    end

    assert_raise Mix.Error, ~r/unknown runner "lxc"; use :native, :podman or :docker/, fn ->
      DevCluster.check_runner!("lxc")
    end
  end

  describe "the container runners" do
    test "the image is the pinned version, by digest" do
      assert Container.image() =~
               ~r|\Aghcr\.io/tigerbeetle/tigerbeetle:#{Regex.escape(DevCluster.version())}@sha256:[0-9a-f]{64}\z|
    end

    test "the container name has the app, the env and a hash of the data directory" do
      name = Container.name(:my_app, :dev, "/w1/_build/tigerbeetle/dev")
      assert name =~ ~r/\Aash_tigerbeetle-my_app-dev-[0-9a-f]{8}\z/
      assert name == Container.name(:my_app, :dev, "/w1/_build/tigerbeetle/dev")
      refute name == Container.name(:my_app, :dev, "/w2/_build/tigerbeetle/dev")
    end

    test "the container listens on every address, and the engine publishes the configured one" do
      settings = DevCluster.settings(data_dir: "/d", addresses: ["127.0.0.1:3555"])
      args = Container.start_args(settings, :podman)

      assert ["--security-opt", "seccomp=unconfined", "--security-opt", "label=disable" | _] =
               args

      assert Enum.take(args, -4) == [
               "start",
               "--addresses=0.0.0.0:3555",
               "--development",
               "/data/0_0.tigerbeetle"
             ]

      assert ["-p", "127.0.0.1:3555:3555"] in Enum.chunk_every(args, 2, 1)
      assert ["-v", "/d:/data"] in Enum.chunk_every(args, 2, 1)

      assert ["--label", "ash_tigerbeetle.data_file=/d/0_0.tigerbeetle"] in Enum.chunk_every(
               args,
               2,
               1
             )

      refute "--user" in args
    end

    test "docker runs the container as the user, so the data file is the user's" do
      settings = DevCluster.settings(data_dir: "/d", addresses: ["127.0.0.1:3555"])
      {uid, 0} = System.cmd("id", ["-u"])
      {gid, 0} = System.cmd("id", ["-g"])
      user = "#{String.trim(uid)}:#{String.trim(gid)}"
      assert ["--user", user] in Enum.chunk_every(Container.start_args(settings, :docker), 2, 1)
    end
  end

  test "settings/1 reads the config of the environment and derives the paths" do
    settings = DevCluster.settings()
    assert settings.env == :test
    assert settings.cluster_id == 0
    assert settings.port_env == "TIGERBEETLE_TEST_PORT"
    assert settings.data_dir_env == "TIGERBEETLE_TEST_DATA_DIR"
    build_root = Path.dirname(Mix.Project.build_path())

    assert settings.data_dir ==
             DevCluster.data_dir(:test, build_root, System.get_env("TIGERBEETLE_TEST_DATA_DIR"))

    assert settings.binary =~ ~r{_build/tigerbeetle-0\.18\.1-}
    assert settings.runner == :native
    assert settings.container == Container.name(:ash_tigerbeetle, :test, settings.data_dir)

    assert Native.start_args(settings) ==
             [
               "start",
               "--addresses=127.0.0.1:#{settings.port}",
               "--development",
               Path.join(settings.data_dir, "0_0.tigerbeetle")
             ]
  end

  test "data_dir/3 takes the value of the variable, else a directory in _build" do
    assert DevCluster.data_dir(:test, "/b", nil) == "/b/tigerbeetle/test"
    assert DevCluster.data_dir(:test, "/b", "") == "/b/tigerbeetle/test"

    assert DevCluster.data_dir(:test, "/b", "/Volumes/tigerbeetle_test") ==
             "/Volumes/tigerbeetle_test"

    assert DevCluster.settings(env: :dev).data_dir_env == nil
  end

  describe "a replica on its own port and data directory" do
    @describetag :dev_cluster
    @describetag timeout: 120_000

    setup do
      dir =
        Path.join(
          System.tmp_dir!(),
          "ash_tigerbeetle_dev_cluster_#{System.unique_integer([:positive])}"
        )

      settings = DevCluster.settings(env: :task_test, data_dir: dir, addresses: [free_port()])

      on_exit(fn ->
        DevCluster.stop!(settings)
        File.rm_rf!(dir)
      end)

      %{settings: settings}
    end

    test "start, conflict, stop and reset", %{settings: settings} do
      assert {:ok, pid} = DevCluster.start!(settings, detach: true)
      assert DevCluster.status(settings) == {:running, pid}
      assert DevCluster.port_open?(settings)

      assert_raise Mix.Error, ~r/already runs/, fn ->
        DevCluster.start!(settings, detach: true)
      end

      assert_raise Mix.Error, ~r/Stop it first/, fn -> DevCluster.reset!(settings) end

      assert DevCluster.stop!(settings) == :stopped
      assert DevCluster.status(settings) == :stopped
      refute DevCluster.port_open?(settings)
      assert DevCluster.stop!(settings) == :not_running

      assert File.exists?(DevCluster.data_file(settings))
      assert DevCluster.reset!(settings) == :ok
      refute File.exists?(DevCluster.data_file(settings))
    end

    test "refuses a port that another process holds", %{settings: settings} do
      {:ok, socket} = :gen_tcp.listen(settings.port, ip: {127, 0, 0, 1})

      assert_raise Mix.Error, ~r/Another process holds .* cannot start/, fn ->
        DevCluster.start!(settings, detach: true)
      end

      :gen_tcp.close(socket)
    end

    test "refuses a port that a listener on every address holds", %{settings: settings} do
      {:ok, socket} = :gen_tcp.listen(settings.port, ip: {0, 0, 0, 0})

      assert_raise Mix.Error, ~r/Another process holds .* cannot start/, fn ->
        DevCluster.start!(settings, detach: true)
      end

      :gen_tcp.close(socket)
    end

    # A stop closes the open client connections from the replica's side, so the replica's
    # port keeps a socket in TIME_WAIT for up to a minute. TigerBeetle binds with
    # SO_REUSEADDR, so that socket does not stop a new start.
    test "starts again on the port at once after a stop with a client connected",
         %{settings: settings} do
      assert {:ok, _pid} = DevCluster.start!(settings, detach: true)

      # A reply proves that the replica accepted the connection. A connection that is still
      # in the accept queue gets a reset at the stop and leaves no TIME_WAIT.
      conn = Facts.connection!(addresses: ["127.0.0.1:#{settings.port}"])

      assert {:ok, []} =
               TigerBeetlex.Connection.lookup_accounts(conn, [TigerBeetlex.ID.generate()])

      assert DevCluster.stop!(settings) == :stopped
      assert {:ok, _pid} = DevCluster.start!(settings, detach: true)
    end

    # The port program loses its stdin when its owner dies, as when the BEAM exits: the
    # wrapper stops the replica. Log lines after the close are writes to a closed pipe, which
    # can kill the replica itself; either way no process stays.
    test "a foreground start stops the replica when the BEAM side goes away",
         %{settings: settings} do
      {:ok, io} = StringIO.open("")

      runner =
        spawn(fn ->
          Process.group_leader(self(), io)
          DevCluster.start!(settings)
        end)

      assert wait_until(fn -> match?({:running, _pid}, DevCluster.status(settings)) end)
      assert wait_until(fn -> DevCluster.port_open?(settings) end)
      {:running, pid} = DevCluster.status(settings)

      Process.exit(runner, :kill)
      # Connections make the replica write log lines.
      for _ <- 1..5, do: DevCluster.port_open?(settings)

      assert wait_until(fn -> DevCluster.status(settings) == :stopped end)
      assert wait_until(fn -> not alive?(pid) end)
    end

    test "a pid file that names another process is not a running replica",
         %{settings: settings} do
      File.mkdir_p!(settings.data_dir)
      File.write!(Native.pid_file(settings), System.pid())
      assert DevCluster.status(settings) == :stopped
      assert DevCluster.stop!(settings) == :not_running
    end
  end

  # After a version change, the replica that the earlier version started still runs the
  # binary of the earlier TigerBeetle version.
  @tag :dev_cluster
  @tag timeout: 120_000
  test "stop and reset see a replica that another TigerBeetle version runs" do
    old = Replica.start!(version: "0.16.77")
    on_exit(fn -> Replica.stop!(old) end)

    pinned = DevCluster.settings(env: :replica, data_dir: old.data_dir, addresses: [old.port])
    refute pinned.binary == old.binary

    assert {:running, _pid} = DevCluster.status(pinned)
    assert_raise Mix.Error, ~r/Stop it first/, fn -> DevCluster.reset!(pinned) end
    assert File.exists?(DevCluster.data_file(pinned))

    assert DevCluster.stop!(pinned) == :stopped
    assert DevCluster.status(old) == :stopped
    refute DevCluster.port_open?(old)
  end

  defp free_port do
    {:ok, socket} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, port} = :inet.port(socket)
    :gen_tcp.close(socket)
    port
  end

  defp wait_until(check, tries \\ 300) do
    cond do
      check.() ->
        true

      tries == 0 ->
        false

      true ->
        Process.sleep(100)
        wait_until(check, tries - 1)
    end
  end

  defp alive?(pid), do: match?({_, 0}, System.cmd("kill", ["-0", pid], stderr_to_stdout: true))
end
