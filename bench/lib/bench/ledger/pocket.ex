defmodule Bench.Ledger.Pocket do
  @moduledoc false
  # The related rows of the aggregate cases: each row holds an Account id, and `deposit`
  # holds in the database the same value as the Account's credits_posted, so an Ash
  # aggregate over `deposit` and a `tigerbeetle_*` aggregate over `credits_posted` give the
  # same result.
  use Ash.Resource,
    domain: Bench.Ledger,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource]

  postgres do
    table "pockets"
    repo Bench.Repo

    custom_indexes do
      index [:group_id]
    end
  end

  attributes do
    tigerbeetle_id(:id, primary_key?: true)
    tigerbeetle_id(:account_id)
    attribute :deposit, :integer, allow_nil?: false, public?: true
  end

  relationships do
    belongs_to :group, Bench.Ledger.Group, allow_nil?: false, public?: true
  end

  calculations do
    calculate :account, AshTigerBeetle.Account, lookup_account(account_id: :account_id),
      public?: true

    calculate :credits_posted, :integer, expr(account[:credits_posted]),
      public?: true,
      filterable?: false,
      sortable?: false
  end

  actions do
    defaults [:read]
  end
end
