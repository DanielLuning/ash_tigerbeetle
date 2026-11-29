# Recipe reviews

One note for each of TigerBeetle's coding recipes (build plan, section 5), written with
TigerBeetle 0.17.9 and the extension after S5. Each note records:

* **Code written** — what a user writes for the recipe.
* **By hand** — the parts the user wrote where the extension could help.
* **Friction** — a confusing error, a missing field source, a guide that was not
  sufficient.
* **Verdict** — nothing, a guide, or a new ticket.

Shared code: `Recipes.Account` opens an Account with a row (one `CreateAccounts` change,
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
stored), and the spread past the source Account's credits (index 1, chain `0..2`).

**By hand.**

* One id attribute for each Transfer of the chain (`id`, `destination_transfer_id`,
  `spread_transfer_id`), each with a default, and each accepted as input so a caller can
  retry with the same ids. A chain of N Transfers on one row needs N id columns.
* The optional spread needs a second action: a static spec list cannot leave out a
  Transfer, and a `nil` spread amount is an error (S2.5), never "no Transfer".
* The rounding: the extension has no part in it, and it should not.

**Friction.**

* The id columns are the main cost. They are also the right design for a retry with the
  same ids (ids.md), so the extension should not generate the ids itself.
* The recipe text says to round in favour of the liquidity Account, but its example rounds
  824213.5 up to 824214, in favour of `A₂`. This is a mismatch in TigerBeetle's docs, not in
  TigerBeetle. The demo rounds down.
* Tooling, not the extension: in a new Mix project on macOS, the first tigerbeetlex
  compile failed with undefined symbols, and the next try with `DEVELOPER_DIR=/nonexistent`
  failed the same way until `_build/test/zig-cache` was deleted. The README of this project
  says so.

**Verdict.** Nothing for the extension. Watch the id columns: if more recipes need many
id columns, a guide section on "one row, N Transfers" may help (decided after R8).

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
