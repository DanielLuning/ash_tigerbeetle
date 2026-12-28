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

  A value that is not an id is refused with a message that says what an id is. A text of
  exactly 16 characters has 16 bytes, so the type cannot tell it from a raw binary: its
  message says what an id is and also names the byte order.

  The full range is allowed, including 0 and 2^128 - 1. TigerBeetle refuses them where they
  are wrong, with its own statuses.
  """

  use Ash.Type

  @max Bitwise.bsl(1, 128) - 1

  # What an id is, for a value that is not one. Ash puts the name of the field before it.
  @not_an_id "must be a TigerBeetle id: a UUID string (32 hex digits in groups of " <>
               "8-4-4-4-12, with dashes) or an integer from 0 to 2^128 - 1"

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

  # The type cannot tell a text of 16 characters (an order number) from 16 raw bytes, so
  # the message is for both: what an id is, and why raw bytes are refused.
  def cast_input(<<_::binary-size(16)>>, _) do
    {:error,
     message:
       @not_an_id <>
         ". A value of 16 bytes can also be a raw binary, which has no known byte order: " <>
         "use AshTigerBeetle.Type.ID.from_wire/1 for tigerbeetlex bytes"}
  end

  def cast_input(value, _) when is_integer(value) and value >= 0 and value <= @max,
    do: {:ok, from_integer(value)}

  def cast_input(value, _) when is_binary(value) or is_integer(value),
    do: {:error, message: @not_an_id}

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

  # A keyset of a page sorted by the id holds the embedded form, and the client sends it
  # back. Only that form is accepted here: the string of 36 characters, not an integer.
  @impl true
  def cast_from_untrusted_embedded(value, _) when is_binary(value) and byte_size(value) == 36,
    do: parse(value)

  def cast_from_untrusted_embedded(_, _), do: :error

  # The wire forms, as plain functions: AshJsonApi and AshGraphql call them by name, and the
  # type needs neither package. An id is a string in both APIs, because a u128 is more than
  # a JSON number can hold. The schema is the same for a read and a write: a request that
  # writes the id as a number is refused, because the number is rounded in many clients.
  @uuid_pattern "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"

  @doc false
  def json_schema(_constraints) do
    %{
      "type" => "string",
      "pattern" => @uuid_pattern,
      "description" => "A TigerBeetle id: an unsigned 128-bit integer, as a UUID string."
    }
  end

  @doc false
  def graphql_type(_constraints), do: :id

  @doc false
  def graphql_input_type(_constraints), do: :id

  @impl true
  def cast_atomic(new_value, _constraints), do: {:atomic, new_value}

  @impl true
  def matches_type?(value, _), do: match?({:ok, _}, parse(value))

  @doc "The id of a tigerbeetlex 16-byte little-endian binary."
  def from_wire(<<int::unsigned-little-128>>), do: from_integer(int)

  @doc "The tigerbeetlex 16-byte little-endian binary of an id. `nil` is 0."
  def to_wire(nil), do: <<0::128>>

  def to_wire(id) when is_binary(id) do
    case decode(id) do
      {:ok, <<int::unsigned-big-128>>} -> <<int::unsigned-little-128>>
      :error -> raise ArgumentError, "not a TigerBeetle id: #{inspect(id)}"
    end
  end

  @doc false
  # {:ok, wire} for an 8-4-4-4-12 string in either case, :error otherwise.
  def string_to_wire(string) do
    case decode(string) do
      {:ok, <<int::unsigned-big-128>>} -> {:ok, <<int::unsigned-little-128>>}
      :error -> :error
    end
  end

  @doc "The id of a u128."
  def from_integer(int) when is_integer(int) and int >= 0 and int <= @max,
    do: format(<<int::unsigned-big-128>>)

  @doc "The u128 of an id string. Raises `ArgumentError` for a string that is not an id."
  def to_integer(id) do
    case decode(id) do
      {:ok, <<int::unsigned-big-128>>} -> int
      :error -> raise ArgumentError, "not a TigerBeetle id: #{inspect(id)}"
    end
  end

  # Exactly 8-4-4-4-12 hex digits with dashes; returns the lower-case form.
  # The canonical string: a lower-case one is returned as it is; an upper- or mixed-case one
  # is lower-cased. Base.decode16 checks the hex digits and decodes in one step (the
  # character-by-character check and a Unicode downcase were measured as most of the cost of
  # each event).
  defp parse(string) do
    case decode(string, :lower) do
      {:ok, _} ->
        {:ok, string}

      :error ->
        case decode(string) do
          {:ok, bytes} -> {:ok, format(bytes)}
          :error -> {:error, message: @not_an_id}
        end
    end
  end

  # The 16 big-endian bytes of an 8-4-4-4-12 string, with hex digits in the given letter
  # case: `:mixed` takes either case, `:lower` only lower case.
  defp decode(string, letter_case \\ :mixed)

  defp decode(
         <<a::binary-8, ?-, b::binary-4, ?-, c::binary-4, ?-, d::binary-4, ?-, e::binary-12>>,
         letter_case
       ),
       do: Base.decode16(a <> b <> c <> d <> e, case: letter_case)

  defp decode(_string, _letter_case), do: :error

  # One binary built from the 32 nibbles, with no intermediate binaries: each read formats
  # several ids for each row, and five Base.encode16 calls joined together cost about
  # fifteen times as much.
  defp format(
         <<a1::4, a2::4, a3::4, a4::4, a5::4, a6::4, a7::4, a8::4, b1::4, b2::4, b3::4, b4::4,
           c1::4, c2::4, c3::4, c4::4, d1::4, d2::4, d3::4, d4::4, e1::4, e2::4, e3::4, e4::4,
           e5::4, e6::4, e7::4, e8::4, e9::4, e10::4, e11::4, e12::4>>
       ) do
    <<h(a1), h(a2), h(a3), h(a4), h(a5), h(a6), h(a7), h(a8), ?-, h(b1), h(b2), h(b3), h(b4), ?-,
      h(c1), h(c2), h(c3), h(c4), ?-, h(d1), h(d2), h(d3), h(d4), ?-, h(e1), h(e2), h(e3), h(e4),
      h(e5), h(e6), h(e7), h(e8), h(e9), h(e10), h(e11), h(e12)>>
  end

  @compile {:inline, h: 1}
  for {nibble, char} <- Enum.zip(0..15, ~c"0123456789abcdef") do
    defp h(unquote(nibble)), do: unquote(char)
  end
end
