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
