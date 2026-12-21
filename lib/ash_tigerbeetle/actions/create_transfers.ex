defmodule AshTigerBeetle.Actions.CreateTransfers do
  @moduledoc """
  A generic action that creates TigerBeetle Transfers and writes no row.

      action :send_transfers, {:array, AshTigerBeetle.CreateTransferResult} do
        argument :transfers, {:array, AshTigerBeetle.Transfer}, allow_nil?: false

        run AshTigerBeetle.Actions.CreateTransfers
      end

  The entity `tigerbeetle_create_transfers` in the `actions` section is the short form of this
  action (see `AshTigerBeetle.Resource`).

  ## Options

    * `:argument` - the list argument that holds the Transfers. Defaults to `:transfers`.
      Its type must be `{:array, AshTigerBeetle.Transfer}`.

  ## Behaviour

  The action sends the elements in list order, in `create_transfers` requests of at most
  `config :ash_tigerbeetle, :request_events_max` events (see `AshTigerBeetle.Client`), one
  request after another. It never cuts a linked chain over two requests: a chain longer
  than that value is an input error, and nothing is sent. It opens no database
  transaction. A `nil` or empty list sends no request.

  The action returns one result for each Transfer, in list order, so that a stored event
  is never hidden inside the error of another event:

    * a stored Transfer: an `AshTigerBeetle.CreateTransferResult` (`id`, `timestamp`,
      `status`), with status `:created` or `:exists`, the same entries that the change puts
      in the record metadata;
    * a Transfer that was not stored: the `AshTigerBeetle.Error.CreateTransfer` that names it
      (`id`, `status`, `index`, `chain`, `path: [argument, index]`). Every
      event of a failed linked chain is refused: the cause with its status, the others
      with `:linked_event_failed`.

  The refusals of a call, in list order:

      for %AshTigerBeetle.Error.CreateTransfer{} = error <- results, do: error

  A refusal is a result, not an action error: independent events may partly succeed, and
  a stored Transfer must not hide inside an error. Check each result's struct. The action
  returns `{:error, _}` only when nothing was sent or the outcome is unknown (an input
  error, a client error, a failed lookup); then retry with the same ids: a stored Transfer
  answers `exists`, which is success.

  You set `linked` yourself. There is no timeout.

  A code interface `define :create_transfers` on the resource defines a `create_transfers/1`
  that clashes with the one the extension imports, when the resource calls it without a
  module name. `AshTigerBeetle.Resource.Builtins` gives the fixes. The example above uses
  another name.

  Declare `returns` on the action, for example `{:array, AshTigerBeetle.CreateTransferResult}`.
  The type is not checked, so a refusal in the list does not fail the action.

  The resource must list the `AshTigerBeetle.Resource` extension, which checks the argument,
  its type and the options when the resource compiles. Without the extension, the action
  raises when it runs.
  """

  use Ash.Resource.Actions.Implementation

  alias AshTigerBeetle.Changes.Run

  @impl true
  def run(input, opts, context),
    do: Run.generic(:transfer, input, opts, context.tracer)
end
