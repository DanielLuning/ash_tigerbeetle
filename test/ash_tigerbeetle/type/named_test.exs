defmodule AshTigerBeetle.Type.NamedTest do
  # The name types of the ledger and of the codes: the type itself (no database), the checks
  # of the macro at compile time, and the database side on AshPostgres.
  use AshTigerBeetle.Test.DataCase, async: true

  alias AshTigerBeetle.Test.Ledger.NamedRow
  alias AshTigerBeetle.Test.Names.{AccountCode, Ledger, TransferCode}
  alias AshTigerBeetle.Test.Repo

  require Ash.Query

  @u32 Bitwise.bsl(1, 32) - 1
  @u16 Bitwise.bsl(1, 16) - 1

  defp cast(type, value), do: Ash.Type.cast_input(type, value, [])

  describe "input" do
    test "a name, a string of a name, and an integer that has a name give the name" do
      assert {:ok, :eur} = cast(Ledger, :eur)
      assert {:ok, :eur} = cast(Ledger, "eur")
      assert {:ok, :eur} = cast(Ledger, 901)
      assert {:ok, :eur} = cast(Ledger, "901")
    end

    test "an integer that has no name stays an integer, also as a string" do
      assert {:ok, 77} = cast(Ledger, 77)
      assert {:ok, 77} = cast(Ledger, "77")
      assert {:ok, @u32} = cast(Ledger, @u32)
      assert {:ok, @u16} = cast(AccountCode, @u16)
    end

    test "nil is nil" do
      assert {:ok, nil} = cast(Ledger, nil)
      assert {:ok, nil} = cast(AccountCode, nil)
      assert {:ok, nil} = cast(TransferCode, nil)
    end

    test "0, a negative integer and an integer above the range are refused" do
      for value <- [0, -1, @u32 + 1, "0", "4294967296", String.duplicate("9", 100)] do
        assert {:error, message: message} = cast(Ledger, value)
        assert message =~ "from 1 to #{@u32}"
      end

      for value <- [0, -1, @u16 + 1, "65536"] do
        assert {:error, message: message} = cast(AccountCode, value)
        assert message =~ "from 1 to #{@u16}"
        assert {:error, message: _} = cast(TransferCode, value)
      end
    end

    test "an unknown name, an empty string and another kind of value are refused" do
      assert {:error, message: message} = cast(Ledger, :gbp)
      assert message =~ "unknown name :gbp"
      assert message =~ "[:eur, :usd, :sek]"
      assert {:error, message: _} = cast(Ledger, "gbp")
      assert {:error, message: message} = cast(Ledger, "1.5")
      assert message =~ ~s("1.5" is not a name or an integer in decimal digits)
      # Ash turns an empty string into nil before the type sees it (a form field that is
      # left empty); the type refuses it when called by itself.
      assert {:ok, nil} = cast(Ledger, "")
      assert {:error, message: _} = Ledger.cast_input("", [])
      assert {:error, message: _} = cast(Ledger, "+5")
      assert {:error, message: _} = cast(Ledger, "5 ")
      # Ash gives its own message when the type answers `:error`.
      assert {:error, _} = cast(Ledger, 1.5)
      assert {:error, _} = cast(Ledger, %{})
      assert :error = Ledger.cast_input(1.5, [])
    end

    test "the names of one type are not the names of another" do
      assert {:error, message: _} = cast(AccountCode, :deposit)
      assert {:error, message: _} = cast(TransferCode, :customer)
    end
  end

  describe "the database form" do
    test "the integer goes to the database, and it comes back as the name" do
      assert {:ok, 901} = Ash.Type.dump_to_native(Ledger, :eur, [])
      assert {:ok, 77} = Ash.Type.dump_to_native(Ledger, 77, [])
      assert {:ok, 902} = Ash.Type.dump_to_native(Ledger, "usd", [])
      assert {:ok, nil} = Ash.Type.dump_to_native(Ledger, nil, [])
      assert :error = Ash.Type.dump_to_native(Ledger, :gbp, [])
      assert :error = Ash.Type.dump_to_native(Ledger, 0, [])

      assert {:ok, :eur} = Ash.Type.cast_stored(Ledger, 901, [])
      assert {:ok, 77} = Ash.Type.cast_stored(Ledger, 77, [])
      assert {:ok, nil} = Ash.Type.cast_stored(Ledger, nil, [])
      assert :error = Ash.Type.cast_stored(Ledger, "eur", [])
    end

    test "a ledger is a bigint column and a code is an integer column" do
      assert :bigint = Ledger.migration_type([])
      assert :integer = AccountCode.migration_type([])
      assert :integer = TransferCode.migration_type([])
    end
  end

  describe "the functions of the module" do
    test "mappings, names, fetch_integer and from_integer" do
      assert [eur: 901, usd: 902, sek: 903] = Ledger.mappings()
      assert [:customer, :liquidity] = AccountCode.names()
      assert :ledger = Ledger.kind()
      assert :account_code = AccountCode.kind()
      assert :transfer_code = TransferCode.kind()

      assert {:ok, 901} = Ledger.fetch_integer(:eur)
      assert {:ok, 77} = Ledger.fetch_integer(77)
      assert :error = Ledger.fetch_integer(:gbp)
      assert :error = Ledger.fetch_integer(0)
      assert :error = Ledger.fetch_integer(@u32 + 1)
      assert :error = Ledger.fetch_integer(nil)
      assert :error = Ledger.fetch_integer("eur")

      assert :eur = Ledger.from_integer(901)
      assert 77 = Ledger.from_integer(77)
    end
  end

  describe "the wire forms of other packages" do
    test "the schema lists the names, an integer in range, and the string of an integer" do
      assert %{
               "anyOf" => [
                 %{"type" => "string", "enum" => ["eur", "usd", "sek"]},
                 %{"type" => "integer", "minimum" => 1, "maximum" => @u32},
                 %{"type" => "string", "pattern" => "^[0-9]+$", "maxLength" => 10}
               ]
             } = Ledger.json_schema([])

      assert %{"anyOf" => [_, %{"maximum" => @u16}, %{"maxLength" => 5}]} =
               AccountCode.json_schema([])
    end

    test "the GraphQL type is a string for a name and for an integer" do
      for type <- [Ledger, AccountCode, TransferCode] do
        assert :string = type.graphql_type([])
        assert :string = type.graphql_input_type([])
      end
    end
  end

  describe "the checks of the macro, when the module compiles" do
    defp define(macro, values_source) do
      name = "AshTigerBeetle.Type.NamedTest.Defined#{System.unique_integer([:positive])}"

      Code.compile_string("""
      defmodule #{name} do
        use AshTigerBeetle.Type.#{macro}, #{values_source}
      end
      """)

      Module.concat([name])
    end

    test "a good list compiles" do
      module = define("Ledger", "values: [eur: 1, usd: #{@u32}]")
      assert {:ok, :eur} = cast(module, 1)
      assert {:ok, :usd} = cast(module, @u32)
    end

    test "a name that is given twice is refused" do
      assert_raise ArgumentError, ~r/the name :eur is given more than once/, fn ->
        define("Ledger", "values: [eur: 1, eur: 2]")
      end
    end

    test "an integer that has two names is refused" do
      assert_raise ArgumentError, ~r/the integer 1 has more than one name/, fn ->
        define("Ledger", "values: [eur: 1, usd: 1]")
      end
    end

    test "0, a negative integer and an integer above the range are refused" do
      for integer <- [0, -1, @u32 + 1] do
        assert_raise ArgumentError, ~r/#{integer} is out of range for the ledger/, fn ->
          define("Ledger", "values: [eur: #{integer}]")
        end
      end

      assert_raise ArgumentError, ~r/65536 is out of range for the Account code/, fn ->
        define("AccountCode", "values: [customer: 65536]")
      end

      assert_raise ArgumentError, ~r/65536 is out of range for the Transfer code/, fn ->
        define("TransferCode", "values: [deposit: 65536]")
      end

      # The largest u32 is a ledger, and it is not a code.
      assert define("Ledger", "values: [big: #{@u32}]")
    end

    test "a name that looks like an integer is refused" do
      for name <- [~s(:"77"), ~s(:"007"), ~s(:"-1"), ~s(:"+5")] do
        assert_raise ArgumentError, ~r/looks like an integer/, fn ->
          define("Ledger", "values: [{#{name}, 1}]")
        end
      end

      # A name with digits in it is fine.
      assert define("Ledger", ~s(values: [eur2: 1, "7up": 2]))
    end

    test "nil, true and false cannot be names" do
      for name <- ["nil", "true", "false"] do
        assert_raise ArgumentError, ~r/#{name} cannot be a name/, fn ->
          define("Ledger", "values: [{#{name}, 1}]")
        end
      end
    end

    test "a missing, an empty or a malformed list is refused" do
      for source <- ["", "values: []", "values: [:eur]", "values: [eur: :one]", "values: 5"] do
        assert_raise ArgumentError, ~r/the option :values must be a non-empty list/, fn ->
          define("Ledger", if(source == "", do: "[]", else: source))
        end
      end
    end

    test "an unknown option is refused" do
      assert_raise ArgumentError, ~r/unknown option\(s\) \[:max\]/, fn ->
        define("Ledger", "values: [eur: 1], max: 5")
      end
    end
  end

  describe "AshPostgres" do
    defp insert!(attrs), do: Ash.create!(NamedRow, attrs)

    defp stored(id) do
      %{rows: [[ledger]]} =
        Repo.query!("SELECT ledger FROM named_rows WHERE id = $1", [
          Ecto.UUID.dump!(id)
        ])

      ledger
    end

    test "a row takes a name, a named integer, an unnamed integer and a string" do
      for {input, name_or_integer, integer} <- [
            {:eur, :eur, 901},
            {903, :sek, 903},
            {77, 77, 77},
            {"77", 77, 77},
            {"usd", :usd, 902}
          ] do
        row = insert!(%{ledger: input})
        assert row.ledger == name_or_integer
        assert stored(row.id) == integer
        assert Ash.get!(NamedRow, row.id).ledger == name_or_integer
      end
    end

    test "a u32 ledger fits the column" do
      row = insert!(%{ledger: 3_000_000_000})
      assert Ash.get!(NamedRow, row.id).ledger == 3_000_000_000
      assert stored(row.id) == 3_000_000_000

      assert [%{id: id}] = NamedRow |> Ash.Query.filter(ledger == 3_000_000_000) |> Ash.read!()
      assert id == row.id
    end

    test "a value that the type refuses does not save a row" do
      for value <- [0, -1, :gbp, @u32 + 1] do
        assert {:error, %Ash.Error.Invalid{}} = Ash.create(NamedRow, %{ledger: value})
      end

      assert Ash.count!(NamedRow) == 0
    end

    test "a filter takes a name, an integer and a string" do
      eur = insert!(%{ledger: :eur})
      usd = insert!(%{ledger: :usd})
      unnamed = insert!(%{ledger: 77})

      ids = fn query -> query |> Ash.read!() |> Enum.map(& &1.id) |> Enum.sort() end

      assert ids.(NamedRow |> Ash.Query.filter(ledger == :eur)) == [eur.id]
      assert ids.(NamedRow |> Ash.Query.filter(ledger == 901)) == [eur.id]
      assert ids.(NamedRow |> Ash.Query.filter(ledger == "eur")) == [eur.id]
      assert ids.(NamedRow |> Ash.Query.filter(ledger == 77)) == [unnamed.id]

      assert ids.(NamedRow |> Ash.Query.filter(ledger in [:eur, 77])) ==
               Enum.sort([eur.id, unnamed.id])

      assert ids.(NamedRow |> Ash.Query.filter(ledger == :usd)) == [usd.id]
    end

    test "a sort is by the stored integer" do
      insert!(%{ledger: :usd})
      insert!(%{ledger: 77})
      insert!(%{ledger: :eur})

      assert NamedRow |> Ash.Query.sort(:ledger) |> Ash.read!() |> Enum.map(& &1.ledger) ==
               [77, :eur, :usd]

      assert NamedRow |> Ash.Query.sort(ledger: :desc) |> Ash.read!() |> Enum.map(& &1.ledger) ==
               [:usd, :eur, 77]
    end

    test "an update with a value is atomic and takes a name" do
      row = insert!(%{ledger: :eur})

      updated = row |> Ash.Changeset.for_update(:update, %{ledger: :usd}) |> Ash.update!()
      assert updated.ledger == :usd
      assert stored(row.id) == 902

      assert Ash.bulk_update!(NamedRow, :update, %{ledger: 77}, return_records?: true).records
             |> Enum.map(& &1.ledger) == [77]
    end

    test "an update with an expression passes to the database" do
      row = insert!(%{ledger: :eur})

      updated = row |> Ash.Changeset.for_update(:raise_ledger, %{by: 1}) |> Ash.update!()
      assert updated.ledger == :usd
      assert stored(row.id) == 902

      assert %{records: [%{ledger: :sek}]} =
               Ash.bulk_update!(NamedRow, :raise_ledger, %{by: 1}, return_records?: true)
    end

    test "the account code and the transfer code take names too" do
      row = insert!(%{account_code: :liquidity, transfer_code: :withdrawal})
      assert %{account_code: :liquidity, transfer_code: :withdrawal} = Ash.get!(NamedRow, row.id)

      row = insert!(%{account_code: 9, transfer_code: 702})
      assert %{account_code: 9, transfer_code: :withdrawal} = Ash.get!(NamedRow, row.id)

      assert {:error, %Ash.Error.Invalid{}} = Ash.create(NamedRow, %{account_code: :deposit})
    end
  end
end
