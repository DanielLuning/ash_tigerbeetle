defmodule Recipes.AccountClosing do
  @moduledoc """
  Recipe: close an Account (<https://docs.tigerbeetle.com/coding/recipes/close-account/>).

  One row for each closing. Two linked Transfers: a balancing Transfer with `AMOUNT_MAX`
  moves the Account's net balance to a control Account, without a lookup of the balance
  first; a pending closing Transfer of 0 closes the Account. The row's id is the id of the
  closing Transfer, so `:reopen` voids it and the Account takes Transfers again. The net
  balance stays at the control Account.

  `:close_credit_balance` is for an Account with a credit balance
  (`debits_must_not_exceed_credits`); `:close_debit_balance` for one with a debit balance
  (`credits_must_not_exceed_debits`).
  """
  use Ash.Resource,
    domain: Recipes,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource]

  postgres do
    table "account_closings"
    repo Recipes.Repo
  end

  attributes do
    # The id of the pending closing Transfer.
    tigerbeetle_id :id, primary_key?: true

    tigerbeetle_id :balancing_transfer_id

    # The id of the void that opened the Account again.
    attribute :reopen_transfer_id, AshTigerBeetle.Type.ID, public?: true

    attribute :ledger, :integer, allow_nil?: false, public?: true
  end

  relationships do
    belongs_to :account, Recipes.Account,
      attribute_type: AshTigerBeetle.Type.ID,
      attribute_public?: true,
      allow_nil?: false

    belongs_to :control_account, Recipes.Account,
      attribute_type: AshTigerBeetle.Type.ID,
      attribute_public?: true,
      allow_nil?: false
  end

  @accept [:id, :balancing_transfer_id, :account_id, :control_account_id, :ledger]
  @amount_max AshTigerBeetle.Type.Amount.amount_max()

  actions do
    defaults [:read]
    default_accept @accept

    create :close_credit_balance do
      change create_transfers(
               defaults: [ledger: {:attribute, :ledger}, code: 1],
               transfers: [
                 [
                   id: {:attribute, :balancing_transfer_id},
                   debit_account_id: {:attribute, :account_id},
                   credit_account_id: {:attribute, :control_account_id},
                   amount: @amount_max,
                   flags: [:linked, :balancing_debit]
                 ],
                 [
                   id: {:attribute, :id},
                   debit_account_id: {:attribute, :account_id},
                   credit_account_id: {:attribute, :control_account_id},
                   amount: 0,
                   flags: [:pending, :closing_debit]
                 ]
               ]
             )
    end

    create :close_debit_balance do
      change create_transfers(
               defaults: [ledger: {:attribute, :ledger}, code: 1],
               transfers: [
                 [
                   id: {:attribute, :balancing_transfer_id},
                   debit_account_id: {:attribute, :control_account_id},
                   credit_account_id: {:attribute, :account_id},
                   amount: @amount_max,
                   flags: [:linked, :balancing_credit]
                 ],
                 [
                   id: {:attribute, :id},
                   debit_account_id: {:attribute, :control_account_id},
                   credit_account_id: {:attribute, :account_id},
                   amount: 0,
                   flags: [:pending, :closing_credit]
                 ]
               ]
             )
    end

    update :reopen do
      # An action's accept replaces default_accept.
      accept [:reopen_transfer_id]
      require_attributes [:reopen_transfer_id]

      change create_transfers(
               transfers: [
                 [
                   id: {:attribute, :reopen_transfer_id},
                   pending_id: {:attribute, :id},
                   amount: 0,
                   flags: [:void_pending_transfer]
                 ]
               ]
             )
    end
  end
end
