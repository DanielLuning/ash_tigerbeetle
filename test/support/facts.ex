defmodule AshTigerBeetle.Test.Facts do
  @moduledoc false
  # Helpers for the TigerBeetle facts suite (design.md section 13, item 17): raw
  # tigerbeetlex only, no Ash and no extension code.

  import ExUnit.Callbacks, only: [start_supervised!: 1]

  alias TigerBeetlex.Connection

  @doc "The TigerBeetle version every fact was last checked on."
  def version, do: "0.17.9"

  def cluster_id,
    do: TigerBeetlex.ID.from_int(Application.fetch_env!(:ash_tigerbeetle, :cluster_id))

  def addresses, do: Application.fetch_env!(:ash_tigerbeetle, :addresses)

  @doc """
  The number of events that the test replica takes in one request. The replica runs with
  `--development`, which sets a request size of 32 KiB: 253 events of 128 bytes.
  """
  def request_limit, do: 253

  @doc "Starts a tigerbeetlex Connection owned by the test, with its own session."
  def connection!(opts \\ []) do
    name = :"facts_#{System.unique_integer([:positive])}"

    start_supervised!(%{
      id: name,
      start:
        {Connection, :start_link,
         [
           [
             name: name,
             cluster_id: Keyword.get(opts, :cluster_id, cluster_id()),
             addresses: Keyword.get(opts, :addresses, addresses())
           ]
         ]}
    })

    name
  end

  @doc "Creates two Accounts on a fresh ledger and returns their ids and the ledger."
  def two_accounts!(conn) do
    ledger = Enum.random(1_000..4_000_000_000)
    a = TigerBeetlex.ID.generate()
    b = TigerBeetlex.ID.generate()

    {:ok, [%{status: :created}, %{status: :created}]} =
      Connection.create_accounts(conn, [
        %TigerBeetlex.Account{id: a, ledger: ledger, code: 1},
        %TigerBeetlex.Account{id: b, ledger: ledger, code: 1}
      ])

    {a, b, ledger}
  end

  @doc "Runs `fun` in a task; `:no_reply` when it has not answered after `ms`."
  def reply_within(fun, ms) do
    task = Task.async(fun)

    case Task.yield(task, ms) || Task.shutdown(task, :brutal_kill) do
      {:ok, reply} -> {:reply, reply}
      nil -> :no_reply
      {:exit, reason} -> {:exit, reason}
    end
  end
end
