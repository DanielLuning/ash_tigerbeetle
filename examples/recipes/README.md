# Recipes

TigerBeetle's documentation shows how to build common ledger patterns from its primitives:
the eight coding recipes (<https://docs.tigerbeetle.com/coding/recipes/>) and the pages
"Two-Phase Transfers" and "Linked Events". This project builds each of them as a user of
ash_tigerbeetle builds them: Ash resources on AshPostgres, with the public API only.

Read them. Each recipe is one resource in `lib/recipes/`, short enough to read in one
sitting, and one test file in `test/recipes/` whose test names state what the recipe does.
The tests check the balances, the stored amounts and the failing index of each chain that
TigerBeetle's page states for TigerBeetle 0.17.9. Together they show that the extension
can build every example of TigerBeetle's Coding section.

## Where to start

1. `lib/recipes/account.ex`: an Account with a row. The row's id is the Account's id, and
   the action `:open` creates both with `change create_accounts(...)`. Every recipe opens
   its Accounts with it.
2. `lib/recipes/currency_exchange.ex`: the first full recipe. A row action sends a linked
   chain of Transfers from static specs that read the row's attributes, and the Account
   references are `belongs_to` with foreign keys.
3. Then any recipe below, in any order.

In every recipe, the shape is the same:

* `attributes`: the row. `tigerbeetle_id` holds an id that the row owns (the id of a
  Transfer it sends); the Account references are in `relationships`.
* `actions`: each action that sends Transfers has one `change create_transfers(...)`,
  always its last change. Its `transfers:` list is the chain, in send order; `linked` on
  every Transfer but the last makes it one chain that succeeds or fails as a whole.
* A refused chain rolls back the row: the action returns `{:error, _}` with an
  `AshTigerBeetle.Error.CreateTransfer` that names the event and TigerBeetle's status.

## The recipes

| TigerBeetle page | Recipe | What it shows |
|---|---|---|
| [Currency exchange](https://docs.tigerbeetle.com/coding/recipes/currency-exchange/) | `Recipes.CurrencyExchange` | Two Transfers on two ledgers, linked through a liquidity Account on each; a third Transfer for the spread in the same chain; a change that computes the destination amount, rounded down. The tests also show a retry with the same ids after the row was saved, and a foreign key that stops an exchange to an Account with no row before anything is sent. |
| [Multi-debit, multi-credit Transfers](https://docs.tigerbeetle.com/coding/recipes/multi-debit-credit-transfers/) | `Recipes.JournalEntry` | A compound journal entry as a linked chain from a list argument (`{:argument, :transfers}`). `Recipes.JournalEntry.Legs` builds the four shapes of the page: one to many, many to one, many to many through a control Account, and balancing debits where each debit pays what it can. |
| [Closing Accounts](https://docs.tigerbeetle.com/coding/recipes/close-account/) | `Recipes.AccountClosing` | A balancing Transfer of `AMOUNT_MAX` moves the net balance away without a lookup first, and a pending closing Transfer closes the Account; an update action voids it to open the Account again. `defaults:` carries the shared ledger and code. |
| [Balance-conditional Transfers](https://docs.tigerbeetle.com/coding/recipes/balance-conditional-transfers/) | `Recipes.ConditionalPayment` | A payment that goes through only when the source holds at least a threshold: a pending check Transfer, its void, then the payment, in one chain. The check leaves no trace. |
| [Balance-invariant Transfers](https://docs.tigerbeetle.com/coding/recipes/balance-invariant-transfers/) | `Recipes.CheckedTransfer` | A balance limit for one Transfer, not for the Account: a pending balancing check of at most 1 against a control Account, voided in the same chain. |
| [Balance bounds](https://docs.tigerbeetle.com/coding/recipes/balance-bounds/) | `Recipes.BoundedPayment` | A payment that may not take the destination past a limit: five Transfers that set the limit, check it with a balancing pending Transfer, void the check and reset the limit. |
| [Correcting Transfers](https://docs.tigerbeetle.com/coding/recipes/correcting-transfers/) | `Recipes.Order` | Transfers are immutable, so a correction adds Transfers. An update action sends the corrections and changes the row's amounts with `atomic_update`; every Transfer carries the order's id in `user_data_128`. |
| [Rate limiting](https://docs.tigerbeetle.com/coding/recipes/rate-limiting/) | `Recipes.RateLimit`, `Recipes.LimitedPayment` | A leaky bucket of pending Transfers whose `timeout` is the window: request rate and bandwidth through a generic action that writes no row, and a limit on the amount sent in a day through a row action. |
| [Two-Phase Transfers](https://docs.tigerbeetle.com/coding/two-phase-transfers/) | `Recipes.Hold` | A hold: reserve with a pending Transfer, post all of it or a part, void it, or let it expire. The row stores no status; a calculation reads it from TigerBeetle with one lookup. A failed hold is retried with the same ids. |
| [Linked Events](https://docs.tigerbeetle.com/coding/linked-events/) | `Recipes.LinkedBatch` | The page's example in one request: a single event, a chain of three, and another single event. A failure in the chain fails the whole chain and nothing else; an open chain at the end of a request is refused. |

## Find a feature

| To see | Read |
|---|---|
| A row action that sends a linked chain from static specs | `CurrencyExchange`, `ConditionalPayment`, `BoundedPayment` |
| A chain from a list argument | `JournalEntry` |
| `defaults:` for the fields that every spec shares | `AccountClosing`, `ConditionalPayment`, `CheckedTransfer`, `BoundedPayment`, `Order` |
| An update action that sends Transfers | `AccountClosing` (`:reopen`), `Order` (`:correct`), `Hold` (`:capture`, `:release`) |
| A Transfer field from an action argument | `Order`, `Hold` (`{:argument, :amount}`) |
| Pending Transfers: post, void, expiry | `Hold`; voided in the same chain: `ConditionalPayment`, `CheckedTransfer`, `BoundedPayment`, `AccountClosing` |
| A `timeout` | `Hold`, `RateLimit` |
| Balancing Transfers and `AMOUNT_MAX` | `AccountClosing`, `CheckedTransfer`, `BoundedPayment`, `JournalEntry` |
| A generic action (no row) and its results | `RateLimit`, `LinkedBatch` |
| The short form of a generic action | `Hold` (`tigerbeetle_lookup_transfers`) |
| State read back from TigerBeetle | `Hold` (the `status` calculation) |
| Account references as `belongs_to` with a foreign key | every recipe with a row |
| `default_accept` | `CurrencyExchange`, `AccountClosing`, `ConditionalPayment`, `CheckedTransfer`, `BoundedPayment` |
| Retries with the same ids | `CurrencyExchange` (after the row was saved), `Hold` (after the row rolled back) |

`RateLimit` and `LinkedBatch` have no data layer, because a request writes no row. The
extension needs AshPostgres, so these two write the long form of the generic action
(`action ... run AshTigerBeetle.Actions.CreateTransfers`).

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
