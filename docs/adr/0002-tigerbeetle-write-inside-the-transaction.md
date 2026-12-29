# The TigerBeetle write runs inside the database transaction

The Transfer change and the Account change call TigerBeetle in `after_action` /
`after_batch`, inside the AshPostgres transaction of the action. A TigerBeetle rejection
then rolls back the row, so the row and the ledger agree in the common case. We accept the
documented gap: when the commit fails after TigerBeetle accepted a Transfer, the Transfer
stays and the row is gone. Decided on 2026-11-24.

The first plan for this library said the opposite ("never call TB from after_action inside
a PG transaction"); this ADR records why the library does it anyway.

## Considered Options

- **An outbox row in the same transaction, sent after commit.** Moved to phase 2: it
  needs Oban and a second resource.

## Consequences

- The transaction stays open while TigerBeetle answers, and Postgres sets the time under
  concurrency. A measurement on 2026-11-24 (one developer machine under load, TigerBeetle
  0.17.9 with one replica, Postgres 18.6, 100 concurrent single creates with one Transfer
  each) gave 32 to 33 ms for the creates without TigerBeetle, 35 ms with the change at a
  pool size of 50, and 47 ms at a pool size of 10. The same 100 calls to TigerBeetle alone
  took 2.1 ms.
- Accounts are created the same way. An Account left after a rollback is an unreferenced
  Account, which is normal.
- The implementer must store the Transfer ids where a retry can find them, because the
  rolled-back row cannot hold them (ADR 0004).

## Two more triggers of the gap (2026-11-28)

The gap has two more triggers that are ordinary, not rare. Both are accepted as documented
gaps; the guide `documentation/creating-events.md` names them.

- **Several creates in one outer transaction.** `Ash.create` calls inside
  `Ash.transaction/3` or `Repo.transaction/2` share one database transaction. When a later
  call fails, every row rolls back, and the Transfers of the earlier calls stay.
- **A step after the Transfer change.** In one action, when a change or an `after_action`
  hook that runs after the Transfer change fails, the Transfer stays and the row rolls
  back.

The change cannot detect the first case: Ecto joins a nested transaction to the outer one,
and the test sandbox wraps every test in a transaction, so a check would refuse every test.
The guide says: for all-or-nothing, link the events in one record instead of wrapping
several creates in one transaction, and put the Transfer change last in the action.
Ash bulk actions, which have the same kind of trigger, are refused instead (ADR 0008).

## Update 2026-12-02: two settings that remove the rollback

The decision depends on the database transaction of the action: it is what rolls back the
row when TigerBeetle refuses an event. Two Ash settings remove that rollback. Their result
is the opposite of the gap above: the row stays, with no Transfer or no Account behind it.

- **`transaction? false` on the action.** Refused at compile time, for the Transfer change
  and the Account change, on create and update actions. No use needs it: to record a
  failure on a row, an application uses a second action or an `after_transaction` hook.
  No run-time guard exists for a call option of the same name. Ash 3.38.1 reads an
  internal option `transaction?` when it runs a create or an update
  (`lib/ash/actions/create/create.ex:577`, `lib/ash/actions/update/update.ex:716`), but
  the public calls do not let it through. Four forms are measured for a create, and a
  test holds each: Ash refuses the option on a call with a changeset
  (`Ash.create(changeset, transaction?: false)`), raises on a code interface function, and
  drops it on the changeset builder and on a call with parameters. For an update, the
  three forms with no code interface function are measured, with the same results. When a later Ash
  version lets the option through, that test fails, and a run-time guard is necessary.
  (Corrected on 2026-12-03: the probe of 2026-12-02 measured only the call with a
  changeset, and this text said "Ash refuses it".)
- **`rollback_on_error?: false` on the call.** Allowed and documented. Ash then commits and
  returns the error of the refused event (probe, Ash 3.38.1, 2026-12-02; a test holds it
  from 2026-12-03). It is an explicit choice of the caller and not a bad default, and its
  use cannot be foreseen. A refusal is also not possible: the change cannot see the option.
  The guide `documentation/creating-events.md` says what the caller gets.

## Update 2026-12-03: the hook in use

Ash bulk actions are refused since 2026-11-28 (ADR 0008), so no `after_batch` call exists.
The two changes call TigerBeetle in the `after_action` hook only.

## Update 2026-12-22: the general advice of Ash

Ash's guide "Multi-Step Actions" (ash 3.42.1, `documentation/topics/advanced/multi-step-actions.md`)
names `before_transaction` and `after_transaction` for work with external services, and
its third example calls a service in `before_transaction` so that the transaction stays
short. It names Reactor for compensation and Oban for durable work. The same example also
calls a service in `after_action`. This decision takes the `after_action` form on purpose:
only a call inside the transaction lets a refusal of TigerBeetle roll back the row, and the
cost is the open transaction above. The guide `documentation/creating-events.md` names the
advice, the reason, and the forms that change the cost or the gap.

## Update 2026-12-29: what is left of "a step after the Transfer change"

ADR 0019 states the rule that these gaps break: a row action leaves no hidden partial state.
The compile step now refuses a change of the action after the Transfer change
(also an `emit` in its default phase `:after_action`), and it warns for a resource-level change
that runs after the Transfer change of an action. So the second trigger of 2026-11-28 is
refused or warned about when it is a declared change. What is left are the `after_action` hooks
that are added at run time, which no compile check can see. A probe on Ash 3.43.1 (create
actions) gave the order, and a test holds it:

- Before the Transfer request, and safe: a hook that an earlier change adds in `change/3`, and a
  hook that the caller or a `before_action` hook adds with `prepend?: true`.
- After the Transfer request: a hook that a `before_action` hook adds (Ash runs the
  `before_action` hooks after all changes), a hook that the caller adds with
  `Ash.Changeset.after_action/2` after `for_create`, and a resource-level change (which also
  gets the compile warning). When it fails, the row rolls back and the Transfer stays. A
  `dynamic?: true` emit runs where the hook that calls it runs; from such a hook, its listener
  runs after the Transfer is stored.

The guide `documentation/creating-events.md` names these hooks and the two safe forms. A check
at run time is possible in principle: when the Transfer change's hook runs, the list of
`after_action` hooks is final. It is not built, because the hooks that Ash adds itself could
give false refusals; it is left for research before the first release.

`manage_relationship` without `bulk?: true` is the first trigger, several creates in one outer
transaction: it creates each related record with its own create inside the parent's
transaction (ADR 0008). A test holds it: when TigerBeetle refuses the Transfer of the second
record, the parent and both rows roll back, and the Transfer of the first record stays.
