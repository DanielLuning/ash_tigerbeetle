# A bulk update is refused by Ash's atomic-query marker

The Account and Transfer changes implement `atomic/3`, so update and destroy actions keep
Ash's default `require_atomic? true`. In `atomic/3` they refuse with
`AshTigerBeetle.Error.BulkNotSupported` when the changeset's data is
`%Ash.Changeset.OriginalDataNotAvailable{reason: :atomic_query_update}`; otherwise they add
the same `after_action` hook as `change/3`. Decided on 2026-11-29, after probes against
Ash 3.38.1.

This is surprising because the changes read an Ash value that is not documented as a bulk
signal, and because the obvious signal does not work.

## The facts behind it

Probes (Ash 3.38.1, 2026-11-29):

- A single atomic `Ash.update` runs through `Ash.Actions.Update.Bulk.run`. Ash calls
  `change/3` and then `atomic/3`, both with `bulk?: false`; only the hooks of `atomic/3`
  run, and they see the updated row.
- `Ash.bulk_update` and `Ash.bulk_destroy` with an atomic strategy call only `atomic/3`,
  also with `bulk?: false`, and with the same changeset context as a single update. So the
  bulk refusal of ADR 0008, which checks `bulk?` in `change/3`, does not see them.
- In every bulk update and destroy probed (on a query, on a list of records, `atomic` and
  `atomic_batches`), `atomic/3` gets
  `%Ash.Changeset.OriginalDataNotAvailable{reason: :atomic_query_update}` as the data; a
  single update gets the loaded row. A single destroy does not call `atomic/3`.
- A non-atomic update loses changes: two concurrent "+5" updates whose value a change
  computes in Elixir from the row it read end at 5, not 10, and both succeed. With an
  `atomic_update` expression they end at 10. Ash refuses such a change on an atomic action.
- The ADR 0005 `before_transaction` hook makes a single update non-atomic (Ash allows only
  `after_action` and `after_transaction` hooks in an atomic update).

## Considered options

- **Non-atomic, explicit:** no `atomic/3`; the action must say `require_atomic? false`, and a
  bulk call streams and is refused by `bulk?`. First chosen, then rejected: it gives up
  Ash's protection against lost updates on every action that moves money.
- **Atomic, gap documented:** `atomic/3` without a refusal; bulk update and destroy would
  bring back the gap of ADR 0008. Rejected.
- **Ask Ash first:** stop the work on update actions and ask whether `bulk?` should be true
  in bulk atomic calls. Not chosen; it is a candidate for feedback to Ash instead.
- **Atomic, refuse by the marker.** Chosen.

## Consequences

- The tests pin every bulk path (`[:atomic]`, `[:atomic_batches]`, `[:stream]`, update and
  destroy) with no TigerBeetle call. An Ash release that changes the marker fails CI, and
  the decision opens again.
- The ADR 0005 hook is added on create actions only.
- Candidate for feedback to Ash (nothing sent): `context.bulk?` is `false` in a bulk atomic
  update or destroy.

## Update 2026-12-01: no destroy actions

By a decision of 2026-11-30 and 2026-12-01, the changes do not compile in a destroy action,
a soft destroy included: the ledger is immutable, and a destroy deletes the row that holds
the event ids. The probe facts above on bulk destroy stay true, but no destroy action can
hold the changes now. The tests pin the bulk update paths only; the bulk destroy test went
with the destroy action of the test resource.
