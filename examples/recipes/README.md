# Recipe demos

TigerBeetle's coding recipes (<https://docs.tigerbeetle.com/coding/recipes/>), and the
examples of its pages "Two-Phase Transfers" (`Recipes.Hold`) and "Linked Events"
(`Recipes.LinkedBatch`), written as a user of ash_tigerbeetle writes them: Ash resources
on AshPostgres, with the public API only. They are documentation, and the proof that the
extension can build each of TigerBeetle's examples. Each recipe has one resource in `lib/recipes/` and one test file in
`test/recipes/`. The tests check the balances, the stored amounts and the failing index
of each chain that the recipes state for TigerBeetle 0.17.9.

The library does not depend on this project, and `mix test` in the root does not run it.
CI runs it in its own job.

## Run the tests

```sh
cd examples/recipes
mix deps.get
DEVELOPER_DIR=/nonexistent MIX_ENV=test mix deps.compile tigerbeetlex   # macOS only, once
MIX_ENV=test mix ash_tigerbeetle.start --detach   # skip when a test replica already runs on :3001
mix test
```

The tests use the same replica port as the library tests (`TIGERBEETLE_TEST_PORT`,
default 3001), so one running test replica serves both.

On macOS, the first tigerbeetlex compile in this project failed once, also with
`DEVELOPER_DIR=/nonexistent` (the cause is not known). After `_build/test/zig-cache` and
`_build/test/lib/tigerbeetlex` were deleted, the same command passed. Try that when the
compile fails.
