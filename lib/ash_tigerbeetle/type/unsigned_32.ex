defmodule AshTigerBeetle.Type.Unsigned32 do
  @moduledoc """
  An unsigned 32-bit integer: the type of the fields `ledger`, `user_data_32` and `timeout`, and
  of the read arguments of the same names.

  The value is an Elixir integer from 0 to 2^32 - 1, as for `Ash.Type.Integer`. The type is
  a new type of it, so a code that accepts an `Ash.Type.Integer` accepts this type too. Input is
  an integer in range or a string of decimal digits; a sign, a space, a fraction and an
  exponent are refused, and a string of more than 10 digits is refused before it is converted.

  ## The wire forms

    * JSON:API: a JSON number. A request can write a number or a string of digits.
    * GraphQL: a `String`, in both directions. `Int` is a signed 32-bit integer, so it cannot
      hold a value above 2^31 - 1.

  The type is for the fields of the structs of this package and for the arguments of its
  actions. It has no column design: a column that holds a u32 needs `bigint`.
  """

  use Ash.Type.NewType,
    subtype_of: :integer,
    constraints: [min: 0, max: 4_294_967_295]

  alias AshTigerBeetle.Type.Unsigned
  require Unsigned

  @max 4_294_967_295
  @max_digits 10
  @description "An unsigned 32-bit integer, from 0 to 4294967295."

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
  Unsigned.wire_forms(@description, @max_digits, %{"maximum" => @max})
end
