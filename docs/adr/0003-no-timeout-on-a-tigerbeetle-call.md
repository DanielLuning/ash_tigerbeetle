# No timeout on a TigerBeetle call

The synchronous change waits for TigerBeetle's answer with no timeout, as every TigerBeetle
client does: the TigerBeetle docs say a client never times out, has no retry limit and
reports no network errors (reference/sessions, retries). Recovery after a caller that was
stopped is a re-send of the same events with the same ids, which returns `exists` for what
was already created (coding/reliable-transaction-submission). Decided on 2026-11-24.

This is surprising because the call runs inside a database transaction (ADR 0002), and a
reader will expect a timeout there.

## Consequences

- Ids must exist and be stored before the send (ADR 0004).
