# The changes run on a temporal resource, for a write at now only

Ash runs a change on a temporal resource only when the change declares `temporal_safe?/1`,
and its rule for that is: the change must not have side effects that assume the present.
Both changes of the extension write to TigerBeetle, and TigerBeetle stores each event at the
time of its cluster, when the request arrives. Decided on 2026-12-15.

- **Both changes declare `true`, and refuse a write with an `as_of` of its own.** A write with
  no `as_of` gets the time of now from Ash, so the row and its events have the same time, to
  within the duration of the request: that write meets the rule. A write as of another
  instant, or over a period, gets `AshTigerBeetle.Error.DatedWrite` before any request, and
  the row rolls back. The alternatives were: `true` with only a text in the guide, which lets
  a back-dated row and its events disagree with no warning; and `false`, which keeps every
  temporal resource away from the changes, also for a write at now.
- **Two checks.** The change checks when it builds the changeset, so a refused write does not
  write the row, and again in its `after_action` hook, where the `as_of` is final: a caller
  can set it after Ash built the changeset.
- **A write at now: pinned by Ash, or at most 5 seconds old.** Ash pins a write with no
  `as_of` to now and keeps the instant as `temporal_recorded_at` in its private context; Ash
  has no public way to tell that write from a write with its own `as_of`, so the check reads
  it, and the tests of the temporal resource fail when an Ash release changes this. A write
  nested in an action at now gets the instant of that action as its `as_of`, with no pinned
  instant, so the private value alone refused it. The check therefore also accepts an `as_of`
  at most 5 seconds before now, and `as_of: :now`. A deliberate back-dated write is days or
  months old; one back-dated on purpose by less than 5 seconds gives a row and events at most
  5 seconds apart, which changes no amount and no balance. The alternative was the strict
  check, which refuses a nested write at now.
- **No import of earlier events.** TigerBeetle can store an event with a time of the past only
  with the `imported` flag, and only after every event that it already holds. That does not
  fit a back-dated write of one row.
- **`DatedWrite` implements no protocol of AshJsonApi, AshGraphql or AshPhoenix.** A client of
  these packages does not set `as_of`: the write comes from the application's code, as for
  `BulkNotSupported`.
- **The generic actions and the calculations ignore `as_of`.** Ash does not check them for
  temporal safety. The Account calculation gives the balance of now on a read as of another
  time.
