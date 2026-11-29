defmodule Bench.Session do
  @moduledoc false
  # One bench session: the run's own replica, the client, the forwarder round trip, the
  # busy loop, two runs of the cases, the order check and the report. The replica and the
  # busy loop are removed at the end, also when a case fails.

  alias Bench.{Busy, Env, Replica, Report, Runner, Stats}

  @doc """
  `cases_fun` gets the session context (`%{replica: replica}`) and returns the cases; it
  runs after the client starts, so cases can set up Accounts.
  """
  def run!(cases_fun, opts \\ []) do
    replica = Replica.start!()
    # Started before the try: a variable bound inside try is not visible in after.
    busy = Busy.start()

    try do
      start_client!(replica)
      start_repo!()

      replica =
        Replica.check_batch_size(replica, &AshTigerBeetle.Client.create_accounts/1)

      rtt = forwarder_rtt()
      env = replica |> Env.collect() |> Map.put(:batch_size, replica.batch_size)
      cases = cases_fun.(%{replica: replica})

      run_1 = Runner.run(cases, opts)
      run_2 = Runner.run(cases, opts)

      result = %{
        env: env,
        forwarder_rtt: rtt,
        runs: [run_1, run_2],
        order: Runner.compare_runs(run_1, run_2)
      }

      {result, Report.write!(result)}
    after
      Busy.stop(busy)
      Replica.stop(replica)
    end
  end

  # The bench database: created when missing, migrated, then the repo with pool size 10.
  defp start_repo! do
    config = Bench.Repo.config()

    case Bench.Repo.__adapter__().storage_up(config) do
      :ok -> :ok
      {:error, :already_up} -> :ok
      {:error, reason} -> raise "cannot create the bench database: #{inspect(reason)}"
    end

    {:ok, _, _} =
      Ecto.Migrator.with_repo(Bench.Repo, &Ecto.Migrator.run(&1, :up, all: true, log: false))

    restart_repo!(pool_size: 10)
  end

  @doc "Starts the repo with the given pool size, stopping a running one first."
  def restart_repo!(opts) do
    if pid = Process.whereis(Bench.Repo), do: Supervisor.stop(pid)
    {:ok, pid} = Bench.Repo.start_link(opts)
    Process.unlink(pid)
    :ok
  end

  defp start_client!(replica) do
    Application.put_env(:ash_tigerbeetle, :addresses, [Replica.address(replica)])
    Application.put_env(:ash_tigerbeetle, :cluster_id, 0)

    {:ok, _} =
      Supervisor.start_link([AshTigerBeetle.Client], strategy: :one_for_one, name: Bench.Sup)

    :ok
  end

  @doc """
  The round trip of one small request: raw lookup_accounts with one id, 25 calls in fresh
  processes. On macOS it includes Podman's port forwarder into the VM.
  """
  def forwarder_rtt(calls \\ 25) do
    id = AshTigerBeetle.Type.ID.to_wire(AshTigerBeetle.ID.generate())
    AshTigerBeetle.Client.lookup_accounts([id])

    times =
      for _ <- 1..calls do
        task =
          Task.async(fn ->
            t0 = System.monotonic_time(:microsecond)
            {:ok, _} = AshTigerBeetle.Client.lookup_accounts([id])
            System.monotonic_time(:microsecond) - t0
          end)

        Task.await(task)
      end

    %{median: Stats.median(times), spread: Stats.spread(times)}
  end
end
