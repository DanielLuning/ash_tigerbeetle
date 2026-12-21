defmodule AshTigerBeetle.Actions.LookupTransfers do
  @moduledoc """
  A generic action that reads TigerBeetle Transfers by id.

      action :lookup_transfers, {:array, AshTigerBeetle.Transfer} do
        argument :ids, {:array, AshTigerBeetle.Type.ID}, allow_nil?: false
        constraints nil_items?: true

        run AshTigerBeetle.Actions.LookupTransfers
      end

  The entity `tigerbeetle_lookup_transfers` in the `actions` section is the short form of this
  action (see `AshTigerBeetle.Resource`).

  The action takes one argument, `ids`, with the type `{:array, AshTigerBeetle.Type.ID}`.
  It returns one entry for each id, in the order of the ids:

    * an `AshTigerBeetle.Transfer` for an id that TigerBeetle knows (a zero `pending_id`,
      `user_data_128`, `ledger` or `code` is `nil`; see `AshTigerBeetle.Transfer`);
    * `nil` for an id that TigerBeetle does not know.

  An id that is in the list twice gets its Transfer twice. Make "only the found Transfers"
  with `Enum.reject(transfers, &is_nil/1)`.

  The action sends `lookup_transfers` requests of at most
  `config :ash_tigerbeetle, :request_events_max` ids, one after another
  (see `AshTigerBeetle.Client`). A `nil` or empty list sends no request.

  Declare `nil_items?: true` in the `constraints` of the action, as above: the list can hold
  `nil`, and AshGraphql makes the items of the list non-null without it, so one missing id
  would fail the whole response. The entity declares it.

  Declare `returns` on the action, for example `{:array, AshTigerBeetle.Transfer}`. The type
  is not checked.

  The resource must list the `AshTigerBeetle.Resource` extension, which checks the argument
  and its type when the resource compiles. Without the extension, the action raises when it
  runs.
  """

  use Ash.Resource.Actions.Implementation

  alias AshTigerBeetle.Actions.Reads

  @impl true
  def run(input, opts, context),
    do: Reads.run(:lookup_transfers, input, opts, context.tracer)
end
