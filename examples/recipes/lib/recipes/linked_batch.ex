defmodule Recipes.LinkedBatch do
  @moduledoc """
  Linked events (<https://docs.tigerbeetle.com/coding/linked-events/>).

  Events in one request succeed or fail on their own, unless `linked` joins an event to
  the next one. A chain ends at the first event without `linked`, and it succeeds or fails
  as a whole: the first event that fails gets its own status, and every other event of the
  chain gets `linked_event_failed`. A request can hold several chains and single events.

  The page's example is one request of five Transfers: A, then the chain B, C, D (B and C
  `linked`), then E. When one of B, C and D fails, all three fail, and A and E do not
  depend on it.

  A row action sends its Transfers as one linked chain, so a request with independent
  events goes through a generic action. The action returns one result for each event: an
  `AshTigerBeetle.CreateTransferResult` for a stored Transfer, the
  `AshTigerBeetle.Error.CreateTransfer` for a refused one. The resource has no data layer,
  so it writes the long form of the action: the extension needs AshPostgres.
  """
  use Ash.Resource, domain: Recipes

  actions do
    action :create_transfers, {:array, AshTigerBeetle.CreateTransferResult} do
      argument :transfers, {:array, AshTigerBeetle.Transfer}, allow_nil?: false
      run AshTigerBeetle.Actions.CreateTransfers
    end
  end
end
