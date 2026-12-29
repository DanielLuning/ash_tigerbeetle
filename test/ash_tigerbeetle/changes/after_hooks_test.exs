defmodule AshTigerBeetle.Changes.AfterHooksTest do
  # The order of an `after_action` hook that the compile step cannot see, because it is added at
  # run time. The Transfer change sends its request in its own `after_action` hook, and Ash runs
  # the hooks in the order in which they were added. A hook that runs before it and fails leaves
  # no Transfer and no row. A hook that runs after it and fails rolls back the row, and the
  # Transfer stays stored: this is the gap that the guide names.
  #
  # Before the Transfer request (Ash 3.43.1): a hook that an earlier change adds in `change/3`,
  # and a hook that the caller adds with `prepend?: true`. After it: a hook that a `before_action`
  # adds (Ash runs the `before_action` hooks after all changes), a hook that the caller adds after
  # `for_create`, and a `dynamic?: true` emit from such a hook. A resource-level change that runs
  # after the Transfer change gets a compile warning (AshTigerBeetle.ResourceTest).
  use AshTigerBeetle.Test.DataCase, async: true

  alias AshTigerBeetle.Test.DataCase

  defmodule Signals do
    @moduledoc false
    use Ash.Signals

    signals do
      signal :paid do
        argument :id, AshTigerBeetle.Type.ID, allow_nil?: false
      end
    end
  end

  defmodule Domain do
    @moduledoc false
    use Ash.Domain, validate_config_inclusion?: false

    resources do
      allow_unregistered? true
    end
  end

  defmodule Listener do
    @moduledoc false
    use Ash.Resource, domain: Domain, validate_domain_inclusion?: false

    signals_in do
      from Signals do
        on :paid, :fail
      end
    end

    actions do
      action :fail do
        argument :signal, Signals.Paid, allow_nil?: false
        run fn _input, _context -> {:error, "the listener failed"} end
      end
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

    def emitting do
      fn changeset, record ->
        send(self(), {:hook, record.id, DataCase.lookup(:transfer, record.id)})

        with :ok <- Ash.Signals.emit(changeset, Signals, :paid, %{id: record.id}),
             do: {:ok, record}
      end
    end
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

      create :emit_from_before_action do
        accept [:ledger, :deposit]
        argument :from, AshTigerBeetle.Type.ID, allow_nil?: false
        argument :to, AshTigerBeetle.Type.ID, allow_nil?: false

        emit Signals, :paid, dynamic?: true

        change fn changeset, _ ->
          Ash.Changeset.before_action(changeset, fn changeset ->
            Ash.Changeset.after_action(changeset, Hooks.emitting())
          end)
        end

        change create_transfers(transfers: [@transfer])
      end
    end
  end

  # Runs the action, and gives the Transfer that the hook saw and the state after the action.
  defp run(action, caller \\ & &1) do
    ledger = fresh_ledger()
    input = %{ledger: ledger, deposit: 2, from: account!(ledger), to: account!(ledger)}

    assert {:error, _} =
             Row |> Ash.Changeset.for_create(action, input) |> caller.() |> Ash.create()

    assert_received {:hook, id, seen}
    {seen, lookup(:transfer, id), Ash.get(Row, id)}
  end

  describe "a hook that runs before the Transfer request and fails leaves nothing" do
    test "when an earlier change adds it in change/3" do
      assert {nil, nil, {:error, _}} = run(:hook_from_change)
    end

    test "when the caller adds it with prepend?: true" do
      assert {nil, nil, {:error, _}} =
               run(:pay, &Ash.Changeset.after_action(&1, Hooks.failing(), prepend?: true))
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

    test "when such a hook emits a dynamic signal whose listener fails" do
      assert {%TigerBeetlex.Transfer{}, %TigerBeetlex.Transfer{}, {:error, _}} =
               run(:emit_from_before_action)
    end
  end
end
