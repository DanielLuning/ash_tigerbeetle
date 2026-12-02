# Recipe reviews

One note for each of TigerBeetle's coding recipes (build plan, section 5), written with
TigerBeetle 0.17.9 and the extension after S5. Each note records:

* **Code written** — what a user writes for the recipe.
* **By hand** — the parts the user wrote where the extension could help.
* **Friction** — a confusing error, a missing field source, a guide that was not
  sufficient.
* **Verdict** — nothing, a guide, or a new ticket.

Shared code: `Recipes.Account` opens an Account with a row (one `create_accounts/1` change,
flags from an argument). Test setup funds Accounts with `AshTigerBeetle.Test.create_transfers!/1`
and checks balances with `assert_account/2`, because reads come in S7.

## R1 Currency exchange (`research-6je.17`)

Outcome: **done.** Every feature it needs is built.

**Code written.** `Recipes.CurrencyExchange`: one row for each exchange, with two
actions. `:exchange` sends the recipe's two linked Transfers (USD `A₁ → L₁`, INR
`L₂ → A₂`). `:exchange_with_spread` sends the source Transfer, the spread and the
destination Transfer in one chain. Each action is a static list of Transfer specs with
`{:attribute, name}` sources, and the second Transfer has no `linked`. A small change
computes the destination amount: the source amount times the rate, rounded down. Tests:
both chains with balances on all four Accounts, one `create_transfers` call each, and two
failures: no liquidity on the destination ledger (index 1, chain `0..1`, both ids not
stored), and the spread past the source Account's credits (index 1, chain `0..2`). Four
more tests retry an exchange whose row was saved (added after the review; see Friction).

**By hand.**

* One id attribute for each Transfer of the chain (`id`, `destination_transfer_id`,
  `spread_transfer_id`), each with a default, and each accepted as input so a caller can
  retry with the same ids. A chain of N Transfers on one row needs N id columns.
* The optional spread needs a second action: a static spec list cannot leave out a
  Transfer, and a `nil` spread amount is an error (S2.5), never "no Transfer".
* The rounding: the extension has no part in it, and it should not.

**Friction.**

