defmodule Bench.Ledger.Region do
  @moduledoc false
  # The grandparent of the aggregate cases: an aggregate over a path of two relationships.
  use Ash.Resource,
    domain: Bench.Ledger,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource]

  postgres do
    table "regions"
    repo Bench.Repo
  end

  attributes do
    uuid_primary_key :id
  end

  relationships do
    has_many :groups, Bench.Ledger.Group, public?: true
  end

  aggregates do
    sum :sql_sum, [:groups, :pockets], :deposit, public?: true
    tigerbeetle_sum(:tb_sum, [:groups, :pockets], :credits_posted, type: :integer, public?: true)
  end

  actions do
    defaults [:read]
  end
end
