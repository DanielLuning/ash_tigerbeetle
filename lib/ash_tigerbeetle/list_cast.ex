defmodule AshTigerBeetle.ListCast do
  @moduledoc false

  alias Ash.Error.Changes.InvalidAttribute

  # The list cast of the typed structs AshTigerBeetle.Transfer and AshTigerBeetle.Account.
  #
  # For an argument {:array, Transfer}, Ash casts and checks each element about five times
  # (new/1, cast_input/2, the subtype's cast and check, and the array's check), so each id
  # is decoded several times and several copies of a long list stay live. new/1 alone
  # casts and checks each field once and gives the same errors, so the typed structs
  # override cast_input_array/2 to call it once for each element, and
  # apply_constraints_array/2 to check nothing more. Ash's array options (nil_items?,
  # remove_nil_items?, min_length, max_length) still apply.
  #
  # The result is the one of Ash's own list path: the same values, and the same error
  # with the element's index in its path, first bad element only. Two differences: an
  # element that is not a map is an "is invalid" error (new/1 raised), and a range error
  # keeps its value (new/1 lost it). The first gets the path [argument, index] of the
  # other list errors.

  @doc "Casts a list for the typed struct `module`; `new` is its `new/1`."
  def cast(nil, _module, _new), do: {:ok, nil}

  def cast(list, module, new) when is_list(list) do
    list
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, []}, fn {item, index}, {:ok, acc} ->
      case cast_one(item, module, new) do
        {:ok, value} -> {:cont, {:ok, [value | acc]}}
        {:error, error} -> {:halt, {:error, at(error, item, index)}}
        :error -> {:halt, {:error, at(not_a_map(item), item, index)}}
      end
    end)
    |> case do
      {:ok, acc} -> {:ok, :lists.reverse(acc)}
      error -> error
    end
  end

  # The common inputs take one new/1. A struct of the module goes through new/1 as a map:
  # new/1 does not check a struct's fields.
  defp cast_one(%module{} = item, module, new), do: new.(Map.from_struct(item))

  defp cast_one(item, _module, new) when is_map(item) and not is_struct(item), do: new.(item)

  defp cast_one(item, module, new) when is_list(item) do
    if Enum.all?(item, &match?({_, _}, &1)),
      do: cast_one(Map.new(item), module, new),
      else: :error
  end

  # Anything else that Ash's cast of one element takes (nil, a JSON string, another
  # struct) goes through it, so it keeps its result.
  defp cast_one(item, module, _new) when is_nil(item) or is_binary(item) or is_struct(item) do
    with {:ok, value} <- Ash.Type.cast_input(module, item),
         {:ok, constraints} <- Ash.Type.init(module, []) do
      Ash.Type.apply_constraints(module, value, constraints)
    end
  end

  defp cast_one(_item, _module, _new), do: :error

  # An element that is not a map. Ash's form for a bad list element names the argument and
  # prints the whole list, which can hold thousands of events; this error names the element
  # (path [argument, index]) as the other list errors do, and prints only the element.
  defp not_a_map(item),
    do: InvalidAttribute.exception(message: "is invalid", value: item)

  # The same error forms as Ash's own list cast.
  defp at(error, item, index) do
    error
    |> errors()
    |> Enum.map(fn
      message when is_binary(message) ->
        [message: message, index: index, path: [index]]

      error when is_exception(error) ->
        error
        |> Ash.Error.to_ash_error()
        |> keep_value(item)
        |> Ash.Error.set_path([index])

      keyword ->
        keyword
        |> Keyword.put(:index, index)
        |> Keyword.update(:path, [index], &[index | &1])
    end)
  end

  # One error or a list of errors; a keyword list is one error.
  defp errors(error) when is_list(error) and error != [] do
    if Keyword.keyword?(error), do: [error], else: error
  end

  defp errors(error), do: [error]

  # A constraint error of a field (a range, for example) comes without the value.
  defp keep_value(%InvalidAttribute{field: field, value: nil} = error, item)
       when is_atom(field) and not is_nil(field) do
    case value_of(item, field) do
      nil -> error
      value -> %{error | value: value}
    end
  end

  defp keep_value(error, _item), do: error

  defp value_of(item, field) when is_map(item),
    do: Map.get(item, field, Map.get(item, Atom.to_string(field)))

  defp value_of(item, field) when is_list(item) do
    if Enum.all?(item, &match?({_, _}, &1)), do: value_of(Map.new(item), field)
  end

  defp value_of(_item, _field), do: nil
end
