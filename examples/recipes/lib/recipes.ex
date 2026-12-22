defmodule Recipes do
  @moduledoc """
  The domain of the recipe demos. One resource for each recipe, plus `Recipes.Account` and
  the resources of two reads: `Recipes.Statement`, and `Recipes.Customer` with
  `Recipes.CustomerAccount`.
  """
  use Ash.Domain

  resources do
    resource Recipes.Account do
      define :open_account, action: :open

      define :get_account,
        action: :read,
        get_by: [:id],
        default_options: [load: [:account, :credit_balance, :debit_balance]]
    end

    resource Recipes.CurrencyExchange do
      define :exchange, action: :exchange
      define :exchange_with_spread, action: :exchange_with_spread
    end

    resource Recipes.JournalEntry do
      define :record_entry, action: :record
    end

    resource Recipes.AccountClosing do
      define :close_credit_balance, action: :close_credit_balance
      define :close_debit_balance, action: :close_debit_balance
      define :reopen, action: :reopen
    end

    resource Recipes.ConditionalPayment do
      define :pay_from_credit_balance, action: :pay_from_credit_balance
      define :pay_from_debit_balance, action: :pay_from_debit_balance
    end

    resource Recipes.BoundedPayment do
      define :pay_to_credit_balance, action: :pay_to_credit_balance
      define :pay_to_debit_balance, action: :pay_to_debit_balance
    end

    resource Recipes.CheckedTransfer do
      define :credit_with_check, action: :credit_with_check
      define :debit_with_check, action: :debit_with_check
    end

    resource Recipes.RateLimit do
      define :rate_limit_transfers, action: :create_transfers, args: [:transfers]
    end

    resource Recipes.LimitedPayment do
      define :limited_pay, action: :pay
    end

    resource Recipes.Hold do
      define :hold, action: :hold
      define :capture, action: :capture
      define :release, action: :release
    end

    resource Recipes.LinkedBatch do
      define :linked_transfers, action: :create_transfers, args: [:transfers]
    end

    resource Recipes.Statement do
      define :statement_page, action: :page, args: [:account_id]
    end

    resource Recipes.Customer do
      define :create_customer, action: :create, args: [:name]
    end

    resource Recipes.CustomerAccount do
      define :open_customer_account, action: :open, args: [:customer_id, :ledger]
    end

    resource Recipes.Payout do
      define :schedule_payout, action: :schedule
    end

    resource Recipes.Order do
      define :place_order, action: :place
      define :correct_order, action: :correct
    end
  end
end
