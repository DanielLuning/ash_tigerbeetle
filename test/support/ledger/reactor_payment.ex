defmodule AshTigerBeetle.Test.Ledger.ReactorPayment do
  @moduledoc false
  # A payment for the Reactor tests: `:pay` sends a Transfer, and `:reverse`, an update
  # action that a Reactor step names as its `undo_action`, sends the reversing Transfer. A
  # stored event cannot be deleted, so an undo adds an event.
  use Ash.Resource,
    domain: AshTigerBeetle.Test.Ledger,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource]

  postgres do
    table "reactor_payments"
    repo AshTigerBeetle.Test.Repo
  end

  attributes do
    # The id of the payment's Transfer.
    tigerbeetle_id :id, primary_key?: true
    # The id of the reversing Transfer, stored with the payment, so that a retried undo
    # sends the same id.
    tigerbeetle_id :reversal_id

    tigerbeetle_id :from_account_id
    tigerbeetle_id :to_account_id
    attribute :ledger, :integer, allow_nil?: false, public?: true
    attribute :amount, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
    attribute :reversed, :boolean, allow_nil?: false, default: false, public?: true
  end

  actions do
    defaults [:read]

    create :pay do
      accept [:id, :reversal_id, :from_account_id, :to_account_id, :ledger, :amount]

      change create_transfers(
               transfers: [
                 [
                   id: {:attribute, :id},
                   debit_account_id: {:attribute, :from_account_id},
                   credit_account_id: {:attribute, :to_account_id},
                   amount: {:attribute, :amount},
                   ledger: {:attribute, :ledger},
                   code: 1
                 ]
               ]
             )
    end

    # The undo of `:pay`. Ash.Reactor passes the changeset of the step as `changeset`.
    update :reverse do
      require_atomic? false
      argument :changeset, :term
      change set_attribute(:reversed, true)

      change create_transfers(
               transfers: [
                 [
                   id: {:attribute, :reversal_id},
                   debit_account_id: {:attribute, :to_account_id},
                   credit_account_id: {:attribute, :from_account_id},
                   amount: {:attribute, :amount},
                   ledger: {:attribute, :ledger},
                   code: 2
                 ]
               ]
             )
    end
  end
end

defmodule AshTigerBeetle.Test.Ledger.Reactors do
  @moduledoc false
  # Reactors over ReactorPayment. Each takes the payment's fields and `fail?`: a step after
  # the payment fails when it is true.

  defmodule Fail do
    @moduledoc false
    use Reactor.Step

    @impl true
    def run(%{fail?: true}, _context, _options), do: {:error, "a later step failed"}
    def run(_arguments, _context, _options), do: {:ok, :done}
  end

  defmodule Undo do
    @moduledoc false
    # A payment step with an undo that sends the reversing Transfer, then a step that fails.
    use Ash.Reactor
    input(:payment)
    input(:fail?)

    ash do
      default_domain AshTigerBeetle.Test.Ledger
    end

    create :pay, AshTigerBeetle.Test.Ledger.ReactorPayment, :pay do
      inputs %{
        id: input(:payment, [:id]),
        reversal_id: input(:payment, [:reversal_id]),
        from_account_id: input(:payment, [:from_account_id]),
        to_account_id: input(:payment, [:to_account_id]),
        ledger: input(:payment, [:ledger]),
        amount: input(:payment, [:amount])
      }

      undo :always
      undo_action :reverse
    end

    step :later, AshTigerBeetle.Test.Ledger.Reactors.Fail do
      argument :fail?, input(:fail?)
      wait_for :pay
    end

    return :pay
  end

  defmodule InTransaction do
    @moduledoc false
    # The same steps in a transaction block, with no undo.
    use Ash.Reactor
    input(:payment)
    input(:fail?)

    ash do
      default_domain AshTigerBeetle.Test.Ledger
    end

    transaction :both, [AshTigerBeetle.Test.Ledger.ReactorPayment] do
      create :pay, AshTigerBeetle.Test.Ledger.ReactorPayment, :pay do
        inputs %{
          id: input(:payment, [:id]),
          reversal_id: input(:payment, [:reversal_id]),
          from_account_id: input(:payment, [:from_account_id]),
          to_account_id: input(:payment, [:to_account_id]),
          ledger: input(:payment, [:ledger]),
          amount: input(:payment, [:amount])
        }
      end

      step :later, AshTigerBeetle.Test.Ledger.Reactors.Fail do
        argument :fail?, input(:fail?)
        wait_for :pay
      end

      return :pay
    end

    return :both
  end

  defmodule InTransactionUndo do
    @moduledoc false
    # The same transaction block, with an undo. `undo` is an argument of the module:
    # `:always` or `:outside_transaction`.
    defmacro __using__(undo) do
      quote do
        use Ash.Reactor
        input(:payment)
        input(:fail?)

        ash do
          default_domain AshTigerBeetle.Test.Ledger
        end

        transaction :both, [AshTigerBeetle.Test.Ledger.ReactorPayment] do
          create :pay, AshTigerBeetle.Test.Ledger.ReactorPayment, :pay do
            inputs %{
              id: input(:payment, [:id]),
              reversal_id: input(:payment, [:reversal_id]),
              from_account_id: input(:payment, [:from_account_id]),
              to_account_id: input(:payment, [:to_account_id]),
              ledger: input(:payment, [:ledger]),
              amount: input(:payment, [:amount])
            }

            undo unquote(undo)
            undo_action :reverse
          end

          step :later, AshTigerBeetle.Test.Ledger.Reactors.Fail do
            argument :fail?, input(:fail?)
            wait_for :pay
          end

          return :pay
        end

        return :both
      end
    end
  end

  defmodule InTransactionUndoAlways do
    @moduledoc false
    use AshTigerBeetle.Test.Ledger.Reactors.InTransactionUndo, :always
  end

  defmodule InTransactionUndoOutside do
    @moduledoc false
    use AshTigerBeetle.Test.Ledger.Reactors.InTransactionUndo, :outside_transaction
  end

  defmodule Bulk do
    @moduledoc false
    # A bulk_create step: one Ash.bulk_create call for a list of payments.
    use Ash.Reactor

    input(:payments)

    ash do
      default_domain AshTigerBeetle.Test.Ledger
    end

    bulk_create :pay_all, AshTigerBeetle.Test.Ledger.ReactorPayment, :pay do
      initial input(:payments)
      return_errors? true
      stop_on_error? true
    end

    return :pay_all
  end
end
