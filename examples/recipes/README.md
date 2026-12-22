# Recipes

TigerBeetle's documentation shows how to build common ledger patterns from its primitives:
the eight coding recipes (<https://docs.tigerbeetle.com/coding/recipes/>) and the pages
"Two-Phase Transfers" and "Linked Events". This project builds each of them as a user of
ash_tigerbeetle builds them: Ash resources on AshPostgres (three have no data layer,
because they write no row), with the public API only.

Read them. Each recipe is one resource in [`lib/recipes/`](lib/recipes/), short enough
to read in one sitting, and one test file in [`test/recipes/`](test/recipes/) whose test
names state what the recipe does. The tests check the balances, the stored amounts and
the failing index of each chain that TigerBeetle's page states (checked on TigerBeetle
0.18.1).
Together they show that the extension can build every example of TigerBeetle's Coding
section.

## Where to start

1. [`lib/recipes/account.ex`](lib/recipes/account.ex): an Account with a row. The row's
   id is the Account's id, and the action `:open` creates both with
   `change create_accounts(...)`. Every recipe opens its Accounts with it. It also reads
   its Account: the calculation `account` and two balance formulas, which the tests use to
   check the balances that TigerBeetle's pages state.
2. [`lib/recipes/currency_exchange.ex`](lib/recipes/currency_exchange.ex): the first full
   recipe. A row action sends a linked chain of Transfers from static specs that read the
   row's attributes, and the Account references are `belongs_to` with foreign keys.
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

