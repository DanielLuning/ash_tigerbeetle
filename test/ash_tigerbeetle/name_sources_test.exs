defmodule AshTigerBeetle.NameSourcesTest do
  # A name in a change: the call `MyApp.Ledger.integer!(:eur)` in a spec, and an attribute or an
  # argument that has a name type as the source of `ledger` or `code`.
  use AshTigerBeetle.Test.DataCase, async: true

  alias Ash.Resource.Info
  alias AshTigerBeetle.NameSourcesTest.NameFunction
  alias AshTigerBeetle.Plan
  alias AshTigerBeetle.Test.Ledger.NamedWallet
  alias AshTigerBeetle.Test.Names
  alias AshTigerBeetle.Test.Names.TransferCode

  defmodule NameFunction do
    @moduledoc false
    # A function source that returns a name, which is not an integer.
    def eur(_changeset, _record), do: :eur
  end

  # A resource with the given attributes and actions, compiled now.
  defp compile(attributes, action) do
    name = Module.concat(__MODULE__, "R#{System.unique_integer([:positive])}")

    Code.compile_quoted(
      quote do
        defmodule unquote(name) do
          use Ash.Resource,
            domain: nil,
            data_layer: AshPostgres.DataLayer,
            extensions: [AshTigerBeetle.Resource]

          postgres do
            table "never_created"
            repo AshTigerBeetle.Test.Repo
          end

          attributes do
            tigerbeetle_id :id, primary_key?: true
            tigerbeetle_id :funding_id
            unquote(attributes)
          end

          actions do
            unquote(action)
          end
        end
      end
    )

    name
  end

  defp compile_error(attributes, action) do
    error = assert_raise Spark.Error.DslError, fn -> compile(attributes, action) end
    error.message
  end

  # The compiled events of the change of `change_module` in the action `:make`.
  defp events(module, change_module) do
    action = Info.action(module, :make)

    [opts] =
      for %Ash.Resource.Change{change: {^change_module, opts}} <- action.changes, do: opts

    {:ok, plan} = Plan.fetch(opts)
    plan.events
  end

  defp lookup_account(id) do
    {:ok, [account]} =
      AshTigerBeetle.Client.lookup_accounts([AshTigerBeetle.Type.ID.to_wire(id)])

    account
  end

  defp lookup_transfer(id) do
    {:ok, [transfer]} =
      AshTigerBeetle.Client.lookup_transfers([AshTigerBeetle.Type.ID.to_wire(id)])

    transfer
  end

  describe "integer!/1 in a spec" do
    test "the integer is in the plan, in a spec and in defaults" do
      module =
        compile(
          quote(do: nil),
          quote do
            create :make do
              change create_accounts(
                       accounts: [
                         [
                           id: {:attribute, :id},
                           ledger: AshTigerBeetle.Test.Names.Ledger.integer!(:eur),
                           code: AshTigerBeetle.Test.Names.AccountCode.integer!(:customer)
                         ]
                       ]
                     )

              change create_transfers(
                       transfers: [
                         [
                           id: {:attribute, :id},
                           debit_account_id: {:attribute, :funding_id},
                           credit_account_id: {:attribute, :id},
                           amount: 1,
                           code: TransferCode.integer!(:withdrawal)
                         ]
                       ],
                       defaults: [ledger: AshTigerBeetle.Test.Names.Ledger.integer!(:usd)]
                     )
            end
          end
        )

      assert [account] = events(module, AshTigerBeetle.Changes.CreateAccounts)
      assert account[:ledger] == {:constant, 901}
      assert account[:code] == {:constant, 601}

      assert [transfer] = events(module, AshTigerBeetle.Changes.CreateTransfers)
      assert transfer[:ledger] == {:constant, 902}
      assert transfer[:code] == {:constant, 702}
    end

    test "a name that does not exist stops the build, and the message lists the names" do
      assert_raise ArgumentError,
                   ~r/AshTigerBeetle.Test.Names.Ledger: unknown name :gbp; the names are \[:eur, :usd, :sek\]/,
                   fn ->
                     compile(
                       quote(do: nil),
                       quote do
                         create :make do
                           change create_accounts(
                                    accounts: [
                                      [
                                        id: {:attribute, :id},
                                        ledger: AshTigerBeetle.Test.Names.Ledger.integer!(:gbp),
                                        code: 1
                                      ]
                                    ]
                                  )
                         end
                       end
                     )
                   end
    end

    test "integer!/1 takes an integer in range, and refuses another value" do
      assert Names.Ledger.integer!(:eur) == 901
      assert Names.Ledger.integer!(77) == 77
      assert Names.AccountCode.integer!(:liquidity) == 602

      for value <- [0, -1, 4_294_967_296, nil, "eur", 1.5] do
        assert_raise ArgumentError, ~r/Names.Ledger: expected a name/, fn ->
          Names.Ledger.integer!(value)
        end
      end

      assert_raise ArgumentError, ~r/unknown name :deposit/, fn ->
        Names.AccountCode.integer!(:deposit)
      end
    end

    test "a name written as an atom is refused, and the message shows the call" do
      message =
        compile_error(
          quote(do: nil),
          quote do
            create :make do
              change create_accounts(accounts: [[id: {:attribute, :id}, ledger: :eur, code: 1]])
            end
          end
        )

      assert message =~ "ledger: expected an integer, got: :eur"
      assert message =~ "YourType.integer!(:eur), where YourType is your module"
    end
  end

  describe "an attribute or an argument with a name type as the source" do
    test "the right kinds compile" do
      compile(
        quote do
          attribute :ledger, AshTigerBeetle.Test.Names.Ledger, public?: true
          attribute :kind, AshTigerBeetle.Test.Names.AccountCode, public?: true
          attribute :reason, AshTigerBeetle.Test.Names.TransferCode, public?: true
        end,
        quote do
          create :make do
            argument :currency, AshTigerBeetle.Test.Names.Ledger

            change create_accounts(
                     accounts: [
                       [
                         id: {:attribute, :id},
                         ledger: {:argument, :currency},
                         code: {:attribute, :kind}
                       ]
                     ]
                   )

            change create_transfers(
                     transfers: [
                       [
                         id: {:attribute, :id},
                         debit_account_id: {:attribute, :funding_id},
                         credit_account_id: {:attribute, :id},
                         amount: 1,
                         ledger: {:attribute, :ledger},
                         code: {:attribute, :reason}
                       ]
                     ]
                   )
          end
        end
      )
    end

    test "a type of another kind is refused, for the ledger and for each code" do
      message =
        compile_error(
          quote(do: attribute(:ledger, AshTigerBeetle.Test.Names.AccountCode, public?: true)),
          quote do
            create :make do
              change create_accounts(
                       accounts: [[id: {:attribute, :id}, ledger: {:attribute, :ledger}, code: 1]]
                     )
            end
          end
        )

      assert message =~
               "attribute :ledger has the type AshTigerBeetle.Test.Names.AccountCode, a type of " <>
                 "Account code names; the field ledger of an Account needs a type of ledger " <>
                 "names, or an integer"

      # A Transfer code type is not an Account code type.
      message =
        compile_error(
          quote(do: attribute(:kind, AshTigerBeetle.Test.Names.TransferCode, public?: true)),
          quote do
            create :make do
              change create_accounts(
                       accounts: [[id: {:attribute, :id}, ledger: 1, code: {:attribute, :kind}]]
                     )
            end
          end
        )

      assert message =~ "the field code of an Account needs a type of Account code names"

      # An argument, and the code of a Transfer.
      message =
        compile_error(
          quote(do: nil),
          quote do
            create :make do
              argument :reason, AshTigerBeetle.Test.Names.AccountCode

              change create_transfers(
                       transfers: [
                         [
                           id: {:attribute, :id},
                           debit_account_id: {:attribute, :funding_id},
                           credit_account_id: {:attribute, :id},
                           amount: 1,
                           ledger: 1,
                           code: {:argument, :reason}
                         ]
                       ]
                     )
            end
          end
        )

      assert message =~ "argument :reason has the type AshTigerBeetle.Test.Names.AccountCode"
      assert message =~ "the field code of a Transfer needs a type of Transfer code names"
    end

    test "an integer attribute still works" do
      compile(
        quote(do: attribute(:ledger, :integer, public?: true)),
        quote do
          create :make do
            change create_accounts(
                     accounts: [[id: {:attribute, :id}, ledger: {:attribute, :ledger}, code: 1]]
                   )
          end
        end
      )
    end
  end

  describe "the name from a function" do
    test "a function that returns a name is refused with the call to write" do
      module =
        compile(
          quote(do: nil),
          quote do
            create :make do
              change create_accounts(
                       accounts: [
                         [
                           id: {:attribute, :id},
                           ledger: &NameFunction.eur/2,
                           code: 1
                         ]
                       ]
                     )
            end
          end
        )

      changeset = Ash.Changeset.for_create(module, :make, %{}, domain: AshTigerBeetle.Test.Ledger)

      plan =
        module
        |> events(AshTigerBeetle.Changes.CreateAccounts)
        |> then(&Plan.static(:account, &1))

      assert {:error, [error]} =
               Plan.Build.build(plan, changeset, %{id: AshTigerBeetle.ID.generate()})

      assert error.message =~ "expected an integer, got: :eur"
      assert error.message =~ "YourType.integer!(:eur), where YourType is your module"
    end
  end

  describe "through TigerBeetle" do
    test "an attribute that holds a ledger name, and a name in the spec for the codes" do
      funding = account!(901)

      wallet =
        NamedWallet
        |> Ash.Changeset.for_create(:open, %{ledger: :eur, deposit: 5, from_account_id: funding})
        |> Ash.create!()

      assert wallet.ledger == :eur
      assert %TigerBeetlex.Account{ledger: 901, code: 601} = lookup_account(wallet.account_id)

      assert %TigerBeetlex.Transfer{ledger: 901, code: 701, amount: 5} =
               lookup_transfer(wallet.id)
    end

    test "names in the spec for the ledger and for the codes" do
      funding = account!(901)

      wallet =
        NamedWallet
        |> Ash.Changeset.for_create(:open_eur, %{deposit: 7, from_account_id: funding})
        |> Ash.create!()

      assert %TigerBeetlex.Account{ledger: 901, code: 602} = lookup_account(wallet.account_id)

      assert %TigerBeetlex.Transfer{ledger: 901, code: 702, amount: 7} =
               lookup_transfer(wallet.id)
    end

    test "an argument that holds a ledger name" do
      funding = account!(902)

      wallet =
        NamedWallet
        |> Ash.Changeset.for_create(:open_in, %{
          currency: "usd",
          deposit: 3,
          from_account_id: funding
        })
        |> Ash.create!()

      assert wallet.ledger == :usd
      assert %TigerBeetlex.Account{ledger: 902, code: 601} = lookup_account(wallet.account_id)

      assert %TigerBeetlex.Transfer{ledger: 902, code: 701, amount: 3} =
               lookup_transfer(wallet.id)
    end

    test "a name that the type does not have is refused before the send" do
      funding = account!(901)

      assert {:error, %Ash.Error.Invalid{}} =
               NamedWallet
               |> Ash.Changeset.for_create(:open, %{
                 ledger: :gbp,
                 deposit: 5,
                 from_account_id: funding
               })
               |> Ash.create()
    end
  end
end
