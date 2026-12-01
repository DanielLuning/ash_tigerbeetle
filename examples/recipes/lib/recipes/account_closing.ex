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
    attribute :id, AshTigerBeetle.Type.ID,
      primary_key?: true,
      allow_nil?: false,
      default: &AshTigerBeetle.ID.generate/0,
      public?: true

    attribute :balancing_transfer_id, AshTigerBeetle.Type.ID,
      allow_nil?: false,
      default: &AshTigerBeetle.ID.generate/0,
      public?: true

    # The id of the void that opened the Account again.
    attribute :reopen_transfer_id, AshTigerBeetle.Type.ID, public?: true

    attribute :account_id, AshTigerBeetle.Type.ID, allow_nil?: false, public?: true
    attribute :control_account_id, AshTigerBeetle.Type.ID, allow_nil?: false, public?: true
    attribute :ledger, :integer, allow_nil?: false, public?: true
  end

  @accept [:id, :balancing_transfer_id, :account_id, :control_account_id, :ledger]
  @amount_max AshTigerBeetle.Type.Amount.amount_max()

  actions do
    defaults [:read]

    create :close_credit_balance do
      accept @accept

      change create_transfers(
               transfers: [
                 [
                   id: {:attribute, :balancing_transfer_id},
                   debit_account_id: {:attribute, :account_id},
                   credit_account_id: {:attribute, :control_account_id},
                   amount: @amount_max,
                   ledger: {:attribute, :ledger},
                   code: 1,
                   flags: [:linked, :balancing_debit]
                 ],
                 [
                   id: {:attribute, :id},
                   debit_account_id: {:attribute, :account_id},
                   credit_account_id: {:attribute, :control_account_id},
                   amount: 0,
                   ledger: {:attribute, :ledger},
                   code: 1,
                   flags: [:pending, :closing_debit]
                 ]
               ]
             )
    end

    create :close_debit_balance do
      accept @accept

      change create_transfers(
               transfers: [
                 [
                   id: {:attribute, :balancing_transfer_id},
                   debit_account_id: {:attribute, :control_account_id},
                   credit_account_id: {:attribute, :account_id},
                   amount: @amount_max,
                   ledger: {:attribute, :ledger},
                   code: 1,
                   flags: [:linked, :balancing_credit]
                 ],
                 [
                   id: {:attribute, :id},
                   debit_account_id: {:attribute, :control_account_id},
                   credit_account_id: {:attribute, :account_id},
                   amount: 0,
                   ledger: {:attribute, :ledger},
                   code: 1,
                   flags: [:pending, :closing_credit]
                 ]
               ]
             )
    end

    update :reopen do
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