* The id columns are the main cost. A retry with the same ids needs them (ids.md), so the
  extension should not generate the ids itself. But the ids alone are not enough. The
  first version of this note called them "the right design for a retry"; a later check
  (a side-agent note, confirmed with tests) found the gap:
  * When the first try stored the row and the Transfers and only the answer was lost, a
    plain retry fails on the row key (`Ash.Error.Changes.InvalidAttribute` on `:id`, "has
    already been taken") and sends no request. The caller sees an error, although the
    exchange is stored.
  * With `upsert?: true` the retry reaches TigerBeetle. The same input answers `exists`
    and succeeds (one `create_transfers` and one lookup). A change that reaches a
    Transfer field is refused (`exists_with_different_amount`), and the row rolls back.
  * But neither upsert form is safe alone (a second side-agent note, checked by probe):
    * The default upsert writes all given fields onto the saved row. A change that
      TigerBeetle cannot see is written without an error: a rate of 82.421351 instead of
      82.42135 rounds to the same destination amount, TigerBeetle answers `exists`, and
      the row now holds the new rate.
    * With `upsert_fields: []` the row keeps its values, and the request still goes out.
      But the `{:attribute, name}` sources then read the stored row, not the input, so a
      retry with a changed amount also succeeds: TigerBeetle sees the stored values and
      answers `exists`. The changed input is lost without an error.
    * The usual rule for a retry with the same key is: the same input gets the stored
      result, other input gets an error. Neither form gives that.
  * In the other cases the row rolls back with the action, so a plain retry works: after a
    refusal (with new ids for a state refusal), after an unknown outcome, and after the
    commit gap of ADR 0002, which the retry repairs.
  * No guide says to use `upsert?: true`, and the library does not test it.
  * Fixed by `research-6je.29`: ids.md, "Retries", gives the pattern (`upsert? true`,
    `upsert_fields []`, and an `upsert_condition` the app writes over every stored input),
    and the library tests pin it. The fourth retry test here uses it on the call: the same
    input answers `exists`; the rate 82.421351 gives `StaleRecord`, and the row keeps its
    rate.
* The recipe text says to round in favour of the liquidity Account, but its example rounds
  824213.5 up to 824214, in favour of `A₂`. This is a mismatch in TigerBeetle's docs, not in
  TigerBeetle. The demo rounds down.
* Tooling, not the extension: in this new Mix project on macOS, the first tigerbeetlex
  compile failed, although it had `DEVELOPER_DIR=/nonexistent` (its error output was not
  kept). A later compile without the variable failed with undefined symbols, as AGENTS.md
  says. After `_build/test/zig-cache` and `_build/test/lib/tigerbeetlex` were deleted, the
  command with the variable passed. The cause of the first failure is not known. The README
  of this project says so.

**Verdict.** A new ticket for the retry, `research-6je.29` (before X1): library tests for
an upsert retry through the changes, and a section in ids.md. Watch the id columns: if
more recipes need many id columns, a guide section on "one row, N Transfers" may help
(decided after R8).

## R2 Multi-debit/credit transfers (`research-6je.18`)

Outcome: **done.** Every feature it needs is built.

**Code written.** `Recipes.JournalEntry`: one row for each compound entry, with one
`:record` action that takes a list argument of `AshTigerBeetle.Transfer`.
`Recipes.JournalEntry.Legs` is plain Elixir that builds the recipe's four chains: one to
many, many to one, balancing debits through a `SETUP` and a `LIMIT` control Account, and
many to many through a control Account. Tests: all four tables, one `create_transfers`
call each; a refused debit stores none of the three Transfers (index 2, chain `0..2`,
path `[:transfers, 2]`); the balancing chain stores 60, 30 and 10 and leaves both control
Accounts at zero; with too little money the last Transfer fails the chain with
`exceeds_credits` at index 5, as the recipe says.

**By hand.**

* The chain builder: one Transfer map for each leg, a new id for each, and `linked` on
  every Transfer except the last. Each builder function ends with the same `link/1`.
* The check that both sides of a many-to-many entry have the same total.

**Friction.**

* A static spec list cannot hold a chain whose length depends on the input, so the
  resource is thin and the logic lives in the caller. This is the list argument's purpose,
  and it worked without surprises.
* `linked` by hand: the extension does not set it (creating-events.md). Every chain in
  R1 and R2 sets it the same way: on every event except the last.
* The demo's first retry test was wrong: it sent the same list again after funding the
  refused Account and got `id_already_failed`. ids.md already says that a refusal that
  depends on the state burns the id. The error names the burnt event (`index`,
  `fields: [:id]`), so the caller knows which id to replace. The guide was sufficient; the
  reader (this demo) had not read it.
* The action returns the id, timestamp and status of each Transfer, not the stored
  amount. To learn what each balancing Transfer took, the user needs a lookup, which comes
  with S7 (reads). The demo uses `assert_transfer/2`.

**Verdict.** Nothing now. Two candidates, decided after R8 with the other recipes: a
public helper that sets `linked` on every event except the last, and a guide section on
chains built in the caller.

## R3 Close account (`research-6je.19`)

Outcome: **done.** Every feature it needs is built.

**Code written.** `Recipes.AccountClosing`: one row for each closing, whose id is the id of
the pending closing Transfer. Two create actions, one for each side of the recipe: a
linked balancing Transfer with `AMOUNT_MAX`, then a pending closing Transfer of 0. An
update action `:reopen` voids the closing Transfer through `pending_id: {:attribute, :id}`.
Tests: the recipe's balances before and after (A and B at net zero with the `closed`
flag, C at 25 debits and 10 credits), the stored balancing amounts 10 and 25, a payment to
the closed Account refused with `credit_account_already_closed`, the reopen of both, and a
second close of a closed Account refused as one chain (`debit_account_already_closed` at
index 0, chain `0..1`, neither id stored, no second row).

**By hand.** The two create actions are mirror images: debit and credit swap, and so do
`balancing_debit`/`balancing_credit` and `closing_debit`/`closing_credit`. A static spec
list has no parameter for the side, so the user writes both.

**Friction.**

* None in the extension. The row id as the closing Transfer's id made `:reopen` one line
  of specs, and the S4 update path worked as the guide says.
