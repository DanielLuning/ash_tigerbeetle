# JSON:API and GraphQL

A TigerBeetle value is often larger than an API can hold: a `timestamp` is a u64, an amount is a
u128, and an id is a u128. This guide shows how each type of the extension appears in AshJsonApi
and in AshGraphql, which limits remain, and what to do about them.

The extension depends on neither package. Each type has plain functions that the packages call
by name (`json_schema/1`, `json_write_schema/1`, `graphql_type/1` and `graphql_input_type/1`).
An application without AshJsonApi or AshGraphql loads none of them.

## Two limits, before the details

* **JSON:API: a JavaScript client rounds a `timestamp`.** A u64 and a u128 are JSON numbers, and
  JavaScript is exact only up to 9007199254740991. See "A JavaScript client reads a large number
  with a rounding error".
* **GraphQL: three field names need a workaround.** Absinthe lists `user_data_32`, `user_data_64`
  and `user_data_128` of `Account` and `Transfer` as `userData32`, `userData64` and `userData128`,
  and its default adapter refuses those names in a query and in an input (the error is
  "Unknown field"). The snake case names work, but a tool that reads the schema (GraphiQL, a
  code generator) sends the listed names. A small adapter fixes this and changes no other name.
  See "GraphQL names with a digit". An app that uses `user_data_128` as the link to its own
  records needs the adapter or the snake case name.

## The forms

| Type | In Elixir | JSON:API | GraphQL |
| --- | --- | --- | --- |
| `AshTigerBeetle.Type.ID` | a UUID string | a string | `ID` |
| `AshTigerBeetle.Type.Amount` (u128) | an integer | a number | `String` |
| `AshTigerBeetle.Type.Unsigned64` (`timestamp`, `user_data_64`) | an integer | a number | `String` |
| `AshTigerBeetle.Type.Unsigned32` (`ledger`, `user_data_32`, `timeout`) | an integer | a number | `String` |
| `code` (a u16) | an integer | a number | `Int` |

An input takes more than an output. JSON:API takes a number or a string of decimal digits for an
amount, a u64 or a u32. GraphQL takes a string. An id is a string in both APIs: the schema
refuses a JSON number, because a client rounds it.

A GraphQL `Int` is a signed 32-bit integer, so it cannot hold a u32 above 2^31 - 1, and a ledger is
often above that. This is why a u32 is a string in GraphQL.

The typed structs `AshTigerBeetle.Account`, `Transfer`, `AccountBalance`, `CreateAccountResult` and
`CreateTransferResult` are GraphQL object types with the names `TigerBeetleAccount`,
`TigerBeetleTransfer`, `TigerBeetleAccountBalance`, `TigerBeetleCreateAccountResult` and
`TigerBeetleCreateTransferResult`. `Account` and `Transfer` also have the input types
`TigerBeetleAccountInput` and `TigerBeetleTransferInput`. A type of the schema has one definition,
also when several resources use it.

## A JavaScript client reads a large number with a rounding error

AshJsonApi writes the Elixir value as it is, and `Jason` writes an integer as a JSON number.
AshJsonApi has no hook for a type to change that. So a u64 or a u128 is a JSON number in JSON:API,
and the extension keeps the value an integer in Elixir, as for AshPostgres.

A JavaScript client reads each JSON number as a 64-bit float, which is exact up to
9007199254740991 (2^53 - 1). A `timestamp` is in nanoseconds since 1970, about 1.8e18, which is 200
times that limit. **A JavaScript client rounds every `timestamp` that it reads from JSON:API.** It
also rounds an amount above the limit. A client in Python or Elixir is not affected. A client that
sends the last `timestamp` + 1 as `timestamp_min` to read the next page gets a wrong page, with a
rounded value.

Do one of these:

* Use GraphQL, where each of these values is a string.
* Read the body of the response with a JSON parser that keeps big numbers exact (for example a
  parser that returns `BigInt`), and keep the `timestamp` as a string or a `BigInt`.
* For an amount of your own attribute, add a calculation with the digits as a string, and read
  that field next to the number:

  ```elixir
  calculations do
    calculate :deposit_text, :string, fn records, _context ->
                Enum.map(records, &Integer.to_string(&1.deposit))
              end,
              public?: true
  end
  ```

  This does not help for a field inside a struct of the extension (`timestamp` of an Account,
  for example). Use the parser for those.

