# Ash bulk actions are refused until researched

The Account change and the Transfer change refuse every Ash bulk action. When the change
context has `bulk?: true`, each change adds `AshTigerBeetle.Error.BulkNotSupported` to the
changeset, before any TigerBeetle request. The first plan had a bulk path with one
TigerBeetle request for each Ash batch. That path is deferred until it is researched.
Decided on 2026-11-28. The maintainer's words: "I think we should defer support of bulk
until later, so first we block bulk. then we will research this and figure out what we
safely and practically can support."

## The fact behind it

Ash 3.38.1 bulk create defaults to `transaction: :batch` and `rollback_on_error?: true`. An
error for one record rolls back the rows of the whole batch (`update/bulk.ex`,
`handle_after_batch_results`, used by bulk create). TigerBeetle cannot undo an event. So
when TigerBeetle refuses one record's Transfer, the other records' Transfers stay stored
while their rows roll back. The application gets an error and is not told which Transfers
are stored. With `rollback_on_error?: false`, the refused record's row commits without its
Transfer.

This gap existed before the refusal: `Ash.bulk_create` calls `change/3` for each changeset
(`create/bulk.ex:2106`), so each record made its own request inside the batch
transaction. The trigger is ordinary (one customer with `exceeds_credits` in a batch),
not rare like the failed commit of ADR 0002.

A change cannot see the bulk options: `Ash.Resource.Change.Context` holds `actor`,
`tenant`, `authorize?`, `tracer`, `bulk?` and `source_context`. It can see `bulk?`, so it
can refuse. The refusal happens when the changeset is built, before any `after_action`
hook, so no record of the batch reaches TigerBeetle.

## Considered options

- **Document the gap, like ADR 0002.** Rejected: an ordinary refusal must not leave stored
  Transfers that the application cannot see.
- **An option that links all events of one Ash batch.** Not chosen now: it is a mode that
  combines records into one chain, against the rule of this library that the plain, visible
  form comes first, and its rollback behaviour depends on the Ash bulk options, which the
  change cannot see. The research may come back to it.
- **Refuse bulk, research later.** Chosen.

## Consequences

- For throughput, the application runs single `Ash.create` calls concurrently. `tb_client`
  merges calls that wait at the same time. Each call holds a pool connection while it
  waits (ADR 0002), so the pool size limits the merge. The effect of the pool size on the
  merge was not measured at the time of this decision; the update of 2026-11-29 below gives
  the measurement.
- For all-or-nothing, the application creates the events in one record (a list argument)
  and sets `linked` on every event except the last.
- Ash runs a code interface called with a list of inputs as a bulk create. This is refused
  too, even for one input: the change cannot see the batch size.
- **Corrected 2026-11-30 (Ash 3.38.1):** `manage_relationship` uses a bulk create only
  with its option `bulk?: true` (default `false`;
  `deps/ash/lib/ash/changeset/changeset.ex:6042-6050`,
  `deps/ash/lib/ash/actions/managed_relationships.ex:879-892`). Without it, each new related
  record and each join record is its own `Ash.create`, which the refusal does not hit (code
  reading, not probed).
- The generic actions (`AshTigerBeetle.Actions.CreateTransfers`, `CreateAccounts`) write no
  row, so the gap does not apply to them; they send a list in one request (since
  2026-12-04, in requests of at most `request_events_max` events, ADR 0011).
- The block also applies to bulk update and bulk destroy, from the time the changes support
  update and destroy actions. That work built it through the atomic-query marker
  ([ADR 0009](0009-a-bulk-update-is-refused-by-ashs-atomic-query-marker.md)), because Ash
  calls `atomic/3` with `bulk?: false` in a bulk update or destroy.
- The guide for the batch size (records x Transfers) and the guide for a nested bulk
  create are deferred with the bulk path.

## Update 2026-11-29: the pool size limits the merge

A benchmark run on 2026-11-29 measured the first consequence above. It ran 100 concurrent
single creates with one Transfer each, and read the request sizes from the Transfer
timestamps (TigerBeetle gives the events of one request timestamps that are 1 ns apart).

| Pool size | Largest request | Requests | Added cost of TigerBeetle for each round |
|---|---|---|---|
| 10 | 9 events | about 550 for 2600 events | 13 to 16 ms |
| 50 | 49 events | about 174 | not recorded |
| 100 | 86 to 95 events | about 145 | 2 to 3 ms |

The pool limits the merge at about the pool size minus 1. An application that needs
throughput from concurrent single creates sets the pool size for it.

## Update 2026-12-03: templates in the options of a change

One fact for the research into a bulk path. In a bulk create, Ash fills the templates in
the options of a change one time for the whole Ash batch only when the options hold no
`arg/1` and no `context/1` (Ash 3.38.1, `lib/ash/actions/create/bulk.ex:458`,
`pre_template`). With one of these two templates, Ash runs the change one time for each
record (measured with Ash 3.38.0), so one Ash batch is no longer one TigerBeetle request.

Until 2026-12-03 a compile warning said this for every template in a field source. The
warning is removed, because each bulk action is refused and the reason could not occur.
As the source of a field, `arg/1` and `tenant/0` are now compile errors for other reasons,
and `actor/1` and `context/1` compile with no warning.

Decided on 2026-12-03 for `context/1`: it stays a source of a field, with no warning. A
refusal and a warning were considered. Its other form is a function that reads
`changeset.context`, which is the general escape hatch and not an exact second form, and
a warning would name a reason that cannot occur while each bulk action is refused. The
research into a bulk path decides again. One way with no break for applications, not
verified: the bulk path keeps the refusal for an action whose fields use `context/1`.

## Update 2026-12-22: a signal listener

Ash runs a create, update or destroy listener of a signal (`signals_in`) as a bulk action
(`Ash.Signals.run_listener/3`, Ash 3.42.1): `Ash.bulk_create`, or `Ash.bulk_update` and
`Ash.bulk_destroy` with the strategies `[:atomic, :atomic_batches, :stream]`. The inline
delivery calls that function, and Ash documents it as the function that a delivery which
runs listeners later calls (read in the source; only the inline delivery was run). So the
refusal makes every emit fail when the action
of a listener holds the Account change or the Transfer change (measured on Postgres for a
create listener with each change and for an update listener with the Transfer change; the
refusal came before any request, and the emitter rolled back).

A listener that fails at each emit is a fault of the resource, so the compile step now
refuses it: an action with a change of the extension cannot be the action of a listener,
whatever the delivery of the listener is.
The message names the listener and the fix, a generic action listener, which runs with
`Ash.run_action` and can call the row action with `Ash.create` or `Ash.update`, or send the
events with a generic create action. When the bulk path is researched, the check is
decided again.

## Update 2026-12-29: `manage_relationship` probed

The correction of 2026-11-30 was code reading. A probe on Ash 3.43.1 confirmed it, and a test
holds it. Without `bulk?: true`, `manage_relationship` creates each related record with its own
create, so each one sends its own request and is not refused. With `bulk?: true`, it uses a bulk
create: both changes refuse it, and nothing is stored. The line numbers of 2026-11-30 refer to
Ash 3.38.1; in 3.43.1 the option is declared in `lib/ash/changeset/changeset.ex` and read in
`can_bulk_create?/2` of `lib/ash/actions/managed_relationships.ex`. The creates of the default
form share the parent's transaction, so they are the trigger "several creates in one outer
transaction" of ADR 0002: a test holds that a refusal of a later record leaves the Transfer of
an earlier one.
