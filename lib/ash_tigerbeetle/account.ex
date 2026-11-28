defmodule AshTigerBeetle.Account do
  @moduledoc """
  A TigerBeetle Account as an Ash typed struct, with TigerBeetle's field names.

  Use it as the type of a list argument whose elements become the Accounts of a change:

      create :open_many do
        argument :accounts, {:array, AshTigerBeetle.Account}, allow_nil?: false

        change {AshTigerBeetle.Changes.CreateAccounts, accounts: {:argument, :accounts}}
      end

  Field types:

    * `id`, `user_data_128`: `AshTigerBeetle.Type.ID`. `id` is required: the extension
      never generates an id.
    * `debits_pending`, `debits_posted`, `credits_pending`, `credits_posted`:
      `AshTigerBeetle.Type.Amount`. TigerBeetle sets the balances; a create with a
      non-zero balance gets a `*_must_be_zero` status from TigerBeetle.
    * `user_data_64`, `user_data_32`, `ledger`, `code`, `timestamp`: integers in the range
      of the TigerBeetle field.
    * `flags`: a list of Account flag atoms.

  On a request, a `nil` field is 0 (no flags for `flags`), as TigerBeetle reads a missing
  field.
  """

  use Ash.TypedStruct

  @u16 Bitwise.bsl(1, 16) - 1
  @u32 Bitwise.bsl(1, 32) - 1
  @u64 Bitwise.bsl(1, 64) - 1

  typed_struct do
    field :id, AshTigerBeetle.Type.ID, allow_nil?: false
    field :debits_pending, AshTigerBeetle.Type.Amount
    field :debits_posted, AshTigerBeetle.Type.Amount
    field :credits_pending, AshTigerBeetle.Type.Amount
    field :credits_posted, AshTigerBeetle.Type.Amount
    field :user_data_128, AshTigerBeetle.Type.ID
    field :user_data_64, :integer, constraints: [min: 0, max: @u64]
    field :user_data_32, :integer, constraints: [min: 0, max: @u32]
    field :ledger, :integer, constraints: [min: 0, max: @u32]
    field :code, :integer, constraints: [min: 0, max: @u16]

    field :flags, {:array, :atom},
      constraints: [items: [one_of: AshTigerBeetle.Plan.flag_names(:account)]]

    field :timestamp, :integer, constraints: [min: 0, max: @u64]
  end
end
