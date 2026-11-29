defmodule Recipes.BoundedPayment do
  @moduledoc """
  Recipe: balance bounds (<https://docs.tigerbeetle.com/coding/recipes/balance-bounds/>).

  One row for each payment that goes through only when the destination Account's balance
  stays at or below the limit afterwards. Five linked Transfers: the payment; the limit
  from the control Account to the operator Account; a pending balancing Transfer of the
  destination's whole balance to the control Account (the control Account's opposite limit
  refuses it when the balance is above the limit); a void of it; and the limit back from
  the operator to the control Account. The control and operator Accounts end at zero.

  The bound holds only for payments made with this action: other Transfers can exceed it.

  `:pay_to_credit_balance` is for a destination with a credit balance
  (`debits_must_not_exceed_credits`, control with `credits_must_not_exceed_debits`);
  `:pay_to_debit_balance` for one with a debit balance (the flags swapped).
  """
  use Ash.Resource,
    domain: Recipes,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource]

  import Recipes.Spec, only: [transfer: 5, void: 3]

  postgres do
    table "bounded_payments"
    repo Recipes.Repo
  end

  @ids [:limit_transfer_id, :check_transfer_id, :void_transfer_id, :reset_transfer_id]

  attributes do
    # The id of the payment Transfer.
    attribute :id, AshTigerBeetle.Type.ID,
      primary_key?: true,
      allow_nil?: false,
      default: &AshTigerBeetle.ID.generate/0,
      public?: true

    for name <- @ids do
      attribute name, AshTigerBeetle.Type.ID,
        allow_nil?: false,
        default: &AshTigerBeetle.ID.generate/0,
        public?: true
    end

    attribute :source_account_id, AshTigerBeetle.Type.ID, allow_nil?: false, public?: true
    attribute :destination_account_id, AshTigerBeetle.Type.ID, allow_nil?: false, public?: true
    attribute :control_account_id, AshTigerBeetle.Type.ID, allow_nil?: false, public?: true
    attribute :operator_account_id, AshTigerBeetle.Type.ID, allow_nil?: false, public?: true
    attribute :ledger, :integer, allow_nil?: false, public?: true
    attribute :amount, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
    attribute :limit, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
  end

  @accept [:id | @ids] ++
            [
              :source_account_id,
              :destination_account_id,
              :control_account_id,
              :operator_account_id,
              :ledger,
              :amount,
              :limit
            ]

  @amount_max AshTigerBeetle.Type.Amount.amount_max()
  @amount {:attribute, :amount}
  @limit {:attribute, :limit}

  @credit_side [
    transfer(:id, :source_account_id, :destination_account_id, @amount, [:linked]),
    transfer(:limit_transfer_id, :control_account_id, :operator_account_id, @limit, [:linked]),
    transfer(:check_transfer_id, :destination_account_id, :control_account_id, @amount_max, [
      :linked,
      :balancing_debit,
      :pending
    ]),
    void(:void_transfer_id, :check_transfer_id, [:linked]),
    transfer(:reset_transfer_id, :operator_account_id, :control_account_id, @limit, [])
  ]

  @debit_side [
    transfer(:id, :destination_account_id, :source_account_id, @amount, [:linked]),
    transfer(:limit_transfer_id, :operator_account_id, :control_account_id, @limit, [:linked]),
    transfer(:check_transfer_id, :control_account_id, :destination_account_id, @amount_max, [
      :linked,
      :balancing_credit,
      :pending
    ]),
    void(:void_transfer_id, :check_transfer_id, [:linked]),
    transfer(:reset_transfer_id, :control_account_id, :operator_account_id, @limit, [])
  ]

  actions do
    defaults [:read]

    create :pay_to_credit_balance do
      accept @accept
      change {AshTigerBeetle.Changes.CreateTransfers, transfers: @credit_side}
    end

    create :pay_to_debit_balance do
      accept @accept
      change {AshTigerBeetle.Changes.CreateTransfers, transfers: @debit_side}
    end
  end
end
