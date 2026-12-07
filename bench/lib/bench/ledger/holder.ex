defmodule Bench.Ledger.Holder do
  @moduledoc false
  # The read cases: rows that hold an Account id, the Account calculation with formulas over
  # it, and the read actions. Each has a twin without TigerBeetle, so a case can time the
  # same read with and without it.
  use Ash.Resource,
    domain: Bench.Ledger,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource]

  postgres do
    table "holders"
    repo Bench.Repo
  end

  attributes do
    tigerbeetle_id(:id, primary_key?: true)
    tigerbeetle_id(:account_id)
    # The rows of one case share a batch number; a case reads its own rows.
    attribute :batch, :integer, allow_nil?: false, public?: true
  end

  calculations do
    calculate :account, AshTigerBeetle.Account, lookup_account(account_id: :account_id)

    calculate :posted, :integer, expr(account[:credits_posted] - account[:debits_posted]),
      filterable?: false,
      sortable?: false

    calculate :pending, :integer, expr(account[:credits_pending] - account[:debits_pending]),
      filterable?: false,
      sortable?: false

    calculate :spendable,
              :integer,
              expr(account[:credits_posted] - account[:debits_posted] - account[:debits_pending]),
              filterable?: false,
              sortable?: false

    calculate :fake_account,
              AshTigerBeetle.Account,
              {Bench.Calculations.FakeAccount, account_id: :account_id},
              filterable?: false,
              sortable?: false

    calculate :fake_posted,
              :integer,
              expr(fake_account[:credits_posted] - fake_account[:debits_posted]),
              filterable?: false,
              sortable?: false

    calculate :fake_pending,
              :integer,
              expr(fake_account[:credits_pending] - fake_account[:debits_pending]),
              filterable?: false,
              sortable?: false

    calculate :fake_spendable,
              :integer,
              expr(
                fake_account[:credits_posted] - fake_account[:debits_posted] -
                  fake_account[:debits_pending]
              ),
              filterable?: false,
              sortable?: false
  end

  actions do
    defaults [:read]

    action :lookup_accounts, {:array, AshTigerBeetle.Account} do
      argument :ids, {:array, AshTigerBeetle.Type.ID}, allow_nil?: false
      run AshTigerBeetle.Actions.LookupAccounts
    end

    action :lookup_accounts_without, {:array, AshTigerBeetle.Account} do
      argument :ids, {:array, AshTigerBeetle.Type.ID}, allow_nil?: false
      run fn _input, _context -> {:ok, []} end
    end

    action :lookup_transfers, {:array, AshTigerBeetle.Transfer} do
      argument :ids, {:array, AshTigerBeetle.Type.ID}, allow_nil?: false
      run AshTigerBeetle.Actions.LookupTransfers
    end

    action :lookup_transfers_without, {:array, AshTigerBeetle.Transfer} do
      argument :ids, {:array, AshTigerBeetle.Type.ID}, allow_nil?: false
      run fn _input, _context -> {:ok, []} end
    end

    action :account_transfers, {:array, AshTigerBeetle.Transfer} do
      argument :account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :limit, :integer, allow_nil?: false
      argument :flags, {:array, :atom}, default: [:debits, :credits]
      run AshTigerBeetle.Actions.GetAccountTransfers
    end

    action :account_transfers_without, {:array, AshTigerBeetle.Transfer} do
      argument :account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :limit, :integer, allow_nil?: false
      argument :flags, {:array, :atom}, default: [:debits, :credits]
      run fn _input, _context -> {:ok, []} end
    end

    action :account_balances, {:array, AshTigerBeetle.AccountBalance} do
      argument :account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :limit, :integer, allow_nil?: false
      argument :flags, {:array, :atom}, default: [:debits, :credits]
      run AshTigerBeetle.Actions.GetAccountBalances
    end

    action :account_balances_without, {:array, AshTigerBeetle.AccountBalance} do
      argument :account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :limit, :integer, allow_nil?: false
      argument :flags, {:array, :atom}, default: [:debits, :credits]
      run fn _input, _context -> {:ok, []} end
    end

    action :query_accounts, {:array, AshTigerBeetle.Account} do
      argument :ledger, :integer, allow_nil?: false
      argument :limit, :integer, allow_nil?: false
      run AshTigerBeetle.Actions.QueryAccounts
    end

    action :query_accounts_without, {:array, AshTigerBeetle.Account} do
      argument :ledger, :integer, allow_nil?: false
      argument :limit, :integer, allow_nil?: false
      run fn _input, _context -> {:ok, []} end
    end

    action :query_transfers, {:array, AshTigerBeetle.Transfer} do
      argument :ledger, :integer, allow_nil?: false
      argument :limit, :integer, allow_nil?: false
      run AshTigerBeetle.Actions.QueryTransfers
    end

    action :query_transfers_without, {:array, AshTigerBeetle.Transfer} do
      argument :ledger, :integer, allow_nil?: false
      argument :limit, :integer, allow_nil?: false
      run fn _input, _context -> {:ok, []} end
    end
  end
end
