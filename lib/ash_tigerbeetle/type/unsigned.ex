defmodule AshTigerBeetle.Type.Unsigned do
  @moduledoc false
  # The part that `AshTigerBeetle.Type.Unsigned64` and `AshTigerBeetle.Type.Unsigned32` share: the cast,
  # the check of a string before Ash converts it, and the wire forms. The amount and the
  # name types use its check of decimal digits, and the amount uses its wire forms.

  @doc """
  The `cast_input/2` of an unsigned integer type. `cast` is the conversion of the new type
  (its `super`); a string is checked before it and every value after it.
  """
  def cast_input(value, max_digits, max, cast) when is_binary(value) do
    with :ok <- check_string(value, max_digits),
         {:ok, value} <- cast.(value),
         do: check_range(value, max)
  end

  def cast_input(value, _max_digits, max, cast) do
    with {:ok, value} <- cast.(value), do: check_range(value, max)
  end

  @doc """
  Checks a string from a client: decimal digits only, and no more than `max_digits`. The
  check comes before the conversion: the conversion of a long string of digits is slow
  (about 1 s for 1,000,000 digits), and Ecto's integer cast also takes a sign.
  """
  def check_string(value, max_digits) do
    cond do
      value == "" or not digits?(value) ->
        {:error, message: "expected a string of decimal digits"}

      byte_size(value) > max_digits ->
        {:error, message: "is too large"}

      true ->
        :ok
    end
  end

  @doc """
  Checks the range. A new type applies the constraints that it declares only after
  `Ash.Type.init/2`, so the type does not rely on them: a direct `cast_input` is checked too.
  """
  def check_range(nil, _max), do: {:ok, nil}
  def check_range(value, max) when value >= 0 and value <= max, do: {:ok, value}
  def check_range(_value, max), do: {:error, message: "must be from 0 to #{max}"}

  @doc """
  Defines the casts of an unsigned integer type: `cast_input/2`, with the check of a string
  before the conversion of the integer type (its `super`) and the range after it; and
  `cast_from_untrusted_embedded/2`, for a keyset that a client sends back. That one takes
  only an integer in range: the callback of the integer type, which a new type inherits,
  does not check the range.
  """
  defmacro casts(max_digits, max) do
    quote do
      @impl true
      def cast_input(value, constraints),
        do:
          unquote(__MODULE__).cast_input(
            value,
            unquote(max_digits),
            unquote(max),
            &super(&1, constraints)
          )

      @impl true
      def cast_from_untrusted_embedded(value, _constraints) when is_integer(value),
        do: unquote(__MODULE__).check_range(value, unquote(max))

      def cast_from_untrusted_embedded(_value, _constraints), do: :error
    end
  end

  @doc "The schema of a value that the API writes as a JSON number."
  def read_schema(description, extra \\ %{}) do
    Map.merge(%{"type" => "integer", "minimum" => 0, "description" => description}, extra)
  end

  @doc """
  Defines the wire forms of an unsigned integer type, as plain functions that AshJsonApi and
  AshGraphql call by name, so the type needs neither package: `json_schema/1` and
  `json_write_schema/1` (a JSON number, and a request can also write a string of at most
  `max_digits` digits), and `graphql_type/1` and `graphql_input_type/1` (a string in both
  directions). `extra` is merged into the number schema.
  """
  defmacro wire_forms(description, max_digits, extra \\ quote(do: %{})) do
    quote do
      @doc false
      def json_schema(_constraints),
        do: unquote(__MODULE__).read_schema(unquote(description), unquote(extra))

      @doc false
      def json_write_schema(_constraints),
        do:
          unquote(__MODULE__).write_schema(
            unquote(description),
            unquote(max_digits),
            unquote(extra)
          )

      @doc false
      def graphql_type(_constraints), do: :string

      @doc false
      def graphql_input_type(_constraints), do: :string
    end
  end

  @doc "The schema of a value that a request can write as a JSON number or as a string."
  def write_schema(description, max_digits, extra \\ %{}) do
    %{
      "anyOf" => [
        read_schema(description, extra),
        %{"type" => "string", "pattern" => "^[0-9]+$", "maxLength" => max_digits}
      ]
    }
  end

  @doc """
  True when the binary has only decimal digits (an empty binary is true: the callers refuse
  it first). One pass over the binary, with no list of its bytes.
  """
  def digits?(<<char, rest::binary>>) when char in ?0..?9, do: digits?(rest)
  def digits?(<<>>), do: true
  def digits?(_other), do: false
end
