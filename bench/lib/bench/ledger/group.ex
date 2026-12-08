defmodule Bench.Ledger.Group do
  @moduledoc false
  # The parent of the aggregate cases. The aggregates come in pairs over the same rows:
  # `sql_*` runs as SQL over the database field, `tb_*` runs in memory over the
  # TigerBeetle value. Each pair gives the same result.
  use Ash.Resource,
    domain: Bench.Ledger,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource]

  postgres do
    table "groups"
    repo Bench.Repo

    custom_indexes do
      index [:region_id]
    end
  end

  attributes do
    uuid_primary_key :id
  end

  relationships do
    belongs_to :region, Bench.Ledger.Region, public?: true
    has_many :pockets, Bench.Ledger.Pocket, public?: true
  end

  aggregates do
    sum :sql_sum, :pockets, :deposit, public?: true
    tigerbeetle_sum(:tb_sum, :pockets, :credits_posted, type: :integer, public?: true)

    # A filter over the value.
    count :sql_count, :pockets do
      filter expr(deposit > 0)
      public? true
    end

    tigerbeetle_count :tb_count, :pockets do
      filter expr(credits_posted > 0)
      public? true
    end
  end

  actions do
    defaults [:read]
  end
end
