defmodule AshTigerBeetle.Type.Unsigned do
  @moduledoc false
  # The part that `AshTigerBeetle.Type.Unsigned64` and `AshTigerBeetle.Type.Unsigned32` share: the check of
  # a string before Ash converts it, and the two JSON schemas.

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

  @doc "The schema of a value that the API writes as a JSON number."
  def read_schema(description, extra \\ %{}) do
    Map.merge(%{"type" => "integer", "minimum" => 0, "description" => description}, extra)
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

  # One pass over the binary, with no list of its bytes.
  defp digits?(<<char, rest::binary>>) when char in ?0..?9, do: digits?(rest)
  defp digits?(<<>>), do: true
  defp digits?(_other), do: false
end
