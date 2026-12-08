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

  @doc """
  A ledger number of its own for one test: no Account of this run or of an earlier run is
  on it. A random number that the replica has no Account on, and that this run gave out
  only once (the table `:fresh_ledgers` from `test_helper.exs`). Sends one
  `query_accounts`.
  """
  def fresh_ledger do
    ledger = Enum.random(1_000..4_000_000_000)

    if :ets.insert_new(:fresh_ledgers, {ledger}) and unused_ledger?(ledger),
      do: ledger,
      else: fresh_ledger()
  end

  # The replica keeps every Account across runs. A ledger with no Account has no Transfer
  # either, because a Transfer needs Accounts on its ledger.
  defp unused_ledger?(ledger) do
    {:ok, accounts} =
      AshTigerBeetle.Client.query_accounts(%TigerBeetlex.QueryFilter{ledger: ledger, limit: 1})

    accounts == []
  end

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
