defmodule AshTigerBeetle.Error.Client do
  @moduledoc """
  A TigerBeetle request that failed as a whole, before any event had a status.

  Fields:

    * `:operation` - the request, for example `:create_transfers`.
    * `:events` - how many events the request had. For a lookup, it is the count of ids;
      for a read with a filter, it is 1.
    * `:reason` - why it failed:
      * a packet status from TigerBeetle: `:too_much_data`, `:client_evicted`,
        `:client_release_too_low`, `:client_release_too_high`,
        `:invalid_operation`, `:invalid_data_size`;
      * a request error from tigerbeetlex: `:client_closed` (also the answer of a request
        that was pending when the client closed), `:out_of_memory`;
      * `:not_running` - no client was running under the name, so nothing was sent;
      * `:connection_stopped` - the client stopped while the request was pending, so the
        request may have been committed. A retry with the same ids is safe.

    * `:results` - only from a generic create action (`AshTigerBeetle.Actions.CreateTransfers`,
      `CreateAccounts`) that split its list into several requests: the results of the
      requests that were answered before this one failed, one for each event, in list order,
      in the same form as the action's own results. They start at the first element of the
      list; the events after them have an unknown outcome. `[]` when the first request
      failed; `nil` for every other call. Retry the whole list with the same ids.

  While the client is blocked after a release mismatch, every call fails at once with the
  release status as the reason, and nothing is sent.

  The message gives the operation and the reason. For `:too_much_data` on a create or a
  lookup it also gives the count, because the size of the request is the cause:

      TigerBeetle create_transfers failed: too_much_data (8190 events in one request)

  The error cannot give the limit: the replica sets it, and the extension cannot read it.
  The client splits a lookup, and the generic create actions split their list, into
  requests of at most `config :ash_tigerbeetle, :request_events_max` events (see
  `AshTigerBeetle.Client`). So `:too_much_data` there means that the value is higher than the
  limit of the replica. On a read with a filter, the `limit` of the filter is the cause: the
  reply cannot hold that many results.

  The error class is `:framework`.

  AshJsonApi, AshGraphql and an AshPhoenix form show this error when the application has the
  package: see the guide "JSON:API and GraphQL", section "Errors".
  """

  use Splode.Error, fields: [:operation, :reason, :events, :results], class: :framework

  @lookups [:lookup_accounts, :lookup_transfers]
  @counted [:create_accounts, :create_transfers | @lookups]

  @impl true
  def message(%{operation: operation, reason: :too_much_data, events: events})
      when is_integer(events) and operation in @counted do
    unit = if operation in @lookups, do: "ids", else: "events"
    "TigerBeetle #{operation} failed: too_much_data (#{events} #{unit} in one request)"
  end

  def message(%{operation: operation, reason: reason}) do
    "TigerBeetle #{operation} failed: #{reason}"
  end
end