* `assert_account/2` with `flags:` compares the full flag list, so the test lists the
  limit flag next to `closed`. That is what "only the given fields" means; it reads well.
* ledger-patterns.md, "Close an Account", says the closing Transfer "can move an amount
  too, for example the last balance". The recipe's way is different: a linked balancing
  Transfer with `AMOUNT_MAX` moves the balance, so the user needs no lookup first, and the
  closing Transfer moves 0. The guide does not show this form.

**Verdict.** A guide change: show the recipe's balancing-plus-closing chain in
ledger-patterns.md, "Close an Account". Small; collected with the other guide candidates
after R8.

## R4 Balance-conditional transfers (`research-6je.20`)

Outcome: **done.** Every feature it needs is built. The open question of the plan, a
void of a pending Transfer created earlier in the same request, works through the
extension.

**Code written.** `Recipes.ConditionalPayment`: one row for each payment, two create
actions (credit-balance and debit-balance source), each a static list of three specs: the
pending check Transfer of the threshold, the void (`pending_id: {:attribute,
:check_transfer_id}`, amount 0, no Accounts), and the payment. Tests, for both sides: a
balance at the threshold pays and leaves the control Account and the pending balances at
zero; a balance one unit below the threshold stores nothing (`exceeds_credits` or
`exceeds_debits` at index 0, chain `0..2`, all three ids not stored), although the payment
alone would fit.

**By hand.** Three id columns on the row (payment, check, void), each with a default and
accepted as input; the two mirror-image actions, as in R3.

**Friction.**

* None in the extension. The void spec is short, because a void takes the Accounts,
  ledger and code from the pending Transfer (ledger-patterns.md says so).
* The library tests have no case for a void or post of a pending Transfer from the same
  request; this demo is the only test of that path now.

**Verdict.** Nothing for the extension. Candidate for X1: a library test for a post or
void of a pending Transfer from the same request, so the path does not depend on the
examples project.

## R5 Balance bounds (`research-6je.21`)

Outcome: **done.** Every feature it needs is built.

**Code written.** `Recipes.BoundedPayment`: one row for each payment, two create actions
(credit-balance and debit-balance destination), each a list of five specs: the payment,
the limit to the operator, the pending balancing check with `AMOUNT_MAX`, its void, and
the limit back. `Recipes.Spec` holds two small functions that build a Transfer spec and a
void spec. Tests, for both sides: a payment that brings the balance to the limit goes
through, the voided check took the whole balance (100), and the control and operator
Accounts end at zero; one unit more stores nothing (`exceeds_debits` or `exceeds_credits`
at index 2, chain `0..4`, all five ids not stored).

**By hand.**

* Five id columns on the row. A `for` over the names inside `attributes` keeps them short;
  each is accepted as input.
