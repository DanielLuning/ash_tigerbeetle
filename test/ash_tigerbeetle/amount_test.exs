defmodule AshTigerBeetle.AmountTest do
  # The conversion between a Money value and the integer amount of TigerBeetle.
  use ExUnit.Case, async: true

  alias AshTigerBeetle.Amount

  @max Bitwise.bsl(1, 128) - 1

  defp money(currency, amount), do: Money.new(currency, amount)

  describe "from_money/3" do
    test "multiplies by 10^asset_scale" do
      assert {:ok, 1050} = Amount.from_money(money(:EUR, "10.50"), :EUR, 2)
      assert {:ok, 1050} = Amount.from_money(money(:EUR, "10.5"), :EUR, 2)
      assert {:ok, 1050} = Amount.from_money(money(:EUR, "10.500"), :EUR, 2)
      assert {:ok, 5} = Amount.from_money(money(:EUR, "0.05"), :EUR, 2)
      assert {:ok, 0} = Amount.from_money(money(:EUR, "0"), :EUR, 2)
      assert {:ok, 7} = Amount.from_money(money(:JPY, 7), :JPY, 0)
    end

    test "a negative asset scale divides" do
      assert {:ok, 15} = Amount.from_money(money(:EUR, 1500), :EUR, -2)
      assert {:ok, 1} = Amount.from_money(money(:EUR, 1000), :EUR, -3)
    end

    test "a scale of more places than the currency has is exact" do
      assert {:ok, 1_500_000_000_000_000_000} = Amount.from_money(money(:EUR, "1.5"), :EUR, 18)
    end

    test "an amount with more places than the scale gives is an error, not a rounding" do
      assert {:error, message} = Amount.from_money(money(:EUR, "10.505"), :EUR, 2)
      assert message =~ "10.505 :EUR is not a whole number of units at the asset scale 2"
      assert message =~ "Round the Money first"

      assert {:error, _} = Amount.from_money(money(:EUR, 1501), :EUR, -2)
    end

    test "a negative amount is an error" do
      assert {:error, message} = Amount.from_money(money(:EUR, "-0.01"), :EUR, 2)
      assert message =~ "is negative"
    end

    test "the largest amount is allowed, and one more is an error" do
      assert {:ok, @max} = Amount.from_money(money(:EUR, Integer.to_string(@max)), :EUR, 0)

      assert {:error, message} =
               Amount.from_money(money(:EUR, Integer.to_string(@max + 1)), :EUR, 0)

      assert message =~ "above 2^128 - 1"
    end

    test "a Money in another currency is an error" do
      assert {:error, message} = Amount.from_money(money(:USD, 5), :EUR, 2)
      assert message =~ "the Money is in :USD, and the ledger is in :EUR"
    end

    test "a digital token is a currency too" do
      token = "M7MD3JKNS"
      assert {:ok, 15_000_000} = Amount.from_money(money(token, "1.5"), token, 7)
      assert {:error, _} = Amount.from_money(money(token, "1.5"), "4H95J0R2X", 7)
    end

    test "other input is an error" do
      assert {:error, message} = Amount.from_money(5, :EUR, 2)
      assert message =~ "expected a Money value, got: 5"
      assert {:error, message} = Amount.from_money(money(:EUR, 5), :EUR, 2.5)
      assert message =~ "the asset scale must be an integer"
    end
  end

  describe "to_money/3" do
    test "divides by 10^asset_scale, with the places of the scale" do
      assert {:ok, %Money{currency: :EUR} = money} = Amount.to_money(1050, :EUR, 2)
      assert Money.equal?(money, money(:EUR, "10.50"))
      assert Decimal.to_string(money.amount, :normal) == "10.50"

      assert {:ok, money} = Amount.to_money(5, :EUR, 2)
      assert Decimal.to_string(money.amount, :normal) == "0.05"
      assert {:ok, money} = Amount.to_money(0, :EUR, 2)
      assert Decimal.to_string(money.amount, :normal) == "0.00"
      assert {:ok, money} = Amount.to_money(7, :JPY, 0)
      assert Money.equal?(money, money(:JPY, 7))
    end

    test "a negative asset scale multiplies" do
      assert {:ok, money} = Amount.to_money(15, :EUR, -2)
      assert Money.equal?(money, money(:EUR, 1500))
    end

    test "the largest amount is allowed" do
      assert {:ok, money} = Amount.to_money(@max, :EUR, 0)
      assert Decimal.to_integer(money.amount) == @max
    end

    test "a digital token" do
      assert {:ok, money} = Amount.to_money(15_000_000, "M7MD3JKNS", 7)
      assert Money.equal?(money, money("M7MD3JKNS", "1.5"))
    end

    test "a negative amount, an amount above the range, and other input are errors" do
      assert {:error, message} = Amount.to_money(-1, :EUR, 2)
      assert message =~ "expected an amount from 0 to 2^128 - 1, got: -1"
      assert {:error, _} = Amount.to_money(@max + 1, :EUR, 2)
      assert {:error, message} = Amount.to_money("5", :EUR, 2)
      assert message =~ "expected an integer amount"
      assert {:error, message} = Amount.to_money(5, :EUR, nil)
      assert message =~ "the asset scale must be an integer"
    end

    test "an unknown currency is an error" do
      assert {:error, message} = Amount.to_money(5, :NOT_A_CURRENCY, 2)
      assert message =~ "is not known"
    end
  end

  describe "the two together" do
    test "the amount goes round, for each scale and amount" do
      for scale <- [-3, 0, 2, 7, 18], amount <- [0, 1, 99, 100, 123_456_789, @max] do
        assert {:ok, money} = Amount.to_money(amount, :EUR, scale)
        assert {:ok, ^amount} = Amount.from_money(money, :EUR, scale)
      end
    end
  end

  describe "the versions with a bang" do
    test "return the value, or raise ArgumentError with the message" do
      assert Amount.from_money!(money(:EUR, "10.50"), :EUR, 2) == 1050
      assert %Money{} = Amount.to_money!(1050, :EUR, 2)

      assert_raise ArgumentError, ~r/is not a whole number/, fn ->
        Amount.from_money!(money(:EUR, "10.505"), :EUR, 2)
      end

      assert_raise ArgumentError, ~r/expected an amount from 0 to 2\^128 - 1/, fn ->
        Amount.to_money!(-1, :EUR, 2)
      end
    end
  end
end
