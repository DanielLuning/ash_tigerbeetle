# The wire form of a type is declared by plain functions, and an integer stays an integer

AshJsonApi and AshGraphql show the values of the extension to a client, and a TigerBeetle value is
often larger than an API can hold: a `timestamp` and `user_data_64` are u64, an amount is a u128,
a ledger is a u32. Decided on 2026-12-11.

- **Plain functions, no dependency.** Each type has the wire functions that it needs as plain
  functions: every type has `json_schema/1`, `graphql_type/1` and `graphql_input_type/1`, and the
  unsigned types (`Type.Amount`, `Type.Unsigned32`, `Type.Unsigned64`) also have
  `json_write_schema/1`, because a request can write them as a string. `Account` and `Transfer`
  have `graphql_type/1` and `graphql_input_type/1`; the result structs and `AccountBalance` are
  output only and have `graphql_type/1`. The packages call them by name. The extension
  does not use `AshJsonApi.Type`, `AshGraphql.Type` or any other module of the packages (the
  behaviours only name the callbacks), so an application that does not use a package pays
  nothing, and the extension builds without them.
- **The Elixir value stays an integer.** A u64 or a u128 is an Elixir integer in every API
  layer. AshJsonApi writes the value of a type as it is and has no hook for a type, so a u64 and
  an amount are JSON numbers in JSON:API. A string in the Elixir value would make every Elixir
  user pay for a limit of JavaScript clients (`last.timestamp + 1`, `DateTime.from_unix`). The
  limit is stated in the guide "JSON:API and GraphQL", with the ways around it. The extension
  wants a hook in AshJsonApi; when AshJsonApi has one, the types use it and no Elixir code changes. A plain-Ash
  repro showed that a type whose `dump_to_embedded/2` gives a string is still a number.
- **GraphQL is exact.** An id is `ID`, and an amount, a u64 and a u32 are `String` in both
  directions: a GraphQL `Int` is a signed 32-bit integer, which cannot hold a u32 above 2^31 - 1,
  and a `timestamp`.
- **Two types for the u32 and u64 fields.** `AshTigerBeetle.Type.Unsigned32` and `Unsigned64` are new types of
  the Ash integer, so a code that accepts `Ash.Type.Integer` accepts them. Input is an integer in
  range or a string of decimal digits, with the string checked before it is converted. The type
  checks its range itself: a new type applies its constraints only after `Ash.Type.init/2`. The
  types are for struct fields and action arguments; they have no column design.
- **The generated read actions use the new types** for the u32 and u64 arguments, so a client can
  send a `timestamp_min`. The check of an argument that an application declares accepts the plain
  integer type too.
- **A refused event is shown through the type of a result.** A generic action returns an
  `Error.CreateAccount` or `CreateTransfer` for an event that TigerBeetle refused, in the same
  list as the results. GraphQL reads the fields of the declared type from each entry, and failed
  the whole response when the `timestamp` was non-null. The `timestamp` of the two result structs
  allows `nil`, and their `status` has no list of values (the OpenAPI document then says `string`,
  which holds for a refused status). The Elixir contract does not change.
- **A lookup list allows nil items.** `lookup_accounts` and `lookup_transfers` give `nil` for an
  id that TigerBeetle does not know. AshGraphql makes the items of a list non-null unless the
  action says `nil_items?: true`, and then one missing id fails the whole response. The generated
  lookup actions declare it, and the docs of the hand-written form show it.
- **The Amount reads back its embedded form.** The round-trip test of the structs found that
  `dump_to_embedded/2` gave a string and `cast_stored/2` and `cast_from_embedded/2` refused it.
- **Not solved here.** Absinthe cannot map a name with an underscore before a digit
  (`user_data_64`; absinthe issue 601), so the schema lists `userData64` and the default adapter
  does not take it. The extension cannot rename a TigerBeetle field. The guide shows the
  `argument_names` of AshGraphql and an adapter, and the tests run both.

The tests send each request through the real router and the real schema, with a ledger above
2^31 and values above 2^53.
