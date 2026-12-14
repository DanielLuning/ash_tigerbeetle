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

  @max 4_294_967_295
  @max_digits 10
  @description "An unsigned 32-bit integer, from 0 to 4294967295."

  @impl true
  def cast_input(value, constraints) when is_binary(value) do
    with :ok <- Unsigned.check_string(value, @max_digits),
         {:ok, value} <- super(value, constraints),
         do: Unsigned.check_range(value, @max)
  end

  def cast_input(value, constraints) do
    with {:ok, value} <- super(value, constraints), do: Unsigned.check_range(value, @max)
  end

  # AshJsonApi calls these for the OpenAPI document and for the check of a request body.
  def json_schema(_constraints),
    do: Unsigned.read_schema(@description, %{"maximum" => 4_294_967_295})

  def json_write_schema(_constraints),
    do: Unsigned.write_schema(@description, @max_digits, %{"maximum" => 4_294_967_295})

  # The wire form in GraphQL is a string, in both directions.
  def graphql_type(_constraints), do: :string
  def graphql_input_type(_constraints), do: :string
end
