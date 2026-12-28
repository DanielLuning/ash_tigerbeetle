defmodule AshTigerBeetle.DevClusterContainerTest do
  # The :podman and :docker runners against a real engine. The default run excludes them
  # (test_helper.exs): run `mix test --only container:podman` or `--only container:docker`
  # on a machine with that engine. On macOS the data directory is under System.tmp_dir!/0
  # (/var/folders), which the podman machine shares.
  use ExUnit.Case, async: true

  alias AshTigerBeetle.DevCluster
  alias AshTigerBeetle.DevCluster.Container
  alias AshTigerBeetle.Test.Facts
  alias TigerBeetlex.{Account, Connection, ID}

  for engine <- [:podman, :docker] do
    describe "the #{engine} runner" do
      @describetag container: engine
      @describetag timeout: 300_000

      setup do
        dir =
          Path.join(
            System.tmp_dir!(),
            "ash_tigerbeetle_container_#{System.unique_integer([:positive])}"
          )

        settings =
          DevCluster.settings(
            env: :container_test,
            data_dir: dir,
            addresses: [free_port()],
            runner: unquote(engine)
          )

        on_exit(fn ->
          DevCluster.stop!(settings)
          File.rm_rf!(dir)
        end)

        %{settings: settings, engine: unquote(engine)}
      end

      test "start, conflicts with the native runner, stop and reset on one data file",
           %{settings: settings, engine: engine} do
        native = %{settings | runner: :native}

        assert {:ok, name} = DevCluster.start!(settings, detach: true)
        assert name == settings.container
        assert DevCluster.status(settings) == {:container, engine}

        conn = Facts.connection!(addresses: ["#{settings.host}:#{settings.port}"])
        id = ID.generate()

        assert {:ok, [%{status: :created}]} =
                 Connection.create_accounts(conn, [%Account{id: id, ledger: 1, code: 1}])

        stop_supervised!(conn)

        assert_raise Mix.Error, ~r/already runs .*\(#{engine} container #{name}/s, fn ->
          DevCluster.start!(settings, detach: true)
        end

        assert_raise Mix.Error, ~r/already runs .*\(#{engine} container #{name}/s, fn ->
          DevCluster.start!(native, detach: true)
        end

        assert_raise Mix.Error, ~r/#{engine} container #{name}\). Stop it first/, fn ->
          DevCluster.reset!(native)
        end

        assert DevCluster.stop!(native) == :stopped
        assert DevCluster.status(settings) == :stopped
        refute DevCluster.port_open?(settings)
        assert DevCluster.stop!(settings) == :not_running

        # The native runner opens the data file that the container formatted and wrote.
        assert {:ok, pid} = DevCluster.start!(native, detach: true)
        conn = Facts.connection!(addresses: ["#{settings.host}:#{settings.port}"])
        assert {:ok, [%Account{id: ^id}]} = Connection.lookup_accounts(conn, [id])
        stop_supervised!(conn)

        assert_raise Mix.Error, ~r/already runs .*\(pid #{pid}/s, fn ->
          DevCluster.start!(settings, detach: true)
        end

        assert DevCluster.stop!(settings) == :stopped

        # And back: the container opens the file that the native runner wrote last.
        assert {:ok, _name} = DevCluster.start!(settings, detach: true)
        conn = Facts.connection!(addresses: ["#{settings.host}:#{settings.port}"])
        assert {:ok, [%Account{id: ^id}]} = Connection.lookup_accounts(conn, [id])
        stop_supervised!(conn)

        assert DevCluster.stop!(settings) == :stopped
        assert DevCluster.reset!(settings) == :ok
        refute File.exists?(DevCluster.data_file(settings))
      end

      test "a foreground start removes an exited container of its name, and stops its container when the BEAM side goes away",
           %{settings: settings, engine: engine} do
        # A detached container stays, exited, when the podman machine or the docker daemon
        # stops. A created container is not running either.
        label = "ash_tigerbeetle.data_file=#{DevCluster.data_file(settings)}"

        {_, 0} =
          System.cmd(
            to_string(engine),
            [
              "create",
              "--name",
              settings.container,
              "--label",
              label,
              Container.image(),
              "version"
            ],
            stderr_to_stdout: true
          )

        # The replica's log goes to the group leader: keep it out of the test output.
        {:ok, io} = StringIO.open("")

        runner =
          spawn(fn ->
            Process.group_leader(self(), io)
            DevCluster.start!(settings)
          end)

        assert wait_until(fn -> DevCluster.status(settings) == {:container, engine} end)
        assert wait_until(fn -> DevCluster.port_open?(settings) end)

        # The port program loses its stdin when its owner dies, as when the BEAM exits.
        Process.exit(runner, :kill)

        assert wait_until(fn -> DevCluster.status(settings) == :stopped end),
               containers(engine)

        assert wait_until(fn -> not DevCluster.port_open?(settings) end)
      end

      # The engine's client dies first, as it does of SIGPIPE when it writes a log line after
      # the BEAM closed the port: the wrapper still stops the container. The BEAM side stays,
      # so the watcher of stdin cannot be what stops it.
      test "a foreground start stops its container when the engine's client exits first",
           %{settings: settings, engine: engine} do
        {:ok, io} = StringIO.open("")

        runner =
          spawn(fn ->
            Process.group_leader(self(), io)
            DevCluster.start!(settings)
          end)

        assert wait_until(fn -> DevCluster.status(settings) == {:container, engine} end)
        assert wait_until(fn -> DevCluster.port_open?(settings) end)

        {_, 0} = System.cmd("kill", ["-KILL", client_pid(settings.container, engine)])

        assert wait_until(fn -> DevCluster.status(settings) == :stopped end),
               containers(engine)

        Process.exit(runner, :kill)
      end
    end
  end

  # The OS pid of the engine's client that the foreground wrapper started for `container`:
  # the engine's executable, with `run` and the name of the container.
  defp client_pid(container, engine) do
    {out, 0} = System.cmd("ps", ["-A", "-o", "pid=,command="])

    [pid] =
      for line <- String.split(out, "\n", trim: true),
          [pid, command] <- [String.split(String.trim(line), ~r/\s+/, parts: 2)],
          [executable, "run" | args] <- [String.split(command)],
          Path.basename(executable) == to_string(engine),
          container in args,
          do: pid

    pid
  end

  # The containers of the engine, for the message of a failed wait.
  defp containers(engine) do
    {out, _} = System.cmd(to_string(engine), ["ps", "-a"], stderr_to_stdout: true)
    "the container did not stop. #{engine} ps -a:\n#{out}"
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

  defp free_port do
    {:ok, socket} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, port} = :inet.port(socket)
    :gen_tcp.close(socket)
    port
  end
end
