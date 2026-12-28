defmodule AshTigerBeetle.Test.Ledger.TenantWallet do
  @moduledoc false
  # A multitenant resource (the attribute strategy) with a tenant check. The building blocks
  # are the ones of Wallet: a create with an Account and a Transfer, an update on the atomic
  # path, a post and a void that leave ledger and code at 0, and the generic actions.
  use Ash.Resource,
    domain: AshTigerBeetle.Test.Ledger,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource]

  postgres do
    table "tenant_wallets"
    repo AshTigerBeetle.Test.Repo
  end

  tigerbeetle do
    tenant_check AshTigerBeetle.Test.Ledger.TenantLedgers
  end

  multitenancy do
    strategy :attribute
    attribute :org_id
  end

  attributes do
    tigerbeetle_id :id, primary_key?: true
    tigerbeetle_id :account_id

    # Ash sets it from the tenant. It can be nil for an action that allows a call with no
    # tenant (`:open_global`).
    attribute :org_id, :string, public?: true
    attribute :ledger, :integer, allow_nil?: false, public?: true
    attribute :deposit, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
  end

  relationships do
    # Every row of the table. A read of a related resource adds the tenant filter, so the
    # rows are those of the tenant of the query, unless an aggregate bypasses the tenant.
    has_many :all_wallets, __MODULE__, no_attributes?: true
  end

  aggregates do
    # The credits of the rows of the tenant, and of the rows of every tenant.
    tigerbeetle_sum :tenant_credits, :all_wallets, :credits_posted,
      type: AshTigerBeetle.Type.Amount,
      default: 0

    tigerbeetle_sum :all_credits, :all_wallets, :credits_posted,
      type: AshTigerBeetle.Type.Amount,
      default: 0,
      multitenancy: :bypass
  end

  calculations do
    # The Account of the row, read from TigerBeetle: the tenant check runs on what it reads.
    calculate :account, AshTigerBeetle.Account, lookup_account(account_id: :account_id),
      public?: true

    # The same Account calculation with Ash's `multitenancy :bypass`: Ash marks only the
    # calculation's own context, and the tenant check still runs.
    calculate :bypass_account, AshTigerBeetle.Account, lookup_account(account_id: :account_id),
      public?: true,
      multitenancy: :bypass

    calculate :credits_posted, AshTigerBeetle.Type.Amount, expr(account[:credits_posted]),
      public?: true,
      filterable?: false,
      sortable?: false
  end

  actions do
    defaults [:read]

    # Ash reads every tenant, also in the reads of the loads: the tenant check does not run.
    read :every_tenant_all do
      multitenancy :bypass_all
    end

    # Ash reads every tenant for the rows only: the tenant check runs.
    read :every_tenant do
      multitenancy :bypass
    end

    # The read actions, in their short form: the tenant check runs on what each one reads.
    tigerbeetle_lookup_accounts :lookup_accounts
    tigerbeetle_lookup_transfers :lookup_transfers
    tigerbeetle_get_account_transfers :account_transfers
    tigerbeetle_get_account_balances :account_balances
    tigerbeetle_get_account_balances :balance_poll, check_empty: false
    tigerbeetle_query_accounts :query_accounts
    tigerbeetle_query_transfers :query_transfers

    # An Account change and a Transfer change in one action: two calls of the check.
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
                   code: 1
                 ]
               ]
             )
    end

    create :open_account do
      accept [:ledger, :deposit]

      change create_accounts(
               accounts: [
                 [id: {:attribute, :account_id}, ledger: {:attribute, :ledger}, code: 10]
               ]
             )
    end

    # The Account and the Transfer are on two ledgers, to see that each change calls the
    # check for itself: the Account is stored when the check of the Transfer refuses.
    create :open_on_two_ledgers do
      accept [:id, :account_id, :ledger, :deposit]
      argument :transfer_ledger, :integer, allow_nil?: false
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
                   ledger: {:argument, :transfer_ledger},
                   code: 1
                 ]
               ]
             )
    end

    # Ash allows a call with no tenant. The check still runs, and gets nil.
    create :open_global do
      multitenancy :allow_global
      accept [:ledger, :deposit]

      change create_accounts(
               accounts: [
                 [id: {:attribute, :account_id}, ledger: {:attribute, :ledger}, code: 10]
               ]
             )
    end

    # A pending Transfer, to post or to void. The credit Account must exist: the caller gives
    # its id.
    create :hold do
      accept [:account_id, :ledger, :deposit]
      argument :from_account_id, AshTigerBeetle.Type.ID, allow_nil?: false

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
                   timeout: 3600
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

    # The atomic path.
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
                   code: 3
                 ]
               ]
             )
    end

    # Post the hold of :hold with ledger and code 0: TigerBeetle takes them from the pending
    # Transfer, and the tenant check refuses it.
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

    # The same post with the ledger and the code of the pending Transfer.
    update :post_hold_explicit do
      argument :post_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :amount, AshTigerBeetle.Type.Amount, allow_nil?: false

      change create_transfers(
               transfers: [
                 [
                   id: {:argument, :post_id},
                   pending_id: {:attribute, :id},
                   amount: {:argument, :amount},
                   ledger: {:attribute, :ledger},
                   code: 2,
                   flags: [:post_pending_transfer]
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
  end
end
