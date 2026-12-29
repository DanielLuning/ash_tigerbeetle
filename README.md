# AshTigerBeetle

An [Ash](https://ash-hq.org) extension that writes
[TigerBeetle](https://tigerbeetle.com) Accounts and Transfers from actions on Ash
resources. An action is one of two kinds:

* An action that saves a row and, in the same action, creates TigerBeetle Accounts or
  Transfers (it calls `create_accounts` or `create_transfers`). Its resource needs the
  AshPostgres data layer: only a database transaction can undo the row when TigerBeetle
  refuses an event. It limits what you can do, and the extension does work for you: the
  rollback, the ids saved with the row, the checks at compile time.
* An action that saves no row: it sends Accounts or Transfers from a list, or reads from
  TigerBeetle. Its resource can have any data layer, or none. It is open, and you record
  what it creates: the ids, and any row of your own.

The creating guide compares the two kinds side by side.

Work in progress. Not released.

## Installation

The package is not on Hex yet. The application needs Ash and AshPostgres. With
[Igniter](https://hexdocs.pm/igniter), one command adds the dependency and does the steps
below:

```sh
mix igniter.install ash_tigerbeetle@github:DanielLuning/ash_tigerbeetle
```

For a new Phoenix application, install the three packages in this order:

```sh
mix igniter.new my_app --with phx.new \
  --install ash,ash_postgres,ash_tigerbeetle@github:DanielLuning/ash_tigerbeetle
```

The installer never changes a resource. You can run it again: each step keeps what is
already there. It does these steps, which you can also do by hand:

1. Add the dependency to `mix.exs`:

   ```elixir
   {:ash_tigerbeetle, github: "DanielLuning/ash_tigerbeetle"}
   ```

2. Add `:ash_tigerbeetle` to `import_deps` in `.formatter.exs`, so `mix format` writes the
   helpers of the extension without parentheses. Add `:tigerbeetle` to the front of the
   section order of `Ash.Resource` in the Spark formatter config.
3. Configure the client for development (`config/dev.exs`) and tests (`config/test.exs`).
   Each environment has a local replica on its own port, so a test run never touches the
   data of development:

   ```elixir
   config :ash_tigerbeetle,
     cluster_id: 0,
     addresses: ["127.0.0.1:" <> System.get_env("TIGERBEETLE_DEV_PORT", "3000")],
     request_events_max: 253
   ```

   In `config/test.exs` the variable is `TIGERBEETLE_TEST_PORT` and the default is 3001.
   The local replica takes 253 events in one request, not the default of 8189; the
   creating guide gives the two limits ("Size").
4. Configure production in `config/runtime.exs`, in the `config_env() == :prod` block. There
   is no default, so a missing variable stops the boot:

   ```elixir
   config :ash_tigerbeetle,
     cluster_id:
       String.to_integer(
         System.get_env("TIGERBEETLE_CLUSTER_ID") ||
           raise("environment variable TIGERBEETLE_CLUSTER_ID is missing")
       ),
     addresses:
       String.split(
         System.get_env("TIGERBEETLE_ADDRESSES") ||
           raise("environment variable TIGERBEETLE_ADDRESSES is missing (comma-separated host:port)"),
         ","
       )
   ```

5. Add `AshTigerBeetle.Client` to your supervision tree, after the Repo:

   ```elixir
   children = [
     MyApp.Repo,
     AshTigerBeetle.Client
   ]
   ```

6. Call `AshTigerBeetle.Test.ensure_replica!()` in `test/test_helper.exs`, before
   `ExUnit.start()`. A test run with no replica then stops at once and says how to start
   one, and does not hang.
7. Add `"ash-functions"` to the `installed_extensions/0` of the repo, and run
   `mix ash.codegen add_ash_functions` and the migration. The atomic range check of
   `AshTigerBeetle.Type.Amount` needs it. Without it, set
   `constraints: [atomic_range_check?: false]` on each amount attribute. The installer
   skips this step with `--no-ash-functions`.

Then start a local replica for development with `mix ash_tigerbeetle.start`, and one for
tests with `MIX_ENV=test mix ash_tigerbeetle.start --detach`. Without `--detach` the task runs
in the foreground until you press Ctrl+C. The task runs on Linux and macOS, not on Windows. With
`--runner podman` or `--runner docker` it runs TigerBeetle in a container; the engine must run
first (for podman on macOS: `podman machine start`). The testing guide describes the tasks and
the container runners.

The dependency `tigerbeetlex` builds the TigerBeetle client as a native library at the
first compile. It downloads its own Zig compiler for that, so you do not install Zig.

## A resource

```elixir
defmodule MyApp.Wallet do
  use Ash.Resource,
    domain: MyApp.Ledger,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource]

  postgres do
    table "wallets"
    repo MyApp.Repo
  end

  attributes do
    tigerbeetle_id :id, primary_key?: true
    tigerbeetle_id :account_id

    attribute :deposit, AshTigerBeetle.Type.Amount, allow_nil?: false
  end

  actions do
    create :open do
      accept [:deposit]
      argument :from_account_id, AshTigerBeetle.Type.ID, allow_nil?: false

      change create_accounts(accounts: [[id: {:attribute, :account_id}, ledger: 1, code: 10]])

      change create_transfers(
               transfers: [
                 [
                   id: {:attribute, :id},
                   debit_account_id: {:argument, :from_account_id},
                   credit_account_id: {:attribute, :account_id},
                   amount: {:attribute, :deposit},
                   ledger: 1,
                   code: 1
                 ]
               ]
             )
    end
  end
end
```

The action writes the row, creates the Account and moves the deposit with one request for
each operation. When TigerBeetle refuses the Transfer, the row rolls back.

The extension imports `create_accounts/1` and `create_transfers/1` from
`AshTigerBeetle.Resource.Builtins` into the resource. They return the change tuple, for
example `{AshTigerBeetle.Changes.CreateTransfers, opts}`, which also works.

The extension also adds `tigerbeetle_id` to the `attributes` section: an
`AshTigerBeetle.Type.ID` attribute that is never nil and defaults to
`AshTigerBeetle.ID.generate/0`. The ids guide shows its options.

For each TigerBeetle operation it adds an entity to the `actions` section, which declares
a generic action that writes no row, with the operation's arguments:

```elixir
actions do
  tigerbeetle_create_transfers :send_transfers
  tigerbeetle_lookup_transfers :lookup_transfers
end
```

The creating and reading guides show the entities and their arguments.

To read the Account of a row and its balances, add the Account calculation and write each
balance as an expression on it:

```elixir
calculations do
  calculate :account, AshTigerBeetle.Account, lookup_account(account_id: :account_id)

  calculate :balance, :integer,
    expr(account[:credits_posted] - account[:debits_posted]),
    filterable?: false,
    sortable?: false
end
```

The reading guide shows the formulas, each with the ledger model that it assumes, and the
read actions.

See the guides for tests, ids, names, policies, multitenancy, reads and error messages. The
[glossary](documentation/glossary.md) defines the TigerBeetle terms and the Ash terms that
the documentation uses, and marks the words that the two systems use for different things.

## Developing the package

The package's own test suite includes a model-based property suite
(`test/property/`), written with [PropCheck](https://hex.pm/packages/propcheck) and
[PropEr](https://hex.pm/packages/proper). Both are licensed GPL-3.0. They are
`only: :test` dependencies of this repository: Hex does not ship a test-only dependency,
so an application that depends on `ash_tigerbeetle` does not get them.

    mix test --only property                 # PROPERTY_RUNS=500 for a longer run

After a change to the property suite, or to the lookup and `exists` rules, run
`test/property/break_check.sh`. It plants known breaks in `lib/` one at a time and checks
that the suite fails for each; it restores the files afterwards. It is not part of CI.

Before a pull request, run `mix ci`: it compiles with no warning, checks the format, runs the
suite with no warning in the tests, runs Dialyzer, checks for duplicated code (ExDNA), runs Credo `--strict` with the
checks of ExSlop, and runs Reach for the layer rules of `.reach.exs`, code smells and dead
code, as CI does. A finding of a quality tool is fixed in the code. A check is narrowed only
with its reason in the tool's configuration file (`.ex_dna.exs`, `.credo.exs` and
`.reach.exs`).
