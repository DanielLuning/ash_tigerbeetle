# An aggregate over a TigerBeetle value is declared

An aggregate that reads a value from TigerBeetle is declared with an entity of the
extension in Ash's `aggregates` section: `tigerbeetle_count`, `tigerbeetle_sum`,
`tigerbeetle_min`, `tigerbeetle_max`, `tigerbeetle_avg`, `tigerbeetle_exists`,
`tigerbeetle_first` or `tigerbeetle_list`. The extension does not find such an aggregate
by itself. Decided on 2026-12-07.

- An Ash aggregate runs as SQL, and the database does not have a value that comes from
  TigerBeetle, so the load fails with an unclear error.
- Each entity takes the arguments and options of the Ash kind. `sum`, `min`, `max`, `first`
  and `list` also take `type`, the type of the field that they read. `count`, `exists` and
  `avg` have a type that does not depend on the field.
- A transformer changes each declaration into a calculation with the same name. The
  calculation loads the related rows (one lookup for all rows of a read), applies the
  filter and the sort in memory, and computes the value as Ash computes the aggregate. It
  applies the read policies of the related resource unless the declaration has
  `authorize? false`, as an Ash aggregate does.
- A verifier runs when every resource is compiled. It warns about an Ash aggregate, or an
  inline aggregate in a formula, that reads a value from TigerBeetle, and names the entity
  to use. It warns about a declaration that reads no value from TigerBeetle, and about a
  `type` that is not the type of the field.

We chose this because the declaration alone decides the behaviour. The transformer does
not look at the related resource, so the result does not depend on the order in which the
compiler compiles the resources, and it does not go stale after an incremental compile.
The cost is that the application must know which values come from TigerBeetle and must
write the type. The verifier tells the application each time it forgets.

## Considered options

- **The transformer finds each Ash aggregate over a TigerBeetle value and changes it.**
  Rejected: to see the related resource, the transformer must wait for it to compile.
  `Code.ensure_compiled!/1` works in one direction, but two resources with an aggregate
  over each other stop the compile with a deadlock. `Code.ensure_compiled/1` can give up
  while no cycle exists, so the result depends on timing. Neither wait records a compile
  dependency, so a change to the related resource does not recompile the resource with
  the aggregate, and its decision goes stale.
- **A preparation that changes the aggregates of each query at run time.** Rejected: a
  preparation does not see the aggregates that a code interface with `load:`, a `for_read`
  followed by `load`, or a formula over the aggregate asks for.
- **A warning only.** Rejected: the application then cannot use an aggregate over a
  TigerBeetle value at all.
- **One entity with the kind as an argument (`tigerbeetle_aggregate :sum, ...`).**
  Rejected: the options differ for each kind, so the schema must accept every option, and
  the transformer must check them.
- **A section of the extension with Ash's kind names.** Rejected: the aggregates of one
  resource sit in two blocks, and a line in the section looks exactly like an Ash
  aggregate.

## Consequences

- Each load reads every related row into memory and looks up its Account. The cost grows
  with the number of related rows. A lookup with more ids than the configured request size
  is split (ADR 0011), so a large relationship is slow, but it does not fail.
- No data layer has the value, so a filter or a sort by a declaration is refused with a
  clear error.
- An aggregate that a query adds at run time (`Ash.Query.aggregate/5`) over a TigerBeetle
  value still runs as SQL and fails. It fails while the data layer builds the SQL, before any
  query is sent: the extension's calculations have no SQL expression (on Ash 3.43.1,
  `Ash.Error.Unknown` that names `expression/2`; a test holds it).
- An Ash aggregate over a related resource that does not compile gets no warning, because
  the verifier cannot see the field.

## Update 2026-12-10: an aggregate over a value that the actor cannot see

The related rows are read with the field policies of their resource, so a field that the
actor cannot see is an `Ash.ForbiddenField` in the row. The first version of the aggregate
computed over it: `tigerbeetle_sum` raised `ArithmeticError`, `min`, `max` and `first`
returned the struct by accident, `list` held it, and a filter with `>` over the field gave a
wrong answer with no error (a struct is above every number in term order).

- **Hidden.** When a value that the aggregate reads is forbidden in any row of a parent (the
  field, a field of the filter or of the sort, or a field of a join filter), the aggregate of
  that parent is `%Ash.ForbiddenField{type: :calculation}`. For these values there is no
  crash, no wrong value and no leak, and the rest of the read works. One rule holds for every
  kind. A row that the `filter` drops still hides the aggregate, because the check runs before
  the filter. The limits are in the list of consequences below. An
  Ash `count` of rows runs as SQL and shows its number: the read policies decide which rows
  count.
