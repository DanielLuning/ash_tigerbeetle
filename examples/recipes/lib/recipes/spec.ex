defmodule Recipes.Spec do
  @moduledoc """
  Shortens the Transfer specs of the longer recipe chains. Called at compile time in a
  module attribute, so it lives in its own module.
  """

  @doc """
  A Transfer spec on the attribute `:ledger` with code 1. `id`, `from` and `to` name the
  attributes that hold the Transfer's id and its debit and credit Account.
  """
  def transfer(id, from, to, amount, flags) do
    [
      id: {:attribute, id},
      debit_account_id: {:attribute, from},
      credit_account_id: {:attribute, to},
      amount: amount,
      ledger: {:attribute, :ledger},
      code: 1,
      flags: flags
    ]
  end

  @doc "A void of the pending Transfer whose id is in the attribute `pending`."
  def void(id, pending, flags \\ []) do
    [
      id: {:attribute, id},
      pending_id: {:attribute, pending},
      amount: 0,
      flags: flags ++ [:void_pending_transfer]
    ]
  end
end
