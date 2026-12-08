defmodule Recipes.RateLimit do
  @moduledoc """
  Recipe: rate limiting (<https://docs.tigerbeetle.com/coding/recipes/rate-limiting/>),
  for request rate and bandwidth.

  A leaky bucket on a ledger of its own: an operator Account grants each user Account
  (with `debits_must_not_exceed_credits`) its limit once. Each request reserves units with
  a pending Transfer back to the operator, with the window as its `timeout`. Nothing posts
  or voids it: when it expires, the units return. A request past the limit gets an
  `AshTigerBeetle.Error.CreateTransfer` with status `exceeds_credits` as its result (the
  generic action returns one result for each event: an `AshTigerBeetle.CreateTransferResult`
  for a stored Transfer, the error for a refused one).

  A request writes no row: `:create_transfers` is the extension's generic action, which
  opens no database transaction. The functions below build its list.
  """
  use Ash.Resource, domain: Recipes

  actions do
    action :create_transfers, {:array, AshTigerBeetle.CreateTransferResult} do
      argument :transfers, {:array, AshTigerBeetle.Transfer}, allow_nil?: false
      run AshTigerBeetle.Actions.CreateTransfers
    end
  end

  @doc "The once-only grant of `limit` units from the operator to the user."
  def grant(operator, user, ledger, limit) do
    [transfer(operator, user, ledger, limit)]
  end

  @doc """
  One request: reserves `units` (1 for a request-rate limit, the request size for a
  bandwidth limit) for `window` seconds.
  """
  def request(user, operator, ledger, units, window) do
    [Map.merge(transfer(user, operator, ledger, units), %{flags: [:pending], timeout: window})]
  end

  defp transfer(debit, credit, ledger, amount) do
    %{
      id: AshTigerBeetle.ID.generate(),
      debit_account_id: debit,
      credit_account_id: credit,
      amount: amount,
      ledger: ledger,
      code: 1
    }
  end
end

defmodule Recipes.LimitedPayment do
  @moduledoc """
  Recipe: rate limiting (<https://docs.tigerbeetle.com/coding/recipes/rate-limiting/>),
  for the amount a user may send in a window.

  One row for each payment. Two linked Transfers: a pending Transfer of the amount on the
  rate-limit ledger, from the user's limit Account to the operator, with the window as its
  `timeout` (one day by default); then the payment itself on the money ledger. When the
  user sent too much in the window, the first Transfer is refused, and so is the payment.
  """
  use Ash.Resource,
    domain: Recipes,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource]

  postgres do
    table "limited_payments"
    repo Recipes.Repo
  end

  attributes do
    # The id of the payment Transfer.
    tigerbeetle_id :id, primary_key?: true

    tigerbeetle_id :limit_transfer_id

    attribute :limit_ledger, :integer, allow_nil?: false, public?: true
    attribute :window_seconds, :integer, allow_nil?: false, default: 86_400, public?: true
    attribute :ledger, :integer, allow_nil?: false, public?: true
    attribute :amount, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
  end

  relationships do
    belongs_to :account, Recipes.Account,
      attribute_type: AshTigerBeetle.Type.ID,
      attribute_public?: true,
      allow_nil?: false

    belongs_to :limit_account, Recipes.Account,
      attribute_type: AshTigerBeetle.Type.ID,
      attribute_public?: true,
      allow_nil?: false

    belongs_to :limit_operator_account, Recipes.Account,
      attribute_type: AshTigerBeetle.Type.ID,
      attribute_public?: true,
      allow_nil?: false

    belongs_to :destination_account, Recipes.Account,
      attribute_type: AshTigerBeetle.Type.ID,
      attribute_public?: true,
      allow_nil?: false
  end

  @limit [
    id: {:attribute, :limit_transfer_id},
    debit_account_id: {:attribute, :limit_account_id},
    credit_account_id: {:attribute, :limit_operator_account_id},
    amount: {:attribute, :amount},
    ledger: {:attribute, :limit_ledger},
    code: 1,
    timeout: {:attribute, :window_seconds},
    flags: [:pending, :linked]
  ]

  @payment [
    id: {:attribute, :id},
    debit_account_id: {:attribute, :account_id},
    credit_account_id: {:attribute, :destination_account_id},
    amount: {:attribute, :amount},
    ledger: {:attribute, :ledger},
    code: 1
  ]

  actions do
    defaults [:read]

    create :pay do
      accept [
        :id,
        :limit_transfer_id,
        :limit_account_id,
        :limit_operator_account_id,
        :limit_ledger,
        :window_seconds,
        :account_id,
        :destination_account_id,
        :ledger,
        :amount
      ]

      change create_transfers(transfers: [@limit, @payment])
    end
  end
end
