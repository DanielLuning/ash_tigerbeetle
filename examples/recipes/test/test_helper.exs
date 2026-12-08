Ecto.Adapters.SQL.Sandbox.mode(Recipes.Repo, :manual)
AshTigerBeetle.Test.ensure_replica!()
# The ledgers that Recipes.DataCase.fresh_ledger/0 gave out in this run.
:ets.new(:fresh_ledgers, [:named_table, :public, :set])

ExUnit.start(capture_log: true)
