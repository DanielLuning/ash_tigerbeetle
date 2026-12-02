defmodule AshTigerBeetle.Test.DataCase do
  @moduledoc false
  use ExUnit.CaseTemplate

  using do
    quote do
      import AshTigerBeetle.Test.DataCase
      alias AshTigerBeetle.Test.Ledger
    end
  end

  setup tags do
    pid =
      Ecto.Adapters.SQL.Sandbox.start_owner!(AshTigerBeetle.Test.Repo, shared: not tags[:async])

    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(pid) end)
    :ok
  end

  @doc "A ledger number of its own for one test (design.md section 13, item 1)."
  def fresh_ledger, do: Enum.random(1_000..4_000_000_000)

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

  @doc """
  The refused results of a generic action, in index order (research-6je.46): each is the
  `AshTigerBeetle.Error.CreateTransfer` or `CreateAccount` itself (research-6je.35).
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
