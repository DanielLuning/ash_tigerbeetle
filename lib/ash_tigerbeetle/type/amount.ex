defmodule AshTigerBeetle.Type.Amount do
  @moduledoc """
  A TigerBeetle amount: an unsigned 128-bit integer.

  Used for `amount` and the four balance fields. The value is an integer from 0 to
  2^128 - 1; storage is Postgres `numeric`, which keeps all 39 digits. Input is an integer
  in range or a string of decimal digits (the wire form for JSON and GraphQL clients, whose
  numbers cannot hold a u128). A sign, a space, a fraction and an exponent are refused. A
  string of more than 39 digits is refused as out of range, leading zeros included: the
  largest amount has 39 digits, and the type does not convert a longer string.

  `amount_max/0` is TigerBeetle's `AMOUNT_MAX` (2^128 - 1), the sentinel for "all" in a
  post and in balancing Transfers.

  ## Atomic updates

  An atomic expression, for example `atomic_update(:fee, expr(fee - ^arg(:correction)))`,
  gets a range check that the database evaluates before the write. A result below 0 or
  above 2^128 - 1 fails the action with `Ash.Error.Changes.InvalidChanges` ("must be from 0
  to 2^128 - 1"), class `:invalid`; the row stays as it was. Ash does not set the field on
  this error (`fields` is `nil`), the same as for its own `Integer` type.

  The check raises its error with the `ash_raise_error` function, which AshPostgres installs
  only when the repo lists `"ash-functions"` in `installed_extensions/0` (AshPostgres's
  installer adds it, and AshPostgres warns at compile time when it is missing). Without the
  function, every atomic update that writes an expression to the attribute fails, also one
  in range. When the repo does not list `"ash-functions"`, Ash refuses the expression before
  any SQL (`Ash.Error.Invalid`: the data layer "does not support the function"). When the
  repo lists it but the database has no such function, Postgres reports `ash_raise_error`
  as an undefined function (`Ash.Error.Unknown`). In both cases set the constraint
  `atomic_range_check?: false` on the attribute; then a result out of range is written and
  fails only when Ash reads it back (`Ash.Error.Unknown`). An integer literal is checked in
  Elixir either way.

  Ash skips the check for an expression given as `{:atomic, expr}`, which includes
  `atomic_update/3` with `cast_atomic?: false`, and nothing in Ash checks a write outside
  Ash. The `numeric` column has no range of its own. To cover those paths too, declare a
  check constraint on your resource; the migration generator creates it:

      postgres do
        check_constraints do
          check_constraint :fee, "fee_is_an_amount",
            check: "fee >= 0 AND fee <= 340282366920938463463374607431768211455",
            message: "must be from 0 to 2^128 - 1"
        end
      end
  """

  use Ash.Type

  alias Ash.Error.Changes.InvalidChanges
  alias AshTigerBeetle.Type.Unsigned

  require Ash.Expr
  require Unsigned

  @max Bitwise.bsl(1, 128) - 1
  # The count of decimal digits of @max.
  @max_digits 39
  @range_message "must be from 0 to 2^128 - 1"

  @constraints [
    atomic_range_check?: [
      type: :boolean,
      default: true,
      doc: """
      Check the result of an atomic expression in the database (see "Atomic updates").
      Set `false` when the repo does not install AshPostgres's `"ash-functions"`.
      """
    ]
  ]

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

  # The length is checked before the conversion. The string comes from a client, and the
  # conversion of a long string of digits is slow (about 1 s for 1,000,000 digits) and
  # raises SystemLimitError for some millions of digits.
  def cast_input(value, _) when is_binary(value) do
    cond do
      value == "" or not Unsigned.digits?(value) ->
        {:error, message: "expected a string of decimal digits"}

      byte_size(value) > @max_digits ->
        {:error, message: @range_message}

      true ->
        check(String.to_integer(value))
    end
  end

  def cast_input(_, _), do: :error

  @impl true
  def cast_stored(nil, _), do: {:ok, nil}
  def cast_stored(value, _) when is_integer(value), do: check(value)

  def cast_stored(%Decimal{} = value, _) do
    if Decimal.integer?(value), do: check(Decimal.to_integer(value)), else: :error
  end

  # The embedded form (see dump_to_embedded/2), for a struct that an app keeps in a map or a
  # JSON attribute: a string of decimal digits.
  def cast_stored(value, constraints) when is_binary(value), do: cast_input(value, constraints)

  def cast_stored(_, _), do: :error

  @impl true
  def cast_from_embedded(value, constraints), do: cast_input(value, constraints)

  # A keyset of a page sorted by an amount holds the embedded form, and the client sends it
  # back. Only that form is accepted here: a string of decimal digits, checked as input is.
  @impl true
  def cast_from_untrusted_embedded(value, constraints) when is_binary(value),
    do: cast_input(value, constraints)

  def cast_from_untrusted_embedded(_, _), do: :error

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

  # The wire forms, as plain functions: AshJsonApi and AshGraphql call them by name, and the
  # type needs neither package.
  #
  # JSON:API writes the Elixir value as it is, so an amount is a JSON number on a read.
  # AshJsonApi has no hook for another form. A request can write a number or a string of
  # digits. A JavaScript client rounds a number above 9007199254740991. GraphQL has the hook:
  # an amount is a string in both directions.
  @description "An unsigned 128-bit integer, from 0 to 340282366920938463463374607431768211455. " <>
                 "A JavaScript client reads a JSON number above 9007199254740991 with a " <>
                 "rounding error."

  Unsigned.wire_forms(@description, @max_digits)

  @impl true
  def constraints, do: @constraints

  @impl true
  def apply_atomic_constraints(nil, _constraints), do: {:ok, nil}

  def apply_atomic_constraints(int, _constraints) when is_integer(int) do
    case check(int) do
      {:ok, _} -> {:ok, int}
      {:error, _} -> {:error, InvalidChanges.exception(message: @range_message)}
    end
  end

  def apply_atomic_constraints(value, constraints) do
    if Ash.Expr.expr?(value) and Keyword.get(constraints, :atomic_range_check?, true) do
      # A map as the error's input: the form Ash.Changeset.set_error_field/2 adds the field
      # to. At ash 3.38.1 it does not reach this error (not yet hydrated), so fields is nil.
      {:ok,
       Ash.Expr.expr(
         if ^value < 0 or ^value > ^@max do
           error(InvalidChanges, %{message: ^@range_message})
         else
           ^value
         end
       )}
    else
      {:ok, value}
    end
  end

  defp check(int) when is_integer(int) and int >= 0 and int <= @max, do: {:ok, int}
  defp check(_), do: {:error, message: @range_message}
end
