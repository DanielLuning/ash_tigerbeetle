defmodule AshTigerBeetle.Type.AmountTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias AshTigerBeetle.Test.Repo
  alias AshTigerBeetle.Type.Amount
  alias Ecto.Adapters.SQL.Sandbox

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

  test "the embedded form is a string of digits, and the type reads it back" do
    for v <- [0, 1, 2 ** 64, 2 ** 100 + 1, @max] do
      assert {:ok, embedded} = Ash.Type.dump_to_embedded(Amount, v, [])
      assert embedded == Integer.to_string(v)

      assert Ash.Type.cast_from_embedded(Amount, embedded, []) == {:ok, v}
      assert Ash.Type.cast_stored(Amount, embedded, []) == {:ok, v}
    end

    assert Ash.Type.dump_to_embedded(Amount, nil, []) == {:ok, nil}
    assert Ash.Type.cast_from_embedded(Amount, nil, []) == {:ok, nil}

    assert Ash.Type.cast_stored(Amount, "-1", []) ==
             {:error, [message: "expected a string of decimal digits"]}

    assert {:error, _} = Ash.Type.cast_from_embedded(Amount, Integer.to_string(@max + 1), [])
  end

  describe "a long string of digits" do
    # The string comes from a client. The type must refuse a long one before it converts
    # it: the conversion of 4,000,000 digits raises SystemLimitError.
    @range {:error, [message: "must be from 0 to 2^128 - 1"]}

    test "39 digits are converted: the largest amount, and leading zeros" do
      largest = Integer.to_string(@max)
      assert String.length(largest) == 39
      assert Ash.Type.cast_input(Amount, largest, []) == {:ok, @max}
      assert Ash.Type.cast_input(Amount, String.duplicate("0", 38) <> "7", []) == {:ok, 7}
    end

    test "40 digits are out of range, also when the number is small" do
      assert Amount.cast_input(Integer.to_string(@max) <> "0", []) == @range
      assert Amount.cast_input(String.duplicate("0", 39) <> "7", []) == @range
    end

    test "millions of digits give the range error, not an exception" do
      assert Amount.cast_input(String.duplicate("9", 1_000_000), []) == @range
      assert Amount.cast_input(String.duplicate("9", 4_000_000), []) == @range
    end

    test "a long string that is not all digits gives the digits error" do
      assert Amount.cast_input(String.duplicate("9", 100) <> "x", []) ==
               {:error, [message: "expected a string of decimal digits"]}
    end

    test "the dump functions refuse a long string too" do
      long = String.duplicate("9", 40)
      assert Amount.dump_to_native(long, []) == @range
      assert Amount.dump_to_embedded(long, []) == @range
    end
  end

  describe "apply_atomic_constraints/2" do
    test "nil and literals in range pass; a literal out of range is refused" do
      assert Ash.Type.apply_atomic_constraints(Amount, nil, []) == {:ok, nil}

      for v <- [0, 1, @max] do
        assert Ash.Type.apply_atomic_constraints(Amount, v, []) == {:ok, v}
      end

      for v <- [-1, @max + 1] do
        assert {:error, %Ash.Error.Changes.InvalidChanges{message: "must be from 0 to 2^128 - 1"}} =
                 Ash.Type.apply_atomic_constraints(Amount, v, [])
      end
    end

    test "an expression gets a range check that the database evaluates" do
      require Ash.Expr
      expr = Ash.Expr.expr(deposit - 1)

      assert {:ok, checked} = Ash.Type.apply_atomic_constraints(Amount, expr, [])
      refute checked == expr
      assert inspect(checked) =~ "must be from 0 to 2^128 - 1"
    end

    test "atomic_range_check?: false leaves an expression as it is; literals are still checked" do
      require Ash.Expr
      expr = Ash.Expr.expr(deposit - 1)
      assert {:ok, constraints} = Ash.Type.init(Amount, atomic_range_check?: false)

      assert Ash.Type.apply_atomic_constraints(Amount, expr, constraints) == {:ok, expr}
      assert {:error, _} = Ash.Type.apply_atomic_constraints(Amount, -1, constraints)
      assert {:ok, [atomic_range_check?: true]} = Ash.Type.init(Amount, [])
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
      :ok = Sandbox.checkout(Repo)
    end

    test "a numeric column keeps all 39 digits" do
      for v <- [0, 1, @max - 1, @max] do
        {:ok, d} = Ash.Type.dump_to_native(Amount, v, [])

        %{rows: [[back, text]]} =
          Repo.query!("SELECT $1::numeric, $1::numeric::text", [d])

        assert Ash.Type.cast_stored(Amount, back, []) == {:ok, v}
        assert text == Integer.to_string(v)
      end
    end
  end
end
