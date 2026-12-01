defmodule Bench.Ledger.Guarded do
  @moduledoc false
  # The policy case (design.md section 8, item 6; research-o7a.23): the generic action
  # behind Ash.Policy.Authorizer with one simple check. Reported without a target.
  use Ash.Resource,
    domain: Bench.Ledger,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [AshTigerBeetle.Resource]

  postgres do
    table "guarded"
    repo Bench.Repo
  end

  attributes do
    uuid_primary_key :id
  end

  actions do
    action :create_transfers, {:array, AshTigerBeetle.CreateTransferResult} do
      argument :transfers, {:array, AshTigerBeetle.Transfer}, allow_nil?: false
      run AshTigerBeetle.Actions.CreateTransfers
    end

    action :create_transfers_without, {:array, AshTigerBeetle.CreateTransferResult} do
      argument :transfers, {:array, AshTigerBeetle.Transfer}, allow_nil?: false
      run fn _input, _context -> {:ok, []} end
    end
  end

  policies do
    policy always() do
      authorize_if actor_present()
    end
  end
end
