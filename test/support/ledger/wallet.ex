defmodule AshTigerBeetle.Test.Ledger.Wallet do
  @moduledoc false
  # The tracer bullet resource: one create action writes the row, creates its Account and
  # moves a deposit into it with one Transfer.
  use Ash.Resource,
    domain: AshTigerBeetle.Test.Ledger,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource]

  postgres do
    table "wallets"
    repo AshTigerBeetle.Test.Repo
  end

  attributes do
    tigerbeetle_id :id, primary_key?: true

    tigerbeetle_id :account_id

    attribute :ledger, :integer, allow_nil?: false, public?: true
    attribute :deposit, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true

    # The ledger is immutable, so a row is closed by an update, not deleted.
    attribute :closed, :boolean, allow_nil?: false, default: false, public?: true
  end

  relationships do
    belongs_to :holder, AshTigerBeetle.Test.Ledger.Holder,
      attribute_writable?: true,
      public?: true
  end

  calculations do
    calculate :account, AshTigerBeetle.Account, lookup_account(account_id: :account_id),
      public?: true

    calculate :credits_posted, AshTigerBeetle.Type.Amount, expr(account[:credits_posted]),
      public?: true,
      filterable?: false,
      sortable?: false

    calculate :spendable,
              :integer,
              expr(account[:credits_posted] - account[:debits_posted] - account[:debits_pending]),
              public?: true,
              filterable?: false,
              sortable?: false
  end

  actions do
    defaults [:read]

    # The read action of an aggregate: only the Wallets that are not closed.
    read :open_wallets do
      filter expr(closed == false)
    end

    create :open do
      accept [:ledger, :deposit]
      argument :from_account_id, AshTigerBeetle.Type.ID, allow_nil?: false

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
                   amount: {:attribute, :deposit},
                   ledger: {:attribute, :ledger},
                   code: 1,
                   user_data_64: 42
                 ]
               ]
             )
    end

    # Every field source and a flag list, on Accounts.
    # A pending Transfer with a static flag list and more Transfer fields.
    create :hold do
      accept [:ledger, :deposit]
      argument :from_account_id, AshTigerBeetle.Type.ID, allow_nil?: false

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
                   amount: {:attribute, :deposit},
                   ledger: {:attribute, :ledger},
                   code: 2,
                   flags: [:pending],
                   timeout: 3600,
                   user_data_128: {:attribute, :account_id},
                   user_data_32: 5
                 ]
               ]
             )
    end

    create :open_with_sources do
      accept [:ledger, :deposit]
      argument :code, :integer, allow_nil?: false
      argument :flags, {:array, :atom}, default: []

      change create_accounts(
               accounts: [
                 [
                   id: {:attribute, :account_id},
                   ledger: {:attribute, :ledger},
                   code: {:argument, :code},
                   flags: {:argument, :flags},
                   user_data_128: {:attribute, :id},
                   user_data_64: &__MODULE__.deposit_times_two/2,
                   user_data_32: 7
                 ]
               ]
             )
    end

    # The Transfers come from a list argument of typed structs.
    create :fund_many do
      accept [:ledger, :deposit]
      argument :transfers, {:array, AshTigerBeetle.Transfer}

      change create_transfers(transfers: {:argument, :transfers})
    end

    # The amount comes from an optional argument; nil must be an error, not 0.
    create :move_argument_amount do
      accept [:ledger, :deposit]
      argument :amount, AshTigerBeetle.Type.Amount
      argument :from_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :to_account_id, AshTigerBeetle.Type.ID, allow_nil?: false

      change create_transfers(
               transfers: [
                 [
                   id: {:attribute, :id},
                   debit_account_id: {:argument, :from_account_id},
                   credit_account_id: {:argument, :to_account_id},
                   amount: {:argument, :amount},
                   ledger: {:attribute, :ledger},
                   code: 1
                 ]
               ]
             )
    end

    # The generic building blocks: no row, one request.
    action :create_transfers, {:array, AshTigerBeetle.CreateTransferResult} do
      argument :transfers, {:array, AshTigerBeetle.Transfer}
      run AshTigerBeetle.Actions.CreateTransfers
    end

    action :create_accounts, {:array, AshTigerBeetle.CreateAccountResult} do
      argument :accounts, {:array, AshTigerBeetle.Account}
      run AshTigerBeetle.Actions.CreateAccounts
    end

    # The read actions, with every argument they take.
    action :lookup_accounts, {:array, AshTigerBeetle.Account} do
      argument :ids, {:array, AshTigerBeetle.Type.ID}, allow_nil?: false
      run AshTigerBeetle.Actions.LookupAccounts
    end

    action :lookup_transfers, {:array, AshTigerBeetle.Transfer} do
      argument :ids, {:array, AshTigerBeetle.Type.ID}, allow_nil?: false
      run AshTigerBeetle.Actions.LookupTransfers
    end

    action :account_transfers, {:array, AshTigerBeetle.Transfer} do
      argument :account_id, AshTigerBeetle.Type.ID
      argument :user_data_128, AshTigerBeetle.Type.ID
      argument :user_data_64, :integer
      argument :user_data_32, :integer
      argument :code, :integer
      argument :timestamp_min, :integer
      argument :timestamp_max, :integer
      argument :limit, :integer, default: 100
      argument :flags, {:array, :atom}, default: [:debits, :credits]
      run AshTigerBeetle.Actions.GetAccountTransfers
    end

    # The same read with a typed code and a flags enum.
    action :typed_transfers, {:array, AshTigerBeetle.Transfer} do
      argument :account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :code, AshTigerBeetle.Test.Ledger.TransferCode
      argument :limit, :integer, default: 100
      argument :flags, {:array, AshTigerBeetle.Test.Ledger.FilterFlag}, default: [:debits]
      run AshTigerBeetle.Actions.GetAccountTransfers
    end

    # An argument of the app's own: a preparation sets account_id from the wallet row.
    action :wallet_transfers, {:array, AshTigerBeetle.Transfer} do
      argument :wallet_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :account_id, AshTigerBeetle.Type.ID
      argument :limit, :integer, default: 100
      argument :flags, {:array, :atom}, default: [:debits, :credits]

      prepare fn input, _context ->
        wallet = Ash.get!(__MODULE__, Ash.ActionInput.get_argument(input, :wallet_id))
        Ash.ActionInput.set_argument(input, :account_id, wallet.account_id)
      end

      run AshTigerBeetle.Actions.GetAccountTransfers
    end

    action :balance_history, {:array, AshTigerBeetle.AccountBalance} do
      argument :account_id, AshTigerBeetle.Type.ID
      argument :code, :integer
      argument :timestamp_min, :integer
      argument :limit, :integer, default: 100
      argument :flags, {:array, :atom}, default: [:debits, :credits]
      run AshTigerBeetle.Actions.GetAccountBalances
    end

    action :balance_poll, {:array, AshTigerBeetle.AccountBalance} do
      argument :account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :limit, :integer, default: 100
      argument :flags, {:array, :atom}, default: [:debits, :credits]
      run {AshTigerBeetle.Actions.GetAccountBalances, check_empty: false}
    end

    action :find_accounts, {:array, AshTigerBeetle.Account} do
      argument :user_data_128, AshTigerBeetle.Type.ID
      argument :user_data_64, :integer
      argument :user_data_32, :integer
      argument :ledger, :integer
      argument :code, :integer
      argument :timestamp_min, :integer
      argument :timestamp_max, :integer
      argument :limit, :integer, default: 100
      argument :flags, {:array, :atom}
      run AshTigerBeetle.Actions.QueryAccounts
    end

    action :find_transfers, {:array, AshTigerBeetle.Transfer} do
      argument :user_data_128, AshTigerBeetle.Type.ID
      argument :user_data_64, :integer
      argument :user_data_32, :integer
      argument :ledger, :integer
      argument :code, :integer
      argument :timestamp_min, :integer
      argument :timestamp_max, :integer
      argument :limit, :integer, default: 100
      argument :flags, {:array, :atom}
      run AshTigerBeetle.Actions.QueryTransfers
    end

    action :create_payouts, {:array, AshTigerBeetle.CreateTransferResult} do
      argument :payouts, {:array, AshTigerBeetle.Transfer}
      run {AshTigerBeetle.Actions.CreateTransfers, argument: :payouts}
    end

    # Update actions, on the atomic path.
    update :top_up do
      argument :transfer_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :from_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :amount, AshTigerBeetle.Type.Amount, allow_nil?: false
      change atomic_update(:deposit, expr(deposit + ^arg(:amount)))

      change create_transfers(
               transfers: [
                 [
                   id: {:argument, :transfer_id},
                   debit_account_id: {:argument, :from_account_id},
                   credit_account_id: {:attribute, :account_id},
                   amount: {:argument, :amount},
                   ledger: {:attribute, :ledger},
                   code: 3,
                   # Read after the write: the new deposit.
                   user_data_64: {:attribute, :deposit}
                 ]
               ]
             )
    end

    update :add_account do
      argument :new_account_id, AshTigerBeetle.Type.ID, allow_nil?: false

      change create_accounts(
               accounts: [
                 [id: {:argument, :new_account_id}, ledger: {:attribute, :ledger}, code: 11]
               ]
             )
    end

    # A close is an update that marks the row closed; a destroy action
    # cannot hold the AshTigerBeetle changes.
    update :close do
      argument :transfer_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :to_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      change set_attribute(:closed, true)

      change create_transfers(
               transfers: [
                 [
                   id: {:argument, :transfer_id},
                   debit_account_id: {:attribute, :account_id},
                   credit_account_id: {:argument, :to_account_id},
                   amount: {:attribute, :deposit},
                   ledger: {:attribute, :ledger},
                   code: 4
                 ]
               ]
             )
    end

    # Post or void the hold of :hold (its Transfer id is the row id). Accounts, ledger
    # and code stay 0, so TigerBeetle takes them from the pending Transfer.
    update :post_hold do
      argument :post_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :amount, AshTigerBeetle.Type.Amount, allow_nil?: false

      change create_transfers(
               transfers: [
                 [
                   id: {:argument, :post_id},
                   pending_id: {:attribute, :id},
                   amount: {:argument, :amount},
                   flags: [:post_pending_transfer]
                 ]
               ]
             )
    end

    update :void_hold do
      argument :void_id, AshTigerBeetle.Type.ID, allow_nil?: false

      change create_transfers(
               transfers: [
                 [
                   id: {:argument, :void_id},
                   pending_id: {:attribute, :id},
                   amount: 0,
                   flags: [:void_pending_transfer]
                 ]
               ]
             )
    end

    # A list that is not one chain is refused on every path. A list argument on an update
    # action (the atomic path), and two static Transfers whose flags come from an argument or
    # from a function (known before the write, or only in the after_action hook).
    update :fund_more do
      argument :transfers, {:array, AshTigerBeetle.Transfer}

      change create_transfers(transfers: {:argument, :transfers})
    end

    create :pair_with_flag_argument do
      accept [:ledger, :deposit]
      argument :first_flags, {:array, :atom}, default: []
      argument :ids, {:array, AshTigerBeetle.Type.ID}, allow_nil?: false
      argument :from_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :to_account_id, AshTigerBeetle.Type.ID, allow_nil?: false

      change create_transfers(
               transfers: [
                 [
                   id: &__MODULE__.first_id/2,
                   debit_account_id: {:argument, :from_account_id},
                   credit_account_id: {:argument, :to_account_id},
                   amount: 1,
                   ledger: {:attribute, :ledger},
                   code: 1,
                   flags: {:argument, :first_flags}
                 ],
                 [
                   id: &__MODULE__.second_id/2,
                   debit_account_id: {:argument, :from_account_id},
                   credit_account_id: {:argument, :to_account_id},
                   amount: 1,
                   ledger: {:attribute, :ledger},
                   code: 1
                 ]
               ]
             )
    end

    create :pair_with_flag_function do
      accept [:ledger, :deposit]
      argument :first_flags, {:array, :atom}, default: []
      argument :ids, {:array, AshTigerBeetle.Type.ID}, allow_nil?: false
      argument :from_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :to_account_id, AshTigerBeetle.Type.ID, allow_nil?: false

      change create_transfers(
               transfers: [
                 [
                   id: &__MODULE__.first_id/2,
                   debit_account_id: {:argument, :from_account_id},
                   credit_account_id: {:argument, :to_account_id},
                   amount: 1,
                   ledger: {:attribute, :ledger},
                   code: 1,
                   flags: &__MODULE__.first_flags/2
                 ],
                 [
                   id: &__MODULE__.second_id/2,
                   debit_account_id: {:argument, :from_account_id},
                   credit_account_id: {:argument, :to_account_id},
                   amount: 1,
                   ledger: {:attribute, :ledger},
                   code: 1
                 ]
               ]
             )
    end

    # The Accounts come from a list argument of typed structs.
    create :open_accounts do
      accept [:ledger, :deposit]
      argument :accounts, {:array, AshTigerBeetle.Account}

      change create_accounts(accounts: {:argument, :accounts})
    end
  end

  def deposit_times_two(_changeset, record), do: record.deposit * 2

  def first_id(changeset, _record), do: Enum.at(Ash.Changeset.get_argument(changeset, :ids), 0)
  def second_id(changeset, _record), do: Enum.at(Ash.Changeset.get_argument(changeset, :ids), 1)
  def first_flags(changeset, _record), do: Ash.Changeset.get_argument(changeset, :first_flags)
end
