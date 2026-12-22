defmodule AshTigerBeetle.ResourceTest do
  use ExUnit.Case, async: true

  alias Ash.Resource.Info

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

  # The data layer matters for a row change only: only a database transaction can roll back
  # the row when TigerBeetle refuses an event. A resource with no row change takes any data
  # layer, also none.
  describe "the data layer" do
    defp on_layer(layer, actions) do
      options =
        [domain: nil, extensions: [AshTigerBeetle.Resource]] ++
          if(layer, do: [data_layer: layer], else: [])

      quote do
        use Ash.Resource, unquote(options)

        attributes do
          tigerbeetle_id :id, primary_key?: true
          attribute :ledger, :integer, allow_nil?: false, public?: true
        end

        actions do
          unquote(actions)
        end
      end
    end

    @row_changes [
      {"the Transfer change in a create action",
       quote(
         do:
           create :pay do
             accept [:id, :ledger]

             change create_transfers(
                      transfers: [
                        [
                          id: {:attribute, :id},
                          debit_account_id: 1,
                          credit_account_id: 2,
                          amount: 1,
                          ledger: {:attribute, :ledger},
                          code: 1
                        ]
                      ]
                    )
           end
       ), :pay},
      {"the Account change in a create action",
       quote(
         do:
           create :open do
             accept [:id, :ledger]

             change create_accounts(
                      accounts: [
                        [id: {:attribute, :id}, ledger: {:attribute, :ledger}, code: 1]
                      ]
                    )
           end
       ), :open},
      {"the Transfer change in an update action",
       quote(
         do:
           update :move do
             require_atomic? false

             change create_transfers(
                      transfers: [
                        [
                          id: 7,
                          debit_account_id: 1,
                          credit_account_id: 2,
                          amount: 1,
                          ledger: {:attribute, :ledger},
                          code: 1
                        ]
                      ]
                    )
           end
       ), :move}
    ]

    for {label, action, name} <- @row_changes, layer <- [Ash.DataLayer.Ets, nil] do
      test "#{label} on #{inspect(layer || :no_data_layer)} does not compile, and the error names the action" do
        error =
          assert_raise Spark.Error.DslError, ~r/needs the AshPostgres data layer/, fn ->
            compile(on_layer(unquote(layer), unquote(Macro.escape(action))))
          end

        assert error.path == [:actions, unquote(name)]
        assert Exception.message(error) =~ "roll back the row"
      end
    end

    test "a row change on another data layer gets the data layer error, also with transaction? false" do
      error =
        assert_raise Spark.Error.DslError, ~r/needs the AshPostgres data layer/, fn ->
          compile(
            on_layer(
              Ash.DataLayer.Ets,
              quote do
                create :pay do
                  transaction? false
                  accept [:id, :ledger]

                  change create_accounts(
                           accounts: [
                             [id: {:attribute, :id}, ledger: {:attribute, :ledger}, code: 1]
                           ]
                         )
                end
              end
            )
          )
        end

      assert error.path == [:actions, :pay]
    end

    test "the error says what a resource with no row change may do" do
      error =
        assert_raise Spark.Error.DslError, fn ->
          compile(on_layer(nil, unquote(Macro.escape(elem(hd(@row_changes), 1)))))
        end

      assert Exception.message(error) =~ "got: no data layer"
      assert Exception.message(error) =~ "takes any data layer"
    end

    for layer <- [Ash.DataLayer.Ets, nil] do
      test "the generic actions and a plain create compile on #{inspect(layer || :no_data_layer)}" do
        compile(
          on_layer(
            unquote(layer),
            quote do
              tigerbeetle_create_transfers :send
              tigerbeetle_get_account_transfers :account_transfers

              create :plain do
                accept [:id, :ledger]
              end
            end
          )
        )
      end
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

  # The ledger is immutable; a destroy action would delete the row that holds the event ids.
  # A soft destroy keeps the row, but is refused too: one rule.
  # With the opt-in, Ash runs a deferred policy check after the Transfer is written; the row
  # would roll back while the Transfer stays.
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
    for {change, key} <- [
          {AshTigerBeetle.Changes.CreateTransfers, :transfers},
          {AshTigerBeetle.Changes.CreateAccounts, :accounts}
        ],
        soft <- [false, true] do
      test "#{inspect(change)} on a destroy action with soft? #{soft} does not compile" do
        change = unquote(change)
        soft = unquote(soft)
        key = unquote(key)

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

  # The changes call TigerBeetle inside the database transaction of the action. With no
  # transaction, a refused event leaves the row with no Transfer or no Account behind it.
  describe "transaction? false" do
    for {change, spec} <- [
          {AshTigerBeetle.Changes.CreateTransfers,
           [transfers: [[id: {:attribute, :id}, amount: 1]]]},
          {AshTigerBeetle.Changes.CreateAccounts,
           [accounts: [[id: {:attribute, :id}, ledger: 1, code: 1]]]}
        ],
        type <- [:create, :update] do
      test "does not compile on #{type} action with #{inspect(change)}" do
        change = unquote(change)
        type = unquote(type)
        spec = unquote(Macro.escape(spec))

        body =
          postgres_resource(
            quote do
              defaults [:read]

              unquote(type)(:a) do
                transaction? false
                change {unquote(change), unquote(spec)}
              end
            end
          )

        assert_raise Spark.Error.DslError,
                     ~r/transaction\? false is refused.*the row stays.*a second action or an\s+after_transaction hook/s,
                     fn -> compile(body) end
      end
    end

    test "transaction? true, and an action without the changes, compile" do
      body =
        postgres_resource(
          quote do
            defaults [:read]

            create :with_change do
              transaction? true

              change {AshTigerBeetle.Changes.CreateTransfers,
                      transfers: [[id: {:attribute, :id}, amount: 1]]}
            end

            create :without_change do
              transaction? false
            end
          end
        )

      assert {{:module, _, _, _}, _} = compile(body)
    end
  end

  describe "one linked chain for each row action" do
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
              argument :second_id, AshTigerBeetle.Type.ID

              change {AshTigerBeetle.Changes.CreateTransfers,
                      transfers: [
                        [id: {:attribute, :id}, amount: 1, flags: [:linked]],
                        [id: {:argument, :second_id}, amount: 1]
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

  # An argument has one form, {:argument, name}. The Ash template arg/1 gives the same
  # value, so it is a compile error that names the form to write.
  test "arg/1 as a field source does not compile; the error names {:argument, name}" do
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

    assert_raise Spark.Error.DslError,
                 ~r/transfers\[0\]: amount: arg\(:amt\) is an Ash template.*\{:argument, :amt\}/s,
                 fn -> compile(body) end
  end

  test "arg/1 in the defaults does not compile" do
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

    assert_raise Spark.Error.DslError,
                 ~r/ledger: arg\(:led\) is an Ash template.*\{:argument, :led\}/s,
                 fn -> compile(body) end
  end

  # The tenant has its own rules for the ledger, and a template gives the tenant after Ash
  # converts it for the resource, so tenant/0 is a compile error for every field.
  for field <- [:ledger, :user_data_64] do
    test "tenant/0 as the source of #{field} does not compile" do
      spec = [{:id, {:attribute, :id}}, {:amount, 1}, {unquote(field), quote(do: tenant())}]

      body =
        postgres_resource(
          quote do
            create :c do
              change {AshTigerBeetle.Changes.CreateTransfers, transfers: [unquote(spec)]}
            end
          end
        )

      assert_raise Spark.Error.DslError,
                   ~r/transfers\[0\]: #{unquote(field)}: tenant\(\) is an Ash template.*changeset\.tenant/s,
                   fn -> compile(body) end
    end
  end

  # These templates have no other form, so they compile, and with no warning.
  test "the templates actor/1 and context/1 compile with no warning" do
    body =
      postgres_resource(
        quote do
          create :c do
            change {AshTigerBeetle.Changes.CreateTransfers,
                    transfers: [
                      [
                        id: {:attribute, :id},
                        amount: context(:amount),
                        user_data_128: actor(:id)
                      ]
                    ]}
          end
        end
      )

    warnings = ExUnit.CaptureIO.capture_io(:stderr, fn -> compile(body) end)
    refute warnings =~ "Ash template"
    refute warnings =~ "transfers[0]"
  end

  # The order of an action: the Transfer change runs last (a compile error), one Account
  # change for each action (a compile error), and warnings for unsafe static specs. A second
  # Transfer change and a static list that is not one linked chain are the compile errors of
  # "one linked chain for each row action" above.
  defmodule Signals do
    @moduledoc false
    use Ash.Signals

    signals do
      signal :paid do
        argument :id, AshTigerBeetle.Type.ID, allow_nil?: false
      end

      signal :held do
        phase :before_action
        argument :id, AshTigerBeetle.Type.ID, allow_nil?: false
      end

      signal :settled do
        phase :after_transaction
        argument :id, AshTigerBeetle.Type.ID, allow_nil?: false
      end
    end
  end

  # A delivery that would run listeners later (in a job, for example). It is never called: the
  # check refuses the listener whatever its delivery is.
  defmodule LaterDelivery do
    @moduledoc false
    @behaviour Ash.Signals.Delivery

    @impl true
    def deliver(_signals, _listeners, _opts, _context), do: :ok
  end

  @transfer_change quote(
                     do:
                       change(
                         {AshTigerBeetle.Changes.CreateTransfers,
                          transfers: [[id: {:attribute, :id}, amount: 1]]}
                       )
                   )

  @account_change quote(
                    do:
                      change(
                        {AshTigerBeetle.Changes.CreateAccounts,
                         accounts: [[id: {:attribute, :id}, ledger: 1, code: 1]]}
                      )
                  )

  defp action(steps) do
    postgres_resource(
      quote do
        create :c do
          (unquote_splicing(steps))
        end
      end
    )
  end

  defp warnings(body), do: ExUnit.CaptureIO.capture_io(:stderr, fn -> compile(body) end)

  describe "the Transfer change runs last" do
    for {label, step} <- [
          {"a change", quote(do: change(set_attribute(:name, "x")))},
          {"an Account change",
           quote(
             do:
               change(
                 {AshTigerBeetle.Changes.CreateAccounts,
                  accounts: [[id: {:attribute, :id}, ledger: 1, code: 1]]}
               )
           )}
        ] do
      test "#{label} after the Transfer change is a compile error" do
        body = action([@transfer_change, unquote(Macro.escape(step))])

        assert_raise Spark.Error.DslError,
                     ~r/CreateTransfers must be the last change of the action.*Move .* before the Transfer change/s,
                     fn -> compile(body) end
      end

      test "#{label} before the Transfer change compiles" do
        body = action([unquote(Macro.escape(step)), @transfer_change])
        assert {{:module, _, _, _}, _} = compile(body)
      end
    end

    # Ash turns a non-dynamic emit into an Ash.Resource.Change.EmitSignal change in its place
    # (ResolveEmits). Only an emit in phase
    # :after_action, Ash's default, is refused after the Transfer change.
    for {label, step} <- [
          {"an emit with the default phase (:after_action)",
           quote(do: emit(AshTigerBeetle.ResourceTest.Signals, :paid))},
          {"an emit with phase: :after_action",
           quote(do: emit(AshTigerBeetle.ResourceTest.Signals, :paid, phase: :after_action))}
        ] do
      test "#{label} after the Transfer change is a compile error" do
        body = action([@transfer_change, unquote(Macro.escape(step))])

        assert_raise Spark.Error.DslError,
                     ~r/CreateTransfers must be the last change of the action, but the emit of AshTigerBeetle.ResourceTest.Signals :paid comes after it in phase :after_action.*Move the emit before the Transfer change/s,
                     fn -> compile(body) end
      end

      test "#{label} before the Transfer change compiles" do
        body = action([unquote(Macro.escape(step)), @transfer_change])
        assert {{:module, _, _, _}, _} = compile(body)
      end
    end

    for {label, step} <- [
          {"an emit with phase: :before_action",
           quote(do: emit(AshTigerBeetle.ResourceTest.Signals, :held, phase: :before_action))},
          {"an emit with phase: :after_transaction",
           quote(
             do: emit(AshTigerBeetle.ResourceTest.Signals, :settled, phase: :after_transaction)
           )}
        ] do
      test "#{label} after the Transfer change compiles" do
        body = action([@transfer_change, unquote(Macro.escape(step))])
        output = warnings(body)
        refute output =~ "must be the last change"
        refute output =~ "is emitted during"
      end

      test "#{label} before the Transfer change compiles" do
        body = action([unquote(Macro.escape(step)), @transfer_change])
        assert {{:module, _, _, _}, _} = compile(body)
      end
    end

    test "an :after_action emit after a :before_action emit after the Transfer change is a compile error" do
      body =
        action([
          @transfer_change,
          quote(do: emit(AshTigerBeetle.ResourceTest.Signals, :held, phase: :before_action)),
          quote(do: emit(AshTigerBeetle.ResourceTest.Signals, :paid))
        ])

      assert_raise Spark.Error.DslError, ~r/the emit of .* :paid comes after it/, fn ->
        compile(body)
      end
    end

    test "a validation after the Transfer change compiles" do
      body = action([@transfer_change, quote(do: validate(present(:name)))])
      assert {{:module, _, _, _}, _} = compile(body)
    end

    test "a change after the Account change compiles: an unreferenced Account is normal" do
      body = action([@account_change, quote(do: change(set_attribute(:name, "x")))])
      assert {{:module, _, _, _}, _} = compile(body)
    end

    test "a resource-level change whose on covers the action gives a warning" do
      body =
        postgres_resource(
          quote do
            create :c do
              unquote(@transfer_change)
            end
          end
        )
        |> with_global_change(quote(do: change(set_attribute(:name, "x"))))

      assert warnings(body) =~
               ~r/action :c: the resource-level change Ash.Resource.Change.SetAttribute runs after AshTigerBeetle.Changes.CreateTransfers/
    end

    test "a resource-level change whose on leaves the action out gives no warning" do
      body =
        postgres_resource(
          quote do
            create :c do
              unquote(@transfer_change)
            end
          end
        )
        |> with_global_change(quote(do: change(set_attribute(:name, "x"), on: [:update])))

      refute warnings(body) =~ "resource-level change"
    end

    # Ash's own where form states that the change stays out of the action.
    for {name, where} <- [
          {"names the action", quote(do: [negate(action_is(:c))])},
          {"lists the action", quote(do: [negate(action_is([:other, :c]))])},
          {"is one of several entries", quote(do: [present(:name), negate(action_is(:c))])}
        ] do
      test "a resource-level change whose where #{name} with negate(action_is) gives no warning" do
        where = unquote(Macro.escape(where))

        body =
          postgres_resource(
            quote do
              create :c do
                unquote(@transfer_change)
              end
            end
          )
          |> with_global_change(
            quote(do: change(set_attribute(:name, "x"), where: unquote(where)))
          )

        refute warnings(body) =~ "resource-level change"
      end
    end

    for {name, where} <- [
          {"negates another action", quote(do: [negate(action_is(:other))])},
          {"holds another condition", quote(do: [present(:name)])},
          {"names the action without negate", quote(do: [action_is(:c)])}
        ] do
      test "a resource-level change whose where #{name} still gives a warning" do
        where = unquote(Macro.escape(where))

        body =
          postgres_resource(
            quote do
              create :c do
                unquote(@transfer_change)
              end
            end
          )
          |> with_global_change(
            quote(do: change(set_attribute(:name, "x"), where: unquote(where)))
          )

        assert warnings(body) =~
                 ~r/action :c: the resource-level change Ash.Resource.Change.SetAttribute runs after .*where: \[negate\(action_is\(:c\)\)\]/
      end
    end
  end

  defp with_global_change({:__block__, meta, body}, change) do
    {:__block__, meta, body ++ [quote(do: changes(do: unquote(change)))]}
  end

  # Ash runs a create or update listener of a signal as a bulk action, and the changes refuse
  # bulk actions, so an action with a change of the extension cannot be the action of a
  # listener. A generic action listener runs with Ash.run_action and compiles.
  describe "a signal listener" do
    defp listening(actions, on) do
      {:__block__, meta, body} = postgres_resource(actions)

      signals_in =
        quote do
          signals_in do
            from AshTigerBeetle.ResourceTest.Signals do
              unquote(on)
            end
          end
        end

      {:__block__, meta, body ++ [signals_in]}
    end

    for {label, change} <- [
          {"the Transfer change", @transfer_change},
          {"the Account change", @account_change}
        ] do
      test "a create listener on an action with #{label} is a compile error" do
        change = unquote(Macro.escape(change))

        body =
          listening(
            quote(do: create(:c, do: unquote(change))),
            quote(do: on(:paid, :c))
          )

        assert_raise Spark.Error.DslError,
                     ~r/the listener :c of AshTigerBeetle.ResourceTest.Signals :paid runs this create action, which holds an AshTigerBeetle change.*Ash runs a create listener as a bulk action.*Listen with a generic action instead/s,
                     fn -> compile(body) end
      end
    end

    test "a create listener with a delivery that runs it later is a compile error too" do
      body =
        listening(
          quote(do: create(:c, do: unquote(@transfer_change))),
          quote(do: on(:paid, :c, delivery: {AshTigerBeetle.ResourceTest.LaterDelivery, []}))
        )

      assert_raise Spark.Error.DslError, ~r/the listener :c of .* runs this create action/, fn ->
        compile(body)
      end
    end

    test "an update listener on an action with the Transfer change is a compile error" do
      body =
        listening(
          quote do
            defaults([:read])

            update :u do
              argument(:transfer_id, AshTigerBeetle.Type.ID, allow_nil?: false)

              change(
                {AshTigerBeetle.Changes.CreateTransfers,
                 transfers: [[id: {:argument, :transfer_id}, amount: 1]]}
              )
            end
          end,
          quote(do: on(:paid, :bump, action: :u, get_by: [id: :id], inputs: [transfer_id: :id]))
        )

      assert_raise Spark.Error.DslError,
                   ~r/the listener :bump of AshTigerBeetle.ResourceTest.Signals :paid runs this update action.*Ash.update once for each signal/s,
                   fn -> compile(body) end
    end

    test "a create listener on an action with no change of the extension compiles" do
      body =
        listening(
          quote do
            create(:c, do: unquote(@transfer_change))
            create(:log, accept: [:id])
          end,
          quote(do: on(:paid, :log))
        )

      assert {{:module, _, _, _}, _} = compile(body)
    end

    test "a generic action listener compiles beside an action with the Transfer change" do
      body =
        listening(
          quote do
            create(:c, do: unquote(@transfer_change))

            action :seen do
              argument(:signal, AshTigerBeetle.ResourceTest.Signals.Paid, allow_nil?: false)
              run(fn _input, _context -> :ok end)
            end
          end,
          quote(do: on(:paid, :seen))
        )

      assert {{:module, _, _, _}, _} = compile(body)
    end
  end

  describe "one Account change for each action" do
    test "two Account changes in one action are a compile error" do
      body = action([@account_change, @account_change])

      assert_raise Spark.Error.DslError,
                   ~r/takes one AshTigerBeetle.Changes.CreateAccounts change/,
                   fn -> compile(body) end
    end
  end

  describe "static spec warnings" do
    defp transfers(specs, arguments \\ []) do
      arguments = for name <- arguments, do: quote(do: argument(unquote(name), :string))

      action(
        arguments ++
          [
            quote(do: change({AshTigerBeetle.Changes.CreateTransfers, transfers: unquote(specs)}))
          ]
      )
    end

    test "two specs with the same id source give a warning" do
      body =
        transfers(
          quote(
            do: [
              [id: {:attribute, :id}, amount: 1, flags: [:linked]],
              [id: {:attribute, :id}, amount: 2]
            ]
          )
        )

      assert warnings(body) =~
               "transfers[1]: id has the same source as transfers[0] ({:attribute, :id})"
    end

    test "two Account specs with the same constant id give a warning" do
      body =
        action([
          quote(
            do:
              change(
                {AshTigerBeetle.Changes.CreateAccounts,
                 accounts: [
                   [id: 7, ledger: 1, code: 1, flags: [:linked]],
                   [id: 7, ledger: 1, code: 1]
                 ]}
              )
          )
        ])

      assert warnings(body) =~
               "accounts[1]: id has the same source as accounts[0] ({:constant, 7})"
    end

    test "an integer id and the same id as a UUID string give a warning (the wire value)" do
      body =
        transfers(
          quote(
            do: [
              [id: 1, amount: 1, flags: [:linked]],
              [id: "00000000-0000-0000-0000-000000000001", amount: 2]
            ]
          )
        )

      assert warnings(body) =~
               "transfers[1]: id has the same source as transfers[0] ({:constant, 1})"
    end

    test "specs with their own id sources give no id warning" do
      body =
        transfers(
          quote(
            do: [
              [id: {:attribute, :id}, amount: 1, flags: [:linked]],
              [id: {:argument, :second}, amount: 2]
            ]
          ),
          [:second]
        )

      refute warnings(body) =~ "id has the same source"
    end

    test "the same source for both accounts gives a warning" do
      body =
        transfers(
          quote(
            do: [
              [
                id: {:attribute, :id},
                debit_account_id: {:argument, :acc},
                credit_account_id: {:argument, :acc},
                amount: 1
              ]
            ]
          ),
          [:acc]
        )

      assert warnings(body) =~
               "transfers[0]: debit_account_id and credit_account_id have the same source " <>
                 "({:argument, :acc}); TigerBeetle refuses a Transfer whose accounts are the " <>
                 "same (accounts_must_be_different)"
    end

    # The transformer merges defaults into each spec before the plan compiles, so the check sees
    # an account id that comes from defaults.
    test "an account from defaults with the same source as the spec's gives a warning" do
      body =
        action([
          quote(do: argument(:acc, :string)),
          quote(
            do:
              change(
                {AshTigerBeetle.Changes.CreateTransfers,
                 transfers: [
                   [id: {:attribute, :id}, credit_account_id: {:argument, :acc}, amount: 1]
                 ],
                 defaults: [debit_account_id: {:argument, :acc}]}
              )
          )
        ])

      assert warnings(body) =~
               "transfers[0]: debit_account_id and credit_account_id have the same source " <>
                 "({:argument, :acc})"
    end

    for {label, accounts} <- [
          {"different sources",
           quote(do: [debit_account_id: {:argument, :a}, credit_account_id: {:argument, :b}])},
          {"no accounts (a post or a void)", quote(do: [])},
          {"both accounts a constant 0", quote(do: [debit_account_id: 0, credit_account_id: 0])}
        ] do
      test "#{label} give no accounts warning" do
        spec = [id: {:attribute, :id}, amount: 1] ++ unquote(accounts)
        body = transfers([spec], [:a, :b])
        refute warnings(body) =~ "accounts_must_be_different"
      end
    end

    test "a pending Transfer with no timeout source gives a warning" do
      body = transfers(quote(do: [[id: {:attribute, :id}, amount: 1, flags: [:pending]]]))

      assert warnings(body) =~
               "transfers[0]: a pending Transfer with no timeout source: if the row rolls back"

      assert warnings(body) =~ "write timeout: 0 for a pending Transfer with no timeout"
    end

    test "a pending Transfer whose later post takes pending_id from another source gives a warning" do
      body =
        transfers(
          quote(
            do: [
              [id: {:attribute, :id}, amount: 1, flags: [:linked, :pending]],
              [
                id: {:argument, :post},
                pending_id: {:argument, :other},
                amount: 1,
                flags: [:post_pending_transfer]
              ]
            ]
          ),
          [:post, :other]
        )

      assert warnings(body) =~ "transfers[0]: a pending Transfer with no timeout source"
    end

    for {label, spec, arguments} <- [
          {"timeout: 0",
           quote(do: [[id: {:attribute, :id}, amount: 1, flags: [:pending], timeout: 0]]), []},
          # A written timeout is a source, even nil (TigerBeetle reads nil as 0).
          {"timeout: nil",
           quote(do: [[id: {:attribute, :id}, amount: 1, flags: [:pending], timeout: nil]]), []},
          {"a timeout from an argument",
           quote(
             do: [[id: {:attribute, :id}, amount: 1, flags: [:pending], timeout: {:argument, :t}]]
           ), [:t]},
          {"closing_debit",
           quote(do: [[id: {:attribute, :id}, amount: 0, flags: [:pending, :closing_debit]]]),
           []},
          {"closing_credit",
           quote(do: [[id: {:attribute, :id}, amount: 0, flags: [:pending, :closing_credit]]]),
           []},
          {"imported",
           quote(
             do: [
               [
                 id: {:attribute, :id},
                 amount: 1,
                 flags: [:pending, :imported],
                 timestamp: {:argument, :ts}
               ]
             ]
           ), [:ts]},
          {"a later spec that posts it",
           quote(
             do: [
               [id: {:attribute, :id}, amount: 1, flags: [:linked, :pending]],
               [
                 id: {:argument, :post},
                 pending_id: {:attribute, :id},
                 amount: 1,
                 flags: [:post_pending_transfer]
               ]
             ]
           ), [:post]},
          {"flags from an argument",
           quote(do: [[id: {:attribute, :id}, amount: 1, flags: {:argument, :f}]]), [:f]}
        ] do
      test "a pending Transfer with #{label} gives no timeout warning" do
        body = transfers(unquote(Macro.escape(spec)), unquote(arguments))
        refute warnings(body) =~ "no timeout source"
      end
    end
  end

  defmodule Domain do
    use Ash.Domain, validate_config_inclusion?: false

    resources do
      allow_unregistered? true
    end
  end

  # One rule: each building block needs the extension, which checks the building block when
  # the resource compiles. Without it, a change, a generic action (a create and a read) and
  # the Account calculation raise the same error before any request. Ash wraps the
  # ArgumentError in Ash.Error.Unknown.
  describe "a building block on a resource without the extension" do
    defmodule NoExtension do
      use Ash.Resource,
        domain: AshTigerBeetle.ResourceTest.Domain,
        data_layer: Ash.DataLayer.Ets,
        validate_domain_inclusion?: false

      attributes do
        attribute :id, AshTigerBeetle.Type.ID, primary_key?: true, allow_nil?: false
      end

      calculations do
        calculate :account,
                  AshTigerBeetle.Account,
                  {AshTigerBeetle.Calculations.LookupAccount, account_id: :id}
      end

      actions do
        defaults [:read]

        create :c do
          accept [:id]
          change {AshTigerBeetle.Changes.CreateTransfers, transfers: [[id: {:attribute, :id}]]}
        end

        create :plain do
          accept [:id]
        end

        action :send, {:array, AshTigerBeetle.CreateTransferResult} do
          argument :transfers, {:array, AshTigerBeetle.Transfer}, allow_nil?: false
          run AshTigerBeetle.Actions.CreateTransfers
        end

        action :lookup, {:array, AshTigerBeetle.Account} do
          argument :ids, {:array, AshTigerBeetle.Type.ID}, allow_nil?: false
          run AshTigerBeetle.Actions.LookupAccounts
        end
      end
    end

    # The count helper is outside assert_raise: inside, the raise would skip its check,
    # and "before any request" would have no proof.
    defp refused(block, fun) do
      error =
        AshTigerBeetle.Test.assert_tigerbeetle_calls([], fn ->
          assert_raise Ash.Error.Unknown, fun
        end)

      message = Exception.message(error)
      assert message =~ "NoExtension uses #{block}, but the resource does not list"
      assert message =~ "does not list the AshTigerBeetle.Resource extension"
      assert message =~ "extensions: [AshTigerBeetle.Resource]"
    end

    test "a change raises" do
      refused("an AshTigerBeetle change", fn ->
        Ash.Changeset.for_create(NoExtension, :c, %{id: AshTigerBeetle.ID.generate()})
      end)
    end

    test "a generic create action raises" do
      id = AshTigerBeetle.ID.generate()
      transfer = %{id: id, debit_account_id: id, credit_account_id: id, amount: 1}

      refused("the generic action AshTigerBeetle.Actions.CreateTransfers", fn ->
        NoExtension
        |> Ash.ActionInput.for_action(:send, %{transfers: [transfer]})
        |> Ash.run_action()
      end)
    end

    test "a read action raises" do
      refused("the generic action AshTigerBeetle.Actions.LookupAccounts", fn ->
        NoExtension
        |> Ash.ActionInput.for_action(:lookup, %{ids: [AshTigerBeetle.ID.generate()]})
        |> Ash.run_action()
      end)
    end

    test "the Account calculation raises" do
      row = Ash.create!(NoExtension, %{id: AshTigerBeetle.ID.generate()}, action: :plain)

      refused("the calculation AshTigerBeetle.Calculations.LookupAccount", fn ->
        Ash.load(row, :account)
      end)
    end

    # A resource can get the extension from a Spark fragment. The check reads the
    # extensions of the resource, which hold those of its fragments.
    defmodule ReadsFragment do
      use Spark.Dsl.Fragment, of: Ash.Resource, extensions: [AshTigerBeetle.Resource]

      actions do
        tigerbeetle_lookup_accounts :lookup
      end
    end

    defmodule ByFragment do
      use Ash.Resource,
        domain: AshTigerBeetle.ResourceTest.Domain,
        data_layer: Ash.DataLayer.Ets,
        fragments: [AshTigerBeetle.ResourceTest.ReadsFragment],
        validate_domain_inclusion?: false

      attributes do
        attribute :id, AshTigerBeetle.Type.ID, primary_key?: true, allow_nil?: false
      end

      calculations do
        calculate :account,
                  AshTigerBeetle.Account,
                  {AshTigerBeetle.Calculations.LookupAccount, account_id: :id}
      end

      actions do
        defaults [:read]

        create :plain do
          accept [:id]
        end
      end
    end

    test "a resource that lists the extension in a fragment passes the check" do
      id = AshTigerBeetle.ID.generate()

      assert {:ok, [nil]} =
               AshTigerBeetle.Test.assert_tigerbeetle_calls([lookup_accounts: 1], fn ->
                 ByFragment
                 |> Ash.ActionInput.for_action(:lookup, %{ids: [id]})
                 |> Ash.run_action()
               end)

      # The calculation runs too: it sends its lookup, and TigerBeetle does not know the id.
      row = Ash.create!(ByFragment, %{id: id}, action: :plain)

      assert {:error, %Ash.Error.Invalid{errors: [%AshTigerBeetle.Error.AccountNotFound{}]}} =
               AshTigerBeetle.Test.assert_tigerbeetle_calls([lookup_accounts: 1], fn ->
                 Ash.load(row, :account)
               end)
    end
  end

  describe "function-form twins" do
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

  describe "the defaults option" do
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

      for action <- Info.actions(module),
          %Ash.Resource.Change{change: {_, opts}} <- Map.get(action, :changes, []),
          {:ok, plan} <- [AshTigerBeetle.Plan.fetch(opts)],
          into: %{},
          do: {action.name, plan}
    end

    test "each static spec takes the fields it does not set; a field a spec sets wins" do
      body =
        postgres_resource(
          quote do
            create :c do
              argument :from, AshTigerBeetle.Type.ID
              argument :second_id, AshTigerBeetle.Type.ID

              change create_transfers(
                       transfers: [
                         [id: {:attribute, :id}, amount: 1, flags: [:linked]],
                         [id: {:argument, :second_id}, amount: 2, code: 9, user_data_32: 3]
                       ],
                       defaults: [ledger: 7, code: 1, debit_account_id: {:argument, :from}]
                     )
            end
          end
        )

      assert %{c: %AshTigerBeetle.Plan{kind: :transfer, events: [first, second]}} =
               compiled_events(body)

      assert first == [
               id: {:attribute, :id},
               amount: {:constant, 1},
               flags: {:constant, [:linked]},
               ledger: {:constant, 7},
               code: {:constant, 1},
               debit_account_id: {:argument, :from}
             ]

      assert second == [
               id: {:argument, :second_id},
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
              argument :second_id, AshTigerBeetle.Type.ID

              change create_accounts(
                       accounts: [[id: {:attribute, :id}], [id: {:argument, :second_id}, code: 2]],
                       defaults: [ledger: 1, code: 10, user_data_64: 4]
                     )
            end
          end
        )

      assert %{c: %AshTigerBeetle.Plan{kind: :account, events: [first, second]}} =
               compiled_events(body)

      assert first == [
               id: {:attribute, :id},
               ledger: {:constant, 1},
               code: {:constant, 10},
               user_data_64: {:constant, 4}
             ]

      assert second == [
               id: {:argument, :second_id},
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
               c: %AshTigerBeetle.Plan{
                 kind: :transfer,
                 events: [[id: {:attribute, :id}, amount: {:constant, 1}]],
                 list: nil
               },
               l: %AshTigerBeetle.Plan{kind: :transfer, events: nil, list: :transfers}
             } = compiled_events(body)
    end

    test "the compile-time warnings see the fields from defaults" do
      body =
        postgres_resource(
          quote do
            create :c do
              argument :account, AshTigerBeetle.Type.ID

              change create_transfers(
                       transfers: [[id: {:attribute, :id}, amount: 1]],
                       defaults: [
                         debit_account_id: {:argument, :account},
                         credit_account_id: {:argument, :account}
                       ]
                     )
            end
          end
        )

      warnings = ExUnit.CaptureIO.capture_io(:stderr, fn -> compile(body) end)

      assert warnings =~
               "transfers[0]: debit_account_id and credit_account_id have the same source"
    end
  end

  # The resource declares the record metadata that the changes put, unless the user declared
  # it; then the user's declaration stays.
  describe "result metadata on the action" do
    defp metadata(module, action) do
      module
      |> Info.action(action)
      |> Map.fetch!(:metadata)
      |> Map.new(&{&1.name, &1})
    end

    test "a create action with both changes declares both keys, with the typed results" do
      body =
        postgres_resource(
          quote do
            create :c do
              change create_accounts(accounts: [[id: {:attribute, :id}, ledger: 1, code: 1]])
              change create_transfers(transfers: [[id: {:attribute, :id}, amount: 1]])
            end

            create :hand_written do
              metadata :tigerbeetle_accounts, {:array, AshTigerBeetle.CreateAccountResult}
              metadata :tigerbeetle_transfers, {:array, AshTigerBeetle.CreateTransferResult}
            end
          end
        )

      {{:module, module, _, _}, _} = compile(body)
      declared = metadata(module, :c)
      hand_written = metadata(module, :hand_written)

      assert Enum.sort(Map.keys(declared)) == [:tigerbeetle_accounts, :tigerbeetle_transfers]

      for key <- Map.keys(declared) do
        assert declared[key].type == hand_written[key].type
        assert declared[key].constraints == hand_written[key].constraints
        assert declared[key].allow_nil? == hand_written[key].allow_nil?
        assert is_binary(declared[key].description)
      end

      assert declared.tigerbeetle_transfers.type ==
               {:array, AshTigerBeetle.CreateTransferResult}

      assert declared.tigerbeetle_accounts.type == {:array, AshTigerBeetle.CreateAccountResult}
    end

    test "an update action with the change declares the key" do
      body =
        postgres_resource(
          quote do
            defaults [:read]

            update :u do
              change create_transfers(transfers: [[id: {:attribute, :id}, amount: 1]])
            end
          end
        )

      {{:module, module, _, _}, _} = compile(body)

      assert %{tigerbeetle_transfers: %{type: {:array, AshTigerBeetle.CreateTransferResult}}} =
               metadata(module, :u)
    end

    test "a declaration the user wrote stays as written" do
      body =
        postgres_resource(
          quote do
            create :c do
              metadata :tigerbeetle_transfers, {:array, :map}, description: "mine"
              change create_transfers(transfers: [[id: {:attribute, :id}, amount: 1]])
            end
          end
        )

      {{:module, module, _, _}, _} = compile(body)

      assert [%{name: :tigerbeetle_transfers, type: {:array, Ash.Type.Map}, description: "mine"}] =
               Info.action(module, :c).metadata
    end

    test "actions without the changes and the generic actions declare nothing" do
      body =
        postgres_resource(
          quote do
            defaults [:read]
            create :plain

            action :g, {:array, :map} do
              argument :transfers, {:array, AshTigerBeetle.Transfer}
              run AshTigerBeetle.Actions.CreateTransfers
            end
          end
        )

      {{:module, module, _, _}, _} = compile(body)

      for action <- [:read, :plain, :g] do
        assert Map.get(Info.action(module, action), :metadata, []) == []
      end
    end
  end
end
