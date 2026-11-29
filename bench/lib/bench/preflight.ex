defmodule Bench.Preflight do
  @moduledoc false
  # The preflight of design.md section 8, item 8: enough disk and memory where the
  # containers run, one bench run at a time, and no crowd of other TigerBeetle replicas.
  # It names the containers it finds and never stops a container it did not create.

  alias Bench.Podman

  @min_disk 10 * 1_000_000_000
  @min_mem 4 * 1024 * 1024 * 1024

  @doc "Returns :ok and a list of notes, or raises with every reason the run cannot start."
  def check!(opts \\ []) do
    min_disk = Keyword.get(opts, :min_disk, @min_disk)
    min_mem = Keyword.get(opts, :min_mem, @min_mem)

    with {:ok, _} <- Podman.cmd(["version", "--format", "{{.Client.Version}}"]) do
      :ok
    else
      {:error, {_, out}} -> raise "podman is not available: #{out}"
    end

    %{disk_free: disk, mem_free: mem} = Podman.host_resources()

    others =
      for c <- Podman.containers(),
          c.state == "running",
          String.contains?(c.image, "tigerbeetle"),
          not Map.has_key?(c.labels, Podman.label()),
          do: c.name

    problems =
      Enum.reject(
        [
          disk < min_disk &&
            "only #{gb(disk)} GB free for containers; the bench needs #{gb(min_disk)} GB",
          mem < min_mem &&
            "only #{gib(mem)} GiB free memory where containers run; the bench needs " <>
              "#{gib(min_mem)} GiB",
          length(others) >= 2 &&
            "#{length(others)} other TigerBeetle replicas run (#{Enum.join(others, ", ")}); " <>
              "stop them yourself, the bench does not"
        ],
        &(!&1)
      )

    if problems != [] do
      raise "bench preflight failed:\n  * " <> Enum.join(problems, "\n  * ")
    end

    notes =
      case others do
        [one] -> ["another TigerBeetle replica runs: #{one} (left alone)"]
        [] -> []
      end

    {:ok, %{disk_free: disk, mem_free: mem, other_replicas: others, notes: notes}}
  end

  defp gb(bytes), do: Float.round(bytes / 1_000_000_000, 1)
  defp gib(bytes), do: Float.round(bytes / (1024 * 1024 * 1024), 1)
end
