defmodule Recipes.Order do
  @moduledoc """
  Recipe: correcting Transfers
  (<https://docs.tigerbeetle.com/coding/recipes/correcting-transfers/>).

  Transfers are immutable, so a correction adds Transfers. One row for each order: `:place`
  sends the payment from the payer to the payee and the fee to the fee Account, linked;
  `:correct` sends the corrections back from the payee and the fee Account, linked, and
  can run again for a correction of a correction. Every Transfer carries the order's id in
  `user_data_128`, so the order's whole history shares one value. Codes: 600 the payment,
  9000 the fee, 10000 a correction (the recipe's example values).

  The row keeps the corrected amounts with `atomic_update`, in the database.
  """
  use Ash.Resource,
    domain: Recipes,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource]

  postgres do
    table "orders"
    repo Recipes.Repo
  end

  attributes do
    # The order's id: the id of the payment Transfer, and user_data_128 of every Transfer.
    tigerbeetle_id :id, primary_key?: true

    tigerbeetle_id :fee_transfer_id

    attribute :ledger, :integer, allow_nil?: false, public?: true
    attribute :amount, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
    attribute :fee, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
  end

  relationships do
    belongs_to :payer_account, Recipes.Account,
      attribute_type: AshTigerBeetle.Type.ID,
      attribute_public?: true,
      allow_nil?: false

    belongs_to :payee_account, Recipes.Account,
      attribute_type: AshTigerBeetle.Type.ID,
      attribute_public?: true,
      allow_nil?: false

    belongs_to :fee_account, Recipes.Account,
      attribute_type: AshTigerBeetle.Type.ID,
      attribute_public?: true,
      allow_nil?: false
  end

  @payment 600
  @fee 9000
  @correction 10_000

  actions do
    defaults [:read]

    create :place do
      accept [
        :id,
        :fee_transfer_id,
        :payer_account_id,
        :payee_account_id,
        :fee_account_id,
        :ledger,
        :amount,
        :fee
      ]

      change create_transfers(
               defaults: [ledger: {:attribute, :ledger}, user_data_128: {:attribute, :id}],
               transfers: [
                 [
                   id: {:attribute, :id},
                   debit_account_id: {:attribute, :payer_account_id},
                   credit_account_id: {:attribute, :payee_account_id},
                   amount: {:attribute, :amount},
                   code: @payment,
                   flags: [:linked]
                 ],
                 [
                   id: {:attribute, :fee_transfer_id},
                   debit_account_id: {:attribute, :payer_account_id},
                   credit_account_id: {:attribute, :fee_account_id},
                   amount: {:attribute, :fee},
                   code: @fee
                 ]
               ]
             )
    end

    update :correct do
      argument :amount_transfer_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :fee_transfer_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :amount_correction, AshTigerBeetle.Type.Amount, allow_nil?: false
      argument :fee_correction, AshTigerBeetle.Type.Amount, allow_nil?: false

      change atomic_update(:amount, expr(amount - ^arg(:amount_correction)))
      change atomic_update(:fee, expr(fee - ^arg(:fee_correction)))

      change create_transfers(
               defaults: [ledger: {:attribute, :ledger}, user_data_128: {:attribute, :id}],
               transfers: [
                 [
                   id: {:argument, :amount_transfer_id},
                   debit_account_id: {:attribute, :payee_account_id},
                   credit_account_id: {:attribute, :payer_account_id},
                   amount: {:argument, :amount_correction},
                   code: @correction,
                   flags: [:linked]
                 ],
                 [
                   id: {:argument, :fee_transfer_id},
                   debit_account_id: {:attribute, :fee_account_id},
                   credit_account_id: {:attribute, :payer_account_id},
                   amount: {:argument, :fee_correction},
                   code: @correction
                 ]
               ]
             )
    end
  end
end
