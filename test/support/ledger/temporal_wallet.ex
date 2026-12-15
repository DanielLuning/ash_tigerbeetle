defmodule AshTigerBeetle.Test.Ledger.TemporalWallet do
  @moduledoc false
  # A temporal resource: every row is valid for a period, and a write takes effect as of an
  # instant. The two changes let a write at now through and refuse a write with an `as_of`
  # of its own.
  use Ash.Resource,
    domain: AshTigerBeetle.Test.Ledger,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource]

  postgres do
    table "temporal_wallets"
    repo AshTigerBeetle.Test.Repo
  end

  temporal do
    strategy :context
    attribute :valid_at
  end

  attributes do
    tigerbeetle_id :id, primary_key?: true
    tigerbeetle_id :account_id
    attribute :ledger, :integer, allow_nil?: false, public?: true
    attribute :note, :string, public?: true
  end

  calculations do
    calculate :account, AshTigerBeetle.Account, lookup_account(account_id: :account_id),
      public?: true
  end

  actions do
    defaults [:read]

    create :open do
      accept [:ledger]
      argument :from_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :amount, :integer, allow_nil?: false

      change create_accounts(
               accounts: [
                 [id: {:attribute, :account_id}, ledger: {:attribute, :ledger}, code: 10]
               ]
             )

      change create_transfers(
               transfers: [
                 [
                   id: {:attribute, :id},
                   debit_account_id: {:argument, :from_account_id},
                   credit_account_id: {:attribute, :account_id},
                   amount: {:argument, :amount},
                   ledger: {:attribute, :ledger},
                   code: 1
                 ]
               ]
             )
    end

    # Not atomic: Ash calls change/3.
    update :pay do
      require_atomic? false
      accept [:note]
      argument :transfer_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :to_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :amount, :integer, allow_nil?: false

      change create_transfers(
               transfers: [
                 [
                   id: {:argument, :transfer_id},
                   debit_account_id: {:attribute, :account_id},
                   credit_account_id: {:argument, :to_account_id},
                   amount: {:argument, :amount},
                   ledger: {:attribute, :ledger},
                   code: 1
                 ]
               ]
             )
    end

    # Atomic: Ash calls atomic/3.
    update :pay_atomic do
      accept [:note]
      argument :transfer_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :to_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :amount, :integer, allow_nil?: false

      change create_transfers(
               transfers: [
                 [
                   id: {:argument, :transfer_id},
                   debit_account_id: {:attribute, :account_id},
                   credit_account_id: {:argument, :to_account_id},
                   amount: {:argument, :amount},
                   ledger: {:attribute, :ledger},
                   code: 1
                 ]
               ]
             )
    end
  end
end
