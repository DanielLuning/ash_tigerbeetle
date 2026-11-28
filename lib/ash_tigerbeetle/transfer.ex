defmodule AshTigerBeetle.Transfer do
  @moduledoc """
  A TigerBeetle Transfer as an Ash typed struct, with TigerBeetle's field names.

  Use it as the type of a list argument whose elements become the Transfers of a change:

      create :pay_out do
        argument :transfers, {:array, AshTigerBeetle.Transfer}, allow_nil?: false

        change {AshTigerBeetle.Changes.CreateTransfers, transfers: {:argument, :transfers}}
      end

  Field types:

    * `id`, `debit_account_id`, `credit_account_id`, `pending_id`, `user_data_128`:
      `AshTigerBeetle.Type.ID`. `id` is required: the extension never generates an id.
    * `amount`: `AshTigerBeetle.Type.Amount`.
    * `user_data_64`, `user_data_32`, `timeout`, `ledger`, `code`, `timestamp`: integers in
      the range of the TigerBeetle field.
    * `flags`: a list of Transfer flag atoms.

  On a request, a `nil` field is 0 (no flags for `flags`), as TigerBeetle reads a missing
  field. You set `linked` yourself.
  """

  use Ash.TypedStruct

  @u16 Bitwise.bsl(1, 16) - 1
  @u32 Bitwise.bsl(1, 32) - 1
  @u64 Bitwise.bsl(1, 64) - 1

  typed_struct do
    field :id, AshTigerBeetle.Type.ID, allow_nil?: false
    field :debit_account_id, AshTigerBeetle.Type.ID
    field :credit_account_id, AshTigerBeetle.Type.ID
    field :amount, AshTigerBeetle.Type.Amount
    field :pending_id, AshTigerBeetle.Type.ID
    field :user_data_128, AshTigerBeetle.Type.ID
    field :user_data_64, :integer, constraints: [min: 0, max: @u64]
    field :user_data_32, :integer, constraints: [min: 0, max: @u32]
    field :timeout, :integer, constraints: [min: 0, max: @u32]
    field :ledger, :integer, constraints: [min: 0, max: @u32]
    field :code, :integer, constraints: [min: 0, max: @u16]

    field :flags, {:array, :atom},
      constraints: [items: [one_of: AshTigerBeetle.Plan.flag_names(:transfer)]]

    field :timestamp, :integer, constraints: [min: 0, max: @u64]
  end
end
