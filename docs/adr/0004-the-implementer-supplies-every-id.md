# The implementer supplies every id

Every Account id and Transfer id is a required field with an explicit source (an argument,
an attribute, a constant or a function), like every other TigerBeetle field. The extension
never generates or derives an id on its own. It offers `AshTigerBeetle.ID.generate/0`, which
wraps `TigerBeetlex.ID.generate/0`, for the implementer to call explicitly. Decided on
2026-11-25.

We chose this because the id is TigerBeetle's idempotency key: a safe retry needs the same id
again, and only the implementer knows where it is stored (a UUIDv7 primary key, an argument,
a request record). An id the extension made up inside the action would be lost with a
rolled-back row (ADR 0002), so a retry would create a second Transfer.

## Consequences

- Every Account and Transfer specification names an id source; the id has no default.
- Guides show how to store the id before the send and how to use a UUIDv7 primary key as
  the id.
