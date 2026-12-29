# Mix.shell is global: the dev cluster code prints through it, so keep it quiet in every test.
Mix.shell(Mix.Shell.Quiet)

{:ok, _} = AshTigerBeetle.Test.Repo.start_link()
Ecto.Adapters.SQL.Sandbox.mode(AshTigerBeetle.Test.Repo, :manual)

# One shared client under the default name, as an application has: tb_client merges
# concurrent calls only inside one client. Sync tests use it too (ImportedTest), so the
# eviction tests keep it out of their eviction runs (test/support/eviction.ex).
{:ok, _} = Supervisor.start_link([AshTigerBeetle.Client], strategy: :one_for_one)
# The skip guard of the testing guide: `mix test --include no_tigerbeetle` runs without a replica.
unless :no_tigerbeetle in ExUnit.configuration()[:include] do
  AshTigerBeetle.Test.ensure_replica!()
end

# The ledgers that DataCase.fresh_ledger/0 gave out in this run.
:ets.new(:fresh_ledgers, [:named_table, :public, :set])

# The container runners need podman or docker: `mix test --only container:podman` runs them.
ExUnit.start(capture_log: true, exclude: [:container, :default_replica])
