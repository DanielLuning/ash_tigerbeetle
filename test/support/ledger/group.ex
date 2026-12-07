defmodule AshTigerBeetle.Test.Ledger.Group do
  @moduledoc false
  # Holders in a group: aggregates over a path of two relationships (with a join filter, and
  # with a policy on the second step), and an aggregate over an aggregate of the related
  # resource.
  use Ash.Resource,
    domain: AshTigerBeetle.Test.Ledger,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource]

  postgres do
    table "groups"
    repo AshTigerBeetle.Test.Repo
  end

  attributes do
    uuid_primary_key :id
  end

  relationships do
    has_many :holders, AshTigerBeetle.Test.Ledger.Holder, public?: true
  end

  aggregates do
    sum :sql_sum, [:holders, :wallets], :deposit, public?: true

    tigerbeetle_sum :tb_sum, [:holders, :wallets], :credits_posted,
      type: AshTigerBeetle.Type.Amount,
      public?: true

    # A join filter on the second step of the path.
    sum :sql_join_sum, [:holders, :wallets], :deposit do
      join_filter [:holders, :wallets], expr(deposit > 15)
      public? true
    end

    tigerbeetle_sum :tb_join_sum, [:holders, :wallets], :credits_posted do
      join_filter [:holders, :wallets], expr(credits_posted > 15)
      type AshTigerBeetle.Type.Amount
      public? true
    end

    # A policy on the second step of the path.
    sum :sql_guarded_sum, [:holders, :guarded_wallets], :deposit, public?: true

    tigerbeetle_sum :tb_guarded_sum, [:holders, :guarded_wallets], :credits_posted,
      type: AshTigerBeetle.Type.Amount,
      public?: true

    tigerbeetle_sum :tb_sum_of_sums, :holders, :tb_sum,
      type: AshTigerBeetle.Type.Amount,
      public?: true
  end

  actions do
    defaults [:read, create: []]
  end
end
