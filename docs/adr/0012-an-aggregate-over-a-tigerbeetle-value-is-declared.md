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
  value still runs as SQL and fails.
- An Ash aggregate over a related resource that does not compile gets no warning, because
  the verifier cannot see the field.
