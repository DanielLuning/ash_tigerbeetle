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

## Update 2026-12-09: each building block needs the extension

A change, a generic action (the short form and the long form) and the Account calculation
raise at run time when their resource does not list the extension, before any request.
The `tigerbeetle_*` aggregates and the short forms are entities of the extension, so they
cannot be written without it. Until this date only the changes raised; the module form of
a generic action or of the Account calculation ran on a resource without the extension,
with none of the checks that the extension does when the resource compiles. Then a wrong
argument type or a missing argument failed at run time with an unclear error, and the
Account calculation stayed filterable and sortable.

We chose one rule because it is simpler to explain, and because no resource needs the
unchecked path: since the same date a resource with no row change takes the extension
with any data layer, also none. The check reads the list of extensions of the resource
for each call (about 0.3 microseconds, measured).

A formula over the Account calculation is an Ash expression and no building block. A
resource without the extension can have one over the Account of a related resource; it
gets no compile warning there.

Not chosen: keep the unchecked path and document it.
