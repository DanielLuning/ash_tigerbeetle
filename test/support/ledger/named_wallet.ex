defmodule AshTigerBeetle.Test.Ledger.NamedWallet do
  @moduledoc false
  # A row whose changes use the name types: a name in a spec (`integer!/1` runs when the
  # resource compiles), an attribute that holds a ledger name, and an argument that holds one.
  use Ash.Resource,
    domain: AshTigerBeetle.Test.Ledger,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource]

  alias AshTigerBeetle.Test.Names

  postgres do
    table "named_wallets"
    repo AshTigerBeetle.Test.Repo
  end

  attributes do
    tigerbeetle_id :id, primary_key?: true
    tigerbeetle_id :account_id

    attribute :ledger, Names.Ledger, allow_nil?: false, public?: true
    attribute :deposit, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
  end

  actions do
    defaults [:read]

    # The ledger is an attribute that holds a name, and the codes are names in the spec.
    create :open do
      accept [:ledger, :deposit]
      argument :from_account_id, AshTigerBeetle.Type.ID, allow_nil?: false

      change create_accounts(
               accounts: [
                 [
                   id: {:attribute, :account_id},
                   ledger: {:attribute, :ledger},
                   code: Names.AccountCode.integer!(:customer)
                 ]
               ]
             )

      change create_transfers(
               transfers: [
                 [
                   id: {:attribute, :id},
                   debit_account_id: {:argument, :from_account_id},
                   credit_account_id: {:attribute, :account_id},
                   amount: {:attribute, :deposit}
                 ]
               ],
               defaults: [
                 ledger: {:attribute, :ledger},
                 code: Names.TransferCode.integer!(:deposit)
               ]
             )
    end

    # The ledger is a name in the spec too.
    create :open_eur do
      accept [:deposit]
      argument :from_account_id, AshTigerBeetle.Type.ID, allow_nil?: false

      change set_attribute(:ledger, :eur)

      change create_accounts(
               accounts: [
                 [
                   id: {:attribute, :account_id},
                   ledger: Names.Ledger.integer!(:eur),
                   code: Names.AccountCode.integer!(:liquidity)
                 ]
               ]
             )

      change create_transfers(
               transfers: [
                 [
                   id: {:attribute, :id},
                   debit_account_id: {:argument, :from_account_id},
                   credit_account_id: {:attribute, :account_id},
                   amount: {:attribute, :deposit},
                   ledger: Names.Ledger.integer!(:eur),
                   code: Names.TransferCode.integer!(:withdrawal)
                 ]
               ]
             )
    end

    # The ledger is an argument that holds a name.
    create :open_in do
      accept [:deposit]
      argument :currency, Names.Ledger, allow_nil?: false
      argument :from_account_id, AshTigerBeetle.Type.ID, allow_nil?: false

      change set_attribute(:ledger, arg(:currency))

      change create_accounts(
               accounts: [
                 [
                   id: {:attribute, :account_id},
                   ledger: {:argument, :currency},
                   code: Names.AccountCode.integer!(:customer)
                 ]
               ]
             )

      change create_transfers(
               transfers: [
                 [
                   id: {:attribute, :id},
                   debit_account_id: {:argument, :from_account_id},
                   credit_account_id: {:attribute, :account_id},
                   amount: {:attribute, :deposit},
                   ledger: {:argument, :currency},
                   code: Names.TransferCode.integer!(:deposit)
                 ]
               ]
             )
    end
  end
end
