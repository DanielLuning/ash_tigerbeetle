defmodule AshTigerBeetle.Test.Ledger.Holder do
  @moduledoc false
  # A row with any number of Accounts: each Wallet of the holder has one. The aggregates
  # come in pairs over the same Wallets: `sql_*` reads the deposit from the database, and
  # `tb_*` reads credits_posted from TigerBeetle. A Wallet that only got its deposit has the
  # same value in both, so each pair must give the same result. Each `tb_*` aggregate is a
  # `tigerbeetle_*` declaration, which runs in memory.
  use Ash.Resource,
    domain: AshTigerBeetle.Test.Ledger,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource]

  postgres do
    table "holders"
    repo AshTigerBeetle.Test.Repo
  end

  attributes do
    uuid_primary_key :id
    attribute :name, :string, public?: true
  end

  relationships do
    belongs_to :group, AshTigerBeetle.Test.Ledger.Group,
      attribute_writable?: true,
      public?: true

    has_many :wallets, AshTigerBeetle.Test.Ledger.Wallet, public?: true

    has_one :first_wallet, AshTigerBeetle.Test.Ledger.Wallet,
      from_many?: true,
      sort: [deposit: :asc],
      public?: true

    has_many :guarded_wallets, AshTigerBeetle.Test.Ledger.GuardedWallet,
      destination_attribute: :holder_id,
      public?: true
  end

  aggregates do
    count :sql_count, :wallets, field: :deposit, public?: true
    tigerbeetle_count :tb_count, :wallets, field: :credits_posted, public?: true
    count :sql_uniq_count, :wallets, field: :deposit, uniq?: true, public?: true

    tigerbeetle_count :tb_uniq_count, :wallets,
      field: :credits_posted,
      uniq?: true,
      public?: true

    sum :sql_sum, :wallets, :deposit, public?: true

    tigerbeetle_sum :tb_sum, :wallets, :credits_posted,
      type: AshTigerBeetle.Type.Amount,
      public?: true

    min :sql_min, :wallets, :deposit, public?: true

    tigerbeetle_min :tb_min, :wallets, :credits_posted,
      type: AshTigerBeetle.Type.Amount,
      public?: true

    max :sql_max, :wallets, :deposit, public?: true

    tigerbeetle_max :tb_max, :wallets, :credits_posted,
      type: AshTigerBeetle.Type.Amount,
      public?: true

    avg :sql_avg, :wallets, :deposit, public?: true
    tigerbeetle_avg :tb_avg, :wallets, :credits_posted, public?: true

    first :sql_first, :wallets, :deposit do
      sort deposit: :desc
      public? true
    end

    tigerbeetle_first :tb_first, :wallets, :credits_posted do
      type AshTigerBeetle.Type.Amount
      sort credits_posted: :desc
      public? true
    end

    list :sql_list, :wallets, :deposit do
      sort deposit: :asc
      public? true
    end

    tigerbeetle_list :tb_list, :wallets, :credits_posted do
      type AshTigerBeetle.Type.Amount
      sort credits_posted: :asc
      public? true
    end

    list :sql_uniq_list, :wallets, :deposit do
      sort deposit: :asc
      uniq? true
      public? true
    end

    tigerbeetle_list :tb_uniq_list, :wallets, :credits_posted do
      type AshTigerBeetle.Type.Amount
      sort credits_posted: :asc
      uniq? true
      public? true
    end

    sum :sql_default_sum, :wallets, :deposit, default: 0, public?: true

    tigerbeetle_sum :tb_default_sum, :wallets, :credits_posted,
      default: 0,
      type: AshTigerBeetle.Type.Amount,
      public?: true

    exists :sql_exists, :wallets do
      filter expr(deposit > 15)
      public? true
    end

    tigerbeetle_exists :tb_exists, :wallets do
      filter expr(credits_posted > 15)
      public? true
    end

    # A filter with a value from TigerBeetle on an aggregate over a database value: the
    # filter alone makes the aggregate read TigerBeetle.
    tigerbeetle_sum :tb_filtered_sum, :wallets, :deposit do
      type AshTigerBeetle.Type.Amount
      filter expr(spendable > 15)
      public? true
    end

    sum :sql_actor_sum, :wallets, :deposit do
      filter expr(deposit > ^actor(:min))
      public? true
    end

    tigerbeetle_sum :tb_actor_sum, :wallets, :credits_posted do
      type AshTigerBeetle.Type.Amount
      filter expr(credits_posted > ^actor(:min))
      public? true
    end

    first :sql_first_wallet, :first_wallet, :deposit, public?: true

    tigerbeetle_first :tb_first_wallet, :first_wallet, :credits_posted,
      type: AshTigerBeetle.Type.Amount,
      public?: true

    # Through a policy on the related resource, and past it.
    sum :sql_guarded_sum, :guarded_wallets, :deposit, public?: true

    tigerbeetle_sum :tb_guarded_sum, :guarded_wallets, :credits_posted,
      type: AshTigerBeetle.Type.Amount,
      public?: true

    sum :sql_unguarded_sum, :guarded_wallets, :deposit, authorize?: false, public?: true

    tigerbeetle_sum :tb_unguarded_sum, :guarded_wallets, :credits_posted,
      authorize?: false,
      type: AshTigerBeetle.Type.Amount,
      public?: true

    # Through a read action of the related resource, with a filter.
    sum :sql_open_sum, :wallets, :deposit, read_action: :open_wallets, public?: true

    tigerbeetle_sum :tb_open_sum, :wallets, :credits_posted do
      read_action :open_wallets
      type AshTigerBeetle.Type.Amount
      public? true
    end

    # A count with no field and no filter reads no value: it stays SQL.
    count :wallet_count, :wallets, public?: true
  end

  calculations do
    calculate :tb_sum_plus_one, :integer, expr(tb_sum + 1),
      public?: true,
      filterable?: false,
      sortable?: false
  end

  actions do
    defaults [:read, create: [:name, :group_id]]
  end

  code_interface do
    define :get_holder, action: :read, get_by: [:id]
  end
end
