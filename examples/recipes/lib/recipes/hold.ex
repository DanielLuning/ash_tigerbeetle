defmodule Recipes.Hold do
  @moduledoc """
  Two-phase Transfers (<https://docs.tigerbeetle.com/coding/two-phase-transfers/>).

  One row for each hold. `:hold` reserves the amount with a pending Transfer from the
  payer to the payee, with a `timeout`. `:capture` posts all of it or a part (the rest goes
  back to the payer); `:release` voids it. When nobody posts or voids it before the
  timeout, TigerBeetle expires it and the amount goes back.

  TigerBeetle owns the state of the hold, so the row stores no status. It stores the ids of
  the pending Transfer, of its post and of its void, chosen when the hold is created. The
  calculation `status` looks the three ids up in one call:

    * the post exists: `:posted`;
    * the void exists: `:voided`;
    * neither, and the pending Transfer's `timestamp` plus its `timeout` has passed:
      `:expired`;
    * else: `:pending`.

  An expiry creates no Transfer, so `:expired` comes from the time: the client's clock
  against TigerBeetle's timestamp. Near the end of the timeout the status can lag or lead
  by the difference between the two clocks. A post or void after the expiry fails with
  `pending_transfer_expired`.

  The Transfer change sends the pending Transfer inside the database transaction. When the
  transaction fails after TigerBeetle stored it, an `after_transaction` hook voids it, so
  the amount does not stay reserved until the timeout. The hook does not run when the
  process stops; then the timeout gives the amount back.
  """
  use Ash.Resource,
    domain: Recipes,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource]

  postgres do
    table "holds"
    repo Recipes.Repo
  end

  attributes do
    # The id of the pending Transfer.
    tigerbeetle_id :id, primary_key?: true

    # The ids of the post and the void, chosen with the hold. At most one of them is used.
    tigerbeetle_id :post_transfer_id
    tigerbeetle_id :void_transfer_id

    attribute :ledger, :integer, allow_nil?: false, public?: true
    attribute :amount, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
    attribute :timeout_seconds, :integer, allow_nil?: false, public?: true
  end

  relationships do
    belongs_to :payer_account, Recipes.Account,
      attribute_type: AshTigerBeetle.Type.ID,
      attribute_public?: true,
      allow_nil?: false

    belongs_to :payee_account, Recipes.Account,
      attribute_type: AshTigerBeetle.Type.ID,
      attribute_public?: true,
      allow_nil?: false
  end

  calculations do
    calculate :status, :atom, Recipes.Hold.Status
  end

  @amount_max AshTigerBeetle.Type.Amount.amount_max()

  actions do
    defaults [:read]

    create :hold do
      accept [
        :id,
        :post_transfer_id,
        :void_transfer_id,
        :payer_account_id,
        :payee_account_id,
        :ledger,
        :amount,
        :timeout_seconds
      ]

      # Before the Transfer change, which must be the last change: it only adds an
      # after_transaction hook.
      change Recipes.Hold.VoidOnError

      change create_transfers(
               transfers: [
                 [
                   id: {:attribute, :id},
                   debit_account_id: {:attribute, :payer_account_id},
                   credit_account_id: {:attribute, :payee_account_id},
                   amount: {:attribute, :amount},
                   ledger: {:attribute, :ledger},
                   code: 1,
                   timeout: {:attribute, :timeout_seconds},
                   flags: [:pending]
                 ]
               ]
             )
    end

    update :capture do
      # A part of the amount. The default AMOUNT_MAX posts the whole pending amount
      # (TigerBeetle 0.16.0 and later).
      argument :amount, AshTigerBeetle.Type.Amount, allow_nil?: false, default: @amount_max

      change create_transfers(
               transfers: [
                 [
                   id: {:attribute, :post_transfer_id},
                   pending_id: {:attribute, :id},
                   amount: {:argument, :amount},
                   flags: [:post_pending_transfer]
                 ]
               ]
             )
    end

    update :release do
      change create_transfers(
               transfers: [
                 [
                   id: {:attribute, :void_transfer_id},
                   pending_id: {:attribute, :id},
                   amount: 0,
                   flags: [:void_pending_transfer]
                 ]
               ]
             )
    end

    # The read of the status calculation, and the void of Recipes.Hold.VoidOnError. The
    # void action sends any list of Transfers and the lookup reads any Transfer, so both
    # are private: only the recipe's own code calls them, never a public interface.
    tigerbeetle_lookup_transfers :lookup_transfers do
      public? false
    end

    tigerbeetle_create_transfers :void_pending do
      public? false
    end
  end
end

defmodule Recipes.Hold.Status do
  @moduledoc false
  # The status of each hold, from one lookup of the pending Transfers, the posts and the
  # voids of all records.
  use Ash.Resource.Calculation

  @impl true
  def load(_query, _opts, _context),
    do: [:id, :post_transfer_id, :void_transfer_id, :timeout_seconds]

  @impl true
  def calculate(holds, _opts, _context) do
    ids = Enum.flat_map(holds, &[&1.id, &1.post_transfer_id, &1.void_transfer_id])

    with {:ok, transfers} <-
           Recipes.Hold
           |> Ash.ActionInput.for_action(:lookup_transfers, %{ids: ids})
           |> Ash.run_action() do
      found = for %AshTigerBeetle.Transfer{} = t <- transfers, into: %{}, do: {t.id, t}
      now = System.os_time(:nanosecond)
      {:ok, Enum.map(holds, &status(&1, found, now))}
    end
  end

  defp status(hold, found, now) do
    cond do
      Map.has_key?(found, hold.post_transfer_id) -> :posted
      Map.has_key?(found, hold.void_transfer_id) -> :voided
      expired?(found[hold.id], now) -> :expired
      Map.has_key?(found, hold.id) -> :pending
      true -> nil
    end
  end

  defp expired?(nil, _now), do: false

  defp expired?(%AshTigerBeetle.Transfer{timestamp: timestamp, timeout: timeout}, now),
    do: timeout > 0 and timestamp + timeout * 1_000_000_000 <= now
end

defmodule Recipes.Hold.VoidOnError do
  @moduledoc false
  # When the hold's transaction fails after TigerBeetle stored the pending Transfer, void
  # it, so the amount is free again before the timeout. A void of a hold that TigerBeetle
  # never stored answers pending_transfer_not_found; nothing is reserved then.
  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.after_transaction(changeset, fn
      _changeset, {:ok, _} = result ->
        result

      changeset, {:error, _} = error ->
        void(changeset)
        error
    end)
  end

  defp void(changeset) do
    Recipes.Hold
    |> Ash.ActionInput.for_action(:void_pending, %{
      transfers: [
        %{
          id: Ash.Changeset.get_attribute(changeset, :void_transfer_id),
          pending_id: Ash.Changeset.get_attribute(changeset, :id),
          amount: 0,
          flags: [:void_pending_transfer]
        }
      ]
    })
    |> Ash.run_action()
  end
end
