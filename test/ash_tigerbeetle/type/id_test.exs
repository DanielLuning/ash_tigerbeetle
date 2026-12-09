defmodule AshTigerBeetle.Type.IDTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias AshTigerBeetle.Type.ID

  @max Integer.pow(2, 128) - 1

  # An independent reading of the UUID string rule of cast_input/2, as an oracle.
  @uuid ~r/\A[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\z/

  defp cast(value), do: Ash.Type.cast_input(ID, value, [])

  defp ints do
    edges = [0, 1, 2, 9, 10, 15, 16, 255, 256, 2 ** 32, 2 ** 64 - 1, 2 ** 64, 2 ** 127]
    random = for bits <- [8, 64, 127, 128], _ <- 1..50, do: Enum.random(0..(2 ** bits - 1))
    edges ++ [@max - 2, @max - 1, @max] ++ random
  end

  defp oracle_string(int) do
    hex = int |> Integer.to_string(16) |> String.downcase() |> String.pad_leading(32, "0")
    <<a::binary-8, b::binary-4, c::binary-4, d::binary-4, e::binary-12>> = hex
    Enum.join([a, b, c, d, e], "-")
  end

  test "integers in range cast to the big-endian UUID string; out of range is refused" do
    for int <- ints() do
      assert cast(int) == {:ok, oracle_string(int)}
    end

    for int <- [-1, -(2 ** 127), @max + 1, 2 ** 128 + 5] do
      assert {:error, _} = cast(int)
    end
  end

  test "strings: exactly the 8-4-4-4-12 hex form is accepted, lower-cased" do
    valid = for int <- ints(), do: oracle_string(int)

    changed =
      for base <- Enum.take_random(valid, 4), pos <- 0..35, byte <- 0..255 do
        <<head::binary-size(^pos), _, tail::binary>> = base
        <<head::binary, byte, tail::binary>>
      end

    shapes =
      Enum.flat_map(Enum.take_random(valid, 50), fn s ->
        [
          String.upcase(s),
          String.replace(s, "-", ""),
          String.replace(s, "-", "_"),
          binary_part(s, 0, 35),
          s <> "0",
          " " <> binary_part(s, 1, 35),
          binary_part(s, 0, 35) <> " ",
          "+" <> binary_part(s, 1, 35),
          "-" <> binary_part(s, 1, 35),
          "0x" <> binary_part(s, 2, 34),
          "{" <> binary_part(s, 1, 35),
          String.slice(s, 0, 8) <> "-" <> String.slice(s, 9, 27)
        ]
      end)

    # Ash.Type.cast_input/3 turns "" into nil before the type sees it, for every type.
    assert cast("") == {:ok, nil}

    fixed = [
      "-",
      "order-2026-00042",
      "00000000-0000-0000-0000-00000000000é",
      String.duplicate("-", 36)
    ]

    for input <- valid ++ changed ++ shapes ++ fixed do
      expected =
        if Regex.match?(@uuid, input), do: {:ok, String.downcase(input)}, else: :refused

      actual = with {:error, _} <- cast(input), do: :refused
      assert actual == expected, "input #{inspect(input)}"
    end
  end

  test "a string or an integer that is not an id is refused with a message that says what an id is" do
    # A text of 16 characters has 16 bytes, as a raw binary has: it gets the same text
    # first, then the sentence on the byte order.
    for input <- ["order-42", "order-2026-00042", "abc", String.duplicate("g", 36), -1, @max + 1] do
      assert {:error, message: message} = ID.cast_input(input, [])
      assert message =~ "must be a TigerBeetle id: a UUID string"
      assert message =~ "or an integer from 0 to 2^128 - 1"
    end
  end

  test "a raw 16-byte binary is refused with a message; other types are refused" do
    assert {:error, message} = cast(:crypto.strong_rand_bytes(16))
    assert inspect(message) =~ "byte order"
    assert inspect(message) =~ "must be a TigerBeetle id"

    for other <- [1.0, :atom, ~c"charlist", %{}, [], Decimal.new(1)] do
      assert {:error, _} = cast(other)
    end

    assert cast(nil) == {:ok, nil}
  end

  property "string, wire and integer forms round-trip, over the full range" do
    check all id <- ID.generator([]) do
      int = ID.to_integer(id)
      assert int in 0..@max
      assert ID.from_integer(int) == id
      assert ID.from_wire(ID.to_wire(id)) == id
      assert ID.to_wire(id) == <<int::little-128>>
      assert {:ok, bytes} = Ash.Type.dump_to_native(ID, id, [])
      assert bytes == <<int::big-128>>
      assert Ash.Type.cast_stored(ID, bytes, []) == {:ok, id}
    end
  end

  test "the wire form matches tigerbeetlex ID.from_int/1" do
    for int <- ints() do
      assert ID.to_wire(oracle_string(int)) == TigerBeetlex.ID.from_int(int)
      assert ID.from_wire(TigerBeetlex.ID.from_int(int)) == oracle_string(int)
    end

    assert ID.to_wire(nil) == <<0::128>>
  end

  test "AshTigerBeetle.ID.generate/0 gives an id with the millisecond in its high 48 bits" do
    before = System.system_time(:millisecond)
    id = AshTigerBeetle.ID.generate()
    later = System.system_time(:millisecond)

    assert Regex.match?(@uuid, id)
    assert Bitwise.bsr(ID.to_integer(id), 80) in before..later
  end

  describe "with Postgres" do
    setup do
      :ok = Ecto.Adapters.SQL.Sandbox.checkout(AshTigerBeetle.Test.Repo)
    end

    test "the uuid column keeps the value; its text form is the id string" do
      for int <- ints() do
        id = oracle_string(int)
        {:ok, bytes} = Ash.Type.dump_to_native(ID, id, [])

        %{rows: [[text, back]]} =
          AshTigerBeetle.Test.Repo.query!("SELECT $1::uuid::text, $1::uuid", [bytes])

        assert text == id
        assert Ash.Type.cast_stored(ID, back, []) == {:ok, id}
      end
    end

    test "a uuid column orders ids from generate/0 by millisecond" do
      ids =
        for _ <- 1..5 do
          Process.sleep(2)
          AshTigerBeetle.ID.generate()
        end

      AshTigerBeetle.Test.Repo.query!("CREATE TEMP TABLE ids (id uuid)")

      for id <- Enum.shuffle(ids) do
        {:ok, bytes} = Ash.Type.dump_to_native(ID, id, [])
        AshTigerBeetle.Test.Repo.query!("INSERT INTO ids VALUES ($1)", [bytes])
      end

      %{rows: rows} = AshTigerBeetle.Test.Repo.query!("SELECT id::text FROM ids ORDER BY id")
      assert List.flatten(rows) == ids
    end

    test "a UUIDv7 key used as an id keeps its millisecond in the high 48 bits" do
      before = System.system_time(:millisecond)
      uuid = Ash.UUIDv7.generate()
      later = System.system_time(:millisecond)

      assert {:ok, ^uuid} = Ash.Type.cast_input(ID, uuid, [])
      assert Bitwise.bsr(ID.to_integer(uuid), 80) in before..later
    end
  end
end
