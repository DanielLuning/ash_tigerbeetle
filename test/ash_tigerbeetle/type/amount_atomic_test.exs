defmodule AshTigerBeetle.Type.AmountAtomicTest do
  # The range check of an atomic expression on an Amount needs the `ash_raise_error` function of
  # AshPostgres. Without it, an atomic update that writes an expression to the attribute fails,
  # also one in range, in one of two ways: when the repo does not list "ash-functions", Ash
  # refuses the expression before any SQL; when the repo lists it and the function is missing in
  # the database, Postgres refuses the query. A literal value, an update of another attribute
  # and `atomic_range_check?: false` do not need the function.
  #
  # Not async: one test drops the function inside its sandbox transaction, and the drop takes a
  # lock that other tests would wait for.
  use AshTigerBeetle.Test.DataCase, async: false

  alias AshTigerBeetle.Test.Repo
  alias Ecto.Adapters.SQL.Sandbox

  defmodule NoFunctionsRepo do
    @moduledoc false
    use AshPostgres.Repo, otp_app: :ash_tigerbeetle, warn_on_missing_ash_functions?: false

    def installed_extensions, do: ["btree_gist"]
    def min_pg_version, do: %Version{major: 18, minor: 0, patch: 0}

    # The connection settings of the test repo, with a small pool.
    def init(type, config) do
      settings = Application.fetch_env!(:ash_tigerbeetle, AshTigerBeetle.Test.Repo)
      super(type, config |> Keyword.merge(settings) |> Keyword.put(:pool_size, 2))
    end
  end

  defmodule Domain do
    @moduledoc false
    use Ash.Domain, validate_config_inclusion?: false

    resources do
      allow_unregistered? true
    end
  end

  for {name, repo, check?} <- [
        {Listed, AshTigerBeetle.Test.Repo, true},
        {NotListed, NoFunctionsRepo, true},
        {NotListedUnchecked, NoFunctionsRepo, false}
      ] do
    defmodule name do
      @moduledoc false
      use Ash.Resource,
        domain: Domain,
        data_layer: AshPostgres.DataLayer,
        extensions: [AshTigerBeetle.Resource]

      postgres do
        table "wallets"
        repo repo
      end

      attributes do
        tigerbeetle_id :id, primary_key?: true
        tigerbeetle_id :account_id
        attribute :ledger, :integer, allow_nil?: false, public?: true

        attribute :deposit, AshTigerBeetle.Type.Amount,
          allow_nil?: false,
          public?: true,
          constraints: [atomic_range_check?: check?]

        attribute :closed, :boolean, allow_nil?: false, default: false, public?: true
      end

      actions do
        defaults [:read, create: [:ledger, :deposit], update: [:deposit]]

        update :add do
          argument :amount, AshTigerBeetle.Type.Amount, allow_nil?: false
          change atomic_update(:deposit, expr(deposit + ^arg(:amount)))
        end

        update :close do
          change set_attribute(:closed, true)
        end
      end
    end
  end

  setup do
    start_supervised!(NoFunctionsRepo)
    owner = Sandbox.start_owner!(NoFunctionsRepo, shared: true)
    on_exit(fn -> Sandbox.stop_owner(owner) end)
  end

  defp row!(resource),
    do: resource |> Ash.Changeset.for_create(:create, %{ledger: 1, deposit: 5}) |> Ash.create!()

  defp update(row, action, input),
    do: row |> Ash.Changeset.for_update(action, input) |> Ash.update()

  test "the repo lists ash-functions: an expression in range is written" do
    assert {:ok, %{deposit: 7}} = update(row!(Listed), :add, %{amount: 2})
  end

  test "the repo does not list ash-functions: Ash refuses the expression before any SQL" do
    row = row!(NotListed)

    assert {:error, %Ash.Error.Invalid{} = error} = update(row, :add, %{amount: 2})
    assert Exception.message(error) =~ "does not support the function"
    assert Ash.get!(NotListed, row.id).deposit == 5

    assert {:ok, %{deposit: 9}} = update(row, :update, %{deposit: 9})
    assert {:ok, %{closed: true}} = update(row, :close, %{})
  end

  test "the repo does not list ash-functions and the check is off: the expression is written" do
    assert {:ok, %{deposit: 7}} = update(row!(NotListedUnchecked), :add, %{amount: 2})
  end

  test "the repo lists ash-functions and the function is missing: Postgres refuses the query" do
    row = row!(Listed)

    for [signature] <-
          Repo.query!(
            "SELECT oid::regprocedure::text FROM pg_proc WHERE proname = 'ash_raise_error'"
          ).rows,
        do: Repo.query!("DROP FUNCTION #{signature}")

    assert {:error, %Ash.Error.Unknown{} = error} = update(row, :add, %{amount: 2})
    assert Exception.message(error) =~ "ash_raise_error"
  end
end
