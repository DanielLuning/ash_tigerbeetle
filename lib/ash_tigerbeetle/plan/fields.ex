defmodule AshTigerBeetle.Plan.Fields do
  @moduledoc false
  # The fields and the flags of an Account and of a Transfer, and the conversion of one
  # value to the form that tigerbeetlex sends. The compile step and the run step of a plan
  # use the same tables, so a value that passes the compile step also passes the run step.

  alias AshTigerBeetle.Type

  @u16 Bitwise.bsl(1, 16) - 1
  @u32 Bitwise.bsl(1, 32) - 1
  @u64 Bitwise.bsl(1, 64) - 1

  @account_fields [
    id: :id,
    debits_pending: :amount,
    debits_posted: :amount,
    credits_pending: :amount,
    credits_posted: :amount,
    user_data_128: :id,
    user_data_64: {:uint, @u64},
    user_data_32: {:uint, @u32},
    ledger: {:uint, @u32},
    code: {:uint, @u16},
    flags: :flags,
    timestamp: {:uint, @u64}
  ]

  @transfer_fields [
    id: :id,
    debit_account_id: :id,
    credit_account_id: :id,
    amount: :amount,
    pending_id: :id,
    user_data_128: :id,
    user_data_64: {:uint, @u64},
    user_data_32: {:uint, @u32},
    timeout: {:uint, @u32},
    ledger: {:uint, @u32},
    code: {:uint, @u16},
    flags: :flags,
    timestamp: {:uint, @u64}
  ]

  @account_flags [
    :linked,
    :debits_must_not_exceed_credits,
    :credits_must_not_exceed_debits,
    :history,
    :imported,
    :closed
  ]

  @transfer_flags [
    :linked,
    :pending,
    :post_pending_transfer,
    :void_pending_transfer,
    :balancing_debit,
    :balancing_credit,
    :closing_debit,
    :closing_credit,
    :imported
  ]

  def fields(:account), do: @account_fields
  def fields(:transfer), do: @transfer_fields

  def flag_names(:account), do: @account_flags
  def flag_names(:transfer), do: @transfer_flags

  @doc "The change option that holds the event list."
  def option(:account), do: :accounts
  def option(:transfer), do: :transfers
  @doc "The typed struct of a kind."
  def struct_type(:account), do: AshTigerBeetle.Account
  def struct_type(:transfer), do: AshTigerBeetle.Transfer

  @doc "The tigerbeetlex struct of a kind."
  def struct_module(:account), do: TigerBeetlex.Account
  def struct_module(:transfer), do: TigerBeetlex.Transfer

  # The fields a `defaults` option may set (research-6je.33, Daniel 2026-12-01): ledger,
  # code, the two account ids and the user data. id, amount, flags, pending_id and timeout
  # stay on each spec. Fields named in neither list (timestamp, the Account balances) are
  # refused too: a later change can allow them, a later refusal would break resources.
  @default_fields [
    account: [:ledger, :code, :user_data_128, :user_data_64, :user_data_32],
    transfer: [
      :debit_account_id,
      :credit_account_id,
      :ledger,
      :code,
      :user_data_128,
      :user_data_64,
      :user_data_32
    ]
  ]

  @doc "The fields a `defaults` option may set."
  def default_fields(kind), do: Keyword.fetch!(@default_fields, kind)
  @doc "True for an Ash template value (`arg/1`, `context/1`, `actor/1`, `tenant/0`)."
  def template?(value) do
    case value do
      {:_arg, _} -> true
      {:_context, _} -> true
      {:_actor, _} -> true
      {:_tenant} -> true
      :_tenant -> true
      _ -> false
    end
  end

  @doc false
  # nil is 0 (no flags for flags), as TigerBeetle reads a missing field (section 4.3.1, item 6).
  def convert(_kind, :id, nil), do: {:ok, <<0::128>>}

  # A UUID string decodes straight to wire bytes; the check is the same as the cast's
  # (S3.5: the cast, then a second parse in to_wire, was part of the per-event cost).
  def convert(_kind, :id, <<_::binary-size(36)>> = value) do
    case Type.ID.string_to_wire(value) do
      {:ok, wire} -> {:ok, wire}
      :error -> {:error, "expected an id (a UUID string or an integer), got: #{inspect(value)}"}
    end
  end

  def convert(_kind, :id, value) do
    case Ash.Type.cast_input(Type.ID, value, []) do
      {:ok, id} when is_binary(id) -> {:ok, Type.ID.to_wire(id)}
      _ -> {:error, "expected an id (a UUID string or an integer), got: #{inspect(value)}"}
    end
  end

  def convert(_kind, :amount, nil), do: {:ok, 0}

  def convert(_kind, :amount, value) do
    case Ash.Type.cast_input(Type.Amount, value, []) do
      {:ok, int} when is_integer(int) -> {:ok, int}
      _ -> {:error, "expected an amount from 0 to 2^128 - 1, got: #{inspect(value)}"}
    end
  end

  def convert(_kind, {:uint, _max}, nil), do: {:ok, 0}

  def convert(_kind, {:uint, max}, value) when is_integer(value) and value >= 0 and value <= max,
    do: {:ok, value}

  def convert(_kind, {:uint, max}, value),
    do: {:error, "expected an integer from 0 to #{max}, got: #{inspect(value)}"}

  def convert(kind, :flags, nil), do: convert(kind, :flags, [])

  def convert(kind, :flags, flags) when is_list(flags) do
    names = flag_names(kind)

    case Enum.reject(flags, &(&1 in names)) do
      [] ->
        module =
          if kind == :account, do: TigerBeetlex.AccountFlags, else: TigerBeetlex.TransferFlags

        {:ok, struct!(module, Map.new(flags, &{&1, true}))}

      unknown ->
        {:error, "unknown #{kind} flag(s) #{inspect(unknown)}; the flags are #{inspect(names)}"}
    end
  end

  def convert(_kind, :flags, other),
    do: {:error, "expected a list of flag atoms, got: #{inspect(other)}"}
end
