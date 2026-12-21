defmodule AshTigerBeetle.Actions.Reads do
  @moduledoc false
  # The run step and the argument rules of the six read actions.
  #
  #   * A lookup takes the argument `ids` and returns one entry for each id, in the order of
  #     the ids, with nil for an id that TigerBeetle does not know.
  #   * A filter read takes one argument for each filter field, with TigerBeetle's name. A
  #     field with no argument, or with nil, is 0: no filter on that field (TigerBeetle's
  #     rule). The flags are one argument `flags`, a list of atoms.
  #   * Before the send, a filter that TigerBeetle's rules make always empty is refused
  #     with an InvalidArgument on the argument: no or a zero limit, no account_id, an
  #     account_id of 0 or 2^128 - 1 (no Account can have either id), no debits or credits
  #     flag, timestamp_min after timestamp_max, a timestamp bound above 2^63 - 1
  #     (TigerBeetle timestamps are below 2^63). So is a limit above the most results that
  #     one reply of the client holds. The error has the value that the caller gave.
  #   * A resource that declares a tenant check (AshTigerBeetle.TenantCheck) has what each
  #     read got checked before it is converted and returned: the records of a lookup, and
  #     the records of a filter read, both raw. get_account_balances has no ledger in its
  #     result, so with a check it looks the Account up first, checks it, and reads only if
  #     the check allows. A resource with no check sends the same requests as before.

  alias Ash.Error.Changes.InvalidArgument
  alias AshTigerBeetle.{Client, Read, Tenant}
  alias AshTigerBeetle.Error.AccountNotFound
  alias AshTigerBeetle.Resource.Required
  alias AshTigerBeetle.Type.ID

  # The most results one reply holds: TigerBeetle 0.18.1 with its default message size,
  # the size the tigerbeetlex client is built with (a replica in its default and in its
  # development configuration answers 8189; a limit of 8190 gets too_much_data).
  @reply_max 8189

  @u16 Bitwise.bsl(1, 16) - 1
  @u32 Bitwise.bsl(1, 32) - 1
  @u64 Bitwise.bsl(1, 64) - 1

  # The largest timestamp bound for which TigerBeetle 0.18.1 can return a record: its
  # timestamps are below 2^63, and a bound above that makes the filter always empty.
  @timestamp_max Bitwise.bsl(1, 63) - 1

  # The two ids that no Account can have: TigerBeetle 0.18.1 answers a create with
  # id_must_not_be_zero and id_must_not_be_int_max, and a read with either id is empty.
  @id_zero <<0::128>>
  @id_max <<Bitwise.bsl(1, 128) - 1::128>>

  @fields %{
    account: [
      account_id: :id,
      user_data_128: :id,
      user_data_64: {:integer, @u64},
      user_data_32: {:integer, @u32},
      code: {:integer, @u16},
      timestamp_min: :timestamp,
      timestamp_max: :timestamp,
      limit: :limit,
      flags: {:flags, [:debits, :credits, :reversed]}
    ],
    query: [
      user_data_128: :id,
      user_data_64: {:integer, @u64},
      user_data_32: {:integer, @u32},
      ledger: {:integer, @u32},
      code: {:integer, @u16},
      timestamp_min: :timestamp,
      timestamp_max: :timestamp,
      limit: :limit,
      flags: {:flags, [:reversed]}
    ]
  }

  # Without these arguments TigerBeetle returns nothing for any call.
  @required %{account: [:account_id, :limit, :flags], query: [:limit]}

  @operations %{
    AshTigerBeetle.Actions.LookupAccounts => :lookup_accounts,
    AshTigerBeetle.Actions.LookupTransfers => :lookup_transfers,
    AshTigerBeetle.Actions.GetAccountTransfers => :get_account_transfers,
    AshTigerBeetle.Actions.GetAccountBalances => :get_account_balances,
    AshTigerBeetle.Actions.QueryAccounts => :query_accounts,
    AshTigerBeetle.Actions.QueryTransfers => :query_transfers
  }

  @modules Map.new(@operations, fn {module, op} -> {op, module} end)

  @doc "The read action modules, each with its TigerBeetle operation."
  def operations, do: @operations

  @doc "The filter of an operation: :account, :query, or nil for a lookup."
  def filter(op) when op in [:get_account_transfers, :get_account_balances], do: :account
  def filter(op) when op in [:query_accounts, :query_transfers], do: :query
  def filter(op) when op in [:lookup_accounts, :lookup_transfers], do: nil

  @doc "The options of an operation's action module."
  def options(:get_account_balances), do: [:check_empty]
  def options(_op), do: []

  @doc """
  The arguments an action of the operation can declare, as {name, Ash type}, and the
  names it must declare.
  """
  def arguments(op) do
    case filter(op) do
      nil ->
        {[ids: {:array, ID}], [:ids]}

      filter ->
        {Enum.map(@fields[filter], fn {name, kind} -> {name, type(kind)} end), @required[filter]}
    end
  end

  @doc """
  The arguments that a generated action declares, as {name, Ash type}: the same as
  `arguments/1`, but the u32 and u64 fields have the types `AshTigerBeetle.Type.Unsigned32` and
  `AshTigerBeetle.Type.Unsigned64`, which GraphQL writes as strings (`Int` has 32 bits, signed). An
  argument that an app declares itself can have the plain integer type; both fit.
  """
  def generated_arguments(op) do
    case filter(op) do
      nil ->
        arguments(op)

      filter ->
        {Enum.map(@fields[filter], fn {name, kind} -> {name, wire_type(kind)} end),
         @required[filter]}
    end
  end

  defp wire_type({:integer, @u64}), do: AshTigerBeetle.Type.Unsigned64
  defp wire_type({:integer, @u32}), do: AshTigerBeetle.Type.Unsigned32
  defp wire_type(:timestamp), do: AshTigerBeetle.Type.Unsigned64
  defp wire_type(kind), do: type(kind)

  defp type(:id), do: ID
  defp type({:integer, _max}), do: Ash.Type.Integer
  defp type(:limit), do: Ash.Type.Integer
  defp type(:timestamp), do: Ash.Type.Integer
  defp type({:flags, _names}), do: {:array, Ash.Type.Atom}

  @doc "Runs the read of `op` for an action input, in an action span."
  def run(op, input, opts, tracer) do
    Required.check!(input.resource, "the generic action #{inspect(@modules[op])}")

    meta = %{resource: input.resource, action: input.action.name, kind: :read, change: nil}
    AshTigerBeetle.Telemetry.action_span(meta, tracer, fn -> read(op, input, opts) end)
  end

  defp read(op, input, _opts) when op in [:lookup_accounts, :lookup_transfers] do
    wires = Enum.map(Map.get(input.arguments, :ids) || [], &ID.to_wire/1)

    with {:ok, raw} <- lookup(op, wires),
         :ok <- Tenant.check_records(input.resource, input.tenant, kind(op), raw) do
      records = Map.new(raw, &{&1.id, convert(op, &1)})
      {:ok, Enum.map(wires, &Map.get(records, &1))}
    end
  end

  # With a tenant check, the Account is looked up before the read: its ledger and code are
  # not in the result of the read. A missing Account has no balances, so there is no read.
  defp read(:get_account_balances = op, input, opts) do
    with {:ok, filter} <- build(filter(op), input.arguments) do
      if Tenant.hook(input.resource),
        do: checked_balances(filter, input, opts),
        else: plain_read(op, filter, input, opts)
    end
  end

  defp read(op, input, opts) do
    with {:ok, filter} <- build(filter(op), input.arguments) do
      plain_read(op, filter, input, opts)
    end
  end

  defp plain_read(op, filter, input, opts) do
    with {:ok, raw} <- fetch(op, filter),
         :ok <- Tenant.check_records(input.resource, input.tenant, kind(op), raw) do
      empty(op, Enum.map(raw, &convert(op, &1)), filter, input.arguments, opts)
    end
  end

  defp checked_balances(filter, input, opts) do
    account_id = input.arguments.account_id

    case Client.lookup_accounts([ID.to_wire(account_id)]) do
      {:ok, []} ->
        if Keyword.get(opts, :check_empty, true),
          do: {:error, account_not_found(account_id)},
          else: {:ok, []}

      {:ok, [account]} ->
        with :ok <- Tenant.check_records(input.resource, input.tenant, :account, [account]),
             {:ok, raw} <- fetch(:get_account_balances, filter) do
          balances_of(account, account_id, Enum.map(raw, &Read.account_balance/1), opts)
        end

      error ->
        error
    end
  end

  # The Account is known here, so an empty list is classified without a second lookup.
  defp balances_of(account, account_id, [], opts) do
    if Keyword.get(opts, :check_empty, true),
      do: classify(account, account_id),
      else: {:ok, []}
  end

  defp balances_of(_account, _account_id, balances, _opts), do: {:ok, balances}

  defp kind(op) when op in [:lookup_accounts, :query_accounts], do: :account
  defp kind(_op), do: :transfer

  defp convert(op, record) when op in [:lookup_accounts, :query_accounts],
    do: Read.account(record)

  defp convert(:get_account_balances, record), do: Read.account_balance(record)
  defp convert(_op, record), do: Read.transfer(record)

  defp lookup(_op, []), do: {:ok, []}
  defp lookup(:lookup_accounts, wires), do: Client.lookup_accounts(wires)
  defp lookup(:lookup_transfers, wires), do: Client.lookup_transfers(wires)

  defp fetch(:get_account_transfers, filter), do: Client.get_account_transfers(filter)
  defp fetch(:get_account_balances, filter), do: Client.get_account_balances(filter)
  defp fetch(:query_accounts, filter), do: Client.query_accounts(filter)
  defp fetch(:query_transfers, filter), do: Client.query_transfers(filter)

  # TigerBeetle gives an empty list for an Account without the history flag and for a
  # missing Account, the same as for a filter that matched nothing. One lookup tells them
  # apart, unless the action turns it off.
  defp empty(:get_account_balances, [], _filter, arguments, opts) do
    if Keyword.get(opts, :check_empty, true),
      do: check_empty(arguments.account_id),
      else: {:ok, []}
  end

  defp empty(_op, records, _filter, _arguments, _opts), do: {:ok, records}

  defp check_empty(account_id) do
    case Client.lookup_accounts([ID.to_wire(account_id)]) do
      {:ok, []} -> {:error, account_not_found(account_id)}
      {:ok, [account]} -> classify(account, account_id)
      error -> error
    end
  end

  defp account_not_found(account_id),
    do: AccountNotFound.exception(account_id: account_id, field: :account_id)

  # An empty reply for an Account that exists: no history flag is an error, because the
  # Account has no balances to give; otherwise the history is empty.
  defp classify(%{flags: %{history: false}}, account_id) do
    {:error,
     InvalidArgument.exception(
       field: :account_id,
       value: account_id,
       message:
         "the Account has no history flag, so TigerBeetle keeps no balances for it and " <>
           "get_account_balances is always empty. The flag is set when the Account is " <>
           "created; it cannot be added later"
     )}
  end

  defp classify(_account, _account_id), do: {:ok, []}

  # The tigerbeetlex filter from the arguments, or the InvalidArgument of the first
  # argument that is wrong.
  defp build(filter, arguments) do
    fields = @fields[filter]

    with {:ok, values} <- values(fields, arguments),
         :ok <- check(filter, values) do
      {:ok, to_struct(filter, values)}
    end
  end

  defp values(fields, arguments) do
    Enum.reduce_while(fields, {:ok, %{}}, fn {name, kind}, {:ok, acc} ->
      case value(kind, Map.get(arguments, name)) do
        {:ok, value} -> {:cont, {:ok, Map.put(acc, name, value)}}
        {:error, message} -> {:halt, {:error, invalid(name, message, Map.get(arguments, name))}}
      end
    end)
  end

  defp value(:id, nil), do: {:ok, nil}
  defp value(:id, id), do: {:ok, id}

  defp value({:integer, _max}, nil), do: {:ok, 0}

  defp value({:integer, max}, n) when is_integer(n) and n >= 0 and n <= max, do: {:ok, n}

  defp value({:integer, max}, n),
    do: {:error, "must be an integer from 0 to #{max}, got: #{inspect(n)}"}

  defp value(:timestamp, nil), do: {:ok, 0}

  defp value(:timestamp, n) when is_integer(n) and n >= 0 and n <= @timestamp_max, do: {:ok, n}

  defp value(:timestamp, n) do
    {:error,
     "must be an integer from 0 to #{@timestamp_max}, got: #{inspect(n)}. TigerBeetle " <>
       "timestamps are below 2^63, and it returns nothing for a bound above that"}
  end

  defp value(:limit, n) when is_integer(n) and n >= 1 and n <= @reply_max, do: {:ok, n}

  defp value(:limit, n) do
    {:error,
     "must be an integer from 1 to #{@reply_max}, got: #{inspect(n)}. TigerBeetle returns " <>
       "nothing for limit 0, and one reply holds at most #{@reply_max} results. Read the " <>
       "next page with timestamp_min set to the last timestamp + 1 (with :reversed, " <>
       "timestamp_max set to the last timestamp - 1): both bounds are inclusive"}
  end

  defp value({:flags, _names}, nil), do: {:ok, []}

  defp value({:flags, names}, flags) when is_list(flags) do
    case Enum.reject(flags, &(&1 in names)) do
      [] -> {:ok, flags}
      unknown -> {:error, "unknown flags #{inspect(unknown)}; the flags are #{inspect(names)}"}
    end
  end

  defp value({:flags, names}, other),
    do: {:error, "must be a list of the flags #{inspect(names)}, got: #{inspect(other)}"}

  # A filter that TigerBeetle would answer with nothing is refused before the request.
  defp check(:account, values) do
    with :ok <- check_account_id(values.account_id),
         :ok <- check_account_flags(values.flags),
         do: check_timestamps(values)
  end

  defp check(_filter, values), do: check_timestamps(values)

  defp check_account_id(nil),
    do:
      {:error,
       invalid(:account_id, "is required: TigerBeetle returns nothing for Account id 0", nil)}

  defp check_account_id(account_id) do
    case ID.to_wire(account_id) do
      @id_zero ->
        {:error,
         invalid(
           :account_id,
           "is the id 0: no Account can have it, so TigerBeetle returns nothing",
           account_id
         )}

      @id_max ->
        {:error,
         invalid(
           :account_id,
           "is the largest id, 2^128 - 1: no Account can have it, so TigerBeetle returns nothing",
           account_id
         )}

      _other ->
        :ok
    end
  end

  defp check_account_flags(flags) do
    if Enum.any?([:debits, :credits], &(&1 in flags)),
      do: :ok,
      else:
        {:error,
         invalid(
           :flags,
           "must hold :debits, :credits or both: TigerBeetle returns nothing without them",
           flags
         )}
  end

  defp check_timestamps(%{timestamp_min: min, timestamp_max: max}) when max != 0 and min > max,
    do:
      {:error,
       invalid(
         :timestamp_min,
         "is after timestamp_max (#{max}): TigerBeetle returns nothing",
         min
       )}

  defp check_timestamps(_values), do: :ok

  defp invalid(field, message, value),
    do: InvalidArgument.exception(field: field, message: message, value: value)

  defp to_struct(:account, values) do
    %TigerBeetlex.AccountFilter{
      account_id: ID.to_wire(values.account_id),
      user_data_128: wire(values.user_data_128),
      user_data_64: values.user_data_64,
      user_data_32: values.user_data_32,
      code: values.code,
      timestamp_min: values.timestamp_min,
      timestamp_max: values.timestamp_max,
      limit: values.limit,
      flags: struct!(TigerBeetlex.AccountFilterFlags, Enum.map(values.flags, &{&1, true}))
    }
  end

  defp to_struct(:query, values) do
    %TigerBeetlex.QueryFilter{
      user_data_128: wire(values.user_data_128),
      user_data_64: values.user_data_64,
      user_data_32: values.user_data_32,
      ledger: values.ledger,
      code: values.code,
      timestamp_min: values.timestamp_min,
      timestamp_max: values.timestamp_max,
      limit: values.limit,
      flags: struct!(TigerBeetlex.QueryFilterFlags, Enum.map(values.flags, &{&1, true}))
    }
  end

  defp wire(nil), do: <<0::128>>
  defp wire(id), do: ID.to_wire(id)
end
