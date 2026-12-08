defmodule Recipes.ConditionalPayment do
  @moduledoc """
  Recipe: balance-conditional Transfers
  (<https://docs.tigerbeetle.com/coding/recipes/balance-conditional-transfers/>).

  One row for each payment that goes through only when the source Account holds at least
  the threshold. Three linked Transfers: a pending Transfer of the threshold to a control
  Account (the source Account's limit refuses it when the balance is too low), a void of
  that pending Transfer, and the payment itself. The check and the payment are atomic; a
  lookup of the balance before the payment would not be.

  `:pay_from_credit_balance` is for a source Account with a credit balance
  (`debits_must_not_exceed_credits`); `:pay_from_debit_balance` for one with a debit
  balance (`credits_must_not_exceed_debits`).
  """
  use Ash.Resource,
    domain: Recipes,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource]

  postgres do
    table "conditional_payments"
    repo Recipes.Repo
  end

  attributes do
    # The id of the payment Transfer.
    tigerbeetle_id :id, primary_key?: true

    tigerbeetle_id :check_transfer_id
    tigerbeetle_id :void_transfer_id

    attribute :ledger, :integer, allow_nil?: false, public?: true
    attribute :threshold, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
    attribute :amount, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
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
  end

  @accept [
    :id,
    :check_transfer_id,
    :void_transfer_id,
    :source_account_id,
    :destination_account_id,
    :control_account_id,
    :ledger,
    :threshold,
    :amount
  ]

  # The void takes ledger and code from defaults too: TigerBeetle accepts a void whose
  # ledger and code equal the pending Transfer's.
  @void [
    id: {:attribute, :void_transfer_id},
    pending_id: {:attribute, :check_transfer_id},
    amount: 0,
    flags: [:linked, :void_pending_transfer]
  ]

  actions do
    defaults [:read]
    default_accept @accept

    create :pay_from_credit_balance do
      change create_transfers(
               defaults: [ledger: {:attribute, :ledger}, code: 1],
               transfers: [
                 [
                   id: {:attribute, :check_transfer_id},
                   debit_account_id: {:attribute, :source_account_id},
                   credit_account_id: {:attribute, :control_account_id},
                   amount: {:attribute, :threshold},
                   flags: [:linked, :pending]
                 ],
                 @void,
                 [
                   id: {:attribute, :id},
                   debit_account_id: {:attribute, :source_account_id},
                   credit_account_id: {:attribute, :destination_account_id},
                   amount: {:attribute, :amount}
                 ]
               ]
             )
    end

    create :pay_from_debit_balance do
      change create_transfers(
               defaults: [ledger: {:attribute, :ledger}, code: 1],
               transfers: [
                 [
                   id: {:attribute, :check_transfer_id},
                   debit_account_id: {:attribute, :control_account_id},
                   credit_account_id: {:attribute, :source_account_id},
                   amount: {:attribute, :threshold},
                   flags: [:linked, :pending]
                 ],
                 @void,
                 [
                   id: {:attribute, :id},
                   debit_account_id: {:attribute, :destination_account_id},
                   credit_account_id: {:attribute, :source_account_id},
                   amount: {:attribute, :amount}
                 ]
               ]
             )
    end
  end
end
