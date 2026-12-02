# AshTigerBeetle

An [Ash](https://ash-hq.org) extension that writes
[TigerBeetle](https://tigerbeetle.com) Accounts and Transfers from actions on
AshPostgres resources.

Work in progress. Not released.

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
`AshTigerBeetle.ID.generate/0`. The ids guide shows its options. Add `:ash_tigerbeetle` to
`import_deps` in `.formatter.exs`, so `mix format` writes it without parentheses.

Add `AshTigerBeetle.Client` to your supervision tree after the Repo, and configure it:

```elixir
config :ash_tigerbeetle, cluster_id: 0, addresses: ["127.0.0.1:3000"]
```

For development, `mix ash_tigerbeetle.start` runs a local replica. See the guides for
tests, ids and error messages.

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
