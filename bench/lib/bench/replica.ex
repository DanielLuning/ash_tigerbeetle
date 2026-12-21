defmodule Bench.Replica do
  @moduledoc false
  # The run's own TigerBeetle replica: a labelled Podman container on a new labelled
  # volume, formatted and started without --development, so the batch size is the
  # production one (8189 events, found by a probe). Removed
  # at the end; leftovers of a crashed run are removed at the next start. One run at a
  # time, guarded by a lock file that holds the OS pid of the run.

  alias Bench.Podman

  @version "0.18.1"
  @lock Path.expand("../../bench.lock", __DIR__)

  defstruct [:run_id, :name, :volume, :port, :version, :batch_size, :preflight]

  def version, do: @version

  @doc """
  Takes the lock, removes leftovers of a crashed run, runs the preflight (after the
  cleanup, so a leftover replica does not count against the free memory), and starts a
  fresh replica.
  """
  def start!(opts \\ []) do
    # Outside the cleanup below: when another live run holds the lock, nothing is removed.
    take_lock!()

    try do
      start_locked!(opts)
    catch
      # Any failure of the start stops what it started, then fails as it was.
      kind, reason ->
        stop()
        :erlang.raise(kind, reason, __STACKTRACE__)
    end
  end

  defp start_locked!(opts) do
    version = Keyword.get(opts, :version, @version)
    remove_leftovers!()
    {:ok, preflight} = Bench.Preflight.check!(Keyword.take(opts, [:min_disk, :min_mem]))

    run_id = "#{System.os_time(:second)}-#{:rand.uniform(99_999)}"
    name = "ash-tb-bench-#{run_id}"
    port = free_port()
    label = "#{Podman.label()}=#{run_id}"
    image = Podman.image(version)

    Podman.cmd!(["volume", "create", "--label", label, name])

    Podman.cmd!(
      ["run", "--rm", "--label", label] ++
        Podman.security_opts() ++
        ["-v", "#{name}:/data", image] ++
        ["format", "--cluster=0", "--replica=0", "--replica-count=1", "/data/0_0.tigerbeetle"]
    )

    Podman.cmd!(
      ["run", "-d", "--name", name, "--label", label] ++
        Podman.security_opts() ++
        ["-p", "127.0.0.1:#{port}:3000", "-v", "#{name}:/data", image] ++
        ["start", "--addresses=0.0.0.0:3000", "/data/0_0.tigerbeetle"]
    )

    replica = %__MODULE__{
      run_id: run_id,
      name: name,
      volume: name,
      port: port,
      version: version,
      preflight: preflight
    }

    wait_for_port!(replica, 60_000)
    replica
  end

  def address(%__MODULE__{port: port}), do: "127.0.0.1:#{port}"

  @doc """
  Sends 8189 and then 8190 Accounts on a ledger of their own through `create_fun` (a
  function that takes a list of TigerBeetlex.Account) and records the result. Measured,
  not assumed, because a replica with --development takes only 253.
  """
  def check_batch_size(%__MODULE__{} = replica, create_fun) do
    ledger = 4_000_000_001
    accounts = fn n -> for _ <- 1..n, do: account(ledger) end

    size =
      case {create_fun.(accounts.(8189)), create_fun.(accounts.(8190))} do
        {{:ok, results}, {:error, _}} when length(results) == 8189 -> 8189
        other -> {:unexpected, other |> inspect(limit: 3)}
      end

    %{replica | batch_size: size}
  end

  defp account(ledger) do
    %TigerBeetlex.Account{
      id: AshTigerBeetle.Type.ID.to_wire(AshTigerBeetle.ID.generate()),
      ledger: ledger,
      code: 1
    }
  end

  @doc "Removes this run's container and volume, then every bench leftover, and the lock."
  def stop(_replica \\ nil) do
    remove_leftovers!()
    release_lock()
    :ok
  end

  @doc "Removes every container and volume with the bench label. Touches nothing else."
  def remove_leftovers! do
    for c <- Podman.containers(), Map.has_key?(c.labels, Podman.label()) do
      Podman.cmd(["rm", "-f", c.name])
    end

    for v <- Podman.bench_volumes(), do: Podman.cmd(["volume", "rm", "-f", v])
    Bench.Busy.remove_leftovers()
    :ok
  end

  ## Lock: one bench run at a time

  defp take_lock! do
    case File.read(@lock) do
      {:ok, pid} ->
        if alive?(String.trim(pid)) do
          raise "another bench run holds #{@lock} (OS pid #{String.trim(pid)}); " <>
                  "one bench replica at a time"
        end

      {:error, :enoent} ->
        :ok
    end

    File.write!(@lock, System.pid())
  end

  defp release_lock do
    case File.read(@lock) do
      {:ok, pid} -> if String.trim(pid) == System.pid(), do: File.rm(@lock)
      _ -> :ok
    end
  end

  defp alive?(pid) do
    match?({_, 0}, System.cmd("kill", ["-0", pid], stderr_to_stdout: true))
  end

  ## Helpers

  defp free_port do
    {:ok, socket} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, port} = :inet.port(socket)
    :gen_tcp.close(socket)
    port
  end

  defp wait_for_port!(replica, timeout) do
    deadline = System.monotonic_time(:millisecond) + timeout

    Stream.repeatedly(fn ->
      case :gen_tcp.connect(~c"127.0.0.1", replica.port, [], 500) do
        {:ok, s} ->
          :gen_tcp.close(s)
          :up

        _ ->
          Process.sleep(200)
          System.monotonic_time(:millisecond) < deadline || :timeout
      end
    end)
    |> Enum.find(&(&1 in [:up, :timeout]))
    |> case do
      :up ->
        :ok

      :timeout ->
        logs = Podman.cmd(["logs", replica.name]) |> elem(1)
        raise "the bench replica did not open port #{replica.port}: #{inspect(logs)}"
    end
  end
end
