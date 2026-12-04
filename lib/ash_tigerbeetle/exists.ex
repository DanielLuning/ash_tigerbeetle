defmodule AshTigerBeetle.Exists do
  @moduledoc false
  # TigerBeetle's `exists` rules at 0.17.9, copied for the lookup of a chain whose cause is
  # `exists` (see AshTigerBeetle.Changes.Results). Source: src/state_machine.zig at tag 0.17.9,
  # create_account_exists (line 3691), create_transfer_exists (line 3988) and
  # post_or_void_pending_transfer_exists (line 4301). The order of the checks is
  # TigerBeetle's, so the first difference gives the same status.
  #
  # Before these rules, TigerBeetle checks each event in the batch loop (line 3030 to 3083):
  # linked_event_chain_open, linked_event_failed, imported_event_expected/not_expected,
  # the imported timestamp range, and timestamp_must_be_zero. The chain lookup compares
  # events TigerBeetle never checked, so the per-event one (timestamp_must_be_zero) is
  # applied here too; the batch-level ones belong to the chain handling.
  #
  # The arguments are tigerbeetlex structs: `input` as sent, `stored` as a lookup returns
  # it, and for a post or void the stored pending Transfer.

  alias TigerBeetlex.{Account, Transfer}

  @amount_max Bitwise.bsl(1, 128) - 1

  @doc "The status TigerBeetle gives a retry of `input` when `stored` has its id."
  def account(%Account{} = input, %Account{} = stored) do
    first_difference([
      {timestamp_set?(input), :timestamp_must_be_zero},
      {input.flags != stored.flags, :exists_with_different_flags},
      {input.user_data_128 != stored.user_data_128, :exists_with_different_user_data_128},
      {input.user_data_64 != stored.user_data_64, :exists_with_different_user_data_64},
      {input.user_data_32 != stored.user_data_32, :exists_with_different_user_data_32},
      {input.ledger != stored.ledger, :exists_with_different_ledger},
      {input.code != stored.code, :exists_with_different_code}
    ])
  end

  @doc """
  The status TigerBeetle gives a retry of the Transfer `input` when `stored` has its id.
  `pending` is the stored pending Transfer of a post or void, and `nil` otherwise.
  """
  def transfer(%Transfer{} = input, %Transfer{} = stored, pending \\ nil) do
    cond do
      timestamp_set?(input) -> :timestamp_must_be_zero
      input.flags != stored.flags -> :exists_with_different_flags
      input.pending_id != stored.pending_id -> :exists_with_different_pending_id
      input.timeout != stored.timeout -> :exists_with_different_timeout
      post_or_void?(input) -> post_or_void(input, stored, pending)
      true -> plain(input, stored)
    end
  end

  defp plain(t, e) do
    amount_differs? =
      if t.flags.balancing_debit or t.flags.balancing_credit,
        do: t.amount < e.amount,
        else: t.amount != e.amount

    first_difference([
      {t.debit_account_id != e.debit_account_id, :exists_with_different_debit_account_id},
      {t.credit_account_id != e.credit_account_id, :exists_with_different_credit_account_id},
      {amount_differs?, :exists_with_different_amount},
      {t.user_data_128 != e.user_data_128, :exists_with_different_user_data_128},
      {t.user_data_64 != e.user_data_64, :exists_with_different_user_data_64},
      {t.user_data_32 != e.user_data_32, :exists_with_different_user_data_32},
      {t.ledger != e.ledger, :exists_with_different_ledger},
      {t.code != e.code, :exists_with_different_code}
    ])
  end

  # For a post or void, a zero account id, ledger or code matches the stored value, and a
  # zero user_data_* matches the pending Transfer's value.
  defp post_or_void(_t, _e, nil),
    do: raise(ArgumentError, "a post or void needs its stored pending Transfer")

  defp post_or_void(t, e, p) do
    first_difference([
      {set_and_differs?(t.debit_account_id, e.debit_account_id),
       :exists_with_different_debit_account_id},
      {set_and_differs?(t.credit_account_id, e.credit_account_id),
       :exists_with_different_credit_account_id},
      {amount_differs?(t, e, p), :exists_with_different_amount},
      {user_data_differs?(t.user_data_128, e.user_data_128, p.user_data_128),
       :exists_with_different_user_data_128},
      {user_data_differs?(t.user_data_64, e.user_data_64, p.user_data_64),
       :exists_with_different_user_data_64},
      {user_data_differs?(t.user_data_32, e.user_data_32, p.user_data_32),
       :exists_with_different_user_data_32},
      {set_and_differs?(t.ledger, e.ledger), :exists_with_different_ledger},
      {set_and_differs?(t.code, e.code), :exists_with_different_code}
    ])
  end

  defp amount_differs?(%{flags: %{void_pending_transfer: true}} = t, e, p),
    do: if(t.amount == 0, do: e.amount != p.amount, else: t.amount != e.amount)

  defp amount_differs?(t, e, p),
    do: if(t.amount == @amount_max, do: e.amount != p.amount, else: t.amount != e.amount)

  defp user_data_differs?(input, stored, pending) when input in [0, <<0::128>>],
    do: stored != pending

  defp user_data_differs?(input, stored, _pending), do: input != stored

  defp set_and_differs?(input, _stored) when input in [0, <<0::128>>], do: false
  defp set_and_differs?(input, stored), do: input != stored

  # Not imported, so the timestamp must be zero (checked before exists).
  defp timestamp_set?(%{flags: %{imported: false}, timestamp: ts}), do: ts != 0
  defp timestamp_set?(_imported), do: false

  defp post_or_void?(%{flags: flags}),
    do: flags.post_pending_transfer or flags.void_pending_transfer

  defp first_difference(checks) do
    Enum.find_value(checks, :exists, fn {differs?, status} -> if differs?, do: status end)
  end
end
