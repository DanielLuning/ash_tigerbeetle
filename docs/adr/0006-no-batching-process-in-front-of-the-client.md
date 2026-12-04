# No batching process in front of the TigerBeetle client

Phase 1 has no batching process of its own in front of the tigerbeetlex client. The first
plan for this library proposed one: collect calls in a short window, send up to 8189 events,
apply backpressure. The extension's client module calls tigerbeetlex directly instead. Two
things give the batching: one Ash batch = one request, and `tb_client`, which already
merges pending calls of the same operation while one request is in flight, with results
and linked chains kept for each call (TigerBeetle source,
`src/clients/c/tb_client/context.zig`, function `packet_enqueue`). Decided on 2026-11-26.

This is surprising because the TigerBeetle docs say to batch at the API layer, and the
sketch planned a batcher as the first build step.

## Considered options

- **A front batcher with a time window.** Rejected for phase 1:
  - It does what `tb_client` already does, but with a window: `tb_client` merges with no
    wait, so it adds no latency at low load, and its batches grow under load.
  - The window adds wait time inside the Postgres transaction (ADR 0002), which also holds
    a pool connection. A measurement on 2026-11-24 (one developer machine under load, 100
    concurrent single creates) gave 47 ms with the synchronous change at a pool size of 10
    against 32 to 33 ms without TigerBeetle; TigerBeetle alone took 2.1 ms for the same
    100 calls.
  - A batcher of its own must split at the request limit, keep chain boundaries between
    callers and split the results again. Phase 1 excludes that kind of hidden work: the
    extension sends what the action gives it, and does not split it.
- **Measure first.** Not done: from Elixir a measurement shows only end-to-end time, not
  the merged request sizes, and the measurement above showed that Postgres sets that time.

## Consequences

- The benchmark harness reports concurrent single actions with and without TigerBeetle.
  If TigerBeetle's added cost there becomes large, the question opens again.
- Every call goes through the extension's client module, so a later batcher fits there with
  no API change.
- The merge works only inside one client, so the app has one shared client.

## Update 2026-12-03: one action call is one request

Ash bulk actions are refused since 2026-11-28 (ADR 0008), so no Ash batch reaches the
changes. The first source of batching is now this: one action call is one request, with
all the events of that call. The second source, the merge in `tb_client`, is as described.
A measurement of that merge is in ADR 0008.

## Update 2026-12-04: a long call is split at a configured size

ADR 0011 changes one point of this record. The extension now splits a lookup, and the list
of a generic create action, into requests of at most `request_events_max` events, and never
cuts a linked chain. A row action is still one request. There is still no batching process
with a time window, and the merge in `tb_client` is as described.
