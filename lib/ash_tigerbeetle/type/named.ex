defmodule AshTigerBeetle.Type.Named do
  @moduledoc false
  # The shared part of AshTigerBeetle.Type.Ledger, AshTigerBeetle.Type.AccountCode and
  # AshTigerBeetle.Type.TransferCode: an Ash type whose value is a name or an integer.
  #
  # `use AshTigerBeetle.Type.Named, kind: kind, values: [name: integer, ...]` defines the
  # type in the calling module. The three public modules add the `kind`. The `Ecto.Enum`
  # model: the database holds the integer, Ash holds the name, and an integer that has no
  # name stays an integer, so a read never fails on a value that TigerBeetle accepted.
  #
  # It is a full `Ash.Type`, not an `Ash.Type.Enum` with overrides. With `Ash.Type.Enum` an
  # integer with no name makes a whole GraphQL query raise, and an atomic update with an
  # expression sends `lower(bigint)` to Postgres.
  #
  # The table of a type is built once, when the type compiles, and passed to the functions
  # of this module, so the generated code stays small and the logic is in one place.

  # The generated code calls this module by its alias, which the quote expands here.
  alias __MODULE__
  alias AshTigerBeetle.Type.Unsigned

  @kinds %{
    ledger: {"ledger", Bitwise.bsl(1, 32) - 1},
    account_code: {"Account code", Bitwise.bsl(1, 16) - 1},
    transfer_code: {"Transfer code", Bitwise.bsl(1, 16) - 1}
  }

  @doc "The kinds of the types, and the largest integer of each."
  def maxima, do: Map.new(@kinds, fn {kind, {_label, max}} -> {kind, max} end)

  @doc "The words that name a kind in a message, for example \"Account code\"."
  def label(kind), do: @kinds |> Map.fetch!(kind) |> elem(0)

  defmacro __using__(opts) do
    quote bind_quoted: [opts: opts] do
      use Ash.Type

      @tb_table Named.table!(__MODULE__, opts)

      @doc "The names and integers of this type, as `[name: integer]`, in the declared order."
      def mappings, do: @tb_table.values

      @doc "The names of this type."
      def names, do: @tb_table.names

      @doc "The field that the type is for: `:ledger`, `:account_code` or `:transfer_code`."
      def kind, do: @tb_table.kind

      @doc """
      The integer of a name, or of an integer in the range of the field: `{:ok, integer}`.
      An unknown name or an integer out of range gives `:error`.
      """
      def fetch_integer(name_or_integer),
        do: Named.fetch_integer(name_or_integer, @tb_table)

      @doc """
      The integer of a name, or of an integer in range. Raises `ArgumentError` for an unknown
      name, with the names in the message. Write it in a spec: it runs when the resource
      compiles, so a name that does not exist stops the build, and the resource compiles
      again when the integers of this type change.

          create_accounts(accounts: [[id: {:attribute, :id}, ledger: #{inspect(__MODULE__)}.integer!(:name)]])
      """
      def integer!(name_or_integer),
        do: Named.integer!(name_or_integer, __MODULE__, @tb_table)

      @doc "The name of an integer, or the integer itself when it has no name."
      def from_integer(integer), do: Named.from_integer(integer, @tb_table)

      @impl Ash.Type
      def storage_type(_constraints), do: :integer

      # AshPostgres makes an `integer` column (int4) from `storage_type :integer`, which
      # holds only 2^31 - 1. A ledger is a u32.
      def migration_type(_constraints), do: @tb_table.migration_type

      @impl Ash.Type
      def generator(_constraints), do: Named.generator(@tb_table)

      @impl Ash.Type
      def cast_input(value, _constraints),
        do: Named.cast_input(value, @tb_table)

      @impl Ash.Type
      def cast_stored(value, _constraints),
        do: Named.cast_stored(value, @tb_table)

      @impl Ash.Type
      def dump_to_native(value, _constraints),
        do: Named.dump_to_native(value, @tb_table)

      # A keyset of a page sorted by this field holds the embedded form (the integer), and
      # the client sends it back. Only an integer in range is accepted: no name, no atom.
      @impl Ash.Type
      def cast_from_untrusted_embedded(value, _constraints),
        do: Named.cast_stored(value, @tb_table)

      # A literal is cast as usual; an expression passes as it is, for the database.
      @impl Ash.Type
      def cast_atomic(value, _constraints),
        do: Named.cast_atomic(value, @tb_table)

      # AshJsonApi calls this for the OpenAPI schema and for the check of a request body: the
      # names as a string enum, an integer in range, or the string of an integer.
      def json_schema(_constraints), do: Named.json_schema(@tb_table)

      # The wire form in GraphQL is a string, for a name and for an integer.
      def graphql_type(_constraints), do: :string
      def graphql_input_type(_constraints), do: :string
    end
  end

  @doc """
  The table of a type, built at compile time. Raises `ArgumentError` for a `values:` list
  that the macro refuses: names and integers must be unique, the integers must be from 1 to
  the largest value of the field, and no name may look like an integer.
  """
  def table!(module, opts) do
    kind = Keyword.fetch!(opts, :kind)
    {label, max} = Map.fetch!(@kinds, kind)

    check_options!(module, opts)
    values = Keyword.get(opts, :values)
    check_values!(module, values)

    names = Keyword.keys(values)
    integers = Keyword.values(values)

    Enum.each(names, &check_name!(module, &1))
    check_unique!(module, names, &"the name #{inspect(&1)} is given more than once")
    Enum.each(integers, &check_range!(module, &1, label, max))
    check_unique!(module, integers, &"the integer #{&1} has more than one name")

    %{
      kind: kind,
      label: label,
      max: max,
      max_digits: max |> Integer.to_string() |> byte_size(),
      values: values,
      names: names,
      by_name: Map.new(values),
      by_integer: Map.new(values, fn {name, integer} -> {integer, name} end),
      by_string: Map.new(names, &{Atom.to_string(&1), &1}),
      migration_type: if(max > 2_147_483_647, do: :bigint, else: :integer)
    }
  end

  defp pair?({name, integer}), do: is_atom(name) and is_integer(integer)
  defp pair?(_other), do: false

  # `nil` is "no value" and 0 on the wire. A name that reads as an integer would make the
  # string "77" on the JSON:API and GraphQL wire ambiguous: the name or the integer.
  defp check_name!(module, name) do
    string = Atom.to_string(name)

    cond do
      name in [nil, true, false] ->
        invalid!(module, "#{inspect(name)} cannot be a name")

      match?({_, ""}, Integer.parse(string)) ->
        invalid!(
          module,
          "the name #{inspect(name)} looks like an integer: on the wire, the string " <>
            "#{inspect(string)} is the integer, not the name"
        )

      true ->
        :ok
    end
  end

  defp invalid!(module, message),
    do: raise(ArgumentError, "#{inspect(module)}: " <> message)

  defp check_options!(module, opts) do
    case Keyword.keys(opts) -- [:kind, :values] do
      [] -> :ok
      unknown -> invalid!(module, "unknown option(s) #{inspect(unknown)}; the option is :values")
    end
  end

  defp check_values!(module, values) do
    if not (is_list(values) and values != [] and Enum.all?(values, &pair?/1)),
      do:
        invalid!(
          module,
          "the option :values must be a non-empty list of name: integer pairs, " <>
            "for example values: [deposit: 1], got: #{inspect(values)}"
        )
  end

  # `message` gets the first value that is in the list more than once.
  defp check_unique!(module, list, message) do
    case list -- Enum.uniq(list) do
      [] -> :ok
      [twice | _] -> invalid!(module, message.(twice))
    end
  end

  defp check_range!(module, integer, label, max) do
    if integer < 1 or integer > max,
      do:
        invalid!(
          module,
          "#{integer} is out of range for the #{label}: it must be from 1 to #{max} " <>
            "(0 is not a value, because TigerBeetle reads 0 as not set)"
        )
  end

  @doc false
  def fetch_integer(name, table) when is_atom(name), do: Map.fetch(table.by_name, name)

  def fetch_integer(integer, table) when is_integer(integer) do
    if in_range?(integer, table), do: {:ok, integer}, else: :error
  end

  def fetch_integer(_other, _table), do: :error

  @doc false
  def integer!(value, module, table) do
    case fetch_integer(value, table) do
      {:ok, integer} ->
        integer

      :error when is_atom(value) and value != nil ->
        raise ArgumentError, "#{inspect(module)}: #{unknown_message(value, table)}"

      :error ->
        raise ArgumentError,
              "#{inspect(module)}: expected a name (#{inspect(table.names)}) or an integer " <>
                "from 1 to #{table.max}, got: #{inspect(value)}"
    end
  end

  @doc """
  True for a module made with `use AshTigerBeetle.Type.Ledger`, `AccountCode` or
  `TransferCode`: it has `kind/0` and `fetch_integer/1`.
  """
  def name_type?(type) do
    is_atom(type) and Code.ensure_loaded?(type) and function_exported?(type, :kind, 0) and
      function_exported?(type, :fetch_integer, 1)
  end

  @doc false
  def from_integer(integer, table) when is_integer(integer),
    do: Map.get(table.by_integer, integer, integer)

  @doc false
  def cast_input(nil, _table), do: {:ok, nil}
  def cast_input(integer, table) when is_integer(integer), do: from_range(integer, table)

  def cast_input(name, table) when is_atom(name) do
    if Map.has_key?(table.by_name, name),
      do: {:ok, name},
      else: {:error, message: unknown_message(name, table)}
  end

  # A string is a name or decimal digits: the wire form of JSON:API and GraphQL. The length is
  # checked before the conversion, as AshTigerBeetle.Type.Amount does.
  def cast_input(string, table) when is_binary(string) do
    case table.by_string do
      %{^string => name} ->
        {:ok, name}

      _ ->
        cond do
          string != "" and Unsigned.digits?(string) and byte_size(string) <= table.max_digits ->
            from_range(String.to_integer(string), table)

          string != "" and Unsigned.digits?(string) ->
            {:error, message: range_message(table)}

          true ->
            {:error, message: unknown_string_message(string, table)}
        end
    end
  end

  def cast_input(_other, _table), do: :error

  @doc false
  def cast_stored(nil, _table), do: {:ok, nil}
  def cast_stored(integer, table) when is_integer(integer), do: from_range(integer, table)
  def cast_stored(_other, _table), do: :error

  @doc false
  def dump_to_native(nil, _table), do: {:ok, nil}

  def dump_to_native(value, table) do
    with {:ok, cast} <- cast_input(value, table),
         {:ok, integer} <- fetch_integer(cast, table) do
      {:ok, integer}
    else
      _ -> :error
    end
  end

  @doc false
  def cast_atomic(value, table) do
    if Ash.Expr.expr?(value) do
      {:atomic, value}
    else
      with {:ok, cast} <- cast_input(value, table), do: {:atomic, cast}
    end
  end

  @doc false
  def json_schema(table) do
    %{
      "anyOf" => [
        %{"type" => "string", "enum" => Enum.map(table.names, &Atom.to_string/1)},
        %{"type" => "integer", "minimum" => 1, "maximum" => table.max},
        # The string of an integer, which cast_input takes too. AshJsonApi checks a request
        # body against this schema before the type sees the value, so a schema without it
        # would refuse the string.
        %{"type" => "string", "pattern" => "^[0-9]+$", "maxLength" => table.max_digits}
      ]
    }
  end

  @doc false
  def generator(table) do
    StreamData.one_of([
      StreamData.member_of(table.names),
      StreamData.integer(1..table.max)
    ])
  end

  defp from_range(integer, table) do
    if in_range?(integer, table),
      do: {:ok, Map.get(table.by_integer, integer, integer)},
      else: {:error, message: range_message(table)}
  end

  defp in_range?(integer, table), do: integer >= 1 and integer <= table.max

  defp range_message(table),
    do: "must be a name or an integer from 1 to #{table.max}"

  defp unknown_message(value, table),
    do: "unknown name #{inspect(value)}; the names are #{inspect(table.names)}"

  # A string can be a name or an integer in decimal digits, so the message names both.
  defp unknown_string_message(string, table),
    do:
      "#{inspect(string)} is not a name or an integer in decimal digits; " <>
        "the names are #{inspect(table.names)}"
end
