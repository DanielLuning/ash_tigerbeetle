defmodule AshTigerBeetle.Changes.MoreSourcesTest do
  use AshTigerBeetle.Test.DataCase, async: true

  import AshTigerBeetle.Test

  alias AshTigerBeetle.Test.Ledger.Wallet

  test "a pending Transfer with a static flag list, timeout and user data" do
    ledger = fresh_ledger()
    from = account!(ledger)

    wallet =
      Wallet
      |> Ash.Changeset.for_create(:hold, %{ledger: ledger, deposit: 40, from_account_id: from})
      |> Ash.create!()

    assert_transfer(wallet.id,
      flags: [:pending],
      timeout: 3600,
      user_data_128: wallet.account_id,
      user_data_32: 5,
      code: 2,
      amount: 40
    )

    assert_account(wallet.account_id, credits_pending: 40, credits_posted: 0)
  end

  defmodule Domain do
    @moduledoc false
    use Ash.Domain, validate_config_inclusion?: false

    resources do
      allow_unregistered? true
    end
  end

  test "a field from an Ash template is filled at run time (and warned about at compile time)" do
    name = Module.concat(__MODULE__, "TemplateWallet")

    warnings =
      ExUnit.CaptureIO.capture_io(:stderr, fn ->
        Code.eval_quoted(
          quote do
            defmodule unquote(name) do
              use Ash.Resource,
                domain: AshTigerBeetle.Changes.MoreSourcesTest.Domain,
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
                create :open do
                  accept [:ledger, :deposit]
                  argument :from_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
                  argument :amt, :integer, allow_nil?: false

                  change {AshTigerBeetle.Changes.CreateAccounts,
                          accounts: [
                            [
                              id: {:attribute, :account_id},
                              ledger: {:attribute, :ledger},
                              code: 1
                            ]
                          ]}

                  change {AshTigerBeetle.Changes.CreateTransfers,
                          transfers: [
                            [
                              id: {:attribute, :id},
                              debit_account_id: {:argument, :from_account_id},
                              credit_account_id: {:attribute, :account_id},
                              amount: arg(:amt),
                              ledger: {:attribute, :ledger},
                              code: 1
                            ]
                          ]}
                end
              end
            end
          end
        )
      end)

    assert warnings =~ "amount uses an Ash template"

    ledger = fresh_ledger()
    from = account!(ledger)

    record =
      name
      |> Ash.Changeset.for_create(:open, %{
        ledger: ledger,
        deposit: 1,
        from_account_id: from,
        amt: 17
      })
      |> Ash.create!()

    assert_transfer(record.id, amount: 17)
  end
end
