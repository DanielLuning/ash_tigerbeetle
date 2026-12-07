defmodule Bench.Calculations.FakeAccount do
  @moduledoc false
  # The twin of the Account calculation without TigerBeetle: the same Ash calculation path
  # (load the id attribute, one call for all records), but each Account is built in memory
  # with zero balances. The bench times the Account calculation against it.
  use Ash.Resource.Calculation

  @impl true
  def load(_query, opts, _context), do: [opts[:account_id]]

  @impl true
  def calculate(records, opts, _context) do
    {:ok,
     Enum.map(records, fn record ->
       %AshTigerBeetle.Account{
         id: Map.fetch!(record, opts[:account_id]),
         debits_pending: 0,
         debits_posted: 0,
         credits_pending: 0,
         credits_posted: 0,
         ledger: 1,
         code: 1,
         user_data_64: 0,
         user_data_32: 0,
         flags: [],
         timestamp: 1
       }
     end)}
  end
end
