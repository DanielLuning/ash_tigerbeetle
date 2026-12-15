defmodule AshTigerBeetle.Test.Ledger.TemporalWallet do
  @moduledoc false
  # A temporal resource: every row is valid for a period, and a write takes effect as of an
  # instant. The two changes let a write at now through and refuse a write with an `as_of`
  # of its own.
  use Ash.Resource,
    domain: AshTigerBeetle.Test.Ledger,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource]

  postgres do
    table "temporal_wallets"
    repo AshTigerBeetle.Test.Repo
  end

  temporal do
    strategy :context
    attribute :valid_at
  end

  attributes do
    tigerbeetle_id :id, primary_key?: true
    tigerbeetle_id :account_id
    attribute :ledger, :integer, allow_nil?: false, public?: true
    attribute :note, :string, public?: true
  end

  calculations do
    calculate :account, AshTigerBeetle.Account, lookup_account(account_id: :account_id),
      public?: true
  end

  actions do
    defaults [:read]

    # A nested write: the change opens a second wallet with Ash.create, in the after_action
    # hook of this create, with the context of this action (and so its as_of).
    create :open_twin do
      accept [:ledger]
      argument :from_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :amount, :integer, allow_nil?: false
      change __MODULE__.OpenTwin
    end

    create :open do
      accept [:ledger]
      argument :from_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :amount, :integer, allow_nil?: false

      change create_accounts(
               accounts: [
                 [id: {:attribute, :account_id}, ledger: {:attribute, :ledger}, code: 10]
               ]
             )

      change create_transfers(
               transfers: [
                 [
                   id: {:attribute, :id},
                   debit_account_id: {:argument, :from_account_id},
                   credit_account_id: {:attribute, :account_id},
                   amount: {:argument, :amount},
                   ledger: {:attribute, :ledger},
                   code: 1
                 ]
               ]
             )
    end

    # Not atomic: Ash calls change/3.
    update :pay do
      require_atomic? false
      accept [:note]
      argument :transfer_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :to_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :amount, :integer, allow_nil?: false

      change create_transfers(
               transfers: [
                 [
                   id: {:argument, :transfer_id},
                   debit_account_id: {:attribute, :account_id},
                   credit_account_id: {:argument, :to_account_id},
                   amount: {:argument, :amount},
                   ledger: {:attribute, :ledger},
                   code: 1
                 ]
               ]
             )
    end

    # Atomic: Ash calls atomic/3.
    update :pay_atomic do
      accept [:note]
      argument :transfer_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :to_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :amount, :integer, allow_nil?: false

      change create_transfers(
               transfers: [
                 [
                   id: {:argument, :transfer_id},
                   debit_account_id: {:attribute, :account_id},
                   credit_account_id: {:argument, :to_account_id},
                   amount: {:argument, :amount},
                   ledger: {:attribute, :ledger},
                   code: 1
                 ]
               ]
             )
    end
  end
end

defmodule AshTigerBeetle.Test.Ledger.TemporalWallet.OpenTwin do
  @moduledoc false
  use Ash.Resource.Change

  @impl true
  def temporal_safe?(_opts), do: true

  @impl true
  def change(changeset, _opts, context) do
    Ash.Changeset.after_action(changeset, fn changeset, record ->
      input = %{
        ledger: record.ledger,
        from_account_id: Ash.Changeset.get_argument(changeset, :from_account_id),
        amount: Ash.Changeset.get_argument(changeset, :amount)
      }

      opts = Ash.Context.to_opts(context, action: :open)

      case Ash.create(AshTigerBeetle.Test.Ledger.TemporalWallet, input, opts) do
        {:ok, twin} -> {:ok, Ash.Resource.put_metadata(record, :twin, twin)}
        {:error, error} -> {:error, error}
      end
    end)
  end
end
