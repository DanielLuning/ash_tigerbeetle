defmodule Recipes do
  @moduledoc """
  The domain of the recipe demos. One resource for each recipe, plus `Recipes.Account`.
  """
  use Ash.Domain

  resources do
    resource Recipes.Account do
      define :open_account, action: :open
    end

    resource Recipes.CurrencyExchange do
      define :exchange, action: :exchange
      define :exchange_with_spread, action: :exchange_with_spread
    end
  end
end
