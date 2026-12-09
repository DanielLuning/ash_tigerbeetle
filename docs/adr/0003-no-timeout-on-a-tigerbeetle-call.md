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

## Update 2026-12-09: the reads wait with no timeout too

The decision named the synchronous change. The reads use the same client: the Account
calculation, the aggregates over it and the read actions also wait for TigerBeetle's
answer with no timeout. While no replica answers, a read does not return and gives no
error.

The reason of the decision is a reason for writes: the outcome of a write that the caller
left is unknown, and the recovery is a re-send with the same ids. A read stores nothing,
so a read that stops after a time has no unknown outcome, and a timeout there is safe. The
rule still applies to reads for now, for two reasons. A timeout option is a feature with
open questions: the client cannot cancel a request, so a timeout frees the caller only,
and the request stays in the client until TigerBeetle answers. And one rule for each call
is simpler until those questions have an answer. A timeout option for reads is a subject
of research; it is not rejected.

The guide `documentation/reading.md` says that a read waits, and shows how an application
limits the wait of a caller with a task.
