defmodule AshTigerBeetle.Telemetry do
  @moduledoc false
  # The action span: one span for the TigerBeetle work of each entry point call (a row
  # action's change, a generic create action, a read action, the Account calculation). It is
  # a :telemetry span `[:ash_tigerbeetle, :action]` and an Ash.Tracer span of type :custom,
  # so OpenTelemetry shows the wait for TigerBeetle inside the action. Each request inside
  # it names the span (`:parent`) and its number in the action (`:request`); the total is
  # on the stop, because a lookup after the create (for `exists`) is not known before.
  #
  # The state lives in the process dictionary: every request of an entry point runs in the
  # process that called it. The innermost span owns a request; the outer state comes back
  # after it, also on an exception.

  require Ash.Tracer

  @key {__MODULE__, :action}

  @doc """
  The metadata of an action span: the resource, the action (nil for a calculation), the
  kind (`:create`, `:read` or `:calculation`) and the change of a row action (else nil).
  """
  def meta(resource, action, kind, change \\ nil),
    do: %{resource: resource, action: action, kind: kind, change: change}

  @doc "Runs `fun` in an action span with the metadata of `meta/4`."
  def action_span(meta, tracer, fun) do
    ref = make_ref()
    outer = Process.get(@key)
    Process.put(@key, %{parent: ref, requests: 0, events: 0})

    try do
      Ash.Tracer.span :custom, name(meta), tracer do
        :telemetry.span(
          [:ash_tigerbeetle, :action],
          Map.put(meta, :telemetry_span_context, ref),
          fn ->
            result = fun.()
            %{requests: requests, events: events} = Process.get(@key)

            stop =
              Map.merge(meta, %{
                telemetry_span_context: ref,
                requests: requests,
                events: events,
                result: result_tag(result)
              })

            Ash.Tracer.set_metadata(tracer, :custom, Map.delete(stop, :telemetry_span_context))
            {result, stop}
          end
        )
      end
    after
      if outer, do: Process.put(@key, outer), else: Process.delete(@key)
    end
  end

  @doc """
  The metadata that a request adds inside an action span (`:parent` and `:request`), and
  counts the request and its events. Outside an action span: `%{}`.
  """
  def request(events) do
    case Process.get(@key) do
      nil ->
        %{}

      %{parent: parent, requests: requests, events: total} = state ->
        Process.put(@key, %{state | requests: requests + 1, events: total + events})
        %{parent: parent, request: requests + 1}
    end
  end

  defp name(%{resource: resource, action: nil}),
    do: "tigerbeetle #{inspect(resource)} calculation"

  defp name(%{resource: resource, action: action}),
    do: "tigerbeetle #{inspect(resource)}.#{action}"

  defp result_tag({:error, _}), do: :error
  defp result_tag(:error), do: :error
  defp result_tag(_ok), do: :ok
end