* `Recipes.Spec`: the five-spec lists are long in plain keyword form. A helper function
  works in a module attribute, but only from another module. A private macro or function
  of the resource itself cannot run in its own module body (a compile error, "undefined
  function spec/5").

**Friction.**

* The spec lists are the hardest part to read in all recipes so far. In the source the
  recipe's table is clearer than the code: the names of the attributes hide the shape
  "debit, credit, amount, flags".
* No friction in the extension: the balancing pending check, the void in the same chain
  and the error index all behaved as the recipe says.

**Verdict.** Nothing for the extension. The length of static spec lists is now the main
friction (R1, R4, R5); decided after R8, with the id-column note of R1.

**Note (2026-12-01, `research-6je.33`).** The text above describes R5 as first written.
Since `research-6je.33`, the five specs take `ledger` and `code` from the `defaults`
option of `create_transfers`, and R5 uses `Recipes.Spec` only for the void. The same holds
where the summary below says that `Recipes.Spec` made R5 read like the recipe table.

## R6 Balance-invariant transfers (`research-6je.22`)

Outcome: **done.** Every feature it needs is built.

**Code written.** `Recipes.CheckedTransfer`: one row for each checked Transfer, two create
actions (`:credit_with_check`, `:debit_with_check`), each three specs built with
`Recipes.Spec`: the Transfer, a pending balancing check of at most 1 against a control
Account with the limit flag, and the void. Tests, for both sides: a Transfer within the
invariant is stored and its check stores amount 0; the next Transfer that breaks the
invariant stores nothing (`exceeds_debits` or `exceeds_credits` at index 1, chain `0..2`,
as the recipe says); a plain Transfer to the destination is not checked.

**By hand.** Three id columns; the two mirror-image actions.

**Friction.**

* None in the extension. A balancing Transfer that moves 0 is stored as amount 0, and a
  void of a pending Transfer of 0 works.
* With `Recipes.Spec` from R5 this recipe took a few minutes: once the spec helper
  existed, the recipe's table maps one row to one line.

**Verdict.** Nothing.

## R7 Rate limiting (`research-6je.23`)

Outcome: **done.** Every feature it needs is built.

**Code written.** Two resources. `Recipes.RateLimit` has no data layer and one generic
action, `AshTigerBeetle.Actions.CreateTransfers`, plus two builder functions: the
once-only grant and one request (a pending Transfer with the window as `timeout`). It
covers the request-rate and the bandwidth variants. `Recipes.LimitedPayment` is a row for
each payment, with two linked specs: the pending limit Transfer on the rate-limit ledger
(`timeout: {:attribute, :window_seconds}`, default one day) and the payment on the money
ledger. Tests: ten requests pass and the eleventh gets `exceeds_credits`, and after the
window the user can send again; 6 MB and 4 MB of a 10 MB window pass, 5 MB in between is
refused; 600 and 400 of a 1000 limit pass, 500 in between is refused with its limit
Transfer (index 0, chain `0..1`, neither id stored); the amount limit refills after the
window and the payments stay.

**By hand.** The two builder functions; the choice between a row and the generic action.

**Friction.**

* The generic action takes only a list argument. A user who wants
  `take(user, units)` as an Ash action with scalar arguments must build the list in the
  caller (as here) or write an action implementation of their own around it. The changes
  have static specs with `{:argument, name}` sources; the generic actions do not.
* The generic action was the right tool for the hot path: no row, no transaction, so no
  database connection waits for TigerBeetle (creating-events.md, "Throughput"). The guide
  presents the generic actions for "many events without a row"; a single event on a hot
  path is the other use, and the guide does not name it.
* Expiry is not exact: with a 1-second timeout the tests wait 2.5 seconds, as the library's
  timeout test does. A user who tests a window needs the same margin; no guide says so.

**Verdict.** Candidates, decided after R8: static specs with argument sources for the
generic actions (a new ticket, if wanted), and two guide lines: the generic action for a
single event on a hot path, and the expiry margin in tests.

## R8 Correcting transfers (`research-6je.24`)

Outcome: **done.** Every feature it needs is built.

**Code written.** `Recipes.Order`: one row for each order. `:place` sends the payment
(code 600) and the fee (code 9000), linked, both with the order's id in `user_data_128`.
The update action `:correct` sends the two corrections back (code 10000, same
`user_data_128`), linked, and lowers the stored amounts with `atomic_update`; it can run
again to correct a correction. Tests: the codes and `user_data_128` of the order's
Transfers; a 10% correction adds two Transfers and leaves the originals as they were; a
correction of the correction; a correction that TigerBeetle refuses (the fee Account
spent part of its money: `exceeds_credits` at index 1, chain `0..1`) stores no Transfer
and leaves the row unchanged; a correction larger than the stored fee (see Friction).

**By hand.** The correction's Transfer ids come from arguments, as the update guide says.
The amounts on the row are the user's choice; the recipe needs only the Transfers.

**Friction.**

* **A defect in `AshTigerBeetle.Type.Amount`.** A correction of 51 on a stored fee of 50
  makes `atomic_update(:fee, expr(fee - ^arg(:fee_correction)))` give -1. The type's
  `cast_atomic/2` passes the expression through with no range check, and the column is a
  plain `numeric` with no check constraint, so Postgres writes -1. Ash fails only when it
  reads the value back: `Ash.Error.Unknown` with `InvalidStoredValue` ("must be from 0 to
  2^128 - 1"), class `unknown`, no field, no path. The action's transaction rolls back, so
  the row stays at 50 and no TigerBeetle request is sent; the money is safe. But the user
  gets an unknown error where an invalid-input error on `fee` is expected. `Type.ID` has
  the same pass-through `cast_atomic/2`. The demo's last test records the behaviour.
* The recipe's second advice (one `user_data_128` for the whole history) pays off with a
  query by `user_data_128`, which comes with S7 (reads). The demo checks the field on each
  Transfer with `assert_transfer/2`.

**Verdict.** A new ticket, `research-6je.27` (before X1): an atomic expression out of
range should fail as an invalid-input error before the write. The remedy is open. Ash's own
`Integer` type checks its range in the callback `apply_atomic_constraints/2`, with an
`error(...)` expression that the database evaluates (ash 3.38.1,
`lib/ash/type/integer.ex:41`); a Postgres check constraint is the other option. The last
test of `order_test.exs` pins today's error and changes with the fix.

**Fixed** in `research-6je.27`: `Type.Amount` now has `apply_atomic_constraints/2`, so the
correction of 51 fails before the write with `Ash.Error.Invalid` and
`Ash.Error.Changes.InvalidChanges` ("must be from 0 to 2^128 - 1"), class `invalid`. Ash
does not set the field (`fields` is `nil`), the same as for its own `Integer` type. Ash
skips the check for `{:atomic, expr}` (`cast_atomic?: false`); the type's moduledoc shows
an optional check constraint for that path, and the Order resource declares none. The
check needs AshPostgres's `"ash-functions"`; the constraint `atomic_range_check?: false`
turns it off for a repo without it.
`Type.ID` needs nothing: its `uuid` column holds only 128-bit values.

## Across the recipes

All eight recipes are possible with the extension after S5, with the public API only. No
recipe ticket closes as "not yet possible". The void of a pending Transfer from the same
request (R4, R5, R6), the plan's one open question, works. Every number the recipes state
for 0.17.9 held: the stored balancing amounts, the failing index and status of each chain.

The findings, by verdict:

* **New ticket (defect):** the range check for atomic expressions on `Type.Amount` (R8),
  `research-6je.27`, placed before X1 (fixed).
* **New ticket (retry gap):** a retry with the same ids of a create whose row was saved
  fails on the row key and never reaches TigerBeetle (R1, added after the review).
  `upsert?: true` makes it reach TigerBeetle, which answers `exists`, but the default form
  can overwrite row fields that TigerBeetle cannot see, and `upsert_fields: []` drops a
  changed input without an error. `research-6je.29`, placed before X1: the retry design
  (with Daniel), library tests and a section in ids.md.
* **Guide changes**, one ticket (`research-6je.28`): the recipe's balancing-plus-closing
  chain in ledger-patterns.md (R3); the generic action for a single event on a hot path,
  and the expiry margin when a test waits for a `timeout` (R7).
* **Input to X1** (a comment on `research-6je.7`): a library test for a post or void of a
  pending Transfer from the same request (R4); today only this project tests it.
* **Nothing, for now:**
  * The id columns. A chain of N Transfers on one row needs N id columns (R1: 2 or 3,
    R5: 5), each with a default and accepted as input. A retry with the same ids needs
    them, together with `upsert?: true` (see above), so they stay the user's.
  * The length of static spec lists. A 30-line helper of the user's own (`Recipes.Spec`)
    made R5 and R6 read like the recipe tables. A helper in the extension is possible
    later; it is not needed.
  * `linked` by hand (R1, R2): every chain sets it the same way, on every event except the
    last. A public `link/1` helper would save three lines in a chain builder. Not now
    (explicit building blocks first).
  * Static specs for the generic actions (R7): a user builds the list in the caller.
* **Outside the extension:** the rounding example of TigerBeetle's currency-exchange
  recipe contradicts its own advice (R1); the stale Zig cache on macOS (R1, README).
* **Reads (S7)** would help three recipes: the stored amount of a balancing Transfer (R2),
  the history of an order by `user_data_128` (R8), and the balance checks, which the demos
  do with the test helpers.
* **Corpus:** the new facts about Ash, TigerBeetle 0.17.9 and its docs are in the
  corpus-update ticket `research-wtn`.
