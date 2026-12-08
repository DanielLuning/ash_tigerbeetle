defmodule Recipes.CheckedTransfer do
  @moduledoc """
  Recipe: balance-invariant Transfers
  (<https://docs.tigerbeetle.com/coding/recipes/balance-invariant-transfers/>).

  One row for each Transfer that must leave the destination Account's balance invariant
  intact, although the destination has no limit flag (so other Transfers are not checked).
  Three Transfers: the Transfer; a pending balancing check of at most 1 to or from a
  control Account that has the limit flag; a void of the check. When the invariant is
  broken, the check moves 1, the control Account's flag refuses it, and the chain fails.

  `:credit_with_check` credits the destination and checks `credits_must_not_exceed_debits`
  (control with that flag); `:debit_with_check` debits the destination and checks
  `debits_must_not_exceed_credits`.
  """
  use Ash.Resource,
    domain: Recipes,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource]

  postgres do
    table "checked_transfers"
    repo Recipes.Repo
  end

  attributes do
    # The id of the Transfer itself.
    tigerbeetle_id :id, primary_key?: true

    for name <- [:check_transfer_id, :void_transfer_id] do
      tigerbeetle_id name
    end

    attribute :ledger, :integer, allow_nil?: false, public?: true
    attribute :amount, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
  end

  relationships do
    belongs_to :source_account, Recipes.Account,
      attribute_type: AshTigerBeetle.Type.ID,
      attribute_public?: true,
      allow_nil?: false

    belongs_to :destination_account, Recipes.Account,
      attribute_type: AshTigerBeetle.Type.ID,
      attribute_public?: true,
      allow_nil?: false

    belongs_to :control_account, Recipes.Account,
      attribute_type: AshTigerBeetle.Type.ID,
      attribute_public?: true,
      allow_nil?: false
  end

  @accept [
    :id,
    :check_transfer_id,
    :void_transfer_id,
    :source_account_id,
    :destination_account_id,
    :control_account_id,
    :ledger,
    :amount
  ]

  @amount {:attribute, :amount}

  # The three Transfers share ledger and code, so they come from defaults. The void takes
  # them too: TigerBeetle accepts a void whose ledger and code equal the pending Transfer's.
  @defaults [ledger: {:attribute, :ledger}, code: 1]

  @credit_check [
    [
      id: {:attribute, :id},
      debit_account_id: {:attribute, :source_account_id},
      credit_account_id: {:attribute, :destination_account_id},
      amount: @amount,
      flags: [:linked]
    ],
    [
      id: {:attribute, :check_transfer_id},
      debit_account_id: {:attribute, :destination_account_id},
      credit_account_id: {:attribute, :control_account_id},
      amount: 1,
      flags: [:linked, :pending, :balancing_debit]
    ],
    [
      id: {:attribute, :void_transfer_id},
      pending_id: {:attribute, :check_transfer_id},
      amount: 0,
      flags: [:void_pending_transfer]
    ]
  ]

  @debit_check [
    [
      id: {:attribute, :id},
      debit_account_id: {:attribute, :destination_account_id},
      credit_account_id: {:attribute, :source_account_id},
      amount: @amount,
      flags: [:linked]
    ],
    [
      id: {:attribute, :check_transfer_id},
      debit_account_id: {:attribute, :control_account_id},
      credit_account_id: {:attribute, :destination_account_id},
      amount: 1,
      flags: [:linked, :pending, :balancing_credit]
    ],
    [
      id: {:attribute, :void_transfer_id},
      pending_id: {:attribute, :check_transfer_id},
      amount: 0,
      flags: [:void_pending_transfer]
    ]
  ]

  actions do
    defaults [:read]
    default_accept @accept

    create :credit_with_check do
      change create_transfers(transfers: @credit_check, defaults: @defaults)
    end

    create :debit_with_check do
      change create_transfers(transfers: @debit_check, defaults: @defaults)
    end
  end
end
