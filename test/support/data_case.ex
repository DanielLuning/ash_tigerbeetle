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

  @doc "Looks up one Account or Transfer by id; nil when it does not exist."
  def lookup(:account, id), do: lookup(&AshTigerBeetle.Client.lookup_accounts/1, id)
  def lookup(:transfer, id), do: lookup(&AshTigerBeetle.Client.lookup_transfers/1, id)

  def lookup(fun, id) when is_function(fun) do
    case fun.([AshTigerBeetle.Type.ID.to_wire(id)]) do
      {:ok, [record]} -> record
      {:ok, []} -> nil
    end
  end

  @doc """
  The client calls that `fun` causes in this process, by operation. A stand-in until
  `AshTigerBeetle.Test.assert_tigerbeetle_calls/2` (S1.8).
  """
  def calls(fun) do
    me = self()

    ref =
      AshTigerBeetle.Test.TelemetryForward.attach(
        [[:ash_tigerbeetle, :client, :request, :stop]],
        &(&1.caller == me)
      )

    result = fun.()
    counts = collect(ref, %{})
    {result, counts}
  end

  defp collect(ref, acc) do
    receive do
      {^ref, _event, _m, metadata} ->
        collect(ref, Map.update(acc, metadata.operation, 1, &(&1 + 1)))
    after
      0 -> acc
    end
  end
end
