defmodule AshTigerBeetle.Type.UnsignedTest do
  # The types Unsigned32 and Unsigned64: a value is an Elixir integer, and input takes an integer or a
  # string of decimal digits. They are new types of the Ash integer, so a read argument
  # that an app declares with the plain integer type still fits.
  use ExUnit.Case, async: true

  alias Ash.Resource.Info
  alias AshTigerBeetle.Type.{Amount, ID, Unsigned32, Unsigned64}

  @types [{Unsigned32, 4_294_967_295, 10}, {Unsigned64, 18_446_744_073_709_551_615, 20}]

  describe "input" do
    test "integers and digit strings in range are accepted" do
      for {type, max, _digits} <- @types, value <- [0, 1, 2_147_483_648, max] do
        assert Ash.Type.cast_input(type, value, []) == {:ok, value}
        assert Ash.Type.cast_input(type, Integer.to_string(value), []) == {:ok, value}
      end
    end

    test "out of range, signs, spaces, fractions and other types are refused" do
      # Ash.Type.cast_input/3 turns "" into nil before the type sees it, for every type.
      for {type, max, _digits} <- @types do
        assert Ash.Type.cast_input(type, "", []) == {:ok, nil}

        inputs = [-1, max + 1, "-1", "+1", " 1", "1 ", "1.0", "1e3", "0x10"]
        inputs = inputs ++ [Integer.to_string(max + 1), 1.0, :one]

        for value <- inputs do
          assert {:error, _} = Ash.Type.cast_input(type, value, []),
                 "#{inspect(type)} input #{inspect(value)}"
        end
      end
    end

    test "a long string of digits is refused before it is converted" do
      # The string comes from a client: the conversion of 4,000,000 digits raises
      # SystemLimitError.
      for {type, max, digits} <- @types do
        assert {:ok, ^max} = Ash.Type.cast_input(type, Integer.to_string(max), [])
        assert String.length(Integer.to_string(max)) == digits

        assert {:error, message: "is too large"} =
                 Ash.Type.cast_input(type, String.duplicate("9", digits + 1), [])

        assert {:error, message: "is too large"} =
                 Ash.Type.cast_input(type, String.duplicate("9", 4_000_000), [])
      end
    end
  end

  describe "the type of a read argument" do
    test "the argument check accepts the new type and the plain integer type" do
      for type <- [Unsigned64, :integer, Ash.Type.Integer] do
        resource = read_resource(type)
        assert Info.action(resource, :query) != nil
      end
    end

    defp read_resource(type) do
      name = Module.concat(__MODULE__, "R#{System.unique_integer([:positive])}")

      Code.eval_quoted(
        quote do
          defmodule unquote(name) do
            use Ash.Resource,
              domain: nil,
              data_layer: AshPostgres.DataLayer,
              extensions: [AshTigerBeetle.Resource]

            postgres do
              table "never_created"
              repo AshTigerBeetle.Test.Repo
            end

            attributes do
              tigerbeetle_id :id, primary_key?: true
            end

            actions do
              tigerbeetle_query_accounts :query do
                argument :timestamp_min, unquote(type)
              end
            end
          end
        end
      )

      name
    end
  end

  describe "the fields of a struct" do
    test "a Transfer takes the u32 and u64 fields as integers or strings, and refuses the rest" do
      {:ok, constraints} = Ash.Type.init(AshTigerBeetle.Transfer, [])
      input = %{id: 1, amount: 5, ledger: "4000000000", timestamp: "1765432100000000001"}

      assert {:ok,
              %AshTigerBeetle.Transfer{
                ledger: 4_000_000_000,
                timestamp: 1_765_432_100_000_000_001
              }} =
               Ash.Type.cast_input(AshTigerBeetle.Transfer, input, constraints)

      for {field, value} <- [
            ledger: 4_294_967_296,
            ledger: "4294967296",
            user_data_32: -1,
            timeout: "-1",
            user_data_64: 18_446_744_073_709_551_616,
            timestamp: "1.5"
          ] do
        assert {:error, _} =
                 Ash.Type.cast_input(
                   AshTigerBeetle.Transfer,
                   Map.put(input, field, value),
                   constraints
                 ),
               "#{field}: #{inspect(value)}"
      end
    end
  end

  describe "the structs, stored as JSON" do
    # An app can keep a struct in a map or a JSON attribute. The dump gives JSON values,
    # and Ash reads them back with cast_stored or cast_from_embedded.
    test "an Account with large values survives a JSON round trip" do
      account = %AshTigerBeetle.Account{
        id: ID.from_integer(7),
        debits_pending: 0,
        debits_posted: 2 ** 100 + 1,
        credits_pending: 0,
        credits_posted: Amount.amount_max(),
        user_data_128: ID.from_integer(2 ** 100),
        user_data_64: 18_446_744_073_709_551_615,
        user_data_32: 4_294_967_295,
        ledger: 4_000_000_000,
        code: 65_535,
        flags: [:linked],
        timestamp: 1_765_432_100_000_000_001
      }

      {:ok, constraints} = Ash.Type.init(AshTigerBeetle.Account, [])

      assert {:ok, dumped} =
               Ash.Type.dump_to_embedded(AshTigerBeetle.Account, account, constraints)

      json = dumped |> Jason.encode!() |> Jason.decode!()

      assert {:ok, ^account} =
               Ash.Type.cast_from_embedded(AshTigerBeetle.Account, json, constraints)

      assert {:ok, ^account} = Ash.Type.cast_stored(AshTigerBeetle.Account, json, constraints)
    end
  end

  describe "the wire forms" do
    test "JSON:API: a number on a read, a number or a string of digits on a write" do
      for {type, max, digits} <- @types do
        assert %{"type" => "integer", "minimum" => 0} = type.json_schema([])

        assert %{"anyOf" => [read, write]} = type.json_write_schema([])
        assert read == type.json_schema([])
        assert write == %{"type" => "string", "pattern" => "^[0-9]+$", "maxLength" => digits}
        assert type.json_schema([])["description"] =~ Integer.to_string(max)
      end

      assert Unsigned32.json_schema([])["maximum"] == 4_294_967_295
    end

    test "GraphQL: a string in both directions" do
      for {type, _max, _digits} <- @types do
        assert type.graphql_type([]) == :string
        assert type.graphql_input_type([]) == :string
      end
    end
  end
end
