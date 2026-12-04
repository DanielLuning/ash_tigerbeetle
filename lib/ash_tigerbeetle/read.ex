defmodule AshTigerBeetle.Read do
  @moduledoc false
  # The read form of the records: a tigerbeetlex Account, Transfer or AccountBalance becomes
  # AshTigerBeetle.Account, AshTigerBeetle.Transfer or AshTigerBeetle.AccountBalance.
  #
  #   * Ids are UUID strings (AshTigerBeetle.Type.ID).
  #   * A zero `pending_id`, `user_data_128`, `ledger` or `code` is `nil`: the reverse of the
  #     request rule, where `nil` is 0. The other integer fields keep 0, which is a value of
  #     its own there. `timestamp` and the balances stay as TigerBeetle stored them, so a
  #     record sent again needs `timestamp` set to nil first (the struct docs say so).
  #   * Flags are a list of the set flag atoms, in the order of TigerBeetle's flag table.
  #
  # The values come from TigerBeetle and are in range, so the structs are built as literals
  # with no cast.

  alias AshTigerBeetle.Plan.Fields
  alias AshTigerBeetle.Type.ID

  @nil_when_zero [:pending_id, :user_data_128, :ledger, :code]

  @doc "An `AshTigerBeetle.Account` from a `TigerBeetlex.Account`."
  def account(%TigerBeetlex.Account{} = account),
    do: struct!(AshTigerBeetle.Account, fields(:account, account))

  @doc "An `AshTigerBeetle.Transfer` from a `TigerBeetlex.Transfer`."
  def transfer(%TigerBeetlex.Transfer{} = transfer),
    do: struct!(AshTigerBeetle.Transfer, fields(:transfer, transfer))

  @doc "An `AshTigerBeetle.AccountBalance` from a `TigerBeetlex.AccountBalance`."
  def account_balance(%TigerBeetlex.AccountBalance{} = balance) do
    %AshTigerBeetle.AccountBalance{
      debits_pending: balance.debits_pending,
      debits_posted: balance.debits_posted,
      credits_pending: balance.credits_pending,
      credits_posted: balance.credits_posted,
      timestamp: balance.timestamp
    }
  end

  defp fields(kind, record) do
    for {field, type} <- Fields.fields(kind) do
      {field, value(kind, field, type, Map.fetch!(record, field))}
    end
  end

  defp value(_kind, field, _type, value)
       when field in @nil_when_zero and value in [0, <<0::128>>],
       do: nil

  defp value(_kind, _field, :id, wire), do: ID.from_wire(wire)

  defp value(kind, :flags, :flags, flags),
    do: Enum.filter(Fields.flag_names(kind), &Map.fetch!(flags, &1))

  defp value(_kind, _field, _type, value), do: value
end
