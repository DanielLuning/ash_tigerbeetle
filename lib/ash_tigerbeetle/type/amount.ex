defmodule AshTigerBeetle.Type.Amount do
  @moduledoc """
  A TigerBeetle amount: an unsigned 128-bit integer.

  Used for `amount` and the four balance fields. The value is an integer from 0 to
  2^128 - 1; storage is Postgres `numeric`, which keeps all 39 digits. Input is an integer
  in range or a string of decimal digits (the wire form for JSON and GraphQL clients, whose
  numbers cannot hold a u128). A sign, a space, a fraction and an exponent are refused.

  `amount_max/0` is TigerBeetle's `AMOUNT_MAX` (2^128 - 1), the sentinel for "all" in a
  post and in balancing Transfers.
  """

  use Ash.Type

  @max Bitwise.bsl(1, 128) - 1

  @doc "TigerBeetle's `AMOUNT_MAX`, 2^128 - 1."
  def amount_max, do: @max

  @impl true
  def storage_type(_constraints), do: :decimal

  @impl true
  def generator(_constraints) do
    StreamData.one_of([
      StreamData.member_of([0, 1, @max - 1, @max]),
      StreamData.integer(0..@max)
    ])
  end

  @impl true
  def cast_input(nil, _), do: {:ok, nil}
  def cast_input(value, _) when is_integer(value), do: check(value)

  def cast_input(value, _) when is_binary(value) do
    if value != "" and digits?(value),
      do: check(String.to_integer(value)),
      else: {:error, message: "expected a string of decimal digits"}
  end

  def cast_input(_, _), do: :error

  @impl true
  def cast_stored(nil, _), do: {:ok, nil}
  def cast_stored(value, _) when is_integer(value), do: check(value)

  def cast_stored(%Decimal{} = value, _) do
    if Decimal.integer?(value), do: check(Decimal.to_integer(value)), else: :error
  end

  def cast_stored(_, _), do: :error

  @impl true
  def dump_to_native(nil, _), do: {:ok, nil}

  def dump_to_native(value, constraints) do
    with {:ok, int} <- cast_input(value, constraints), do: {:ok, Decimal.new(int)}
  end

  @impl true
  def dump_to_embedded(value, constraints) do
    with {:ok, int} when is_integer(int) <- cast_input(value, constraints),
         do: {:ok, Integer.to_string(int)}
  end

  @impl true
  def cast_atomic(new_value, _constraints), do: {:atomic, new_value}

  defp check(int) when int >= 0 and int <= @max, do: {:ok, int}
  defp check(_), do: {:error, message: "must be from 0 to 2^128 - 1"}

  defp digits?(string), do: string |> :binary.bin_to_list() |> Enum.all?(&(&1 in ?0..?9))
end
