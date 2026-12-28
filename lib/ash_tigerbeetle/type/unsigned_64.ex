defmodule AshTigerBeetle.Type.Unsigned64 do
  @moduledoc """
  An unsigned 64-bit integer: the type of the fields `timestamp` and `user_data_64`, and of the
  read arguments of the same names.

  The value is an Elixir integer from 0 to 2^64 - 1, as for `Ash.Type.Integer`. The type is
  a new type of it, so a code that accepts an `Ash.Type.Integer` accepts this type too. Input is
  an integer in range or a string of decimal digits; a sign, a space, a fraction and an
  exponent are refused, and a string of more than 20 digits is refused before it is converted.

  ## The wire forms

  The type declares the form of its value in each API, with plain functions that need no
  other package:

    * JSON:API: a JSON number. AshJsonApi writes the Elixir value as it is and has no hook for
      a type, so the value cannot be a string. A request can write a number or a string of
      digits.
    * GraphQL: a `String`, in both directions. `Int` is 32 bits.

  A JavaScript client reads every JSON number as a 64-bit float, which is exact only up to
  2^53 - 1 (9007199254740991). A TigerBeetle `timestamp` is in nanoseconds since 1970, about
  1.8e18, so a JavaScript client rounds each one it reads from JSON:API. Use the
  GraphQL string, or read the response with a parser that keeps big numbers exact. See the
  guide "JSON:API and GraphQL".

  The type is for the fields of the structs of this package and for the arguments of its
  actions. It has no column design: a column that holds a u64 needs `numeric`, and `bigint`
  holds up to 2^63 - 1.
  """

  use Ash.Type.NewType,
    subtype_of: :integer,
    constraints: [min: 0, max: 18_446_744_073_709_551_615]

  alias AshTigerBeetle.Type.Unsigned
  require Unsigned

  @max 18_446_744_073_709_551_615
  @max_digits 20
  @description "An unsigned 64-bit integer, from 0 to 18446744073709551615. A JavaScript " <>
                 "client reads a JSON number above 9007199254740991 with a rounding error."

  @impl true
  def cast_input(value, constraints),
    do: Unsigned.cast_input(value, @max_digits, @max, &super(&1, constraints))

  # A keyset of a page sorted by this field holds the integer, and the client sends it back.
  # The cast of the integer type does not check the range, so this one does.
  @impl true
  def cast_from_untrusted_embedded(value, _constraints) when is_integer(value),
    do: Unsigned.check_range(value, @max)

  def cast_from_untrusted_embedded(_, _), do: :error

  # AshJsonApi reads the JSON schemas for the OpenAPI document and for the check of a request
  # body. The wire form in GraphQL is a string, in both directions.
  Unsigned.wire_forms(@description, @max_digits)
end
