# Testing with TigerBeetle

Your tests run against a real TigerBeetle replica. AshTigerBeetle has no fake client: a
fake one would have to copy TigerBeetle's validation, and the real replica is fast (with
its data file in memory, see below).

The [glossary](glossary.md) defines the TigerBeetle terms and the Ash terms that this guide
uses.

## Start the test replica once

```sh
MIX_ENV=test mix ash_tigerbeetle.start --detach
```

Keep it running across test runs. Each start formats a new data file (about 5 seconds), so
the test run does not start the replica itself. The replica listens on `127.0.0.1:3001`;
set `TIGERBEETLE_TEST_PORT` to use another port. `mix ash_tigerbeetle.stop` stops it.

## Keep the data file in memory

The replica syncs its journal to the disk for each request. On macOS that sync waits for
the drive itself, about 12 ms, and the replica handles one request at a time: about 85
requests per second, with one client or with many. With the data file on a RAM disk, one
request takes less than 1 ms, and more clients get more requests through. (Measured with
TigerBeetle 0.18.1 on an Apple silicon Mac: the suite of this project took 35 s instead of
about 160 s.)

Set `TIGERBEETLE_TEST_DATA_DIR` to a directory in memory before you start the test
replica. The test replica starts empty at each start, so nothing is lost when the memory is
cleared. The dev replica keeps its data file in `_build`.

On macOS, make a RAM disk of 2 GiB (the data file takes about 1.1 GiB) and point the
variable at it:

```sh
diskutil erasevolume APFS tigerbeetle_test $(diskutil image attach --noMount ram://4194304)
export TIGERBEETLE_TEST_DATA_DIR=/Volumes/tigerbeetle_test
MIX_ENV=test mix ash_tigerbeetle.start --detach
```

The RAM disk is gone after a restart; make it again before the next start. Eject it with
`diskutil eject /Volumes/tigerbeetle_test` after `mix ash_tigerbeetle.stop`.

On Linux, `/dev/shm` is in memory:

```sh
export TIGERBEETLE_TEST_DATA_DIR=/dev/shm/tigerbeetle_test
```

## Run the replica in a container

The default runner runs the TigerBeetle binary on your machine. To run it in a container
with podman or Docker instead, set the runner in the config, or give it for one call:

```elixir
config :ash_tigerbeetle, :dev_cluster, runner: :podman
```

```sh
MIX_ENV=test mix ash_tigerbeetle.start --detach --runner docker
```

The container runs TigerBeetle's image of the pinned version, on the same data file as the
native runner, and the engine publishes the configured address, so the client config does
not change. `mix ash_tigerbeetle.stop` and `mix ash_tigerbeetle.reset` find the replica
whichever runner started it. TigerBeetle needs io_uring, which the default seccomp profile
of a container blocks, so the container runs with `seccomp=unconfined` and
`label=disable`. On macOS the engine runs in a Linux machine that shares only some folders
of your Mac (podman: `/Users`, `/private` and `/var/folders`), so a RAM disk under
`/Volumes` works with the native runner only.

## Check the replica before the run

A request to a replica that does not run waits forever, without an error. Call
`AshTigerBeetle.Test.ensure_replica!/0` in `test/test_helper.exs`, after your application
started the client, so a missing replica fails at once with the address and the start
command. The installer adds the call before `ExUnit.start()`:

```elixir
AshTigerBeetle.Test.ensure_replica!()
ExUnit.start()
```

To run tests that need no replica, skip the check with a tag of your own:

```elixir
unless :no_tigerbeetle in ExUnit.configuration()[:include] do
  AshTigerBeetle.Test.ensure_replica!()
end
```

A replica that stops in the middle of a run still makes the waiting tests hang until the
ExUnit timeout.

## In CI

Start the replica before `mix test`, in the same job:

```yaml
- run: mix ash_tigerbeetle.start --detach
  env:
    MIX_ENV: test
- run: mix test
```

The task downloads the pinned TigerBeetle release for the runner, checks its SHA-256 and
returns when the replica accepts connections. On Linux, the TigerBeetle 0.18.1 replica
uses io_uring (the client uses epoll); GitHub's hosted runners allow it, the default Docker
seccomp profile does not.

