# Requests are split at a configured size

The extension splits a long call into requests of a size that the application configures:
`config :ash_tigerbeetle, request_events_max: 8189`. The default is 8189, the limit of a
replica in TigerBeetle's default configuration. Decided on 2026-12-04.

- A lookup with more ids than the value is sent as several requests, one after another, and
  the results are joined in the order of the ids.
- The generic create actions (`CreateTransfers`, `CreateAccounts`) split their list into
  requests of at most the value. A linked chain is never cut: TigerBeetle stores a chain
  all or nothing only inside one request. A chain longer than the value is an input error
  before any request.
- A row action sends its events in one request, because they are one linked chain or the
  events of one row. More events than the value is an input error before any request.
- The value counts events of 128 bytes. A lookup id is 16 bytes, and the reply holds one
  record of 128 bytes for each id. Measured with TigerBeetle 0.17.9 and again with 0.18.1 on
  2026-12-16: a replica in the default configuration takes 8189 ids in one lookup (8190 get
  `too_much_data`), and a replica with `--development` takes 2031. So the value of each replica (8189 and 253) is safe for its
  lookups too. There is one value and no formula for each operation. A facts test holds the
  default configuration since 2026-12-29 (8189 ids in one lookup, 8189 Accounts in one create);
  it starts a replica of its own, is excluded from the default run, and CI runs it in a step
  of its own (`mix test --only default_replica`).
- A value above the limit of the replica gets `too_much_data`. That is a configuration
  error: the extension does not try again with a smaller request.

This changes ADR 0006, which said that the extension sends what the action gives it and
does not split it. ADR 0006 still holds for its main point: there is no batching process
with a time window in front of the client, and `tb_client` merges concurrent calls.

We chose this because the replica sets the limit, the client learns it when it connects,
and neither `tb_client` nor tigerbeetlex gives it to the application. Without a split, a
read of more records than the limit fails, and a user must split each list by hand at the
limit of the smallest replica. The maintainer's rule: assume that the system is configured
with the correct size, and treat `too_much_data` as a configuration error.

## Considered options

- **No split; `too_much_data` for a call over the limit.** Rejected: a read that loads a
  balance for more records than the limit fails, and the user must page every read.
- **A split only after `too_much_data`, in halves.** Rejected: it costs a wasted request
  and hides a configuration error.
- **One value for each operation, or a formula from the size in bytes.** Rejected: one
  value is simpler to set, and it is always safe for lookups.

## Consequences

- The chunks of one call go one after another: the client has one request in flight for
  each session, so sending them at the same time gives no gain.
- A chunk that fails as a whole after an earlier chunk was stored gives `{:error, _}` for
  the action. The outcome is then unknown, and a retry with the same ids is safe: a stored
  event answers `exists`.
- A replica started with `--development` (the dev cluster of this library) takes 253
  events in one request. Its config sets `request_events_max: 253`.
- The lookup that settles a chain answered with `exists` (ADR 0007) is split at the same
  value.
- When tigerbeetlex gives the limit to the application, the setting can become a default
  from the replica, with no change to the split.
