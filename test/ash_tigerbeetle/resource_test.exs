defmodule AshTigerBeetle.ResourceTest do
  use ExUnit.Case, async: true

  defp compile(body) do
    name = Module.concat(__MODULE__, "R#{System.unique_integer([:positive])}")

    Code.eval_quoted(
      quote do
        defmodule unquote(name) do
          unquote(body)
        end
      end
    )
  end

  test "a resource on another data layer does not compile (ADR 0001)" do
    assert_raise Spark.Error.DslError, ~r/needs the AshPostgres data layer/, fn ->
      compile(
        quote do
          use Ash.Resource,
            domain: nil,
            data_layer: Ash.DataLayer.Ets,
            extensions: [AshTigerBeetle.Resource]

          attributes do
            uuid_primary_key :id
          end
        end
      )
    end
  end

  defp postgres_resource(action_body) do
    quote do
      use Ash.Resource,
        domain: nil,
        data_layer: AshPostgres.DataLayer,
        extensions: [AshTigerBeetle.Resource]

      postgres do
        table "never_created"
        repo AshTigerBeetle.Test.Repo
      end

      attributes do
        attribute :id, AshTigerBeetle.Type.ID, primary_key?: true, allow_nil?: false
        attribute :name, :string
        attribute :amount, :integer
      end

      actions do
        unquote(action_body)
      end
    end
  end

  for {label, change, pattern} <- [
        {"an unknown attribute", quote(do: [[id: {:attribute, :nope}, amount: 1]]),
         ~r/no attribute :nope/},
        {"an id field from an attribute without the id type",
         quote(do: [[id: {:attribute, :name}, amount: 1]]),
         ~r/must have the type AshTigerBeetle.Type.ID/},
        {"an unknown argument", quote(do: [[id: {:attribute, :id}, amount: {:argument, :nope}]]),
         ~r/no argument :nope/},
        {"an unknown field", quote(do: [[id: {:attribute, :id}, amout: 1]]),
         ~r/unknown transfer field\(s\) \[:amout\]/},
        {"a missing id", quote(do: [[amount: 1]]), ~r/the id field needs a source/},
        {"a missing amount", quote(do: [[id: {:attribute, :id}]]),
         ~r/the amount field needs a source; write amount: 0/},
        {"a nil amount", quote(do: [[id: {:attribute, :id}, amount: nil]]),
         ~r/the amount field needs a source/},
        {"an unknown flag", quote(do: [[id: {:attribute, :id}, amount: 1, flags: [:pendng]]]),
         ~r/unknown transfer flag/},
        {"a constant out of range", quote(do: [[id: {:attribute, :id}, amount: 1, code: 70_000]]),
         ~r/code: expected an integer from 0 to 65535/}
      ] do
    test "a Transfer change with #{label} does not compile" do
      transfers = unquote(Macro.escape(change))

      body =
        postgres_resource(
          quote do
            create :c do
              change {AshTigerBeetle.Changes.CreateTransfers, transfers: unquote(transfers)}
            end
          end
        )

      assert_raise Spark.Error.DslError, unquote(Macro.escape(pattern)), fn -> compile(body) end
    end
  end

  for {label, argument, option, pattern} <- [
        {"a list argument of the wrong type", quote(do: argument(:transfers, {:array, :map})),
         quote(do: {:argument, :transfers}),
         ~r/must have the type \{:array, AshTigerBeetle.Transfer\}/},
        {"a list argument of Accounts",
         quote(do: argument(:transfers, {:array, AshTigerBeetle.Account})),
         quote(do: {:argument, :transfers}),
         ~r/must have the type \{:array, AshTigerBeetle.Transfer\}/},
        {"a missing list argument", nil, quote(do: {:argument, :nope}), ~r/no argument :nope/},
        {"a list argument mixed with static specs",
         quote(do: argument(:transfers, {:array, AshTigerBeetle.Transfer})),
         quote(do: [{:argument, :transfers}, [id: {:attribute, :id}]]),
         ~r/does not mix with static specs/}
      ] do
    test "a Transfer change with #{label} does not compile" do
      argument = unquote(Macro.escape(argument))
      option = unquote(Macro.escape(option))

      body =
        postgres_resource(
          quote do
            create :c do
              unquote(argument)
              change {AshTigerBeetle.Changes.CreateTransfers, transfers: unquote(option)}
            end
          end
        )

      assert_raise Spark.Error.DslError, unquote(Macro.escape(pattern)), fn -> compile(body) end
    end
  end

  for {label, action, pattern} <- [
        {"an argument of the wrong type",
         quote do
           action :g, {:array, :map} do
             argument :transfers, {:array, :map}
             run AshTigerBeetle.Actions.CreateTransfers
           end
         end, ~r/must have the type \{:array, AshTigerBeetle.Transfer\}/},
        {"no argument with the default name",
         quote do
           action :g, {:array, :map} do
             run AshTigerBeetle.Actions.CreateTransfers
           end
         end, ~r/no argument :transfers/},
        {"an unknown option",
         quote do
           action :g, {:array, :map} do
             argument :transfers, {:array, AshTigerBeetle.Transfer}
             run {AshTigerBeetle.Actions.CreateTransfers, argumnt: :transfers}
           end
         end, ~r/unknown options \[:argumnt\]/},
        {"no return type",
         quote do
           action :g do
             argument :accounts, {:array, AshTigerBeetle.Account}
             run AshTigerBeetle.Actions.CreateAccounts
           end
         end, ~r/must declare a return type/}
      ] do
    test "a generic action with #{label} does not compile" do
      body = postgres_resource(unquote(Macro.escape(action)))
      assert_raise Spark.Error.DslError, unquote(Macro.escape(pattern)), fn -> compile(body) end
    end
  end

  test "a Transfer change with a list argument of Transfers compiles" do
    body =
      postgres_resource(
        quote do
          create :c do
            argument :transfers, {:array, AshTigerBeetle.Transfer}
            change {AshTigerBeetle.Changes.CreateTransfers, transfers: {:argument, :transfers}}
          end
        end
      )

    assert {{:module, _, _, _}, _} = compile(body)
  end

  test "an AshTigerBeetle change in the resource-level changes section does not compile" do
    body =
      quote do
        use Ash.Resource,
          domain: nil,
          data_layer: AshPostgres.DataLayer,
          extensions: [AshTigerBeetle.Resource]

        postgres do
          table "never_created"
          repo AshTigerBeetle.Test.Repo
        end

        attributes do
          attribute :id, AshTigerBeetle.Type.ID, primary_key?: true, allow_nil?: false
        end

        changes do
          change {AshTigerBeetle.Changes.CreateTransfers, transfers: [[id: {:attribute, :id}]]}
        end
      end

    assert_raise Spark.Error.DslError, ~r/inside a create action/, fn -> compile(body) end
  end

  for atomic <- [true, false] do
    test "an AshTigerBeetle change on an update action with require_atomic? #{atomic} compiles" do
      atomic = unquote(atomic)

      body =
        postgres_resource(
          quote do
            defaults [:read]

            update :u do
              require_atomic? unquote(atomic)

              change {AshTigerBeetle.Changes.CreateTransfers,
                      transfers: [[id: {:attribute, :id}, amount: 1]]}
            end
          end
        )

      assert {{:module, _, _, _}, _} = compile(body)
    end
  end

  # research-6je.49: the ledger is immutable; a destroy action would delete the row that
  # holds the event ids. A soft destroy keeps the row, but is refused too: one rule.
  # research-6je.45 (ADR 0005): with the opt-in, Ash runs a deferred policy check after the
  # Transfer is written; the row would roll back while the Transfer stays.
  describe "allow_post_action_authorization?" do
    test "does not compile on an action with the Transfer change" do
      body =
        postgres_resource(
          quote do
            defaults [:read]

            create :c do
              allow_post_action_authorization? true

              change {AshTigerBeetle.Changes.CreateTransfers,
                      transfers: [[id: {:attribute, :id}, amount: 1]]}
            end
          end
        )

      assert_raise Spark.Error.DslError,
                   ~r/allow_post_action_authorization\? true is refused.*the Transfer stays/s,
                   fn -> compile(body) end
    end

    test "compiles on an action with only the Account change: an unreferenced Account is normal" do
      body =
        postgres_resource(
          quote do
            defaults [:read]

            create :c do
              allow_post_action_authorization? true

              change {AshTigerBeetle.Changes.CreateAccounts,
                      accounts: [[id: {:attribute, :id}, ledger: 1, code: 1]]}
            end
          end
        )

      assert {{:module, _, _, _}, _} = compile(body)
    end
  end

  describe "destroy actions" do
    for change <- [AshTigerBeetle.Changes.CreateTransfers, AshTigerBeetle.Changes.CreateAccounts],
        soft <- [false, true] do
      test "#{inspect(change)} on a destroy action with soft? #{soft} does not compile" do
        change = unquote(change)
        soft = unquote(soft)
        key = if change == AshTigerBeetle.Changes.CreateTransfers, do: :transfers, else: :accounts

        body =
          postgres_resource(
            quote do
              defaults [:read]

              destroy :close do
                soft? unquote(soft)
                change {unquote(change), [{unquote(key), [[id: {:attribute, :id}]]}]}
              end
            end
          )

        assert_raise Spark.Error.DslError,
                     ~r/not in destroy actions.*an update action that marks it closed/s,
                     fn -> compile(body) end
      end
    end

    test "a destroy action without the changes compiles" do
      body = postgres_resource(quote(do: defaults([:read, :destroy])))
      assert {{:module, _, _, _}, _} = compile(body)
    end
  end

  describe "one linked chain for each row action (research-6je.43)" do
    for {name, transfers} <- [
          {"an unlinked static list",
           quote(do: [[id: {:attribute, :id}, amount: 1], [id: {:attribute, :id}, amount: 1]])},
          {"a static chain whose last spec is linked",
           quote(
             do: [
               [id: {:attribute, :id}, amount: 1, flags: [:linked]],
               [id: {:attribute, :id}, amount: 1, flags: [:linked]]
             ]
           )},
          {"one static spec with linked",
           quote(do: [[id: {:attribute, :id}, amount: 1, flags: [:linked]]])}
        ] do
      test "#{name} is a compile error" do
        transfers = unquote(Macro.escape(transfers))

        body =
          postgres_resource(
            quote do
              create :c do
                change {AshTigerBeetle.Changes.CreateTransfers, transfers: unquote(transfers)}
              end
            end
          )

        assert_raise Spark.Error.DslError, ~r/must be one linked chain/, fn -> compile(body) end
      end
    end

    test "two Transfer changes in one action are a compile error" do
      body =
        postgres_resource(
          quote do
            create :c do
              change {AshTigerBeetle.Changes.CreateTransfers,
                      transfers: [[id: {:attribute, :id}, amount: 1]]}

              change {AshTigerBeetle.Changes.CreateTransfers,
                      transfers: [[id: {:attribute, :id}, amount: 2]]}
            end
          end
        )

      assert_raise Spark.Error.DslError,
                   ~r/takes one AshTigerBeetle.Changes.CreateTransfers change/,
                   fn ->
                     compile(body)
                   end
    end

    test "a linked static chain compiles" do
      body =
        postgres_resource(
          quote do
            create :c do
              change {AshTigerBeetle.Changes.CreateTransfers,
                      transfers: [
                        [id: {:attribute, :id}, amount: 1, flags: [:linked]],
                        [id: {:attribute, :id}, amount: 1]
                      ]}
            end
          end
        )

      assert {{:module, _, _, _}, _} = compile(body)
    end
  end

  test "a static flag list that TigerBeetle must refuse gives a warning" do
    body =
      postgres_resource(
        quote do
          create :c do
            change {AshTigerBeetle.Changes.CreateTransfers,
                    transfers: [
                      [
                        id: {:attribute, :id},
                        amount: 0,
                        flags: [:linked, :post_pending_transfer, :balancing_debit]
                      ],
                      [id: {:attribute, :id}, amount: 0, flags: [:closing_debit]]
                    ]}
          end
        end
      )

    warnings = ExUnit.CaptureIO.capture_io(:stderr, fn -> compile(body) end)

    assert warnings =~
             "transfers[0]: TigerBeetle refuses post_pending_transfer with balancing_debit"

    assert warnings =~
             "transfers[1]: TigerBeetle refuses closing_debit or closing_credit without pending"
  end

  test "a field that uses an Ash template gives a warning" do
    body =
      postgres_resource(
        quote do
          create :c do
            argument :amt, :integer

            change {AshTigerBeetle.Changes.CreateTransfers,
                    transfers: [[id: {:attribute, :id}, amount: arg(:amt)]]}
          end
        end
      )

    warnings = ExUnit.CaptureIO.capture_io(:stderr, fn -> compile(body) end)
    assert warnings =~ "amount uses an Ash template"
  end

  defmodule Domain do
    use Ash.Domain, validate_config_inclusion?: false

    resources do
      allow_unregistered? true
    end
  end

  test "a change on a resource without the extension raises at run time" do
    defmodule NoExtension do
      use Ash.Resource,
        domain: AshTigerBeetle.ResourceTest.Domain,
        data_layer: Ash.DataLayer.Ets,
        validate_domain_inclusion?: false

      attributes do
        attribute :id, AshTigerBeetle.Type.ID, primary_key?: true, allow_nil?: false
      end

      actions do
        create :c do
          accept [:id]
          change {AshTigerBeetle.Changes.CreateTransfers, transfers: [[id: {:attribute, :id}]]}
        end
      end
    end

    # Ash wraps the ArgumentError of a change in Ash.Error.Unknown.
    assert_raise Ash.Error.Unknown, ~r/does not list the AshTigerBeetle.Resource extension/, fn ->
      NoExtension
      |> Ash.Changeset.for_create(:c, %{id: AshTigerBeetle.ID.generate()})
    end
  end

  describe "function-form twins (research-6je.31)" do
    # The tuple-form cases above stay as coverage that the tuple form is valid. These twins
    # check that the imported functions reach the same checks.
    test "create_transfers/1 with a missing id does not compile" do
      body =
        postgres_resource(
          quote(do: create(:c, do: change(create_transfers(transfers: [[amount: 1]]))))
        )

      assert_raise Spark.Error.DslError, ~r/the id field needs a source/, fn -> compile(body) end
    end

    test "create_accounts/1 on a destroy action does not compile" do
      body =
        postgres_resource(
          quote do
            defaults [:read]

            destroy :close do
              change create_accounts(accounts: [[id: {:attribute, :id}]])
            end
          end
        )

      assert_raise Spark.Error.DslError, ~r/not in destroy actions/, fn -> compile(body) end
    end

    test "two create_transfers/1 changes in one action are a compile error" do
      body =
        postgres_resource(
          quote do
            create :c do
              change create_transfers(transfers: [[id: {:attribute, :id}, amount: 1]])
              change create_transfers(transfers: [[id: {:attribute, :id}, amount: 2]])
            end
          end
        )

      assert_raise Spark.Error.DslError,
                   ~r/takes one AshTigerBeetle.Changes.CreateTransfers change/,
                   fn -> compile(body) end
    end
  end

  describe "the defaults option (research-6je.33)" do
    for {label, change, pattern} <- [
          {"a default id",
           quote(
             do: create_transfers(transfers: [[amount: 1]], defaults: [id: {:attribute, :id}])
           ), ~r/defaults: id cannot have a default; set it on each spec/},
          {"a default amount",
           quote(
             do: create_transfers(transfers: [[id: {:attribute, :id}]], defaults: [amount: 1])
           ), ~r/defaults: amount cannot have a default/},
          {"default flags",
           quote(
             do:
               create_transfers(
                 transfers: [[id: {:attribute, :id}, amount: 1]],
                 defaults: [flags: [:linked]]
               )
           ), ~r/defaults: flags cannot have a default/},
          {"a default pending_id",
           quote(
             do:
               create_transfers(
                 transfers: [[id: {:attribute, :id}, amount: 1]],
                 defaults: [pending_id: {:attribute, :id}]
               )
           ), ~r/defaults: pending_id cannot have a default/},
          {"a default timeout",
           quote(
             do:
               create_transfers(
                 transfers: [[id: {:attribute, :id}, amount: 1]],
                 defaults: [timeout: 10]
               )
           ), ~r/defaults: timeout cannot have a default/},
          {"a default timestamp",
           quote(
             do:
               create_transfers(
                 transfers: [[id: {:attribute, :id}, amount: 1]],
                 defaults: [timestamp: 1]
               )
           ), ~r/defaults: timestamp cannot have a default/},
          {"a default Account id",
           quote(do: create_accounts(accounts: [[ledger: 1]], defaults: [id: {:attribute, :id}])),
           ~r/defaults: id cannot have a default/},
          {"default Account flags",
           quote(
             do:
               create_accounts(
                 accounts: [[id: {:attribute, :id}]],
                 defaults: [flags: [:history]]
               )
           ), ~r/defaults: flags cannot have a default/},
          {"a default Account balance",
           quote(
             do:
               create_accounts(
                 accounts: [[id: {:attribute, :id}]],
                 defaults: [debits_posted: 0]
               )
           ), ~r/defaults: debits_posted cannot have a default/},
          {"an Account field in Transfer defaults",
           quote(
             do:
               create_transfers(
                 transfers: [[id: {:attribute, :id}, amount: 1]],
                 defaults: [debits_posted: 0]
               )
           ), ~r/defaults: unknown transfer field\(s\) \[:debits_posted\]/},
          {"defaults that are not a keyword list",
           quote(
             do:
               create_transfers(
                 transfers: [[id: {:attribute, :id}, amount: 1]],
                 defaults: :ledger
               )
           ), ~r/defaults: expected a keyword list of transfer fields/},
          {"a field twice in defaults",
           quote(
             do:
               create_transfers(
                 transfers: [[id: {:attribute, :id}, amount: 1]],
                 defaults: [ledger: 1, ledger: 2]
               )
           ), ~r/defaults: ledger is given more than once/},
          {"a default from an unknown attribute",
           quote(
             do:
               create_transfers(
                 transfers: [[id: {:attribute, :id}, amount: 1]],
                 defaults: [ledger: {:attribute, :nope}]
               )
           ), ~r/defaults: ledger: the resource has no attribute :nope/},
          {"a default account id from an attribute without the id type",
           quote(
             do:
               create_transfers(
                 transfers: [[id: {:attribute, :id}, amount: 1]],
                 defaults: [debit_account_id: {:attribute, :name}]
               )
           ), ~r/defaults: debit_account_id: attribute :name must have the type/},
          {"a default constant out of range",
           quote(
             do:
               create_transfers(
                 transfers: [[id: {:attribute, :id}, amount: 1]],
                 defaults: [code: 70_000]
               )
           ), ~r/defaults: code: expected an integer from 0 to 65535/},
          {"defaults with a list argument",
           quote(
             do:
               create_transfers(
                 transfers: {:argument, :transfers},
                 defaults: [ledger: 1, code: 1]
               )
           ), ~r/defaults: a list argument \(transfers: \{:argument, name\}\) takes no defaults/},
          {"Account defaults with a list argument",
           quote(do: create_accounts(accounts: {:argument, :accounts}, defaults: [ledger: 1])),
           ~r/defaults: a list argument \(accounts: \{:argument, name\}\) takes no defaults/},
          {"a Transfer field in Account defaults",
           quote(
             do:
               create_accounts(
                 accounts: [[id: {:attribute, :id}]],
                 defaults: [debit_account_id: {:attribute, :id}]
               )
           ), ~r/defaults: unknown account field\(s\) \[:debit_account_id\]/},
          {"the tuple form with a default amount",
           quote(
             do:
               {AshTigerBeetle.Changes.CreateTransfers,
                transfers: [[id: {:attribute, :id}]], defaults: [amount: 1]}
           ), ~r/defaults: amount cannot have a default/}
        ] do
      test "#{label} does not compile" do
        change = unquote(Macro.escape(change))

        body =
          postgres_resource(
            quote do
              create :c do
                argument :transfers, {:array, AshTigerBeetle.Transfer}
                change unquote(change)
              end
            end
          )

        assert_raise Spark.Error.DslError, unquote(Macro.escape(pattern)), fn ->
          compile(body)
        end
      end
    end

    defp compiled_events(body) do
      {{:module, module, _, _}, _} = compile(body)

      for action <- Ash.Resource.Info.actions(module),
          %Ash.Resource.Change{change: {_, opts}} <- Map.get(action, :changes, []),
          plan = opts[:__plan__],
          plan != nil,
          into: %{},
          do: {action.name, plan}
    end

    test "each static spec takes the fields it does not set; a field a spec sets wins" do
      body =
        postgres_resource(
          quote do
            create :c do
              argument :from, AshTigerBeetle.Type.ID

              change create_transfers(
                       transfers: [
                         [id: {:attribute, :id}, amount: 1, flags: [:linked]],
                         [id: {:attribute, :id}, amount: 2, code: 9, user_data_32: 3]
                       ],
                       defaults: [ledger: 7, code: 1, debit_account_id: {:argument, :from}]
                     )
            end
          end
        )

      assert %{c: [kind: :transfer, events: [first, second]]} = compiled_events(body)

      assert first == [
               id: {:attribute, :id},
               amount: {:constant, 1},
               flags: {:constant, [:linked]},
               ledger: {:constant, 7},
               code: {:constant, 1},
               debit_account_id: {:argument, :from}
             ]

      assert second == [
               id: {:attribute, :id},
               amount: {:constant, 2},
               code: {:constant, 9},
               user_data_32: {:constant, 3},
               ledger: {:constant, 7},
               debit_account_id: {:argument, :from}
             ]
    end

    test "Account defaults compile into each Account spec" do
      body =
        postgres_resource(
          quote do
            create :c do
              change create_accounts(
                       accounts: [[id: {:attribute, :id}], [id: {:attribute, :id}, code: 2]],
                       defaults: [ledger: 1, code: 10, user_data_64: 4]
                     )
            end
          end
        )

      assert %{c: [kind: :account, events: [first, second]]} = compiled_events(body)

      assert first == [
               id: {:attribute, :id},
               ledger: {:constant, 1},
               code: {:constant, 10},
               user_data_64: {:constant, 4}
             ]

      assert second == [
               id: {:attribute, :id},
               code: {:constant, 2},
               ledger: {:constant, 1},
               user_data_64: {:constant, 4}
             ]
    end

    test "defaults: [] is no defaults, also with a list argument" do
      body =
        postgres_resource(
          quote do
            create :c do
              change create_transfers(
                       transfers: [[id: {:attribute, :id}, amount: 1]],
                       defaults: []
                     )
            end

            create :l do
              argument :transfers, {:array, AshTigerBeetle.Transfer}
              change create_transfers(transfers: {:argument, :transfers}, defaults: [])
            end
          end
        )

      assert %{
               c: [kind: :transfer, events: [[id: {:attribute, :id}, amount: {:constant, 1}]]],
               l: [kind: :transfer, list: :transfers]
             } = compiled_events(body)
    end

    test "the compile-time warnings see the fields from defaults" do
      body =
        postgres_resource(
          quote do
            create :c do
              argument :led, :integer

              change create_transfers(
                       transfers: [[id: {:attribute, :id}, amount: 1]],
                       defaults: [ledger: arg(:led)]
                     )
            end
          end
        )

      warnings = ExUnit.CaptureIO.capture_io(:stderr, fn -> compile(body) end)
      assert warnings =~ "transfers[0]: ledger uses an Ash template"
    end
  end
end
