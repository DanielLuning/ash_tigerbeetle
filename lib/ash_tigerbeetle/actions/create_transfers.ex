defmodule AshTigerBeetle.Actions.CreateTransfers do
  @moduledoc """
  A generic action that creates TigerBeetle Transfers and writes no row.

      action :create_transfers, {:array, :map} do
        argument :transfers, {:array, AshTigerBeetle.Transfer}, allow_nil?: false

        run AshTigerBeetle.Actions.CreateTransfers
      end

  ## Options

    * `:argument` - the list argument that holds the Transfers. Defaults to `:transfers`.
      Its type must be `{:array, AshTigerBeetle.Transfer}`.

  ## Behaviour

  The action sends one `create_transfers` request with the elements in list order, and
  opens no database transaction. A `nil` or empty list sends no request.

  When every Transfer answers `created` or `exists`, the action returns
  `%{id: id, timestamp: timestamp, status: status}` for each Transfer, in list order: the
  same entries that `AshTigerBeetle.Changes.CreateTransfers` puts in the record metadata.
  Otherwise it fails with one `AshTigerBeetle.Error.CreateTransfer` for each Transfer that
  was not created, with `index` and `path: [argument, index]`. The other Transfers are
  stored, unless they are linked to a failed one, and nothing undoes them. So an error
  does not mean that nothing happened. Retry with the same ids: a stored Transfer answers
  `exists`, which is success. A retry with new ids creates the stored Transfers a second
  time. The errors name the failed events by `index`; for events that are not linked,
  every other index was stored.

  You set `linked` yourself. There is no timeout.

  Declare `returns` on the action, for example `{:array, :map}`. With the
  `AshTigerBeetle.Resource` extension, the resource checks the argument, its type and the
  options at compile time; without it, the checks run when the action runs.
  """

  use Ash.Resource.Actions.Implementation

  @impl true
  def run(input, opts, _context), do: AshTigerBeetle.Changes.Run.generic(:transfer, input, opts)
end
