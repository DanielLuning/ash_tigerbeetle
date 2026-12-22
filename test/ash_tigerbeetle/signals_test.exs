defmodule AshTigerBeetle.SignalsTest do
  # A resource of the extension as the listener of an Ash signal. Ash runs a create or update
  # listener as a bulk action, which the changes refuse, so that does not compile
  # (AshTigerBeetle.ResourceTest). A generic action listener works: it sends the events with
  # a generic create action, or calls a row action with Ash.create. The emitter here is a
  # plain AshPostgres resource; the inline delivery runs each listener in the test process,
  # inside the emitter's transaction for a signal of phase :after_action.
  use AshTigerBeetle.Test.DataCase, async: true

  alias AshTigerBeetle.Test.Ledger.{TenantLedgers, TenantWallet}
  alias AshTigerBeetle.Test.Repo

  defmodule Signals do
    @moduledoc false
    use Ash.Signals

    signals do
      for name <- [
            :paid,
            :paid_twice,
            :paid_unchecked,
            :paid_many,
            :ordered,
            :by_signal_id,
            :opened
          ] do
        signal name do
          argument :transfer_id, AshTigerBeetle.Type.ID
          argument :from, AshTigerBeetle.Type.ID, allow_nil?: false
          argument :to, AshTigerBeetle.Type.ID, allow_nil?: false
          argument :ledger, :integer, allow_nil?: false
        end
      end

      signal :held do
        phase :before_action
        argument :transfer_id, AshTigerBeetle.Type.ID, allow_nil?: false
        argument :from, AshTigerBeetle.Type.ID, allow_nil?: false
        argument :to, AshTigerBeetle.Type.ID, allow_nil?: false
        argument :ledger, :integer, allow_nil?: false
      end

      signal :settled do
        phase :after_transaction
        argument :transfer_id, AshTigerBeetle.Type.ID, allow_nil?: false
        argument :from, AshTigerBeetle.Type.ID, allow_nil?: false
        argument :to, AshTigerBeetle.Type.ID, allow_nil?: false
        argument :ledger, :integer, allow_nil?: false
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

  # A row with the Transfer change, which a generic listener calls with Ash.create.
  defmodule Payment do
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
      tigerbeetle_id :id, primary_key?: true, writable?: true
      tigerbeetle_id :account_id
      attribute :ledger, :integer, allow_nil?: false, public?: true
      attribute :deposit, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
      attribute :closed, :boolean, allow_nil?: false, default: false, public?: true
    end

    actions do
      defaults [:read]

      create :pay do
        accept [:id, :ledger, :deposit]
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

  # The listeners: generic actions on a resource with no data layer.
  defmodule Listener do
    @moduledoc false
    use Ash.Resource,
      domain: Domain,
      validate_domain_inclusion?: false,
      extensions: [AshTigerBeetle.Resource]

    signals_in do
      from Signals do
        on :paid, :send
        on :settled, :send_settled, action: :send
        on :held, :send_held, action: :send
        # Ash runs the listeners of a signal in the order of their declaration.
        on :paid_twice, :send_first, action: :send
        on :paid_twice, :fail_second
        on :paid_unchecked, :send_unchecked
        on :paid_many, :send_all, batch?: true
        on :ordered, :pay_row
        on :by_signal_id, :send_by_signal_id
        on :opened, :open_tenant_account
      end
    end

    actions do
      tigerbeetle_create_transfers :send_transfers

      # Checks the results: a refused Transfer is a result of the generic action, not an error.
      action :send do
        argument :signal, :struct, allow_nil?: false

        run fn input, context ->
          signal = input.arguments.signal
          send_checked([transfer(signal, signal.transfer_id)], context)
        end
      end

      action :fail_second do
        argument :signal, :struct, allow_nil?: false
        run fn _input, _context -> {:error, "the second listener failed"} end
      end

      action :send_unchecked do
        argument :signal, :struct, allow_nil?: false

        run fn input, context ->
          signal = input.arguments.signal

          with {:ok, _results} <- send_transfers([transfer(signal, signal.transfer_id)], context),
               do: :ok
        end
      end

      action :send_all do
        argument :signals, {:array, :struct}, allow_nil?: false

        run fn input, context ->
          input.arguments.signals
          |> Enum.map(&transfer(&1, &1.transfer_id))
          |> send_checked(context)
        end
      end

      action :pay_row do
        argument :signal, :struct, allow_nil?: false

        run fn input, context ->
          signal = input.arguments.signal
          values = %{id: signal.transfer_id, ledger: signal.ledger, deposit: 1}
          arguments = %{from: signal.from, to: signal.to}

          Payment
          |> Ash.Changeset.for_create(
            :pay,
            Map.merge(values, arguments),
            Ash.Context.to_opts(context)
          )
          |> Ash.create()
          |> case do
            {:ok, _row} -> :ok
            error -> error
          end
        end
      end

      action :send_by_signal_id do
        argument :signal, :struct, allow_nil?: false

        run fn input, context ->
          signal = input.arguments.signal
          send(self(), {:signal_id, signal.signal_id})
          send_checked([transfer(signal, signal.signal_id)], context)
        end
      end

      action :open_tenant_account do
        argument :signal, :struct, allow_nil?: false

        run fn input, context ->
          send(self(), {:listener_scope, context.tenant, context.actor})

          TenantWallet
          |> Ash.Changeset.for_create(
            :open_account,
            %{ledger: input.arguments.signal.ledger, deposit: 0},
            Ash.Context.to_opts(context)
          )
          |> Ash.create()
          |> case do
            {:ok, _row} -> :ok
            error -> error
          end
        end
      end
    end

    def transfer(signal, id) do
      %{
        id: id,
        debit_account_id: signal.from,
        credit_account_id: signal.to,
        amount: 1,
        ledger: signal.ledger,
        code: 1
      }
    end

    def send_transfers(transfers, context) do
      __MODULE__
      |> Ash.ActionInput.for_action(
        :send_transfers,
        %{transfers: transfers},
        Ash.Context.to_opts(context)
      )
      |> Ash.run_action()
    end

    def send_checked(transfers, context) do
      with {:ok, results} <- send_transfers(transfers, context),
           do: error_for_refused(results)
    end

    defp error_for_refused(results) do
      case for(%AshTigerBeetle.Error.CreateTransfer{} = refused <- results, do: refused) do
        [] -> :ok
        refused -> {:error, refused}
      end
    end
  end

  # The emitter: a plain AshPostgres row. Each action emits one signal, and a later
  # after_action change fails when the test asks.
  defmodule Emitter do
    @moduledoc false
    use Ash.Resource,
      domain: Domain,
      validate_domain_inclusion?: false,
      data_layer: AshPostgres.DataLayer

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

      for signal <- [
            :paid,
            :paid_twice,
            :settled,
            :paid_unchecked,
            :ordered,
            :by_signal_id,
            :opened
          ] do
        create signal do
          accept [:ledger, :deposit]
          argument :transfer_id, AshTigerBeetle.Type.ID
          argument :from, AshTigerBeetle.Type.ID, allow_nil?: false
          argument :to, AshTigerBeetle.Type.ID, allow_nil?: false

          emit Signals, signal,
            phase: if(signal == :settled, do: :after_transaction, else: :after_action),
            values: [transfer_id: arg(:transfer_id), from: arg(:from), to: arg(:to)],
            fields: [:ledger]

          change after_action(fn _changeset, record, _context ->
                   if Process.get(:fail_emitter),
                     do: {:error, "the emitter failed after its listener"},
                     else: {:ok, record}
                 end)
        end
      end

      create :held do
        accept [:id, :ledger, :deposit]
        argument :transfer_id, AshTigerBeetle.Type.ID, allow_nil?: false
        argument :from, AshTigerBeetle.Type.ID, allow_nil?: false
        argument :to, AshTigerBeetle.Type.ID, allow_nil?: false

        emit Signals, :held,
          phase: :before_action,
          values: [transfer_id: arg(:transfer_id), from: arg(:from), to: arg(:to)],
          fields: [:ledger]
      end

      create :paid_many do
        accept [:ledger, :deposit]
        argument :transfer_ids, {:array, AshTigerBeetle.Type.ID}, allow_nil?: false
        argument :from, AshTigerBeetle.Type.ID, allow_nil?: false
        argument :to, AshTigerBeetle.Type.ID, allow_nil?: false

        emit Signals, :paid_many, dynamic?: true

        change after_action(fn changeset, record, _context ->
                 %{transfer_ids: ids, from: from, to: to} = changeset.arguments

                 payloads =
                   for id <- ids,
                       do: %{transfer_id: id, from: from, to: to, ledger: record.ledger}

                 with :ok <- Ash.Signals.emit_many(changeset, Signals, :paid_many, payloads),
                      do: {:ok, record}
               end)
      end
    end
  end

  defp emit(action, input, opts \\ []) do
    Emitter
    |> Ash.Changeset.for_create(action, Map.merge(%{deposit: 1}, input), opts)
    |> Ash.create()
  end

  defp input(ledger) do
    %{
      ledger: ledger,
      transfer_id: AshTigerBeetle.ID.generate(),
      from: account!(ledger),
      to: account!(ledger)
    }
  end

  defp stored?(id), do: match?({:ok, _}, Ash.get(Emitter, id))

  test "a generic listener sends the Transfer of the signal" do
    input = input(fresh_ledger())

    assert {:ok, row} =
             assert_tigerbeetle_calls([create_transfers: 1], fn -> emit(:paid, input) end)

    assert stored?(row.id)
    assert_transfer(input.transfer_id, amount: 1, ledger: input.ledger)
  end

  test "a batch listener gets the signals of emit_many at once: one request" do
    ledger = fresh_ledger()
    %{from: from, to: to} = input(ledger)
    ids = for _ <- 1..3, do: AshTigerBeetle.ID.generate()
    input = %{ledger: ledger, transfer_ids: ids, from: from, to: to}

    assert {:ok, _row} =
             assert_tigerbeetle_calls([create_transfers: 1], fn -> emit(:paid_many, input) end)

    for id <- ids, do: assert_transfer(id, amount: 1)
  end

  test "a generic listener calls a row action with the Transfer change" do
    input = input(fresh_ledger())

    assert {:ok, row} = emit(:ordered, input)
    assert stored?(row.id)
    assert {:ok, _payment} = Ash.get(Payment, input.transfer_id)
    assert_transfer(input.transfer_id, amount: 1)
  end

  describe "a refused Transfer" do
    test "fails the emit when the listener checks the results: the emitter rolls back" do
      input = %{input(fresh_ledger()) | from: AshTigerBeetle.ID.generate()}

      assert {:error, %Ash.Error.Invalid{errors: [error]}} = emit(:paid, input)

      assert %AshTigerBeetle.Error.CreateTransfer{status: :debit_account_not_found} = error
      refute_transfer(input.transfer_id)
      assert Ash.read!(Emitter) |> Enum.filter(&(&1.ledger == input.ledger)) == []
    end

    test "is lost when the listener does not check: the emitter succeeds" do
      input = %{input(fresh_ledger()) | from: AshTigerBeetle.ID.generate()}

      assert {:ok, row} = emit(:paid_unchecked, input)
      assert stored?(row.id)
      refute_transfer(input.transfer_id)
    end
  end

  describe "the emitter and the listener are not one write" do
    test "a failure of the emitter after the listener rolls back the row; the Transfer stays" do
      input = input(fresh_ledger())
      Process.put(:fail_emitter, true)

      assert {:error, _error} = emit(:paid, input)
      assert Ash.read!(Emitter) |> Enum.filter(&(&1.ledger == input.ledger)) == []
      assert_transfer(input.transfer_id, amount: 1)
    end

    test "a second listener that fails rolls back the row; the Transfer of the first stays" do
      input = input(fresh_ledger())

      assert {:error, _error} = emit(:paid_twice, input)
      assert Ash.read!(Emitter) |> Enum.filter(&(&1.ledger == input.ledger)) == []
      assert_transfer(input.transfer_id, amount: 1)
    end

    test "before the action (:before_action), a failed insert of the emitter leaves the Transfer" do
      input = input(fresh_ledger())
      assert {:ok, row} = emit(:paid, input(input.ledger))

      held = Map.merge(input, %{id: row.id})
      assert {:error, %Ash.Error.Invalid{}} = emit(:held, held)
      assert_transfer(input.transfer_id, amount: 1)
    end

    test "the row of a row action in the listener rolls back with the emitter; its Transfer stays" do
      input = input(fresh_ledger())
      Process.put(:fail_emitter, true)

      assert {:error, _error} = emit(:ordered, input)
      assert {:error, _not_found} = Ash.get(Payment, input.transfer_id)
      assert_transfer(input.transfer_id, amount: 1)
    end

    test "after the commit (:after_transaction), a refused Transfer is the emitter's error; the row stays" do
      input = %{input(fresh_ledger()) | from: AshTigerBeetle.ID.generate()}

      assert {:error, %Ash.Error.Invalid{errors: [error]}} = emit(:settled, input)
      assert %AshTigerBeetle.Error.CreateTransfer{status: :debit_account_not_found} = error
      assert [_row] = Ash.read!(Emitter) |> Enum.filter(&(&1.ledger == input.ledger))
    end
  end

  test "after the commit, inside an outer transaction that rolls back: the Transfer stays" do
    input = input(fresh_ledger())

    assert {:error, :outer} =
             Repo.transaction(fn ->
               {:ok, _row} = emit(:settled, input)
               Repo.rollback(:outer)
             end)

    assert Ash.read!(Emitter) |> Enum.filter(&(&1.ledger == input.ledger)) == []
    assert_transfer(input.transfer_id, amount: 1)
  end

  describe "a retry of the emitter" do
    test "with the Transfer id from the signal's data: the Transfer answers exists" do
      input = input(fresh_ledger())
      Process.put(:fail_emitter, true)
      assert {:error, _error} = emit(:paid, input)

      Process.delete(:fail_emitter)
      assert {:ok, _row} = emit(:paid, input)
      assert_transfer(input.transfer_id, amount: 1)
    end

    test "with signal_id as the Transfer id: a second Transfer" do
      input = input(fresh_ledger())
      Process.put(:fail_emitter, true)
      assert {:error, _error} = emit(:by_signal_id, input)
      assert_received {:signal_id, first}

      Process.delete(:fail_emitter)
      assert {:ok, _row} = emit(:by_signal_id, input)
      assert_received {:signal_id, second}

      assert first != second
      assert_transfer(first, amount: 1)
      assert_transfer(second, amount: 1)
    end
  end

  test "the listener gets the tenant and the actor of the emitter; the tenant check runs" do
    ledger = fresh_ledger()
    TenantLedgers.allow("org-a", [ledger])
    actor = %{id: "actor-a"}

    assert {:ok, _row} = emit(:opened, input(ledger), tenant: "org-a", actor: actor)
    assert_received {:listener_scope, "org-a", ^actor}
    assert_received {:tenant_check, "org-a", [{:account, ^ledger, 10}]}
  end
end
