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

  postgres do
    table "bounded_payments"
    repo Recipes.Repo
  end

  @ids [:limit_transfer_id, :check_transfer_id, :void_transfer_id, :reset_transfer_id]

  attributes do
    # The id of the payment Transfer.
    tigerbeetle_id :id, primary_key?: true

    for name <- @ids do
      tigerbeetle_id name
    end

    attribute :ledger, :integer, allow_nil?: false, public?: true
    attribute :amount, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
    attribute :limit, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
  end

  relationships do
    belongs_to :source_account, Recipes.Account,
      attribute_type: AshTigerBeetle.Type.ID,
      attribute_public?: true,
      allow_nil?: false

    belongs_to :destination_account, Recipes.Account,
      attribute_type: AshTigerBeetle.Type.ID,
      attribute_public?: true,
      allow_nil?: false

    belongs_to :control_account, Recipes.Account,
      attribute_type: AshTigerBeetle.Type.ID,
      attribute_public?: true,
      allow_nil?: false

    belongs_to :operator_account, Recipes.Account,
      attribute_type: AshTigerBeetle.Type.ID,
      attribute_public?: true,
      allow_nil?: false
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

  # The five Transfers share ledger and code, so they come from defaults.
  # The void takes them too: TigerBeetle accepts a void whose ledger and code equal the
  # pending Transfer's.
  @defaults [ledger: {:attribute, :ledger}, code: 1]

  @credit_side [
    [
      id: {:attribute, :id},
      debit_account_id: {:attribute, :source_account_id},
      credit_account_id: {:attribute, :destination_account_id},
      amount: @amount,
      flags: [:linked]
    ],
    [
      id: {:attribute, :limit_transfer_id},
      debit_account_id: {:attribute, :control_account_id},
      credit_account_id: {:attribute, :operator_account_id},
      amount: @limit,
      flags: [:linked]
    ],
    [
      id: {:attribute, :check_transfer_id},
      debit_account_id: {:attribute, :destination_account_id},
      credit_account_id: {:attribute, :control_account_id},
      amount: @amount_max,
      flags: [:linked, :balancing_debit, :pending]
    ],
    [
      id: {:attribute, :void_transfer_id},
      pending_id: {:attribute, :check_transfer_id},
      amount: 0,
      flags: [:linked, :void_pending_transfer]
    ],
    [
      id: {:attribute, :reset_transfer_id},
      debit_account_id: {:attribute, :operator_account_id},
      credit_account_id: {:attribute, :control_account_id},
      amount: @limit
    ]
  ]

  @debit_side [
    [
      id: {:attribute, :id},
      debit_account_id: {:attribute, :destination_account_id},
      credit_account_id: {:attribute, :source_account_id},
      amount: @amount,
      flags: [:linked]
    ],
    [
      id: {:attribute, :limit_transfer_id},
      debit_account_id: {:attribute, :operator_account_id},
      credit_account_id: {:attribute, :control_account_id},
      amount: @limit,
      flags: [:linked]
    ],
    [
      id: {:attribute, :check_transfer_id},
      debit_account_id: {:attribute, :control_account_id},
      credit_account_id: {:attribute, :destination_account_id},
      amount: @amount_max,
      flags: [:linked, :balancing_credit, :pending]
    ],
    [
      id: {:attribute, :void_transfer_id},
      pending_id: {:attribute, :check_transfer_id},
      amount: 0,
      flags: [:linked, :void_pending_transfer]
    ],
    [
      id: {:attribute, :reset_transfer_id},
      debit_account_id: {:attribute, :control_account_id},
      credit_account_id: {:attribute, :operator_account_id},
      amount: @limit
    ]
  ]

  actions do
    defaults [:read]
    default_accept @accept

    create :pay_to_credit_balance do
      change create_transfers(transfers: @credit_side, defaults: @defaults)
    end

    create :pay_to_debit_balance do
      change create_transfers(transfers: @debit_side, defaults: @defaults)
    end
  end
end
