defmodule AshTigerBeetle.Type.ID do
  @moduledoc """
  A TigerBeetle id: an unsigned 128-bit integer, as a lower-case UUID string.

  Used for `id`, `debit_account_id`, `credit_account_id`, `pending_id` and
  `user_data_128`, and for the attributes that hold an Account id.

  The value is the big-endian hex of the u128 in UUID form, for example
  `"019535d9-3df7-79fb-b466-fa907fa17f9e"`. It is the same as the Postgres `uuid` text, so a
  UUIDv7 primary key is an id without conversion: its high 48 bits are the millisecond, as in
  TigerBeetle's time-based ids. Storage is Postgres `uuid`.

  ## Input

    * A UUID string: 32 hex digits in groups of 8-4-4-4-12 with dashes, either case.
      A sign, a space, braces, `0x` and a string without dashes are refused.
    * An integer from 0 to 2^128 - 1.
    * A raw 16-byte binary is refused: its byte order is not known (tigerbeetlex bytes are
      little-endian, `Ecto.UUID` bytes are big-endian). Use `from_wire/1` for tigerbeetlex
      bytes.

  The full range is allowed, including 0 and 2^128 - 1. TigerBeetle refuses them where they
  are wrong, with its own statuses.
  """

  use Ash.Type

  @max Bitwise.bsl(1, 128) - 1

  @impl true
  def storage_type(_constraints), do: :uuid

  @impl true
  def generator(_constraints) do
    StreamData.one_of([
      StreamData.member_of([0, 1, @max - 1, @max]),
      StreamData.integer(0..@max)
    ])
    |> StreamData.map(&from_integer/1)
  end

  @impl true
  def cast_input(nil, _), do: {:ok, nil}
  def cast_input(value, _) when is_binary(value) and byte_size(value) == 36, do: parse(value)

  def cast_input(<<_::binary-size(16)>>, _) do
    {:error,
     message:
       "a 16-byte binary has no known byte order; use AshTigerBeetle.Type.ID.from_wire/1 " <>
         "for tigerbeetlex bytes or a UUID string"}
  end

  def cast_input(value, _) when is_integer(value) and value >= 0 and value <= @max,
    do: {:ok, from_integer(value)}

  def cast_input(_, _), do: :error

  @impl true
  def cast_stored(nil, _), do: {:ok, nil}
  def cast_stored(<<int::unsigned-big-128>>, _), do: {:ok, from_integer(int)}
  def cast_stored(value, _) when is_binary(value) and byte_size(value) == 36, do: parse(value)
  def cast_stored(_, _), do: :error

  @impl true
  def dump_to_native(nil, _), do: {:ok, nil}

  def dump_to_native(value, _) do
    case parse(value) do
      {:ok, string} -> {:ok, <<to_integer(string)::unsigned-big-128>>}
      _ -> :error
    end
  end

  @impl true
  def dump_to_embedded(value, constraints), do: cast_input(value, constraints)

  @impl true
  def cast_atomic(new_value, _constraints), do: {:atomic, new_value}

  @impl true
  def matches_type?(value, _), do: match?({:ok, _}, parse(value))

  @doc "The id of a tigerbeetlex 16-byte little-endian binary."
  def from_wire(<<int::unsigned-little-128>>), do: from_integer(int)

  @doc "The tigerbeetlex 16-byte little-endian binary of an id. `nil` is 0."
  def to_wire(nil), do: <<0::128>>
  def to_wire(id) when is_binary(id), do: <<to_integer(id)::unsigned-little-128>>

  @doc "The id of a u128."
  def from_integer(int) when is_integer(int) and int >= 0 and int <= @max do
    <<a::binary-8, b::binary-4, c::binary-4, d::binary-4, e::binary-12>> =
      int |> Integer.to_string(16) |> String.downcase() |> String.pad_leading(32, "0")

    a <> "-" <> b <> "-" <> c <> "-" <> d <> "-" <> e
  end

  @doc "The u128 of an id string. Raises `ArgumentError` for a string that is not an id."
  def to_integer(id) do
    case parse(id) do
      {:ok, <<a::binary-8, ?-, b::binary-4, ?-, c::binary-4, ?-, d::binary-4, ?-, e::binary-12>>} ->
        String.to_integer(a <> b <> c <> d <> e, 16)

      _ ->
        raise ArgumentError, "not a TigerBeetle id: #{inspect(id)}"
    end
  end

  # Exactly 8-4-4-4-12 hex digits with dashes; returns the lower-case form.
  defp parse(
         <<a::binary-8, ?-, b::binary-4, ?-, c::binary-4, ?-, d::binary-4, ?-, e::binary-12>> =
           string
       ) do
    if hex?(a) and hex?(b) and hex?(c) and hex?(d) and hex?(e),
      do: {:ok, String.downcase(string)},
      else: {:error, message: "not a UUID string"}
  end

  defp parse(_), do: {:error, message: "not a UUID string"}

  defp hex?(digits), do: digits |> :binary.bin_to_list() |> Enum.all?(&hex_digit?/1)

  defp hex_digit?(c), do: c in ?0..?9 or c in ?a..?f or c in ?A..?F
end
