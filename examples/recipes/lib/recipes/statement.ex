defmodule Recipes.Statement do
  @moduledoc """
  The statement of one Account, newest first, page by page: each Transfer with its signed
  amount and the balance of the Account after it.

  TigerBeetle gives the two halves in two reads. `get_account_transfers` gives the
  Transfers, and `get_account_balances` gives the balances of the Account after each
  Transfer. The balances need an Account with the flag `history`. One balance has the
  `timestamp` of its Transfer, so the action `:page` joins the two by `timestamp`. The
  balance read takes the timestamps of the page of Transfers as its bounds: a Transfer that
  arrives between the two reads is then outside both, and the two pages hold the same
  timestamps. The same filter is not enough on the newest page, which has no upper bound.

  The model: money comes in as credits and goes out as debits, so the balance is the
  credit balance and a credit is a positive amount.

  The resource only reads TigerBeetle, so it has no data layer.
  """
  use Ash.Resource, domain: Recipes, extensions: [AshTigerBeetle.Resource]

  # Newest first: the Transfers on both sides of the Account, in reverse order.
  @newest_first [:debits, :credits, :reversed]

  actions do
    tigerbeetle_get_account_transfers :transfers do
      argument :flags, {:array, :atom}, allow_nil?: false, default: @newest_first
    end

    tigerbeetle_get_account_balances :balances do
      argument :flags, {:array, :atom}, allow_nil?: false, default: @newest_first
    end

    action :page, :map do
      description """
      One page of the statement: `%{lines: lines, next: timestamp_max}`. Each line is
      `%{transfer: transfer, amount: signed_amount, balance: balance_after}`. `next` is the
      `before` of the next page, or `nil` after the last page.
      """

      argument :account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :limit, :integer, allow_nil?: false, default: 100

      # The timestamp_max of the page: nil for the newest page.
      argument :before, AshTigerBeetle.Type.Unsigned64

      run Recipes.Statement.Page
    end
  end
end

defmodule Recipes.Statement.Page do
  @moduledoc """
  The action `:page` of `Recipes.Statement`: one read of Transfers, one read of balances
  with the same filter, and a join by `timestamp`.
  """
  use Ash.Resource.Actions.Implementation

  @impl true
  def run(input, _opts, context) do
    account_id = input.arguments.account_id
    limit = input.arguments.limit
    # An argument that the caller left out with no default is not in `input.arguments`.
    before = Ash.ActionInput.get_argument(input, :before)
    filter = %{account_id: account_id, limit: limit, timestamp_max: before}
    opts = Ash.Context.to_opts(context)

    with {:ok, transfers} <- read(:transfers, filter, opts),
         {:ok, balances} <- balances(transfers, account_id, limit, opts) do
      by_timestamp = Map.new(balances, &{&1.timestamp, &1})
      lines = Enum.map(transfers, &line(&1, Map.fetch!(by_timestamp, &1.timestamp), account_id))
      {:ok, %{lines: lines, next: next(transfers, limit)}}
    end
  end

  # A page with no Transfer needs no balance. The balance read would also send one more
  # request: on an empty answer it looks the Account up, to tell "no Transfer" from "no
  # history flag" and "no Account".
  defp balances([], _account_id, _limit, _opts), do: {:ok, []}

  # The bounds are the newest and the oldest Transfer of the page, newest first.
  defp balances([newest | _] = transfers, account_id, limit, opts) do
    read(
      :balances,
      %{
        account_id: account_id,
        limit: limit,
        timestamp_min: List.last(transfers).timestamp,
        timestamp_max: newest.timestamp
      },
      opts
    )
  end

  defp read(action, filter, opts) do
    Recipes.Statement
    |> Ash.ActionInput.for_action(action, filter, opts)
    |> Ash.run_action()
  end

  defp line(transfer, balance, account_id) do
    amount =
      if transfer.credit_account_id == account_id, do: transfer.amount, else: -transfer.amount

    %{
      transfer: transfer,
      amount: amount,
      balance: balance.credits_posted - balance.debits_posted
    }
  end

  # Both timestamp bounds are inclusive, so the next page ends 1 before the oldest line. A
  # page with fewer Transfers than the limit is the last one.
  defp next(transfers, limit) when length(transfers) < limit, do: nil
  defp next(transfers, _limit), do: List.last(transfers).timestamp - 1
end
