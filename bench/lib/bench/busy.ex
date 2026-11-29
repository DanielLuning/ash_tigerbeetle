defmodule Bench.Busy do
  @moduledoc false
  # A busy loop in the Podman VM during a run on macOS (design.md section 8, item 7), so the
  # VM's CPUs do not idle between calls and wake up late. On Linux there is no VM: no-op.

  def start do
    case :os.type() do
      {:unix, :darwin} ->
        port =
          Port.open({:spawn_executable, System.find_executable("podman")}, [
            :binary,
            :exit_status,
            # One string: podman machine ssh joins its arguments into one remote command
            # line, so separate arguments lose their quoting. The remote shell runs the loop
            # itself, so $$ is the pid to kill.
            args: ["machine", "ssh", "--", "echo $$; #{marker()}=1; while :; do :; done"]
          ])

        receive do
          {^port, {:data, pid}} -> {:busy, port, String.trim(pid)}
        after
          10_000 -> {:busy, port, nil}
        end

      _ ->
        :none
    end
  end

  # The loop's remote command line carries this marker, so a cleanup after a crash can
  # find and stop it (remove_leftovers!/0).
  def marker, do: "ASH_TB_BENCH_BUSY"

  @doc "Stops every busy loop a crashed run left in the VM. macOS only; no-op elsewhere."
  def remove_leftovers do
    if match?({:unix, :darwin}, :os.type()),
      do: System.cmd("podman", ["machine", "ssh", "--", "pkill -f #{marker()}=1 || true"])

    :ok
  end

  def stop(:none), do: :ok

  def stop({:busy, port, vm_pid}) do
    if vm_pid not in [nil, ""],
      do: System.cmd("podman", ["machine", "ssh", "--", "kill #{vm_pid}"])

    # The local ssh client too: it would otherwise keep running, and keep its output pipe.
    case Port.info(port, :os_pid) do
      {:os_pid, os_pid} -> System.cmd("kill", [to_string(os_pid)], stderr_to_stdout: true)
      nil -> :ok
    end

    if Port.info(port), do: Port.close(port)
    :ok
  end
end
