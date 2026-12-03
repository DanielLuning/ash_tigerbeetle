defmodule AshTigerBeetle.Changes.TemplateSourcesTest.Domain do
  @moduledoc false
  use Ash.Domain, validate_config_inclusion?: false

  resources do
    resource AshTigerBeetle.Changes.TemplateSourcesTest.TemplateWallet
  end
end

defmodule AshTigerBeetle.Changes.TemplateSourcesTest.TemplateWallet do
  @moduledoc false
  # Fields from the Ash template actor/1, and the ledger from a function that reads the
  # tenant of the changeset. Same table as Wallet.
  use Ash.Resource,
    domain: AshTigerBeetle.Changes.TemplateSourcesTest.Domain,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource]

  postgres do
    table "wallets"
    repo AshTigerBeetle.Test.Repo
    migrate? false
  end

  attributes do
    tigerbeetle_id :id, primary_key?: true
    tigerbeetle_id :account_id
    attribute :ledger, :integer, allow_nil?: false, public?: true
    attribute :deposit, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
  end

  actions do
    defaults [:read]

    create :open do
      accept [:ledger, :deposit]
      argument :from_account_id, AshTigerBeetle.Type.ID, allow_nil?: false

      change create_accounts(
               accounts: [
                 [
                   id: {:attribute, :account_id},
                   ledger: &__MODULE__.tenant_ledger/2,
                   code: 1,
                   user_data_128: actor(:id)
                 ]
               ]
             )

      change create_transfers(
               transfers: [
                 [
                   id: {:attribute, :id},
                   debit_account_id: {:argument, :from_account_id},
                   credit_account_id: {:attribute, :account_id},
                   amount: {:attribute, :deposit},
                   ledger: &__MODULE__.tenant_ledger/2,
                   code: 1,
                   user_data_128: actor(:id),
                   user_data_64: actor(:number)
                 ]
               ]
             )
    end
  end

  # The form that the compile error for tenant/0 names: a function reads the tenant that
  # the caller gave.
  def tenant_ledger(changeset, _record), do: changeset.tenant
end

defmodule AshTigerBeetle.Changes.TemplateSourcesTest do
  # The Ash template actor/1 as the source of a field (context/1 is in
  # more_sources_test.exs and one_chain_test.exs). Ash fills a template before the change
  # runs, so the extension gets a plain value. The tenant comes from a function:
  # tenant/0 does not compile as a source.
  use AshTigerBeetle.Test.DataCase, async: true

  import AshTigerBeetle.Test

  alias AshTigerBeetle.Changes.TemplateSourcesTest.TemplateWallet
  alias AshTigerBeetle.Error

  defp open(ledger, opts) do
    from = account!(ledger)

    result =
      TemplateWallet
      |> Ash.Changeset.for_create(
        :open,
        %{ledger: ledger, deposit: 5, from_account_id: from},
        opts
      )
      |> Ash.create()

    {result, from}
  end

  test "actor/1 with a UUID id, and the tenant from a function: both events get the values" do
    ledger = fresh_ledger()
    actor_id = AshTigerBeetle.ID.generate()

    assert {{:ok, wallet}, _from} =
             open(ledger, actor: %{id: actor_id, number: 9}, tenant: ledger)

    assert_account(wallet.account_id, ledger: ledger, user_data_128: actor_id)
    assert_transfer(wallet.id, ledger: ledger, user_data_128: actor_id, user_data_64: 9)
  end

  test "actor/1 with an integer id" do
    ledger = fresh_ledger()

    assert {{:ok, wallet}, _from} = open(ledger, actor: %{id: 42, number: 9}, tenant: ledger)

    assert lookup(:transfer, wallet.id).user_data_128 == <<42::little-128>>
  end

  # A template that gives nil is 0, as for an argument. The action does not fail.
  test "no actor: the fields from actor/1 are 0, and the events are stored" do
    ledger = fresh_ledger()

    assert {{:ok, wallet}, _from} = open(ledger, tenant: ledger)

    transfer = lookup(:transfer, wallet.id)
    assert transfer.user_data_128 == <<0::128>>
    assert transfer.user_data_64 == 0
    assert lookup(:account, wallet.account_id).user_data_128 == <<0::128>>
  end

  test "an actor id that is not an id: an error before the request, and no row" do
    ledger = fresh_ledger()

    from = account!(ledger)

    # The Account change reads the actor first, so not one request is sent.
    result =
      assert_tigerbeetle_calls([], fn ->
        TemplateWallet
        |> Ash.Changeset.for_create(
          :open,
          %{ledger: ledger, deposit: 5, from_account_id: from},
          actor: %{id: "not an id"},
          tenant: ledger
        )
        |> Ash.create()
      end)

    assert {:error, %Ash.Error.Invalid{errors: [error]}} = result
    assert %Ash.Error.Changes.InvalidChanges{message: message} = error
    assert message =~ "user_data_128: expected an id"
    assert Ash.read!(TemplateWallet) == []
    assert lookup(:account, from).debits_posted == 0
  end

  # The function gives what the caller gave. With no tenant it gives nil, the ledger is 0,
  # and TigerBeetle refuses a ledger of 0. The error names no field, because a function is
  # not an attribute or an argument. A function that must have a tenant raises by itself.
  test "the tenant from a function, with no tenant: TigerBeetle refuses the ledger of 0" do
    ledger = fresh_ledger()

    assert {{:error, %Ash.Error.Invalid{errors: [error]}}, from} = open(ledger, actor: %{id: 1})

    assert %Error.CreateAccount{status: :ledger_must_not_be_zero, fields: []} = error
    assert Ash.read!(TemplateWallet) == []
    assert lookup(:account, from).debits_posted == 0
  end
end
