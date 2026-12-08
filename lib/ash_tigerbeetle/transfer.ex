defmodule AshTigerBeetle.Transfer do
  @moduledoc """
  A TigerBeetle Transfer as an Ash typed struct, with TigerBeetle's field names.

  Use it as the type of a list argument whose elements become the Transfers of a change:

      create :pay_out do
        argument :transfers, {:array, AshTigerBeetle.Transfer}, allow_nil?: false

        change create_transfers(transfers: {:argument, :transfers})
      end

  Field types:

    * `id`, `debit_account_id`, `credit_account_id`, `pending_id`, `user_data_128`:
      `AshTigerBeetle.Type.ID`. `id` is required: the extension never generates an id.
    * `amount`: `AshTigerBeetle.Type.Amount`, required. To send 0, write 0: TigerBeetle
      accepts amount 0, so a missing amount must not become 0.
    * `user_data_64`, `user_data_32`, `timeout`, `ledger`, `code`, `timestamp`: integers in
      the range of the TigerBeetle field.
    * `flags`: a list of Transfer flag atoms.

  On a request, any other `nil` field is 0 (no flags for `flags`), as TigerBeetle reads a missing
  field. A map with a key that is not a field is refused, so a misspelled key cannot
  send its field as 0. You set `linked` yourself; on a row action several Transfers must
  be one linked chain (`AshTigerBeetle.Changes.CreateTransfers`).

  The reads of the extension return the same struct, with every field as TigerBeetle
  stored it. A zero `pending_id`, `user_data_128`, `ledger` or `code` is `nil` there, the
  reverse of the request rule; the other fields keep 0, and `flags` lists the set flags.
  To send a read Transfer again (for example as a retry), set `timestamp` to `nil`:
  TigerBeetle refuses a create with a timestamp (`timestamp_must_be_zero`), unless the
  Transfer is `imported`.
  """

  use Ash.TypedStruct

  @u16 Bitwise.bsl(1, 16) - 1
  @u32 Bitwise.bsl(1, 32) - 1
  @u64 Bitwise.bsl(1, 64) - 1

  typed_struct do
    field :id, AshTigerBeetle.Type.ID, allow_nil?: false
    field :debit_account_id, AshTigerBeetle.Type.ID
    field :credit_account_id, AshTigerBeetle.Type.ID
    field :amount, AshTigerBeetle.Type.Amount, allow_nil?: false
    field :pending_id, AshTigerBeetle.Type.ID
    field :user_data_128, AshTigerBeetle.Type.ID
    field :user_data_64, :integer, constraints: [min: 0, max: @u64]
    field :user_data_32, :integer, constraints: [min: 0, max: @u32]
    field :timeout, :integer, constraints: [min: 0, max: @u32]
    field :ledger, :integer, constraints: [min: 0, max: @u32]
    field :code, :integer, constraints: [min: 0, max: @u16]

    field :flags, {:array, :atom},
      constraints: [items: [one_of: AshTigerBeetle.Plan.Fields.flag_names(:transfer)]]

    field :timestamp, :integer, constraints: [min: 0, max: @u64]
  end

  @known Enum.flat_map(AshTigerBeetle.Plan.Fields.fields(:transfer), fn {f, _} ->
           [f, Atom.to_string(f)]
         end)

  # A misspelled key would otherwise be dropped, and its field sent as 0.
  # cast_input/2 and the list cast call new/1, so the check covers action arguments and
  # direct calls.
  def new(fields) when (is_map(fields) and not is_struct(fields)) or is_list(fields) do
    case fields |> Enum.map(&elem(&1, 0)) |> Enum.reject(&(&1 in @known)) do
      [] ->
        super(fields)

      [first | _] = unknown ->
        {:error,
         Ash.Error.Changes.InvalidAttribute.exception(
           field: first,
           message:
             "unknown Transfer field(s) #{inspect(unknown)}; the fields are " <>
               inspect(Keyword.keys(AshTigerBeetle.Plan.Fields.fields(:transfer)))
         )}
    end
  end

  def new(fields), do: super(fields)

  # A list argument: Ash would cast and check each element about five times; the list
  # cast calls new/1 once for each element (AshTigerBeetle.ListCast).
  @impl Ash.Type
  def cast_input_array(list, _constraints),
    do: AshTigerBeetle.ListCast.cast(list, __MODULE__, &new/1)

  # cast_input_array/2 has checked each field. The list goes back as it is: Ash has
  # already removed the nil elements when the argument asks for that.
  @impl Ash.Type
  def apply_constraints_array(list, _constraints), do: {:ok, list}
end
