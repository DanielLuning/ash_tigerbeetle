defmodule Bench.Podman do
  @moduledoc false
  # Thin calls to the podman CLI. Every container and volume the harness creates has the
  # label `ash-tb-bench=<run id>`; the harness never touches anything without it.

  @label "ash-tb-bench"
  @image "ghcr.io/tigerbeetle/tigerbeetle"

  def label, do: @label
  def image(version), do: "#{@image}:#{version}"

  # Options a TigerBeetle container needs in the Podman VM (probe, research-6je.3.1):
  # io_uring is blocked by the default seccomp profile, and SELinux blocks the format.
  def security_opts,
    do: ["--security-opt", "seccomp=unconfined", "--security-opt", "label=disable"]

  @doc "Runs podman; returns {:ok, output} or {:error, {status, output}}."
  def cmd(args) do
    case System.cmd("podman", args, stderr_to_stdout: true) do
      {out, 0} -> {:ok, String.trim(out)}
      {out, status} -> {:error, {status, String.trim(out)}}
    end
  rescue
    e in ErlangError -> {:error, {:enoent, Exception.message(e)}}
  end

  def cmd!(args) do
    case cmd(args) do
      {:ok, out} ->
        out

      {:error, {status, out}} ->
        raise "podman #{Enum.join(args, " ")} failed (#{inspect(status)}): #{out}"
    end
  end

  @doc "Containers as maps with :name, :image, :state and :labels (a map)."
  def containers do
    "ps"
    |> List.wrap()
    |> Kernel.++(["-a", "--format", "{{.Names}}\t{{.Image}}\t{{.State}}\t{{.Labels}}"])
    |> cmd!()
    |> String.split("\n", trim: true)
    |> Enum.map(fn line ->
      [name, image, state, labels] = String.split(line, "\t", parts: 4)
      %{name: name, image: image, state: state, labels: parse_labels(labels)}
    end)
  end

  @doc "Volume names with the bench label."
  def bench_volumes do
    ["volume", "ls", "--filter", "label=#{@label}", "--format", "{{.Name}}"]
    |> cmd!()
    |> String.split("\n", trim: true)
  end

  # Go template map output: map[key:value key2:value2]
  defp parse_labels("map[" <> rest) do
    rest
    |> String.trim_trailing("]")
    |> String.split(" ", trim: true)
    |> Map.new(fn pair ->
      case String.split(pair, ":", parts: 2) do
        [k, v] -> {k, v}
        [k] -> {k, ""}
      end
    end)
  end

  defp parse_labels(_), do: %{}

  @doc "Bytes free for container storage, and bytes of free memory, where containers run."
  def host_resources do
    mem = "info" |> List.wrap() |> Kernel.++(["--format", "{{.Host.MemFree}}"]) |> cmd!()
    root = "info" |> List.wrap() |> Kernel.++(["--format", "{{.Store.GraphRoot}}"]) |> cmd!()

    df = ["df", "-B1", "--output=avail", root]

    disk_out =
      case :os.type() do
        {:unix, :darwin} -> cmd!(["machine", "ssh" | df])
        _ -> df |> then(fn [c | a] -> System.cmd(c, a) end) |> elem(0)
      end

    disk = disk_out |> String.split("\n", trim: true) |> List.last() |> String.trim()
    %{disk_free: String.to_integer(disk), mem_free: String.to_integer(mem)}
  end
end
