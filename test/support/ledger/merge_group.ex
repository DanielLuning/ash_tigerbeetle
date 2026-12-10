defmodule AshTigerBeetle.Test.Ledger.MergeGroup do
  @moduledoc false
  # Two aggregates of one record that go through the same first step, `merge_holders`:
  #
  #   * `merge_inner_total` sums an aggregate of the holders, which needs the wallets of each
  #     holder as its own dependency;
  #   * `merge_deep_total` sums the credits of the wallets, through the holders.
  #
  # Ash merges the two loads of `merge_holders` when the holders have an authorizer, and the
  # merge can drop the wallets that `merge_deep_total` needs: the relationship holds `nil`,
  # and the aggregate was `nil`. Which of the two is hit depends on the order of the atoms in
  # the VM. The names are not used anywhere else, and the inner aggregate comes first, so that
  # the atom order that gave `nil` holds when the file is compiled (the test file names them
  # in the same order).
  use Ash.Resource,
    domain: AshTigerBeetle.Test.Ledger,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [AshTigerBeetle.Resource]

  postgres do
    table "groups"
    repo AshTigerBeetle.Test.Repo
    migrate? false
  end

  attributes do
    uuid_primary_key :id
  end

  relationships do
    has_many :merge_holders, AshTigerBeetle.Test.Ledger.MergeHolder,
      destination_attribute: :group_id,
      public?: true
  end

  aggregates do
    tigerbeetle_sum :merge_inner_total, :merge_holders, :merge_holder_total,
      type: AshTigerBeetle.Type.Amount,
      public?: true

    tigerbeetle_sum :merge_deep_total, [:merge_holders, :merge_wallets], :merge_credits,
      type: AshTigerBeetle.Type.Amount,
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
