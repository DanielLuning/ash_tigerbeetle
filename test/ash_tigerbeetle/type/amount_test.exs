defmodule AshTigerBeetle.Type.AmountTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias AshTigerBeetle.Type.Amount

  @max Integer.pow(2, 128) - 1

  test "integers and digit strings in range are accepted" do
    for v <- [0, 1, 2 ** 64, @max] do
      assert Ash.Type.cast_input(Amount, v, []) == {:ok, v}
      assert Ash.Type.cast_input(Amount, Integer.to_string(v), []) == {:ok, v}
    end

    assert Amount.amount_max() == @max
    assert Amount.amount_max() == TigerBeetlex.Transfer.amount_max()
  end

  test "out of range, signs, spaces, fractions and other types are refused" do
    # Ash.Type.cast_input/3 turns "" into nil before the type sees it, for every type.
    assert Ash.Type.cast_input(Amount, "", []) == {:ok, nil}

    inputs = [-1, @max + 1, "-1", "+1", " 1", "1 ", "1.0", "1e3", "0x10"]
    inputs = inputs ++ [Integer.to_string(@max + 1), 1.0, :one]

    for v <- inputs do
      assert {:error, _} = Ash.Type.cast_input(Amount, v, []), "input #{inspect(v)}"
    end
  end

  property "numeric storage keeps every u128" do
    check all v <- Amount.generator([]) do
      assert {:ok, %Decimal{} = d} = Ash.Type.dump_to_native(Amount, v, [])
      assert Ash.Type.cast_stored(Amount, d, []) == {:ok, v}
    end
  end

  describe "with Postgres" do
    setup do
      :ok = Ecto.Adapters.SQL.Sandbox.checkout(AshTigerBeetle.Test.Repo)
    end

    test "a numeric column keeps all 39 digits" do
      for v <- [0, 1, @max - 1, @max] do
        {:ok, d} = Ash.Type.dump_to_native(Amount, v, [])

        %{rows: [[back, text]]} =
          AshTigerBeetle.Test.Repo.query!("SELECT $1::numeric, $1::numeric::text", [d])

        assert Ash.Type.cast_stored(Amount, back, []) == {:ok, v}
        assert text == Integer.to_string(v)
      end
    end
  end
end
