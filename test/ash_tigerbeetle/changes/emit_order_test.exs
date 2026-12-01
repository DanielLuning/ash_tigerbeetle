defmodule AshTigerBeetle.Changes.EmitOrderTest do
  # research-6je.34: an `emit` (Ash signals, phase :after_action) becomes a change in its
  # place among the action's changes (Ash.Resource.Transformers.ResolveEmits). Before the
  # Transfer change, its listener runs before TigerBeetle stores the Transfer, in a create
  # and in an atomic update, and a failed listener leaves nothing behind. After the Transfer
  # change an emit in phase :after_action (the default, as here) is a compile error, and an
  # emit in phase :before_action or :after_transaction compiles (Daniel, 2026-12-01;
  # AshTigerBeetle.ResourceTest). In a probe on b9d51d4, an emit with the default phase after
  # the Transfer change ran its listener after the Transfer was stored, and a failed listener
  # rolled back the row while the Transfer stayed (ADR 0002).
  use AshTigerBeetle.Test.DataCase, async: true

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
        on :paid, :seen
      end
    end

    actions do
      # Runs in the test process (the default delivery is a nested action): it reports
      # whether the Transfer was stored when it ran, and fails when the test asks.
      action :seen do
        argument :signal, Signals.Paid, allow_nil?: false

        run fn input, _context ->
          id = input.arguments.signal.id
          send(self(), {:listener, id, AshTigerBeetle.Test.DataCase.lookup(:transfer, id)})
          if Process.get(:fail_listener), do: {:error, "listener failed"}, else: :ok
        end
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
      attribute :id, AshTigerBeetle.Type.ID,
        primary_key?: true,
        allow_nil?: false,
        default: &AshTigerBeetle.ID.generate/0,
        public?: true

      attribute :account_id, AshTigerBeetle.Type.ID,
        allow_nil?: false,
        default: &AshTigerBeetle.ID.generate/0,
        public?: true

      attribute :ledger, :integer, allow_nil?: false, public?: true
      attribute :deposit, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
      attribute :closed, :boolean, allow_nil?: false, default: false, public?: true
    end

    actions do
      defaults [:read]

      create :pay do
        accept [:ledger, :deposit]
        argument :from, AshTigerBeetle.Type.ID, allow_nil?: false
        argument :to, AshTigerBeetle.Type.ID, allow_nil?: false

        emit Signals, :paid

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

      update :repay do
        argument :transfer_id, AshTigerBeetle.Type.ID, allow_nil?: false
        argument :from, AshTigerBeetle.Type.ID, allow_nil?: false
        argument :to, AshTigerBeetle.Type.ID, allow_nil?: false

        emit Signals, :paid, values: [id: arg(:transfer_id)]

        change create_transfers(
                 transfers: [
                   [
                     id: {:argument, :transfer_id},
                     debit_account_id: {:argument, :from},
                     credit_account_id: {:argument, :to},
                     amount: 1,
                     ledger: {:attribute, :ledger},
                     code: 1
                   ]
                 ]
               )
      end
    end
  end

  defp pay(ledger) do
    input = %{ledger: ledger, deposit: 5, from: account!(ledger), to: account!(ledger)}
    Row |> Ash.Changeset.for_create(:pay, input) |> Ash.create()
  end

  test "an emit before the Transfer change: its listener runs before the Transfer is stored" do
    assert {:ok, row} = pay(fresh_ledger())
    assert_received {:listener, id, nil}
    assert id == row.id
    assert lookup(:transfer, id) != nil
  end

  test "a failed listener before the Transfer change leaves no Transfer and no row" do
    Process.put(:fail_listener, true)
    assert {:error, _} = pay(fresh_ledger())
    assert_received {:listener, id, nil}
    assert lookup(:transfer, id) == nil
    assert Ash.get(Row, id) |> elem(0) == :error
  end

  test "a failed listener before the Transfer change of an atomic update leaves no Transfer" do
    ledger = fresh_ledger()
    assert {:ok, row} = pay(ledger)
    assert_received {:listener, _id, nil}

    Process.put(:fail_listener, true)
    transfer_id = AshTigerBeetle.ID.generate()
    input = %{transfer_id: transfer_id, from: account!(ledger), to: account!(ledger)}

    assert {:error, _} = row |> Ash.Changeset.for_update(:repay, input) |> Ash.update()
    assert_received {:listener, ^transfer_id, nil}
    assert lookup(:transfer, transfer_id) == nil
  end
end