The OpenAPI document of AshJsonApi says `integer` for a read and, for a write, a number or a string
of digits. A client that is generated from the document reads a `timestamp` as a number, so it has
the same limit.

## A refused event is in the same list

The generic actions `create_accounts` and `create_transfers` return one entry for each event. An
event that TigerBeetle did not create is an `AshTigerBeetle.Error.CreateAccount` or
`CreateTransfer` in Elixir. An API shows it through the type of a result, with its `id` and its
`status` (the TigerBeetle status, for example `credit_account_not_found`), and no `timestamp`:

```json
[
  {"id": "01a273bf-5584-ea71-bf4b-e352f679e5d0", "status": "created", "timestamp": 1797238248847905001},
  {"id": "01a273bf-5584-ea71-bf4b-e352f679e5d1", "status": "credit_account_not_found"}
]
```

In GraphQL the `timestamp` of the refused event is `null`. The type of a result allows `null`
there. The client does not see `index`, `chain` or `fields`.

## GraphQL names with a digit

Absinthe cannot turn a name with an underscore before a digit, such as `user_data_64`, into a
GraphQL name and back (absinthe issue 601). The schema lists `userData64`, and the default
adapter does not take that name in a query or in an input. This affects `user_data_32`,
`user_data_64` and `user_data_128` of `Account` and `Transfer`, as fields of an input and of a result.
The snake case name (`user_data_64`) works.

AshGraphql warns at compile time about an action with such an argument (an error with
`--warnings-as-errors`), and asks for a name in `argument_names`. The generated read actions `query_accounts`, `query_transfers`,
`get_account_transfers` and `get_account_balances` have such arguments:

```elixir
graphql do
  argument_names query_transfers: [
                   user_data_128: :user_data128,
                   user_data_64: :user_data64,
                   user_data_32: :user_data32
                 ]
end
```

For the fields of the structs, use an adapter that gives these three names back, and give it to
Absinthe (`adapter: MyApp.GraphqlAdapter` in the pipeline or in `Absinthe.run/3`):

```elixir
defmodule MyApp.GraphqlAdapter do
  use Absinthe.Adapter

  # The default adapter turns `userData64` into `user_data64`.
  @user_data %{
    "user_data32" => "user_data_32",
    "user_data64" => "user_data_64",
    "user_data128" => "user_data_128"
  }

  @impl true
  def to_internal_name(nil, _role), do: nil

  def to_internal_name(name, :field) do
    internal = Absinthe.Adapter.LanguageConventions.to_internal_name(name, :field)
    Map.get(@user_data, internal, internal)
  end

  def to_internal_name(name, role),
    do: Absinthe.Adapter.LanguageConventions.to_internal_name(name, role)

  @impl true
  def to_external_name(name, role),
    do: Absinthe.Adapter.LanguageConventions.to_external_name(name, role)
end
```

The adapter changes these three names and no other. A field of your own with an underscore
before a digit has the same problem: add its name to the map. The arguments keep the names of
`argument_names`, because the adapter changes the role `:field` only.

## The read actions in GraphQL

The generated read actions declare their arguments with the types `AshTigerBeetle.Type.Unsigned64` for
`timestamp_min`, `timestamp_max` and `user_data_64`, and `AshTigerBeetle.Type.Unsigned32` for `ledger`
and `user_data_32`. In GraphQL they are strings. An action that you write yourself can declare
the plain `:integer` type: the check of the extension accepts both. A plain `:integer` is a
GraphQL `Int`, so it cannot hold a u32 above 2^31 - 1 or a timestamp.

A lookup (`lookup_accounts`, `lookup_transfers`) gives `null` in the list for an id that
TigerBeetle does not know. The type of its list allows `null` items: the entity declares
`nil_items?: true`, and an action that you write declares `constraints nil_items?: true`.
AshGraphql makes the items non-null otherwise, and one missing id fails the whole response.

Read the next page of a read with `timestamp_min` set to the last `timestamp` + 1, as a string:

```graphql
query($ledger: String!, $timestampMin: String!) {
  queryTransfers(ledger: $ledger, limit: 100, timestampMin: $timestampMin) { id timestamp }
}
```
