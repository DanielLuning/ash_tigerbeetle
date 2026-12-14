defmodule AshTigerBeetle.Account do
  @moduledoc """
  A TigerBeetle Account as an Ash typed struct, with TigerBeetle's field names.

  Use it as the type of a list argument whose elements become the Accounts of a change:

      create :open_many do
        argument :accounts, {:array, AshTigerBeetle.Account}, allow_nil?: false

        change create_accounts(accounts: {:argument, :accounts})
      end

  Field types:

    * `id`, `user_data_128`: `AshTigerBeetle.Type.ID`. `id` is required: the extension
      never generates an id.
    * `debits_pending`, `debits_posted`, `credits_pending`, `credits_posted`:
      `AshTigerBeetle.Type.Amount`. TigerBeetle sets the balances; a create with a
      non-zero balance gets a `*_must_be_zero` status from TigerBeetle.
    * `user_data_64`, `timestamp`: `AshTigerBeetle.Type.Unsigned64`. `user_data_32`, `ledger`:
      `AshTigerBeetle.Type.Unsigned32`. `code`: an integer from 0 to 65535. Each value is an Elixir
      integer in the range of the TigerBeetle field.
    * `flags`: a list of Account flag atoms.

  On a request, a `nil` field is 0 (no flags for `flags`), as TigerBeetle reads a missing
  field. A map with a key that is not a field is refused, so a misspelled key cannot
  send its field as 0.

  The reads of the extension return the same struct, with every field as TigerBeetle
  stored it. A zero `user_data_128`, `ledger` or `code` is `nil` there, the reverse of the
  request rule; the other fields keep 0, and `flags` lists the set flags. To send a read
  Account again (for example as a retry), set `timestamp` to `nil`: TigerBeetle refuses a
  create with a timestamp (`timestamp_must_be_zero`), unless the Account is `imported`.
  The read balances can stay: TigerBeetle finds the stored Account before it checks them
  (TigerBeetle 0.17.9).
  """

  use Ash.TypedStruct

  @u16 Bitwise.bsl(1, 16) - 1

  typed_struct do
    field :id, AshTigerBeetle.Type.ID, allow_nil?: false
    field :debits_pending, AshTigerBeetle.Type.Amount
    field :debits_posted, AshTigerBeetle.Type.Amount
    field :credits_pending, AshTigerBeetle.Type.Amount
    field :credits_posted, AshTigerBeetle.Type.Amount
    field :user_data_128, AshTigerBeetle.Type.ID
    field :user_data_64, AshTigerBeetle.Type.Unsigned64
    field :user_data_32, AshTigerBeetle.Type.Unsigned32
    field :ledger, AshTigerBeetle.Type.Unsigned32
    field :code, :integer, constraints: [min: 0, max: @u16]

    field :flags, {:array, :atom},
      constraints: [items: [one_of: AshTigerBeetle.Plan.Fields.flag_names(:account)]]

    field :timestamp, AshTigerBeetle.Type.Unsigned64
  end

  @known Enum.flat_map(AshTigerBeetle.Plan.Fields.fields(:account), fn {f, _} ->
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
             "unknown Account field(s) #{inspect(unknown)}; the fields are " <>
               inspect(Keyword.keys(AshTigerBeetle.Plan.Fields.fields(:account)))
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

  # The names of the GraphQL types, as plain functions that AshGraphql calls by name: the
  # struct needs no package. AshGraphql builds the object type from the fields.
  @doc false
  def graphql_type(_constraints), do: :tiger_beetle_account

  @doc false
  def graphql_input_type(_constraints), do: :tiger_beetle_account_input
end
