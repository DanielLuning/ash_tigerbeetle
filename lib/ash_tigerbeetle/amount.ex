if Code.ensure_loaded?(Money) do
  defmodule AshTigerBeetle.Amount do
    @moduledoc """
    Converts between a `Money` value and the integer amount of TigerBeetle.

    TigerBeetle stores no currency and no decimal point: an amount is a count of the smallest
    useful unit of the ledger's asset, as a u128 (see `AshTigerBeetle.Type.Amount`). The asset
    scale is the power of ten between the unit of the asset and that count: for US dollars in
    cents it is 2, for yen it is 0, and it can be negative (an amount in thousands has the
    scale -3). The extension keeps neither the currency nor the asset scale of a ledger: you
    give both to each call.

        iex> AshTigerBeetle.Amount.from_money(Money.new(:EUR, "10.50"), :EUR, 2)
        {:ok, 1050}

        iex> AshTigerBeetle.Amount.to_money(1050, :EUR, 2)
        {:ok, Money.new(:EUR, "10.50")}

    This module exists only when `ex_money` is a dependency of your application. The
    extension needs neither it nor `ash_money` for anything else: without them an amount is an
    integer, and you convert it yourself.

    On the write side, call `from_money!/3` in a function field source. A function source is a
    capture of a function with two arguments, the changeset and the record (the changes have no
    Money form for `amount`):

        create_transfers(
          transfers: [
            [
              id: {:attribute, :id},
              debit_account_id: ...,
              credit_account_id: ...,
              amount: &__MODULE__.price_amount/2
            ]
          ]
        )

        def price_amount(_changeset, record),
          do: AshTigerBeetle.Amount.from_money!(record.price, :EUR, 2)

    On the read side, call `to_money/3` where you show an amount, for example in a calculation
    of your own over the Account calculation.

    ## Rules

      * The amount is `money.amount * 10^asset_scale`, computed with `Decimal`, so it is exact.
        ex_money's `Money.to_integer_exp/1` is not used: it rounds to the digits of the
        currency, and has no negative scale and no digital token.
      * The result must be a whole number. `from_money(Money.new(:EUR, "10.505"), :EUR, 2)` is
        an error, not a rounded amount: money is lost silently by a rounding that nobody asked
        for. Round the `Money` first (`Money.round/2`) when you want that.
      * The result must be from 0 to 2^128 - 1. A negative amount is an error: TigerBeetle has
        no negative amount, and a debit is a Transfer the other way.
      * The currency of the `Money` must be the currency that you give. A digital token
        (ISO 24165) is a string, as ex_money has it: `"M7MD3JKNS"`.
      * Compare two `Money` values with `Money.equal?/2`: `Decimal` keeps the places that it
        was made with, so `==` can say that `10.5` and `10.50` differ.
    """

    @max Bitwise.bsl(1, 128) - 1

    @typedoc "A currency as `Money` has it: an atom (`:EUR`), or a string for a digital token."
    @type currency :: atom() | String.t()

    @doc """
    The amount of TigerBeetle for a `Money` value: `{:ok, integer}` or `{:error, message}`.
    See the rules in the module doc.
    """
    @spec from_money(Money.t(), currency(), integer()) ::
            {:ok, non_neg_integer()} | {:error, String.t()}
    def from_money(%Money{currency: money_currency, amount: amount}, currency, scale)
        when is_integer(scale) do
      if money_currency == currency do
        scaled(amount, currency, scale)
      else
        {:error,
         "the Money is in #{inspect(money_currency)}, and the ledger is in " <>
           "#{inspect(currency)}"}
      end
    end

    def from_money(other, _currency, scale) when is_integer(scale),
      do: {:error, "expected a Money value, got: #{inspect(other)}"}

    def from_money(_money, _currency, scale),
      do: {:error, "the asset scale must be an integer, got: #{inspect(scale)}"}

    @doc "Like `from_money/3`, and raises `ArgumentError` for an error."
    @spec from_money!(Money.t(), currency(), integer()) :: non_neg_integer()
    def from_money!(money, currency, scale), do: bang!(from_money(money, currency, scale))

    @doc """
    The `Money` value of an amount of TigerBeetle: `{:ok, money}` or `{:error, message}`.
    The amount is `integer * 10^-asset_scale`, with the places that the scale gives:
    `to_money(5, :EUR, 2)` is 0.05 EUR, and `to_money(1050, :EUR, 2)` is 10.50 EUR.
    """
    @spec to_money(integer(), currency(), integer()) :: {:ok, Money.t()} | {:error, String.t()}
    def to_money(integer, currency, scale)
        when is_integer(integer) and integer >= 0 and integer <= @max and is_integer(scale) do
      case Money.new(currency, Decimal.new(1, integer, -scale)) do
        %Money{} = money -> {:ok, money}
        {:error, {_exception, message}} -> {:error, message}
      end
    end

    def to_money(integer, _currency, _scale) when not is_integer(integer),
      do: {:error, "expected an integer amount, got: #{inspect(integer)}"}

    def to_money(integer, _currency, scale) when is_integer(scale),
      do: {:error, "expected an amount from 0 to 2^128 - 1, got: #{inspect(integer)}"}

    def to_money(_integer, _currency, scale),
      do: {:error, "the asset scale must be an integer, got: #{inspect(scale)}"}

    @doc "Like `to_money/3`, and raises `ArgumentError` for an error."
    @spec to_money!(integer(), currency(), integer()) :: Money.t()
    def to_money!(integer, currency, scale), do: bang!(to_money(integer, currency, scale))

    # The amount times 10^scale, exact. `Decimal.mult/2` is not used: it rounds to the precision
    # of the Decimal context (28 digits), and an amount has up to 39. The value of a Decimal
    # is sign * coef * 10^exp, so the product is an integer shift of the coefficient.
    defp scaled(%Decimal{sign: sign, coef: coef, exp: exp} = amount, currency, scale)
         when is_integer(coef) do
      shift = exp + scale

      cond do
        coef == 0 ->
          {:ok, 0}

        # 10^39 is above the largest amount, so a longer shift needs no big number.
        shift > 39 ->
          in_range(sign * @max * 10, amount, currency, scale)

        shift >= 0 ->
          in_range(sign * coef * Integer.pow(10, shift), amount, currency, scale)

        # A shift to the right drops digits, and they must all be zero.
        -shift <= length(Integer.digits(coef)) and rem(coef, Integer.pow(10, -shift)) == 0 ->
          in_range(sign * div(coef, Integer.pow(10, -shift)), amount, currency, scale)

        true ->
          {:error,
           "#{Decimal.to_string(amount, :normal)} #{inspect(currency)} is not a whole number " <>
             "of units at the asset scale #{scale}: it has more places than the scale gives. " <>
             "Round the Money first"}
      end
    end

    defp scaled(amount, currency, _scale),
      do:
        {:error,
         "the amount #{inspect(amount)} of the Money is not a number: #{inspect(currency)}"}

    defp in_range(integer, amount, currency, _scale) when integer < 0,
      do:
        {:error,
         "#{Decimal.to_string(amount, :normal)} #{inspect(currency)} is negative, and an " <>
           "amount of TigerBeetle is not"}

    defp in_range(integer, _amount, _currency, scale) when integer > @max,
      do: {:error, "the amount is above 2^128 - 1 at the asset scale #{scale}"}

    defp in_range(integer, _amount, _currency, _scale), do: {:ok, integer}

    defp bang!({:ok, value}), do: value
    defp bang!({:error, message}), do: raise(ArgumentError, message)
  end
end
