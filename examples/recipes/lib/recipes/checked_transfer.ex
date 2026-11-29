defmodule Recipes.CheckedTransfer do
  @moduledoc """
  Recipe: balance-invariant Transfers
  (<https://docs.tigerbeetle.com/coding/recipes/balance-invariant-transfers/>).

  One row for each Transfer that must leave the destination Account's balance invariant
  intact, although the destination has no limit flag (so other Transfers are not checked).
  Three Transfers: the Transfer; a pending balancing check of at most 1 to or from a
  control Account that has the limit flag; a void of the check. When the invariant is
  broken, the check moves 1, the control Account's flag refuses it, and the chain fails.

  `:credit_with_check` credits the destination and checks `credits_must_not_exceed_debits`
  (control with that flag); `:debit_with_check` debits the destination and checks
  `debits_must_not_exceed_credits`.
  """
  use Ash.Resource,
    domain: Recipes,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource]

  import Recipes.Spec, only: [transfer: 5, void: 2]

  postgres do
    table "checked_transfers"
    repo Recipes.Repo
  end

  attributes do
    # The id of the Transfer itself.
    attribute :id, AshTigerBeetle.Type.ID,
      primary_key?: true,
      allow_nil?: false,
      default: &AshTigerBeetle.ID.generate/0,
      public?: true

    for name <- [:check_transfer_id, :void_transfer_id] do
      attribute name, AshTigerBeetle.Type.ID,
        allow_nil?: false,
        default: &AshTigerBeetle.ID.generate/0,
        public?: true
    end

    attribute :source_account_id, AshTigerBeetle.Type.ID, allow_nil?: false, public?: true
    attribute :destination_account_id, AshTigerBeetle.Type.ID, allow_nil?: false, public?: true
    attribute :control_account_id, AshTigerBeetle.Type.ID, allow_nil?: false, public?: true
    attribute :ledger, :integer, allow_nil?: false, public?: true
    attribute :amount, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
  end

  @accept [
    :id,
    :check_transfer_id,
    :void_transfer_id,
    :source_account_id,
    :destination_account_id,
    :control_account_id,
    :ledger,
    :amount
  ]

  @amount {:attribute, :amount}

  @credit_check [
    transfer(:id, :source_account_id, :destination_account_id, @amount, [:linked]),
    transfer(:check_transfer_id, :destination_account_id, :control_account_id, 1, [
      :linked,
      :pending,
      :balancing_debit
    ]),
    void(:void_transfer_id, :check_transfer_id)
  ]

  @debit_check [
    transfer(:id, :destination_account_id, :source_account_id, @amount, [:linked]),
    transfer(:check_transfer_id, :control_account_id, :destination_account_id, 1, [
      :linked,
      :pending,
      :balancing_credit
    ]),
    void(:void_transfer_id, :check_transfer_id)
  ]

  actions do
    defaults [:read]

    create :credit_with_check do
      accept @accept
      change {AshTigerBeetle.Changes.CreateTransfers, transfers: @credit_check}
    end

    create :debit_with_check do
      accept @accept
      change {AshTigerBeetle.Changes.CreateTransfers, transfers: @debit_check}
    end
  end
end
