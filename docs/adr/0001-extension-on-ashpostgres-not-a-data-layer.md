# An extension on AshPostgres resources, not a data layer

The library is a Spark extension that adds TigerBeetle building blocks (types, changes,
generic actions, calculations, errors) to a resource whose data layer is AshPostgres. A
transformer error refuses every other data layer in phase 1. The limit to AshPostgres
dates from 2026-11-25. Since 2026-12-09 it applies to the actions that save a row and
create Accounts or Transfers in the same action (a create or update action with the
Transfer change or the Account change). A resource with no such action takes any data
layer, also none: its generic actions write no row, and its calculations and aggregates
read.

We chose this for two reasons. A first attempt made TigerBeetle a data layer, and it
fought Ash's per-record create path; that attempt was stopped, and its last decision was
to build an extension instead. And no data layer can roll back a TigerBeetle write: only a
resource whose own rows live in a store with default transactions can roll back its rows
when TigerBeetle rejects a Transfer. AshPostgres is the one layer that has transactions on
by default, row locks and an exact u128 `numeric` column.

## Considered Options

- **A TigerBeetle data layer as the entry point.** Rejected: the first attempt built it
  and stopped.
- **Every data layer from the start**, with a `before_action` path where there are no
  transactions. Deferred to phase 2, not rejected: phase 1 must work first.

## Consequences

- A user on SQLite, MySQL, ETS or Mnesia cannot use the changes in phase 1. The generic
  actions, the calculations and the aggregates take any data layer.
- Lifting the restriction later needs the non-transactional path and its gap (an orphan
  Transfer when the row write fails).