| TigerBeetle page | Recipe | Test | What it shows |
|---|---|---|---|
| [Currency exchange](https://docs.tigerbeetle.com/coding/recipes/currency-exchange/) | [`Recipes.CurrencyExchange`](lib/recipes/currency_exchange.ex) | [`currency_exchange_test.exs`](test/recipes/currency_exchange_test.exs) | Two Transfers on two ledgers, linked through a liquidity Account on each; a third Transfer for the spread in the same chain; a change that computes the destination amount, rounded down. The tests also show a retry with the same ids after the row was saved, and a foreign key that stops an exchange to an Account with no row before anything is sent. |
| [Multi-debit, multi-credit Transfers](https://docs.tigerbeetle.com/coding/recipes/multi-debit-credit-transfers/) | [`Recipes.JournalEntry`](lib/recipes/journal_entry.ex) | [`journal_entry_test.exs`](test/recipes/journal_entry_test.exs) | A compound journal entry as a linked chain from a list argument (`{:argument, :transfers}`). `Recipes.JournalEntry.Legs` builds the four shapes of the page: one to many, many to one, many to many through a control Account, and balancing debits where each debit pays what it can. |
| [Closing Accounts](https://docs.tigerbeetle.com/coding/recipes/close-account/) | [`Recipes.AccountClosing`](lib/recipes/account_closing.ex) | [`account_closing_test.exs`](test/recipes/account_closing_test.exs) | A balancing Transfer of `AMOUNT_MAX` moves the net balance away without a lookup first, and a pending closing Transfer closes the Account; an update action voids it to open the Account again. `defaults:` carries the shared ledger and code. |
| [Balance-conditional Transfers](https://docs.tigerbeetle.com/coding/recipes/balance-conditional-transfers/) | [`Recipes.ConditionalPayment`](lib/recipes/conditional_payment.ex) | [`conditional_payment_test.exs`](test/recipes/conditional_payment_test.exs) | A payment that goes through only when the source holds at least a threshold: a pending check Transfer, its void, then the payment, in one chain. The check leaves no trace. |
| [Balance-invariant Transfers](https://docs.tigerbeetle.com/coding/recipes/balance-invariant-transfers/) | [`Recipes.CheckedTransfer`](lib/recipes/checked_transfer.ex) | [`checked_transfer_test.exs`](test/recipes/checked_transfer_test.exs) | A balance limit for one Transfer, not for the Account: a pending balancing check of at most 1 against a control Account, voided in the same chain. |
| [Balance bounds](https://docs.tigerbeetle.com/coding/recipes/balance-bounds/) | [`Recipes.BoundedPayment`](lib/recipes/bounded_payment.ex) | [`bounded_payment_test.exs`](test/recipes/bounded_payment_test.exs) | A payment that may not take the destination past a limit: five Transfers that set the limit, check it with a balancing pending Transfer, void the check and reset the limit. |
| [Correcting Transfers](https://docs.tigerbeetle.com/coding/recipes/correcting-transfers/) | [`Recipes.Order`](lib/recipes/order.ex) | [`order_test.exs`](test/recipes/order_test.exs) | Transfers are immutable, so a correction adds Transfers. An update action sends the corrections and changes the row's amounts with `atomic_update`; every Transfer carries the order's id in `user_data_128`. |
| [Rate limiting](https://docs.tigerbeetle.com/coding/recipes/rate-limiting/) | [`Recipes.RateLimit`](lib/recipes/rate_limit.ex), [`Recipes.LimitedPayment`](lib/recipes/rate_limit.ex) | [`rate_limit_test.exs`](test/recipes/rate_limit_test.exs) | A leaky bucket of pending Transfers whose `timeout` is the window: request rate and bandwidth through a generic action that writes no row, and a limit on the amount sent in a day through a row action. |
| [Two-Phase Transfers](https://docs.tigerbeetle.com/coding/two-phase-transfers/) | [`Recipes.Hold`](lib/recipes/hold.ex) | [`hold_test.exs`](test/recipes/hold_test.exs) | A hold: reserve with a pending Transfer, post all of it or a part, void it, or let it expire. The row stores no status; a calculation reads it from TigerBeetle with one lookup. A failed hold is retried with the same ids. |
| [Linked Events](https://docs.tigerbeetle.com/coding/linked-events/) | [`Recipes.LinkedBatch`](lib/recipes/linked_batch.ex) | [`linked_batch_test.exs`](test/recipes/linked_batch_test.exs) | The page's example in one request: a single event, a chain of three, and another single event. A failure in the chain fails the whole chain and nothing else; an open chain at the end of a request is refused. |

## Two reads

TigerBeetle's Coding section has no page for reads. Two resources show reads that an
application needs and that no page shows:

* [`Recipes.Statement`](lib/recipes/statement.ex)
  ([`statement_test.exs`](test/recipes/statement_test.exs)): the statement of one Account,
  newest first, page by page. The action `:page` reads a page of Transfers, then the
  balances after them within the timestamps of that page, and joins the two by
  `timestamp`. The balances need an Account with the flag `history`. A page with no Transfer reads no
  balance, because an empty balance read sends one more lookup.
* [`Recipes.Customer`](lib/recipes/customer.ex) and
  [`Recipes.CustomerAccount`](lib/recipes/customer_account.ex)
  ([`customer_test.exs`](test/recipes/customer_test.exs)): a customer with any number of
  Accounts, and the sum of their balances in a `tigerbeetle_sum` with `default: 0`. A page
  of customers sends one lookup. The tests also show the two lookups of a load that holds
  the sum and the related rows, and the sort in Elixir.

## A background job: AshOban

One more resource is not a page of TigerBeetle: [`Recipes.Payout`](lib/recipes/payout.ex)
([`payout_test.exs`](test/recipes/payout_test.exs)) sends a payout from an AshOban trigger.
`:schedule` writes the row, and the trigger runs `:send` on each row that is not sent,
which sends the Transfer and marks the row. The tests show three rules:

* The trigger's action has `require_atomic? false`. AshOban runs a trigger on an atomic
  update action with `Ash.bulk_update`, which the changes refuse
  (`AshTigerBeetle.Error.BulkNotSupported`); a test runs such a trigger and sees its job fail.
* The trigger has no `chunks`, which are bulk calls too.
* The Transfer id is stored in the row. When TigerBeetle stored the Transfer and the
  database commit failed, the next run of the job sends the same id; TigerBeetle answers
  `exists`, and the row is marked sent with no second Transfer.

The trigger tries each job three times with the same id, so a short network problem does
not fail the payout. A refusal that depends on the state (for example `exceeds_credits`)
burns the id, so the later attempts get `id_already_failed`. After the last attempt, the
trigger's `on_error` action stores the status in `failed_status`, and the trigger skips the
row. `:retry` sends the payout again: with a new Transfer id after a burned id, because
TigerBeetle stored nothing for it, and with the same id after any other error, because the
Transfer may be stored. Tests: a refused payout, funded and retried, is sent with a new id;
a payout whose reply was lost is retried with the same id and paid once.

This project depends on `ash_oban` for this recipe only. The library does not.

## Find a feature

| To see | Read |
|---|---|
| A row action that sends a linked chain from static specs | [`CurrencyExchange`](lib/recipes/currency_exchange.ex), [`ConditionalPayment`](lib/recipes/conditional_payment.ex), [`BoundedPayment`](lib/recipes/bounded_payment.ex) |
| A chain from a list argument | [`JournalEntry`](lib/recipes/journal_entry.ex) |
| `defaults:` for the fields that every spec shares | [`AccountClosing`](lib/recipes/account_closing.ex), [`ConditionalPayment`](lib/recipes/conditional_payment.ex), [`CheckedTransfer`](lib/recipes/checked_transfer.ex), [`BoundedPayment`](lib/recipes/bounded_payment.ex), [`Order`](lib/recipes/order.ex) |
| An update action that sends Transfers | [`AccountClosing`](lib/recipes/account_closing.ex) (`:reopen`), [`Order`](lib/recipes/order.ex) (`:correct`), [`Hold`](lib/recipes/hold.ex) (`:capture`, `:release`) |
| A Transfer field from an action argument | [`Order`](lib/recipes/order.ex), [`Hold`](lib/recipes/hold.ex) (`{:argument, :amount}`) |
| Pending Transfers: post, void, expiry | [`Hold`](lib/recipes/hold.ex); voided in the same chain: [`ConditionalPayment`](lib/recipes/conditional_payment.ex), [`CheckedTransfer`](lib/recipes/checked_transfer.ex), [`BoundedPayment`](lib/recipes/bounded_payment.ex), [`AccountClosing`](lib/recipes/account_closing.ex) |
| A `timeout` | [`Hold`](lib/recipes/hold.ex), [`RateLimit`](lib/recipes/rate_limit.ex) |
| Balancing Transfers and `AMOUNT_MAX` | [`AccountClosing`](lib/recipes/account_closing.ex), [`CheckedTransfer`](lib/recipes/checked_transfer.ex), [`BoundedPayment`](lib/recipes/bounded_payment.ex), [`JournalEntry`](lib/recipes/journal_entry.ex) |
| A generic action (no row) and its results | [`RateLimit`](lib/recipes/rate_limit.ex), [`LinkedBatch`](lib/recipes/linked_batch.ex) |
| The short form of a generic action | [`Hold`](lib/recipes/hold.ex) (`tigerbeetle_lookup_transfers`), [`RateLimit`](lib/recipes/rate_limit.ex) and [`LinkedBatch`](lib/recipes/linked_batch.ex) (`tigerbeetle_create_transfers`, on a resource with no data layer) |
| State read back from TigerBeetle | [`Hold`](lib/recipes/hold.ex) (the `status` calculation) |
| The Account calculation and balance formulas | [`Account`](lib/recipes/account.ex), [`CustomerAccount`](lib/recipes/customer_account.ex) |
| A `tigerbeetle_*` aggregate | [`Customer`](lib/recipes/customer.ex) |
| The read actions and pages by timestamp | [`Statement`](lib/recipes/statement.ex) |
| Account references as `belongs_to` with a foreign key | every recipe with a row |
| `default_accept` | [`CurrencyExchange`](lib/recipes/currency_exchange.ex), [`AccountClosing`](lib/recipes/account_closing.ex), [`ConditionalPayment`](lib/recipes/conditional_payment.ex), [`CheckedTransfer`](lib/recipes/checked_transfer.ex), [`BoundedPayment`](lib/recipes/bounded_payment.ex) |
| Retries with the same ids | [`CurrencyExchange`](lib/recipes/currency_exchange.ex) (after the row was saved), [`Hold`](lib/recipes/hold.ex) (after the row rolled back), [`Payout`](lib/recipes/payout.ex) (an Oban job that runs again) |
| A background job (AshOban trigger) | [`Payout`](lib/recipes/payout.ex) |

[`RateLimit`](lib/recipes/rate_limit.ex), [`LinkedBatch`](lib/recipes/linked_batch.ex)
and [`Statement`](lib/recipes/statement.ex) have no data layer, because they write no row.
A resource whose actions save no row takes any data layer, also none, so the first two use
the short form of the generic action (`tigerbeetle_create_transfers :create_transfers`),
and `Statement` the short forms of the two Account reads.

The library does not depend on this project, and `mix test` in the root does not run it.
CI runs it in its own job.

## Run the tests

```sh
cd examples/recipes
mix deps.get
MIX_ENV=test mix ash_tigerbeetle.start --detach   # skip when a test replica already runs on :3001
mix test
```

The tests use the same replica port as the library tests (`TIGERBEETLE_TEST_PORT`,
default 3001), so one running test replica serves both.
