defmodule AshTigerBeetle.Test do
  @moduledoc """
  Test helpers for applications that use AshTigerBeetle, with TigerBeetle field names.

  The tests run against a real TigerBeetle replica: start it once with
  `MIX_ENV=test mix ash_tigerbeetle.start --detach` and keep it alive across runs. Call
  `ensure_replica!/0` in `test/test_helper.exs`, so a run without a replica fails at once
  instead of hanging.

  ## Isolation

  TigerBeetle cannot delete or roll back. The Ecto sandbox rolls back your rows, and the
  TigerBeetle records stay. So each test creates its own Accounts with fresh ids
  (`AshTigerBeetle.ID.generate/0`) and asserts balances only on those Accounts. Do not use
  fixed ids such as `1`: the replica keeps its data across runs, so a fixed id collides on
  the next run. Reset the TigerBeetle test replica whenever you reset the test database
  (`MIX_ENV=test mix ash_tigerbeetle.reset`, after `mix ash_tigerbeetle.stop`).

  A test of "TigerBeetle refuses, so the row rolls back" still works in the sandbox: the
  action's transaction is a savepoint inside the sandbox transaction.

  ## Values

  Ids are `AshTigerBeetle.Type.ID` values (UUID strings) or integers; amounts are integers;
  `flags` is a list of flag atoms.
  """

  import ExUnit.Assertions

  alias AshTigerBeetle.Client
  alias AshTigerBeetle.Plan.Fields
  alias AshTigerBeetle.Type.ID

  @check_timeout 10_000

  # The operations of the client, which assert_tigerbeetle_calls/2 counts.
  @operations [
    :create_accounts,
    :create_transfers,
    :lookup_accounts,
    :lookup_transfers,
    :get_account_transfers,
    :get_account_balances,
    :query_accounts,
    :query_transfers
  ]

  @doc """
  Checks that the configured client reaches a TigerBeetle replica: one `lookup_accounts`
  with a deadline of about 10 seconds. Raises with the address, the cluster id and the
  start command when there is no answer.

  A real request is needed, because a TCP connect does not detect a wrong cluster id. The
  check is not on the call path of the changes, which have no timeout. A replica that
  stops in the middle of a run still makes tests wait until the ExUnit timeout.

  Skip it for a run that needs no replica, for example with a tag:

      unless :no_tigerbeetle in ExUnit.configuration()[:include] do
        AshTigerBeetle.Test.ensure_replica!()
      end
  """
  def ensure_replica! do
    task = Task.async(fn -> Client.lookup_accounts([<<1::128>>]) end)

    case Task.yield(task, @check_timeout) || Task.shutdown(task, :brutal_kill) do
      {:ok, {:ok, _}} ->
        :ok

      {:ok, {:error, error}} ->
        raise RuntimeError, "TigerBeetle check failed: #{Exception.message(error)}. " <> hint()

      nil ->
        raise RuntimeError,
              "TigerBeetle did not answer within #{div(@check_timeout, 1000)} s. " <> hint()
    end
  end

  defp hint do
    config = Application.get_all_env(:ash_tigerbeetle)

    """
    Expected a replica at #{inspect(config[:addresses])} with cluster id \
    #{inspect(config[:cluster_id])}.
    Start it with: MIX_ENV=test mix ash_tigerbeetle.start --detach
    If another process holds the port, set TIGERBEETLE_TEST_PORT to a free port.
    The AshTigerBeetle.Client child must run (it is in your application's supervision tree).
    """
  end

  @doc """
  Asserts that the Account exists and has the given fields. Sends one `lookup_accounts`.
  Only the given fields are compared.

      assert_account(wallet.account_id, credits_posted: 250, ledger: 1)
  """
  def assert_account(id, fields), do: assert_record(:account, id, fields)

  @doc "Like `assert_account/2`, for a Transfer. Sends one `lookup_transfers`."
  def assert_transfer(id, fields), do: assert_record(:transfer, id, fields)

  @doc "Asserts that no Account has this id, for example after a refused action."
  def refute_account(id), do: refute_record(:account, id)

  @doc "Asserts that no Transfer has this id."
  def refute_transfer(id), do: refute_record(:transfer, id)

  defp assert_record(kind, id, fields) do
    case lookup(kind, id) do
      nil ->
        flunk("expected a TigerBeetle #{kind} with id #{id}, but it does not exist")

      record ->
        expected =
          Map.new(fields, fn {field, value} -> {field, expected_value(kind, field, value)} end)

        actual = record |> readable() |> Map.take(Map.keys(expected))

        unless actual == expected do
          raise ExUnit.AssertionError,
            left: actual,
            right: expected,
            message: "TigerBeetle #{kind} #{id} does not have the expected fields"
        end

        record
    end
  end

  defp refute_record(kind, id) do
    case lookup(kind, id) do
      nil ->
        :ok

      record ->
        flunk("expected no TigerBeetle #{kind} with id #{id}, got: #{inspect(readable(record))}")
    end
  end

  defp lookup(kind, id) do
    wire = wire_id!(id)
    fun = if kind == :account, do: &Client.lookup_accounts/1, else: &Client.lookup_transfers/1

    case fun.([wire]) do
      {:ok, [record]} -> record
      {:ok, []} -> nil
      {:error, error} -> raise error
    end
  end

  defp wire_id!(id) do
    case Fields.convert(:transfer, :id, id) do
      {:ok, wire} -> wire
      {:error, message} -> raise ArgumentError, message
    end
  end

  # Field values as a test writes them: ids as strings, flags as a sorted atom list.
  defp readable(record) do
    record
    |> Map.from_struct()
    |> Map.new(fn
      {:flags, flags} ->
        {:flags,
         flags
         |> Map.from_struct()
         |> Enum.filter(&elem(&1, 1))
         |> Enum.map(&elem(&1, 0))
         |> Enum.sort()}

      {key, <<_::128>> = wire} ->
        {key, ID.from_wire(wire)}

      other ->
        other
    end)
  end

  defp expected_value(_kind, :flags, flags) when is_list(flags), do: Enum.sort(flags)

  defp expected_value(kind, field, value) do
    case Fields.fields(kind)[field] do
      :id -> ID.from_wire(wire_id!(value))
      _ -> value
    end
  end

  @doc """
  Creates Accounts with one request and raises unless every one answers `created`.
  Takes keyword lists with TigerBeetle fields, or `TigerBeetlex.Account` structs. It
  generates no id: give every id. A missing field is 0, except `amount` on a Transfer:
  as in the changes, a keyword list without `amount` raises (write `amount: 0` to send
  0). A tigerbeetlex struct is sent as it is.

      create_accounts!([[id: AshTigerBeetle.ID.generate(), ledger: 1, code: 1]])
  """
  def create_accounts!(accounts), do: create!(:account, accounts)

  @doc "Like `create_accounts!/1`, for Transfers."
  def create_transfers!(transfers), do: create!(:transfer, transfers)

  defp create!(kind, events) do
    structs = Enum.map(events, &to_struct!(kind, &1))
    fun = if kind == :account, do: &Client.create_accounts/1, else: &Client.create_transfers/1

    case fun.(structs) do
      {:ok, results} ->
        failed =
          for {result, index} <- Enum.with_index(results),
              result.status != :created,
              do: {index, result.status}

        if failed != [],
          do: raise(RuntimeError, "TigerBeetle did not create every #{kind}: #{inspect(failed)}")

        structs

      {:error, error} ->
        raise error
    end
  end

  defp to_struct!(_kind, %TigerBeetlex.Account{} = account), do: account
  defp to_struct!(_kind, %TigerBeetlex.Transfer{} = transfer), do: transfer

  defp to_struct!(kind, fields) when is_list(fields) do
    unless Keyword.has_key?(fields, :id), do: raise(ArgumentError, "every #{kind} needs an id")

    # The same rule as the changes and the typed struct: no silent 0, because TigerBeetle
    # accepts amount 0.
    if kind == :transfer and Keyword.get(fields, :amount) == nil,
      do: raise(ArgumentError, "every transfer needs an amount; write amount: 0 to send 0")

    known = Fields.fields(kind)

    values =
      Map.new(fields, fn {field, value} ->
        type = known[field] || raise ArgumentError, "unknown #{kind} field #{inspect(field)}"

        case Fields.convert(kind, type, value) do
          {:ok, converted} -> {field, converted}
          {:error, message} -> raise ArgumentError, "#{field}: #{message}"
        end
      end)

    module = if kind == :account, do: TigerBeetlex.Account, else: TigerBeetlex.Transfer
    struct!(module, values)
  end

  @doc """
  Runs `fun` and asserts how many client calls it caused, for each operation. An
  operation not in the list must have no call. Returns the result of `fun`.

      assert_tigerbeetle_calls([create_accounts: 1, create_transfers: 1], fn ->
        Ash.create!(changeset)
      end)

  It counts the client's telemetry event for each call, and only events from this
  process and from processes that have it in their `$callers` (tasks), so it works in
  async tests. It counts the requests that the extension sends: a lookup or a generic
  create action over `request_events_max` counts once for each request of its split. These
  are not wire requests: TigerBeetle's client can merge the requests of several tests into
  one.

  The names are TigerBeetle's operations: `create_accounts`, `create_transfers`,
  `lookup_accounts`, `lookup_transfers`, `get_account_transfers`, `get_account_balances`,
  `query_accounts` and `query_transfers`. Another name raises an `ArgumentError` before
  `fun` runs: a name that is no operation, such as the calculation `lookup_account`, can
  never have a call.

  On a mismatch the failure gives both: `left` is the calls that ran, and `right` is the
  calls that the test expected.
  """
  def assert_tigerbeetle_calls(expected, fun) when is_list(expected) and is_function(fun, 0) do
    case for {operation, _count} <- expected, operation not in @operations, do: operation do
      [] ->
        :ok

      unknown ->
        raise ArgumentError,
              "assert_tigerbeetle_calls/2: #{inspect(unknown)} is no TigerBeetle operation, so " <>
                "it can never have a call. The operations are #{inspect(@operations)}"
    end

    me = self()
    ref = make_ref()
    handler = {__MODULE__, ref}

    :ok =
      :telemetry.attach(
        handler,
        [:ash_tigerbeetle, :client, :request, :stop],
        &__MODULE__.count_call/4,
        {me, ref}
      )

    result =
      try do
        fun.()
      after
        :telemetry.detach(handler)
      end

    counts = collect(ref, %{})
    expected = expected |> Enum.reject(fn {_op, n} -> n == 0 end) |> Map.new()

    unless counts == expected do
      raise ExUnit.AssertionError,
        left: counts,
        right: expected,
        message:
          "TigerBeetle calls by operation do not match. " <>
            "The calls that ran (left): #{inspect(counts)}. " <>
            "The expected calls (right): #{inspect(expected)}"
    end

    result
  end

  @doc false
  def count_call(_event, _measurements, metadata, {pid, ref}) do
    if metadata.caller == pid or pid in metadata.callers,
      do: send(pid, {ref, metadata.operation})
  end

  defp collect(ref, acc) do
    receive do
      {^ref, operation} -> collect(ref, Map.update(acc, operation, 1, &(&1 + 1)))
    after
      0 -> acc
    end
  end
end
