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

The package is not on Hex yet. Add it to the dependencies in `mix.exs` as a git
dependency:

```elixir
def deps do
  [
    {:ash_tigerbeetle, github: "DanielLuning/ash_tigerbeetle"}
  ]
end
```

Then do these steps:

1. Add `:ash_tigerbeetle` to `import_deps` in `.formatter.exs`, so `mix format` writes the
   helpers of the extension without parentheses.
2. Add `AshTigerBeetle.Client` to your supervision tree, after the Repo:

   ```elixir
   children = [
     MyApp.Repo,
     AshTigerBeetle.Client
   ]
   ```

3. Configure the client:

   ```elixir
   config :ash_tigerbeetle, cluster_id: 0, addresses: ["127.0.0.1:3000"]
   ```

4. For development, run a local replica with `mix ash_tigerbeetle.start`. This replica
   takes 253 events in one request, not the default of 8189, so set the request size in
   the config of each environment that uses it (`config/dev.exs`, `config/test.exs`):

   ```elixir
   config :ash_tigerbeetle, request_events_max: 253
   ```

   The creating guide gives the two limits ("Size").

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
