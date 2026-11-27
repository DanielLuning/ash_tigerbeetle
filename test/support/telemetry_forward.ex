defmodule AshTigerBeetle.Test.TelemetryForward do
  @moduledoc false
  # Forwards telemetry events to a test process as `{ref, event, measurements, metadata}`.

  def attach(events, filter \\ fn _metadata -> true end) do
    ref = make_ref()
    :telemetry.attach_many({__MODULE__, ref}, events, &__MODULE__.handle/4, {self(), ref, filter})
    ExUnit.Callbacks.on_exit(fn -> :telemetry.detach({__MODULE__, ref}) end)
    ref
  end

  def handle(event, measurements, metadata, {pid, ref, filter}) do
    if filter.(metadata), do: send(pid, {ref, event, measurements, metadata})
  end
end
