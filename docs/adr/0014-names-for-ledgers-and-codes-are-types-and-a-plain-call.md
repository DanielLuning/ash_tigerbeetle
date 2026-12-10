# Names for ledgers and codes are types and a plain call

A ledger is a u32 and a code is a u16, and their meaning lives in the application: ledger 1
is euros, code 7 is a deposit. The extension helps the implementer to write the name and not
the integer, so a typo does not compile and an action reads clearly. Decided on 2026-12-10.

- **The types.** The application makes one module for each kind with
  `use AshTigerBeetle.Type.Ledger`, `AccountCode` or `TransferCode`, and
  `values: [eur: 1, usd: 2]`. The module is a full Ash type on the model of `Ecto.Enum`: the
  database holds the integer, Ash holds the name, and an integer with no name stays an
  integer. The macro refuses duplicate names and integers, 0, an integer out of range, a name
  that looks like an integer (`:"77"`), and `nil`, `true` and `false` as names.
- **A name in a change is a call.** The implementer writes `ledger: MyApp.Ledger.integer!(:eur)`
  in the spec. The call runs when the resource compiles. A name that does not exist raises
  with the list of the names, so the build stops. The plan holds the integer. A call in the
  module body of a resource is a compile-time dependency, so the resource compiles again when
  the integers of the type change. The extension adds no step for this.
- **An attribute or an argument with a name type is a source.** `{:attribute, :ledger}` works
  when the attribute has the ledger type: the extension asks the type for the integer when the
  action runs. The compile step checks the kind. A type of Account codes as the source of
  `ledger`, or a type of Transfer codes as the `code` of an Account, is a compile error: one
  integer means two things in the two fields, and no range check can see the mistake.
- **A name written as an atom is refused** (`ledger: :eur`), and the message shows the call.
- **Reads give integers.** A record and a read action keep the integer of TigerBeetle. The
  application turns an integer into a name with `MyApp.Ledger.from_integer/1` when it wants
  one.
- **The tests found two facts.** `AshJsonApi` checks a request body against the schema of the
  type before the type sees the value, so the schema lists the string of an integer as a third
  alternative. An `Ash.Type.Enum` with overrides fails: one integer with no name makes a whole
  GraphQL query raise, and an atomic update with an expression sends `lower(bigint)` to
  Postgres. So the types are full Ash types.

We chose this because the application can do the rest in one line, and the extension would
only add state. The compile-time call checks the name and keeps the integer fresh with
the tools of the compiler, and a name type works in an attribute, a JSON:API body and a
GraphQL input without more code.

## Considered options

- **The type in the app config, and names as atoms** (`ledger: :eur`). The extension built
  it and measured it. Three types of the library read the type from the app config each time
  they cast a value, a transformer turned each atom into its integer and added the
  compile-time dependency itself, and a read returned names. Rejected: the config is global
  state, a read changes silently (with `eur: 1` in the config, `account.ledger == 1` becomes
  false), the tests of the records cannot run in parallel, and it is about 700 lines more for
  a shorter spelling of what one call already gives. The read cost was not the reason: it was
  0.07 microseconds for each record.
- **One function for each name** (`Ledger.eur()`). Rejected: the macro would have to refuse a
  name that clashes with its own functions (`kind`, `names`), and the message for a missing
  name is "undefined function", not the list of the names.
- **A Mix task that makes the type module** (`mix ash_tigerbeetle.gen.type`). Rejected: it
  writes a module of three lines and one line of config.
- **A `money:` option on a calculation.** Rejected: the extension has no balance calculation.
  The application writes its own calculation and calls `AshTigerBeetle.Amount.to_money/3`.

## Consequences

- A result record shows an integer. An application that wants names in an API writes an
  attribute or a calculation with the name type.
- The list argument of typed records (`AshTigerBeetle.Account`, `AshTigerBeetle.Transfer`)
  takes integers for `ledger` and `code`. The caller writes `MyApp.Ledger.integer!(:eur)` where
  it builds the record.
- A function source that returns a name is refused at run time, with the call in the message.
- The names can come back as result values later. Adding them breaks no code, and removing
  them would.
