defmodule Bench.Stats do
  @moduledoc false
  # Medians and spreads of a list of numbers (microseconds).

  def median([]), do: nil

  def median(values) do
    sorted = Enum.sort(values)
    n = length(sorted)
    mid = div(n, 2)

    if rem(n, 2) == 1,
      do: Enum.at(sorted, mid),
      else: (Enum.at(sorted, mid - 1) + Enum.at(sorted, mid)) / 2
  end

  @doc "Minimum, the 25th and 75th percentile, and maximum (nearest rank)."
  def spread([]), do: nil

  def spread(values) do
    sorted = Enum.sort(values)
    %{min: hd(sorted), p25: rank(sorted, 0.25), p75: rank(sorted, 0.75), max: List.last(sorted)}
  end

  defp rank(sorted, p) do
    index = max(ceil(p * length(sorted)) - 1, 0)
    Enum.at(sorted, index)
  end
end