## Fresh ids, no cleanup

TigerBeetle cannot delete or roll back anything. The Ecto sandbox rolls back your rows,
and the TigerBeetle records stay. So:

* Each test creates its own Accounts with fresh ids (`AshTigerBeetle.ID.generate/0`) and
  asserts balances only on those Accounts. Async tests then never see each other's
  balances.
* Do not use fixed ids such as `1`: the replica keeps its data across runs, and the next
  run collides with the last one.
* A test that queries by ledger or code also sees the records of other tests. Give it a
  ledger of its own, or a unique `user_data_*` value.
* An Account created in `setup_all` or by seeds can be a counterparty, but its balance
  changes at random in async tests.

A test of "TigerBeetle refuses, so the row rolls back" works in the sandbox: the action's
transaction is a savepoint inside the sandbox transaction.

## Reset the replica with the database

Ids from an integer primary key, and ledger numbers from a database sequence, start again
after `MIX_ENV=test mix ecto.reset`. The replica still holds the old records, so a create
gets `exists` or `exists_with_different_*`, and a test can pass when it should fail.
Reset the replica whenever you reset the test database:

```sh
MIX_ENV=test mix ash_tigerbeetle.stop
MIX_ENV=test mix ash_tigerbeetle.reset
MIX_ENV=test mix ash_tigerbeetle.start --detach
```

`ensure_replica!/0` cannot detect this.

## Assertions

`AshTigerBeetle.Test` has helpers with TigerBeetle field names:

```elixir
import AshTigerBeetle.Test

assert_account(wallet.account_id, credits_posted: 250, ledger: 1)
assert_transfer(wallet.id, amount: 250, flags: [])
refute_transfer(refused_id)

create_accounts!([[id: AshTigerBeetle.ID.generate(), ledger: 1, code: 1]])
```

`assert_account/2` compares only the fields you give. There is no helper for a balance
change: it is not safe on a shared Account in async tests.

`assert_tigerbeetle_calls/2` counts the client calls of a block, for each operation:

```elixir
assert_tigerbeetle_calls([create_accounts: 1, create_transfers: 1], fn ->
  Ash.create!(changeset)
end)
```

It counts the calls of the test process and of the processes it started (tasks), so it
works in async tests. The names are TigerBeetle's operations (`lookup_accounts`, not the
calculation `lookup_account`); another name raises before the block runs. On a mismatch,
`left` is the calls that ran and `right` is the calls that the test expected.

## Pending Transfers with a timeout

A pending Transfer expires exactly at its `timestamp` plus its `timeout`: from then on, a
post or a void gets `pending_transfer_expired`. TigerBeetle removes the pending balance of
an expired Transfer later, as a best effort, so a read soon after the expiry can still see
the amount in `debits_pending` or `credits_pending`. A test that waits for the expiry
needs a margin:

```elixir
# One pending Transfer with timeout: 1, then:
Process.sleep(2_500)
assert_account(user_account_id, debits_pending: 0)
```

* The `timeout` is in whole seconds, so the shortest is 1. The tests of this library and of
  the recipes in `examples/recipes` wait 2.5 seconds for a `timeout` of 1.
* The clock of the cluster decides the expiry, not the clock of the test. In place of a
  fixed wait, a test can read again every 200 ms until the amount is back, with a limit of
  some seconds, as the hold test of the recipes does.
* The time counts from the arrival of each Transfer at the cluster. With a short `timeout`,
  send one call before the wait: a test that sends several holds with a `timeout` of 1 and
  then checks that they still reserve can see the first one expire on a slow runner. For a
  test that checks a reservation, use a long `timeout`, for example 60.

## One replica, many worktrees

Each git worktree has its own `_build`, so it gets its own replica. Set
`TIGERBEETLE_DEV_PORT` and `TIGERBEETLE_TEST_PORT` to free ports in a second worktree.
Each replica pre-allocates about 1 GiB of disk and takes about 1.5 GB of memory. With
`TIGERBEETLE_TEST_DATA_DIR`, give each worktree a directory of its own, on a RAM disk with
room for each data file (about 1.1 GiB each).
