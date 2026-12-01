defmodule AshTigerBeetle.Test.Ledger.RetryRow do
  @moduledoc false
  # research-6je.29: a retry with the same ids after the row was saved (the reply was lost).
  # The extension has no retry code: the app writes the comparison (documentation/ids.md,
  # "Retries"). Each create opens an Account for the row and moves the amount into it.
  use Ash.Resource,
    domain: AshTigerBeetle.Test.Ledger,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    extensions: [AshTigerBeetle.Resource]

  require Ash.Expr

  postgres do
    table "retry_rows"
    repo AshTigerBeetle.Test.Repo
  end

  attributes do
    # The Transfer id.
    attribute :id, AshTigerBeetle.Type.ID,
      primary_key?: true,
      allow_nil?: false,
      default: &AshTigerBeetle.ID.generate/0,
      public?: true

    attribute :account_id, AshTigerBeetle.Type.ID,
      allow_nil?: false,
      default: &AshTigerBeetle.ID.generate/0,
      public?: true

    # The app's own key, for the upsert by another identity.
    attribute :ref, :string, allow_nil?: false, public?: true
    attribute :ledger, :integer, allow_nil?: false, public?: true
    attribute :amount, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
    # TigerBeetle never sees the note.
    attribute :note, :string, allow_nil?: false, public?: true
    # A nullable field: the comparison needs the nil-safe form.
    attribute :owner_id, :uuid, public?: true
    # The app's guard for an update retry: the id of the last Transfer of an update.
    attribute :last_transfer_id, AshTigerBeetle.Type.ID, public?: true
    update_timestamp :updated_at
  end

  identities do
    identity :ref, [:ref]
  end

  @accept [:id, :account_id, :ref, :ledger, :amount, :note, :owner_id]

  @account_change {AshTigerBeetle.Changes.CreateAccounts,
                   accounts: [
                     [id: {:attribute, :account_id}, ledger: {:attribute, :ledger}, code: 10]
                   ]}

  @transfer [
    id: {:attribute, :id},
    debit_account_id: {:argument, :from_account_id},
    credit_account_id: {:attribute, :account_id},
    amount: {:attribute, :amount},
    ledger: {:attribute, :ledger},
    code: 1
  ]

  @transfer_change {AshTigerBeetle.Changes.CreateTransfers, transfers: [@transfer]}

  # The condition of :open_retry, for the other retry actions on the primary key.
  @same_input Ash.Expr.expr(
                id == upsert_conflict(:id) and
                  account_id == upsert_conflict(:account_id) and
                  ref == upsert_conflict(:ref) and
                  ledger == upsert_conflict(:ledger) and
                  amount == upsert_conflict(:amount) and
                  note == upsert_conflict(:note) and
                  ((is_nil(owner_id) and is_nil(upsert_conflict(:owner_id))) or
                     owner_id == upsert_conflict(:owner_id))
              )

  actions do
    defaults [:read]

    # A plain create: a retry fails on the row key. Tests also pass the upsert options here.
    create :open do
      accept @accept
      argument :from_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      change @account_change
      change @transfer_change
    end

    # The documented retry form (ids.md, "Retries"): upsert on the primary key, keep the
    # stored values, and compare every stored input. A difference gives StaleRecord.
    create :open_retry do
      accept @accept
      argument :from_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      upsert? true
      upsert_fields []

      upsert_condition expr(
                         id == upsert_conflict(:id) and
                           account_id == upsert_conflict(:account_id) and
                           ref == upsert_conflict(:ref) and
                           ledger == upsert_conflict(:ledger) and
                           amount == upsert_conflict(:amount) and
                           note == upsert_conflict(:note) and
                           ((is_nil(owner_id) and is_nil(upsert_conflict(:owner_id))) or
                              owner_id == upsert_conflict(:owner_id))
                       )

      change @account_change
      change @transfer_change
    end

    # The same form with a linked chain: the deposit and a fee Transfer whose id is an
    # argument (not stored on the row).
    create :open_retry_chain do
      accept @accept
      argument :from_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :fee_transfer_id, AshTigerBeetle.Type.ID, allow_nil?: false
      upsert? true
      upsert_fields []

      upsert_condition @same_input

      change @account_change

      change {AshTigerBeetle.Changes.CreateTransfers,
              transfers: [
                Keyword.put(@transfer, :flags, [:linked]),
                [
                  id: {:argument, :fee_transfer_id},
                  debit_account_id: {:attribute, :account_id},
                  credit_account_id: {:argument, :from_account_id},
                  amount: 1,
                  ledger: {:attribute, :ledger},
                  code: 2
                ]
              ]}
    end

    # The retry form by another identity: the condition compares the id attributes too.
    create :open_retry_by_ref do
      accept @accept
      argument :from_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      upsert? true
      upsert_identity :ref
      upsert_fields []

      upsert_condition expr(
                         id == upsert_conflict(:id) and
                           account_id == upsert_conflict(:account_id) and
                           ledger == upsert_conflict(:ledger) and
                           amount == upsert_conflict(:amount) and
                           note == upsert_conflict(:note) and
                           ((is_nil(owner_id) and is_nil(upsert_conflict(:owner_id))) or
                              owner_id == upsert_conflict(:owner_id))
                       )

      change @account_change
      change @transfer_change
    end

    # An upsert by another identity with no comparison: the hazard ids.md documents.
    create :open_by_ref_plain do
      accept @accept
      argument :from_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      upsert? true
      upsert_identity :ref
      change @account_change
      change @transfer_change
    end

    # The retry form under a simple policy check (see policies below).
    create :open_retry_admin do
      accept @accept
      argument :from_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      upsert? true
      upsert_fields []

      upsert_condition @same_input

      change @account_change
      change @transfer_change
    end

    # The retry form under a filter check that needs the row (ADR 0005).
    create :open_retry_owner do
      accept @accept
      argument :from_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      upsert? true
      upsert_fields []

      upsert_condition @same_input

      change @account_change
      change @transfer_change
    end

    # An update that adds to the row: a retry adds again while TigerBeetle answers exists.
    update :add do
      argument :transfer_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :from_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :by, AshTigerBeetle.Type.Amount, allow_nil?: false
      change atomic_update(:amount, expr(amount + ^arg(:by)))

      change {AshTigerBeetle.Changes.CreateTransfers,
              transfers: [
                [
                  id: {:argument, :transfer_id},
                  debit_account_id: {:argument, :from_account_id},
                  credit_account_id: {:attribute, :account_id},
                  amount: {:argument, :by},
                  ledger: {:attribute, :ledger},
                  code: 3
                ]
              ]}
    end

    # The app's guard: the row keeps the last Transfer id, and the add is skipped when the
    # update repeats it. Covers only the immediate retry (ids.md, "Retries").
    update :add_once do
      argument :transfer_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :from_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :by, AshTigerBeetle.Type.Amount, allow_nil?: false

      change atomic_update(
               :amount,
               expr(
                 if is_nil(last_transfer_id) or last_transfer_id != ^arg(:transfer_id) do
                   amount + ^arg(:by)
                 else
                   amount
                 end
               )
             )

      change set_attribute(:last_transfer_id, arg(:transfer_id))

      change {AshTigerBeetle.Changes.CreateTransfers,
              transfers: [
                [
                  id: {:argument, :transfer_id},
                  debit_account_id: {:argument, :from_account_id},
                  credit_account_id: {:attribute, :account_id},
                  amount: {:argument, :by},
                  ledger: {:attribute, :ledger},
                  code: 3
                ]
              ]}
    end

    # The guard for a field TigerBeetle never sees: a repeat with another note is an error.
    update :set_note_once do
      argument :transfer_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :from_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
      argument :note, :string, allow_nil?: false

      change atomic_update(
               :note,
               expr(
                 if not is_nil(last_transfer_id) and last_transfer_id == ^arg(:transfer_id) and
                      note != ^arg(:note) do
                   error(Ash.Error.Changes.InvalidArgument, %{
                     field: :note,
                     message: "retry with other input"
                   })
                 else
                   ^arg(:note)
                 end
               )
             )

      change set_attribute(:last_transfer_id, arg(:transfer_id))

      change {AshTigerBeetle.Changes.CreateTransfers,
              transfers: [
                [
                  id: {:argument, :transfer_id},
                  debit_account_id: {:argument, :from_account_id},
                  credit_account_id: {:attribute, :account_id},
                  amount: 1,
                  ledger: {:attribute, :ledger},
                  code: 4
                ]
              ]}
    end
  end

  policies do
    policy action(:open_retry_admin) do
      authorize_if actor_attribute_equals(:admin, true)
    end

    policy action(:open_retry_owner) do
      authorize_if expr(owner_id == ^actor(:id))
    end

    policy action_type([:read, :create, :update]) do
      authorize_if always()
    end
  end
end
