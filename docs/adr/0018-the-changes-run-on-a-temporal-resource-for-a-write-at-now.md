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
- **The check reads the private context of Ash.** Ash pins a write with no `as_of` to now and
  keeps the instant as `temporal_recorded_at`; a write with its own `as_of` has none, or a
  different one. Ash has no public way to tell the two apart. The tests of the temporal
  resource fail when an Ash release changes this. An explicit `as_of: :now` is refused too.
- **No import of earlier events.** TigerBeetle can store an event with a time of the past only
  with the `imported` flag, and only after every event that it already holds. That does not
  fit a back-dated write of one row.
- **The generic actions and the calculations ignore `as_of`.** Ash does not check them for
  temporal safety. The Account calculation gives the balance of now on a read as of another
  time.
