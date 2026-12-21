defmodule AshTigerBeetle.Test.DataCase do
  @moduledoc false
  use ExUnit.CaseTemplate

  using do
    quote do
      import AshTigerBeetle.Test.DataCase

      import AshTigerBeetle.Test,
        only: [
          assert_account: 2,
          assert_transfer: 2,
          refute_account: 1,
          refute_transfer: 1,
          assert_tigerbeetle_calls: 2
        ]

      alias AshTigerBeetle.ID
      alias AshTigerBeetle.Test.Ledger
    end
  end

  setup tags do
    pid =
      Ecto.Adapters.SQL.Sandbox.start_owner!(AshTigerBeetle.Test.Repo, shared: not tags[:async])

    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(pid) end)
    :ok
  end

  @doc """
  A ledger number of its own for one test, for a query by ledger or code: no Account of
  this run or of an earlier run is on it. A random number that the replica has no Account
  on, and that this run gave out only once (the table `:fresh_ledgers` from
  `test_helper.exs`). Sends one `query_accounts`.
  """
  def fresh_ledger do
    ledger = Enum.random(1_000..4_000_000_000)

    if :ets.insert_new(:fresh_ledgers, {ledger}) and unused_ledger?(ledger),
      do: ledger,
      else: fresh_ledger()
  end

  @doc """
  True when the replica has no Account on `ledger`. The replica keeps every Account across
  runs, and a ledger with no Account has no Transfer either: a Transfer needs Accounts on
  its ledger.
  """
  def unused_ledger?(ledger) do
    {:ok, accounts} =
      AshTigerBeetle.Client.query_accounts(%TigerBeetlex.QueryFilter{ledger: ledger, limit: 1})

    accounts == []
  end

  @doc "Creates a plain Account through the client and returns its id."
  def account!(ledger, flags \\ %TigerBeetlex.AccountFlags{}) do
    id = AshTigerBeetle.ID.generate()

    {:ok, [%{status: :created}]} =
      AshTigerBeetle.Client.create_accounts([
        %TigerBeetlex.Account{
          id: AshTigerBeetle.Type.ID.to_wire(id),
          ledger: ledger,
          code: 1,
          flags: flags
        }
      ])

    id
  end

  @doc "Creates a Transfer of `amount` through the client, with code 1."
  def transfer_between!(debit, credit, ledger, amount) do
    {:ok, [%{status: :created}]} =
      AshTigerBeetle.Client.create_transfers([
        %TigerBeetlex.Transfer{
          id: AshTigerBeetle.Type.ID.to_wire(AshTigerBeetle.ID.generate()),
          debit_account_id: AshTigerBeetle.Type.ID.to_wire(debit),
          credit_account_id: AshTigerBeetle.Type.ID.to_wire(credit),
          amount: amount,
          ledger: ledger,
          code: 1
        }
      ])
  end

  @doc """
  The input of one Transfer for an action: a new id, amount 1 and code 1; `fields`
  overrides any of them and adds others (`flags: [:linked]`).
  """
  def transfer_input(ledger, from, to, fields \\ []) do
    Map.merge(
      %{
        id: AshTigerBeetle.ID.generate(),
        debit_account_id: from,
        credit_account_id: to,
        amount: 1,
        ledger: ledger,
        code: 1
      },
      Map.new(fields)
    )
  end

  @doc """
  A `Wallet` row with a pending Transfer of `amount` from a new Account (the action
  `:hold`). Returns the row and the Account's id.
  """
  def hold!(ledger, amount) do
    from = account!(ledger)

    {:ok, wallet} =
      AshTigerBeetle.Test.Ledger.Wallet
      |> Ash.Changeset.for_create(:hold, %{ledger: ledger, deposit: amount, from_account_id: from})
      |> Ash.create()

    {wallet, from}
  end

  @doc """
  The refused results of a generic action, in index order: each is the
  `AshTigerBeetle.Error.CreateTransfer` or `CreateAccount` itself.
  """
  def refusals(results) do
    for %error{} = result <- results,
        error in [AshTigerBeetle.Error.CreateTransfer, AshTigerBeetle.Error.CreateAccount],
        do: result
  end

  @doc "Looks up one Account or Transfer by id; nil when it does not exist."
  def lookup(:account, id), do: lookup(&AshTigerBeetle.Client.lookup_accounts/1, id)
  def lookup(:transfer, id), do: lookup(&AshTigerBeetle.Client.lookup_transfers/1, id)

  def lookup(fun, id) when is_function(fun) do
    case fun.([AshTigerBeetle.Type.ID.to_wire(id)]) do
      {:ok, [record]} -> record
      {:ok, []} -> nil
    end
  end
end
