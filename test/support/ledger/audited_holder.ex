defmodule AshTigerBeetle.Test.Ledger.AuditedHolder do
  @moduledoc false
  # The holders table with an aggregate of each kind over the credits of its AuditedWallets,
  # a field that an actor may not see (see AuditedWallet). An aggregate whose field, filter,
  # sort or join filter reads a value that the actor cannot see is hidden for that actor.
  use Ash.Resource,
    domain: AshTigerBeetle.Test.Ledger,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [AshTigerBeetle.Resource]

  postgres do
    table "holders"
    repo AshTigerBeetle.Test.Repo
    migrate? false
  end

  attributes do
    uuid_primary_key :id
    attribute :name, :string, public?: true
  end

  relationships do
    has_many :audited_wallets, AshTigerBeetle.Test.Ledger.AuditedWallet,
      destination_attribute: :holder_id,
      public?: true
  end

  aggregates do
    tigerbeetle_sum :tb_sum, :audited_wallets, :credits_posted,
      type: AshTigerBeetle.Type.Amount,
      public?: true

    tigerbeetle_avg :tb_avg, :audited_wallets, :credits_posted, public?: true

    tigerbeetle_min :tb_min, :audited_wallets, :credits_posted,
      type: AshTigerBeetle.Type.Amount,
      public?: true

    tigerbeetle_max :tb_max, :audited_wallets, :credits_posted,
      type: AshTigerBeetle.Type.Amount,
      public?: true

    tigerbeetle_list :tb_list, :audited_wallets, :credits_posted,
      type: AshTigerBeetle.Type.Amount,
      public?: true

    # Counts the rows that have a value: it reads the field.
    tigerbeetle_count :tb_count_field, :audited_wallets do
      field :credits_posted
      public? true
    end

    # Counts the rows: it reads no field, so it runs as SQL (an Ash aggregate), and a row that
    # the actor can read counts.
    count :wallet_count, :audited_wallets, public?: true

    # A filter on the field.
    tigerbeetle_count :tb_count_positive, :audited_wallets do
      filter expr(credits_posted > 0)
      public? true
    end

    tigerbeetle_exists :tb_exists_positive, :audited_wallets do
      filter expr(credits_posted > 0)
      public? true
    end

    # A sort by the field.
    tigerbeetle_first :tb_deposit_of_richest, :audited_wallets, :deposit do
      sort credits_posted: :desc
      type AshTigerBeetle.Type.Amount
      public? true
    end

    # A join filter on the field.
    tigerbeetle_sum :tb_sum_joined, :audited_wallets, :credits_posted do
      join_filter [:audited_wallets], expr(credits_posted > 0)
      type AshTigerBeetle.Type.Amount
      public? true
    end

    # A join filter on the field, and a field that the actor can see: only the join filter reads
    # a value that the actor may not see.
    tigerbeetle_sum :tb_deposit_joined, :audited_wallets, :deposit do
      join_filter [:audited_wallets], expr(credits_posted > 0)
      type AshTigerBeetle.Type.Amount
      public? true
    end

    # The way to read the values whatever the field policy says: the read policies of the
    # related resource are off too.
    tigerbeetle_sum :tb_sum_unauthorized, :audited_wallets, :credits_posted,
      type: AshTigerBeetle.Type.Amount,
      authorize?: false,
      public?: true
  end

  actions do
    defaults [:read]
  end

  policies do
    policy action_type(:read) do
      authorize_if always()
    end
  end
end
