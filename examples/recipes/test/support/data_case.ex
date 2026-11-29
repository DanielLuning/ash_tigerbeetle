defmodule Recipes.DataCase do
  @moduledoc false
  use ExUnit.CaseTemplate

  using do
    quote do
      import Recipes.DataCase
      import AshTigerBeetle.Test
    end
  end

  setup tags do
    pid = Ecto.Adapters.SQL.Sandbox.start_owner!(Recipes.Repo, shared: not tags[:async])
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(pid) end)
    :ok
  end

  @doc "A ledger number of its own for one test: the replica keeps every run's records."
  def fresh_ledger, do: Enum.random(1_000..4_000_000_000)

  @doc "Opens an Account through `Recipes.Account` and returns its id."
  def open!(ledger, flags \\ []) do
    Recipes.open_account!(%{ledger: ledger, code: 1, flags: flags}).id
  end

  @doc "Moves `amount` from `from` to `to` with one plain Transfer (test setup only)."
  def fund!(from, to, ledger, amount) do
    AshTigerBeetle.Test.create_transfers!([
      [
        id: AshTigerBeetle.ID.generate(),
        debit_account_id: from,
        credit_account_id: to,
        amount: amount,
        ledger: ledger,
        code: 1
      ]
    ])
  end
end