- **Ash computes its own aggregates over the real values.** Ash authorises the related rows of
  an aggregate but not the field that it aggregates, so an aggregate over a Postgres column
  shows the value to an actor that may not see the field. The in-memory path cannot copy that: the row holds `ForbiddenField` with a
  `nil` `original_value`, and the real value would need a second read of the related rows
  with `authorize? false`. Considered and not built: that second read (about twice the
  queries), and an error for the read. An application that needs the number for every actor
  declares the aggregate with `authorize? false`, which turns the read policies of the related
  resource off too, and protects it with a field policy on the aggregate.
- **A formula is not protected.** Ash does not authorise what a calculation reads, so a formula
  over a field with a field policy shows the value unless the formula has a field policy of its
  own. This is Ash's rule for any calculation, and the policies guide says it.
- A hidden value is a marker in the result, and Ash applies its own hiding after a calculation
  has run. So a formula or an aggregate over a hidden aggregate gets the marker as an input,
  and Ash evaluates it to `nil` (`expr(total + 1)` is `nil`, and an aggregate over that formula
  is `nil`; with `default: 0` it is 0). Give each formula over an aggregate a field policy of
  its own.
- The check sees the fields of the related rows. A field that a `filter` reaches through a
  relationship path (`expr(holder.name == "x")`), `exists/2` or `parent/1` is read by Ash over
  the real value, so the result of such a filter is computed over a field that the actor
  cannot see. Ash does the same for its own aggregates.

## Update 2026-12-10: Ash can lose the nested rows of an aggregate

The aggregate calculation reads the related rows that Ash loaded before it ran. Two aggregates
of one record that go through the same first relationship step can have their loads merged by
Ash, and the merge can drop the nested rows of one of them. The case: `merge_deep_total` sums the
credits of the wallets through the holders, and `merge_inner_total` sums an aggregate of the
holders, which needs the wallets of each holder as its own dependency (Ash hides a dependency
after use). When the holders have an authorizer, the load of the holders has no nested load, the
relationship `wallets` holds `nil`, and the first version of the calculation took `nil` for no
rows: the aggregate was `nil`, a wrong number with no error. Which of the two aggregates was hit
depended on the order of the atoms in the VM, so the same code could give another number after a
restart. It happened on Ash 3.38.1 and 3.40.1. A plain load of the holders with the aggregate was
not affected, and a plain-Ash reproduction with module calculations did not fail.

- **Check and repair.** Before it computes, the calculation checks that each step of the path is
  loaded, and that the fields that it reads are loaded on the rows (a to-many step with `nil` is not
  loaded; zero rows is `[]`). It loads what is missing for the records that lack it, with a load
  of its own that has the actor, the tenant and the authorisation of the calculation and the same
  query as `load/3`. The usual case costs one walk over the rows (no difference for 50,000 related
  rows under one parent; about 0.1 microseconds more for each parent when there are 50,000
  parents). In the case of the defect there is one more read.
- **An error, not zero rows.** When the rows are still missing after the load, the calculation
  returns an error that names the aggregate and the path.
- **Not chosen:** a load of its own for every aggregate (it loses the shared load that Ash gives
  when nothing is authorised, and changes the number of lookups), and waiting for Ash to fix the
  merge.

## Update 2026-12-28: an aggregate with `multitenancy :bypass`

A `tigerbeetle_*` aggregate takes Ash's option `multitenancy :bypass`: it reads the related rows of
every tenant, as Ash's own aggregate does.

- **A load of its own.** A bypass aggregate asks `load/3` for no load and reads its rows itself,
  with the actor, the tenant and the authorisation of the calculation, so the read policies of the
  related resource apply. Ash merges the loads of one relationship into one, so a shared load
  cannot read every tenant for one aggregate and one tenant for another. This is the load of its
  own that the update of 2026-12-10 did not choose for every aggregate; it is chosen here only for
  a bypass aggregate, and costs one read of the related rows for each such aggregate.
- **The `:context` strategy is refused.** Ash refuses `multitenancy :bypass` on its own aggregate
  when the resource or a resource on the path has the `:context` strategy, because the tenant of
  such a resource is a schema and one read cannot reach every schema. The aggregate gives the same
  refusal, with Ash's error (`Ash.Error.Query.InvalidQuery`).
- **The tenant check.** The decision record on the tenant check says how the Account calculation
  of the related resource treats the read of every tenant.
