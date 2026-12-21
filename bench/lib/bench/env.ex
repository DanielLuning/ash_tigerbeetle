defmodule Bench.Env do
  @moduledoc false
  # What a result must record: machine, load, versions, and how requests reach the replica
  # (on macOS through Podman's port forwarder into the VM).

  def collect(replica) do
    %{
      machine: machine(),
      load: load(),
      versions: versions(replica),
      network: network(),
      recorded_at: DateTime.utc_now() |> DateTime.to_iso8601()
    }
  end

  defp machine do
    case :os.type() do
      {:unix, :darwin} ->
        %{
          os: "macOS " <> sh("sw_vers", ["-productVersion"]),
          cpu: sh("sysctl", ["-n", "machdep.cpu.brand_string"]),
          cores: sh("sysctl", ["-n", "hw.ncpu"]),
          memory_bytes: sh("sysctl", ["-n", "hw.memsize"])
        }

      {:unix, _} ->
        %{
          os: sh("uname", ["-sr"]),
          cpu:
            "/proc/cpuinfo"
            |> File.read!()
            |> then(&Regex.run(~r/model name\s*:\s*(.+)/, &1, capture: :all_but_first))
            |> List.wrap()
            |> List.first(),
          cores: sh("nproc", []),
          memory_bytes: nil
        }
    end
  end

  defp load, do: sh("uptime", [])

  defp versions(replica) do
    app = fn name -> name |> Application.spec(:vsn) |> to_string() end

    %{
      elixir: System.version(),
      otp: to_string(:erlang.system_info(:otp_release)),
      ash: app.(:ash),
      ash_postgres: app.(:ash_postgres),
      ash_tigerbeetle: app.(:ash_tigerbeetle),
      tigerbeetlex: app.(:tigerbeetlex),
      tigerbeetle: replica && replica.version,
      podman: sh("podman", ["version", "--format", "{{.Client.Version}}"])
    }
  end

  defp network do
    case :os.type() do
      {:unix, :darwin} ->
        vm = sh("podman", ["machine", "list", "--format", "{{.VMType}}"])

        %{
          path: "macOS -> Podman port forwarder -> Linux VM (#{vm}) -> container",
          note:
            "every TigerBeetle request crosses the forwarder; see forwarder_rtt for its " <>
              "round trip"
        }

      _ ->
        %{path: "Linux host -> container (rootless port forwarding)", note: nil}
    end
  end

  defp sh(cmd, args) do
    case System.cmd(cmd, args, stderr_to_stdout: true) do
      {out, 0} -> String.trim(out)
      {out, _} -> "unknown (#{String.trim(out)})"
    end
  rescue
    # System.cmd/3 raises ErlangError (:enoent) when the command is not installed.
    _ in ErlangError -> "unknown"
  end
end
