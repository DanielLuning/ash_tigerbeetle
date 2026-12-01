defmodule AshTigerBeetle.Changes.DefaultsTest do
  # The defaults option of the changes (research-6je.33, Daniel 2026-12-01): each static
  # spec takes the fields it does not set, and the values reach TigerBeetle.
  use AshTigerBeetle.Test.DataCase, async: true

  import AshTigerBeetle.Test

  defmodule Domain do
    @moduledoc false
    use Ash.Domain, validate_config_inclusion?: false

    resources do
      allow_unregistered? true
    end
  end

  defmodule Hold do
    @moduledoc false
    use Ash.Resource,
      domain: AshTigerBeetle.Changes.DefaultsTest.Domain,
      data_layer: AshPostgres.DataLayer,
      extensions: [AshTigerBeetle.Resource],
      validate_domain_inclusion?: false

    postgres do
      table "wallets"
      repo AshTigerBeetle.Test.Repo
    end

    attributes do
      attribute :id, AshTigerBeetle.Type.ID,
        primary_key?: true,
        allow_nil?: false,
        default: &AshTigerBeetle.ID.generate/0

      attribute :account_id, AshTigerBeetle.Type.ID,
        allow_nil?: false,
        default: &AshTigerBeetle.ID.generate/0

      attribute :ledger, :integer, allow_nil?: false, public?: true
      attribute :deposit, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
    end

    actions do
      defaults [:read]

      # A pending Transfer and its void in one linked chain. The void sets neither ledger
      # nor code nor the account ids: it takes them from defaults, equal to the pending
      # Transfer's.
      create :hold_and_void do
        accept [:ledger, :deposit]
        argument :from_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
        argument :void_id, AshTigerBeetle.Type.ID, allow_nil?: false

        change create_accounts(
                 accounts: [[id: {:attribute, :account_id}, user_data_32: 8]],
                 defaults: [ledger: {:attribute, :ledger}, code: 1, user_data_32: 7]
               )

        change create_transfers(
                 transfers: [
                   [
                     id: {:attribute, :id},
                     amount: {:attribute, :deposit},
                     flags: [:linked, :pending]
                   ],
                   [
                     id: {:argument, :void_id},
                     pending_id: {:attribute, :id},
                     amount: 0,
                     flags: [:void_pending_transfer]
                   ]
                 ],
                 defaults: [
                   debit_account_id: {:argument, :from_account_id},
                   credit_account_id: {:attribute, :account_id},
                   ledger: {:attribute, :ledger},
                   code: 2
                 ]
               )
      end
    end
  end

  test "a pending Transfer and its void take ledger, code and the account ids from defaults" do
    ledger = fresh_ledger()
    from = account!(ledger)
    void_id = AshTigerBeetle.ID.generate()

    hold =
      Hold
      |> Ash.Changeset.for_create(:hold_and_void, %{
        ledger: ledger,
        deposit: 40,
        from_account_id: from,
        void_id: void_id
      })
      |> Ash.create!()

    # A field the spec sets (user_data_32: 8) wins over the default (7).
    assert_account(hold.account_id, ledger: ledger, code: 1, user_data_32: 8)

    assert_transfer(hold.id, ledger: ledger, code: 2, amount: 40, flags: [:linked, :pending])

    assert_transfer(void_id,
      ledger: ledger,
      code: 2,
      debit_account_id: from,
      credit_account_id: hold.account_id,
      pending_id: hold.id,
      flags: [:void_pending_transfer]
    )

    assert_account(hold.account_id, credits_pending: 0, credits_posted: 0)
  end
end
