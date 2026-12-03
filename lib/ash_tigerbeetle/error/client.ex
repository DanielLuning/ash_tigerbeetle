defmodule AshTigerBeetle.Error.Client do
  @moduledoc """
  A TigerBeetle request that failed as a whole, before any event had a status.

  Fields:

    * `:operation` - the request, for example `:create_transfers`.
    * `:events` - how many events the request had. For a lookup, it is the count of ids.
    * `:reason` - why it failed:
      * a packet status from TigerBeetle: `:too_much_data`, `:client_evicted`,
        `:client_release_too_low`, `:client_release_too_high`, `:client_shutdown`,
        `:invalid_operation`, `:invalid_data_size`;
      * a request error from tigerbeetlex: `:client_closed`, `:out_of_memory`;
      * `:not_running` - no client was running under the name, so nothing was sent;
      * `:connection_stopped` - the client stopped while the request was pending, so the
        request may have been committed. A retry with the same ids is safe.

  While the client is blocked after a release mismatch, every call fails at once with the
  release status as the reason, and nothing is sent.

  The message gives the operation and the reason. For `:too_much_data` it also gives the
  count, because the size of the request is the cause:

      TigerBeetle create_transfers failed: too_much_data (8190 events in one request)

  The error cannot give the limit: the replica sets it, and the extension cannot read it.

  The error class is `:framework`.
  """

  use Splode.Error, fields: [:operation, :reason, :events], class: :framework

  @lookups [:lookup_accounts, :lookup_transfers]

  @impl true
  def message(%{operation: operation, reason: :too_much_data, events: events})
      when is_integer(events) do
    unit = if operation in @lookups, do: "ids", else: "events"
    "TigerBeetle #{operation} failed: too_much_data (#{events} #{unit} in one request)"
  end

  def message(%{operation: operation, reason: reason}) do
    "TigerBeetle #{operation} failed: #{reason}"
  end
end
