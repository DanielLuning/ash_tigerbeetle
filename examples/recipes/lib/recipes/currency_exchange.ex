defmodule Recipes.CurrencyExchange do
  @moduledoc """
  Recipe: currency exchange (<https://docs.tigerbeetle.com/coding/recipes/currency-exchange/>).

  One row for each exchange. Two linked Transfers move the source amount from the source
  Account to the source liquidity Account on the source ledger, and the destination amount
  from the destination liquidity Account to the destination Account on the destination
  ledger. Both succeed or both fail. `:exchange_with_spread` adds the fee as a third
  Transfer on the source ledger, in the same chain.

  The destination amount is the source amount times the rate, rounded down, so the
  rounding favours the liquidity provider. Both ledgers must use the same asset scale.
  """
  use Ash.Resource,
    domain: Recipes,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource]

  postgres do
    table "currency_exchanges"
    repo Recipes.Repo
  end

  attributes do
    # The id of the source Transfer (T1).
    tigerbeetle_id :id, primary_key?: true

    # The id of the destination Transfer (T2).
    tigerbeetle_id :destination_transfer_id

    # The id of the spread Transfer; set only by :exchange_with_spread.
    attribute :spread_transfer_id, AshTigerBeetle.Type.ID, public?: true

    attribute :source_ledger, :integer, allow_nil?: false, public?: true
    attribute :destination_ledger, :integer, allow_nil?: false, public?: true
    attribute :source_amount, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
    attribute :rate, :decimal, allow_nil?: false, public?: true
    attribute :destination_amount, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
    attribute :spread, AshTigerBeetle.Type.Amount, public?: true
  end

  # The four Accounts are rows of Recipes.Account; the foreign keys refuse an id with no
  # row. Each attribute keeps the name and the type that the Transfer specs read.
  relationships do
    belongs_to :source_account, Recipes.Account,
      attribute_type: AshTigerBeetle.Type.ID,
      attribute_public?: true,
      allow_nil?: false

    belongs_to :source_liquidity_account, Recipes.Account,
      attribute_type: AshTigerBeetle.Type.ID,
      attribute_public?: true,
      allow_nil?: false

    belongs_to :destination_liquidity_account, Recipes.Account,
      attribute_type: AshTigerBeetle.Type.ID,
      attribute_public?: true,
      allow_nil?: false

    belongs_to :destination_account, Recipes.Account,
      attribute_type: AshTigerBeetle.Type.ID,
      attribute_public?: true,
      allow_nil?: false
  end

  # The Transfer ids are optional input, so a caller can retry with the same ids.
  @accept [
    :id,
    :destination_transfer_id,
    :source_account_id,
    :source_liquidity_account_id,
    :destination_liquidity_account_id,
    :destination_account_id,
    :source_ledger,
    :destination_ledger,
    :source_amount,
    :rate
  ]

  @source [
    id: {:attribute, :id},
    debit_account_id: {:attribute, :source_account_id},
    credit_account_id: {:attribute, :source_liquidity_account_id},
    amount: {:attribute, :source_amount},
    ledger: {:attribute, :source_ledger},
    code: 1,
    flags: [:linked]
  ]

  @destination [
    id: {:attribute, :destination_transfer_id},
    debit_account_id: {:attribute, :destination_liquidity_account_id},
    credit_account_id: {:attribute, :destination_account_id},
    amount: {:attribute, :destination_amount},
    ledger: {:attribute, :destination_ledger},
    code: 1
  ]

  @spread [
    id: {:attribute, :spread_transfer_id},
    debit_account_id: {:attribute, :source_account_id},
    credit_account_id: {:attribute, :source_liquidity_account_id},
    amount: {:attribute, :spread},
    ledger: {:attribute, :source_ledger},
    code: 2,
    flags: [:linked]
  ]

  actions do
    defaults [:read]

    default_accept @accept

    create :exchange do
      change Recipes.CurrencyExchange.DestinationAmount
      change create_transfers(transfers: [@source, @destination])
    end

    create :exchange_with_spread do
      # An action's accept replaces default_accept.
      accept @accept ++ [:spread, :spread_transfer_id]
      validate present(:spread)
      change set_new_attribute(:spread_transfer_id, &AshTigerBeetle.ID.generate/0)
      change Recipes.CurrencyExchange.DestinationAmount

      # The recipe's order: the source Transfer, the spread, then the destination Transfer
      # (the only one without linked).
      change create_transfers(transfers: [@source, @spread, @destination])
    end
  end
end

defmodule Recipes.CurrencyExchange.DestinationAmount do
  @moduledoc false
  # destination_amount = floor(source_amount * rate): round in favour of the liquidity
  # Account (the recipe's advice against arbitrage).
  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    source = Ash.Changeset.get_attribute(changeset, :source_amount)
    rate = Ash.Changeset.get_attribute(changeset, :rate)

    if is_integer(source) and is_struct(rate, Decimal) do
      amount = source |> Decimal.new() |> Decimal.mult(rate) |> Decimal.round(0, :floor)

      Ash.Changeset.force_change_attribute(
        changeset,
        :destination_amount,
        Decimal.to_integer(amount)
      )
    else
      changeset
    end
  end
end
