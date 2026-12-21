defmodule AshTigerBeetle.Test.Ledger.WirePayment do
  @moduledoc false
  # A row on the wallets table that shows each error of the extension through AshJsonApi,
  # AshGraphql and an AshPhoenix form: a create with a Transfer change (a refused event), a
  # tenant check that refuses one ledger, and a generic action that fails as a TigerBeetle
  # request does. The error tests send each request through the real router, the real schema
  # and a real form.
  use Ash.Resource,
    domain: AshTigerBeetle.Test.Ledger,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource, AshJsonApi.Resource, AshGraphql.Resource]

  alias AshTigerBeetle.Error.Client

  postgres do
    table "wallets"
    repo AshTigerBeetle.Test.Repo
    migrate? false
  end

  tigerbeetle do
    tenant_check AshTigerBeetle.Test.Ledger.WireCheck
  end

  json_api do
    type "wire_payment"

    routes do
      base("/wire_payments")

      post(:pay)
      post(:pay_code_zero, route: "/pay_code_zero")
      post(:pay_linked, route: "/pay_linked")
      post(:pay_many, route: "/pay_many")
      route(:post, "/fail_request", :fail_request)
    end
  end

  graphql do
    type :wire_payment

    mutations do
      create :pay_wire_payment, :pay
      create :pay_wire_payment_code_zero, :pay_code_zero
      create :pay_wire_payment_linked, :pay_linked
      create :pay_wire_payment_many, :pay_many
      action :fail_request, :fail_request
    end
  end

  attributes do
    tigerbeetle_id :id, primary_key?: true, public?: true, default: &AshTigerBeetle.ID.generate/0
    tigerbeetle_id :account_id, public?: true
    attribute :ledger, :integer, allow_nil?: false, public?: true
    attribute :deposit, AshTigerBeetle.Type.Amount, allow_nil?: false, public?: true
  end

  @transfer [
    id: {:attribute, :id},
    debit_account_id: {:argument, :debit_account_id},
    credit_account_id: {:argument, :credit_account_id},
    amount: {:attribute, :deposit},
    ledger: {:attribute, :ledger},
    code: 1
  ]

  # A second Transfer, with its own id and debit Account, so its error has its own input.
  @second [
    id: {:argument, :second_id},
    debit_account_id: {:argument, :second_debit_account_id},
    credit_account_id: {:argument, :credit_account_id},
    amount: 1,
    ledger: {:attribute, :ledger},
    code: 1
  ]

  actions do
    defaults [:read]

    # Two events in a linked chain (a row action sends one chain): one error, on the cause,
    # with the range of the chain.
    create :pay_linked do
      accept [:account_id, :ledger, :deposit]
      argument :debit_account_id, AshTigerBeetle.Type.ID, allow_nil?: false, public?: true
      argument :credit_account_id, AshTigerBeetle.Type.ID, allow_nil?: false, public?: true
      argument :second_id, AshTigerBeetle.Type.ID, allow_nil?: false, public?: true

      argument :second_debit_account_id, AshTigerBeetle.Type.ID,
        allow_nil?: false,
        public?: true

      change create_transfers(transfers: [Keyword.put(@transfer, :flags, [:linked]), @second])
    end

    # The Transfers come from a list argument: an error names the struct field, and its path
    # is the argument and the index.
    create :pay_many do
      accept [:account_id, :ledger, :deposit]
      argument :transfers, {:array, AshTigerBeetle.Transfer}, allow_nil?: false, public?: true
      change create_transfers(transfers: {:argument, :transfers})
    end

    create :pay do
      accept [:account_id, :ledger, :deposit]
      argument :debit_account_id, AshTigerBeetle.Type.ID, allow_nil?: false, public?: true
      argument :credit_account_id, AshTigerBeetle.Type.ID, allow_nil?: false, public?: true
      change create_transfers(transfers: [@transfer])
    end

    # The code is a constant, so a refusal for the code names no input of the action.
    create :pay_code_zero do
      accept [:account_id, :ledger, :deposit]
      argument :debit_account_id, AshTigerBeetle.Type.ID, allow_nil?: false, public?: true
      argument :credit_account_id, AshTigerBeetle.Type.ID, allow_nil?: false, public?: true
      change create_transfers(transfers: [Keyword.put(@transfer, :code, 0)])
    end

    # A TigerBeetle request that failed as a whole, with a reason that the client must not
    # see. A real one needs a client that is not running or an eviction.
    action :fail_request, :boolean do
      run fn _input, _context ->
        {:error,
         Client.exception(
           operation: :create_transfers,
           reason: :client_evicted,
           events: 1,
           results: []
         )}
      end
    end
  end
end

defmodule AshTigerBeetle.Test.Ledger.WireCheck do
  @moduledoc false
  # The tenant check of WirePayment: it refuses the ledger `refused_ledger/0` with a text for
  # the client, and the ledger `refused_ledger/0 + 1` with a term that is not a string.
  @behaviour AshTigerBeetle.TenantCheck

  def refused_ledger, do: 4_100_000_001

  @impl true
  def check(_tenant, pairs) do
    refused = refused_ledger()
    other = refused + 1

    cond do
      Enum.any?(pairs, &match?({_, ^refused, _}, &1)) ->
        {:error, "this ledger is closed for you"}

      Enum.any?(pairs, &match?({_, ^other, _}, &1)) ->
        {:error, {:internal, AshTigerBeetle.Test.Ledger.WirePayment}}

      true ->
        :ok
    end
  end
end
