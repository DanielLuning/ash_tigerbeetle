defmodule AshTigerBeetle.Changes.AfterHooksTest do
  # The order of an `after_action` hook that the compile step cannot see, because it is added at
  # run time. The Transfer change sends its request in its own `after_action` hook, and Ash runs
  # the hooks in the order in which they were added. A hook that runs before it and fails leaves
  # no Transfer and no row. A hook that runs after it and fails rolls back the row, and the
  # Transfer stays stored: this is the gap that the guide names.
  #
  # Before the Transfer request (Ash 3.43.1): a hook that an earlier change adds in `change/3`,
  # and a hook that the caller or a `before_action` adds with `prepend?: true`. After it: a hook that a `before_action`
  # adds (Ash runs the `before_action` hooks after all changes), and a hook that the caller adds
  # after `for_create`, and a resource-level change (the compile step warns for it). An emit
  # with `dynamic?: true` from such a hook: emit_order_test.exs.
  use AshTigerBeetle.Test.DataCase, async: true

  alias AshTigerBeetle.Test.DataCase

  defmodule Domain do
    @moduledoc false
    use Ash.Domain, validate_config_inclusion?: false

    resources do
      allow_unregistered? true
    end
  end

  defmodule Hooks do
    @moduledoc false
    # Each hook reports whether the Transfer was stored when it ran, and then fails.
    def failing do
      fn _changeset, record ->
        send(self(), {:hook, record.id, DataCase.lookup(:transfer, record.id)})
        {:error, "the hook failed"}
      end
    end

    # The same hook as a change function: `after_action/1` of a change passes a context.
    def failing_change(changeset, record, _context), do: failing().(changeset, record)
  end

  defmodule Row do
    @moduledoc false
    use Ash.Resource,
      domain: Domain,
      validate_domain_inclusion?: false,
      data_layer: AshPostgres.DataLayer,
      extensions: [AshTigerBeetle.Resource]

    postgres do
      table "wallets"
      repo AshTigerBeetle.Test.Repo
    end

    attributes do
      tigerbeetle_id :id, primary_key?: true
      tigerbeetle_id :account_id
      attribute :ledger, :integer, allow_nil?: false, public?: true
      attribute :deposit, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
      attribute :closed, :boolean, allow_nil?: false, default: false, public?: true
    end

    @transfer [
      id: {:attribute, :id},
      debit_account_id: {:argument, :from},
      credit_account_id: {:argument, :to},
      amount: {:attribute, :deposit},
      ledger: {:attribute, :ledger},
      code: 1
    ]

    actions do
      defaults [:read]

      create :pay do
        accept [:ledger, :deposit]
        argument :from, AshTigerBeetle.Type.ID, allow_nil?: false
        argument :to, AshTigerBeetle.Type.ID, allow_nil?: false
        change create_transfers(transfers: [@transfer])
      end

      create :hook_from_change do
        accept [:ledger, :deposit]
        argument :from, AshTigerBeetle.Type.ID, allow_nil?: false
        argument :to, AshTigerBeetle.Type.ID, allow_nil?: false
        change fn changeset, _ -> Ash.Changeset.after_action(changeset, Hooks.failing()) end
        change create_transfers(transfers: [@transfer])
      end

      create :hook_from_before_action do
        accept [:ledger, :deposit]
        argument :from, AshTigerBeetle.Type.ID, allow_nil?: false
        argument :to, AshTigerBeetle.Type.ID, allow_nil?: false

        change fn changeset, _ ->
          Ash.Changeset.before_action(changeset, fn changeset ->
            Ash.Changeset.after_action(changeset, Hooks.failing())
          end)
        end

        change create_transfers(transfers: [@transfer])
      end

      create :prepended_from_before_action do
        accept [:ledger, :deposit]
        argument :from, AshTigerBeetle.Type.ID, allow_nil?: false
        argument :to, AshTigerBeetle.Type.ID, allow_nil?: false

        change fn changeset, _ ->
          Ash.Changeset.before_action(changeset, fn changeset ->
            Ash.Changeset.after_action(changeset, Hooks.failing(), prepend?: true)
          end)
        end

        change create_transfers(transfers: [@transfer])
      end
    end
  end

  # A resource whose resource-level `changes` section adds a hook to every create. It runs
  # after the action's changes, so the compile step warns; the test compiles it and reads
  # the warning.
  defp compile_resource_level! do
    name = Module.concat(__MODULE__, "Level#{System.unique_integer([:positive])}")

    body =
      quote do
        use Ash.Resource,
          domain: AshTigerBeetle.Changes.AfterHooksTest.Domain,
          validate_domain_inclusion?: false,
          data_layer: AshPostgres.DataLayer,
          extensions: [AshTigerBeetle.Resource]

        postgres do
          table "wallets"
          repo AshTigerBeetle.Test.Repo
        end

        attributes do
          tigerbeetle_id :id, primary_key?: true
          tigerbeetle_id :account_id
          attribute :ledger, :integer, allow_nil?: false, public?: true
          attribute :deposit, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
          attribute :closed, :boolean, allow_nil?: false, default: false, public?: true
        end

        changes do
          change after_action(&AshTigerBeetle.Changes.AfterHooksTest.Hooks.failing_change/3),
            on: [:create]
        end

        actions do
          defaults [:read]

          create :pay do
            accept [:ledger, :deposit]
            argument :from, AshTigerBeetle.Type.ID, allow_nil?: false
            argument :to, AshTigerBeetle.Type.ID, allow_nil?: false

            change create_transfers(
                     transfers: [
                       [
                         id: {:attribute, :id},
                         debit_account_id: {:argument, :from},
                         credit_account_id: {:argument, :to},
                         amount: {:attribute, :deposit},
                         ledger: {:attribute, :ledger},
                         code: 1
                       ]
                     ]
                   )
          end
        end
      end

    warning =
      ExUnit.CaptureIO.capture_io(:stderr, fn ->
        Code.eval_quoted(quote(do: defmodule(unquote(name), do: unquote(body))))
      end)

    assert warning =~ "the resource-level change"
    name
  end

  # Runs the action, and gives the Transfer that the hook saw and the state after the action.
  defp run(action, caller \\ & &1, resource \\ Row) do
    ledger = fresh_ledger()
    input = %{ledger: ledger, deposit: 2, from: account!(ledger), to: account!(ledger)}

    assert {:error, _} =
             resource |> Ash.Changeset.for_create(action, input) |> caller.() |> Ash.create()

    assert_received {:hook, id, seen}
    {seen, lookup(:transfer, id), Ash.get(resource, id)}
  end

  describe "a hook that runs before the Transfer request and fails leaves nothing" do
    test "when an earlier change adds it in change/3" do
      assert {nil, nil, {:error, _}} = run(:hook_from_change)
    end

    test "when the caller adds it with prepend?: true" do
      assert {nil, nil, {:error, _}} =
               run(:pay, &Ash.Changeset.after_action(&1, Hooks.failing(), prepend?: true))
    end

    test "when a before_action adds it with prepend?: true" do
      assert {nil, nil, {:error, _}} = run(:prepended_from_before_action)
    end
  end

  describe "a hook that runs after the Transfer request and fails leaves the Transfer stored" do
    test "when a before_action adds it" do
      assert {%TigerBeetlex.Transfer{}, %TigerBeetlex.Transfer{}, {:error, _}} =
               run(:hook_from_before_action)
    end

    test "when the caller adds it after for_create" do
      assert {%TigerBeetlex.Transfer{}, %TigerBeetlex.Transfer{}, {:error, _}} =
               run(:pay, &Ash.Changeset.after_action(&1, Hooks.failing()))
    end

    test "when a resource-level change adds it (the compile step warns)" do
      resource = compile_resource_level!()

      assert {%TigerBeetlex.Transfer{}, %TigerBeetlex.Transfer{}, {:error, _}} =
               run(:pay, & &1, resource)
    end
  end
end
