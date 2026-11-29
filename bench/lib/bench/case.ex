defmodule Bench.Case do
  @moduledoc false
  # One benchmark case (design.md section 8).
  #
  #   * `name`, `n` (events per call), `target?` (a k target case, item 6).
  #   * `variants`: a map with `:with` (the action with TigerBeetle), `:without` (the same
  #     action without it) and optionally `:raw` (raw create_transfers at the same N, the
  #     base of k). Each is `fn input -> any end`; only this call is timed.
  #   * `setup`: `fn variant -> input end`, outside the timed region (fresh ids, rows).
  #   * `teardown`: `fn variant, input -> any end`, outside the timed region.
  #   * `round_teardown`: `fn -> any end`, after each round (for example a truncate).
  #   * `concurrency`: 1, or C concurrent calls that are timed together (item 6).
  #   * `prepare`: `fn -> any end`, once before the warm-up (for example the pool size).
  #   * `extra`: `fn -> map end`, once after the rounds; its map goes into the result.

  @enforce_keys [:name, :n, :variants, :setup]
  defstruct [
    :name,
    :n,
    :variants,
    :setup,
    target?: false,
    concurrency: 1,
    teardown: nil,
    round_teardown: nil,
    prepare: nil,
    extra: nil,
    notes: []
  ]
end
