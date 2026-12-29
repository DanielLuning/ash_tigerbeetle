# JSON:API and GraphQL

A TigerBeetle value is often larger than an API can hold: a `timestamp` is a u64, an amount is a
u128, and an id is a u128. This guide shows how each type of the extension appears in AshJsonApi
and in AshGraphql, which limits remain, and what to do about them.

The extension calls neither package. Each type has plain functions that the packages call by
name (`json_schema/1`, `json_write_schema/1`, `graphql_type/1` and `graphql_input_type/1`). The
packages are optional dependencies of the extension, for the protocols of its errors (see
"Errors"): an application without AshJsonApi or AshGraphql does not fetch them. AshAdmin
needs no code from the extension; see "AshAdmin" for what it shows and its limits.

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

## Keyset pages

A keyset page gives each record a keyset, and the client sends it back as `after` or `before`
to get the next page. The keyset holds the sort values of the record. With no
`config :ash, :keyset_signing_secret`, Ash writes a keyset as JSON, and only for a sort on
types that implement `cast_from_untrusted_embedded/2`; for any other type the keyset is `nil`.
Each type of the extension implements it, so a resource with
`tigerbeetle_id :id, primary_key?: true` pages by keyset, and streams by keyset
(`Ash.stream!/2` with `stream_with: :keyset`), with no secret.

The client can send any keyset back, so each type accepts only the form that it writes:

* an id: the string of 36 characters, in either case;
* an amount: a string of decimal digits, in range;
* a ledger, an Account code or a Transfer code: the integer, in range, and not a name;
* `Unsigned32` and `Unsigned64`: the integer, in range.

With a secret, Ash encrypts the keyset, and the client cannot read the values in it.

## Errors

AshJsonApi, AshGraphql and AshPhoenix show an error only when the error implements their
protocol. Without one, AshJsonApi and AshGraphql answer "something went wrong" with an error id,
and an AshPhoenix form drops the error. The extension implements the three protocols for its
errors when the application has the package: `AshJsonApi.ToJsonApiError`, `AshGraphql.Error`
and `AshPhoenix.FormData.Error`. The packages call them; you do not. If you build JSON:API
errors yourself, use `AshJsonApi.Error.to_json_api_errors/4`: it gives the source pointers and
one error for each input, and `to_json_api_error/1` alone gives neither.

| Error | Code | JSON:API status | Field | `meta` (JSON:API) and `vars` (GraphQL, form) |
|---|---|---|---|---|
| `Error.CreateTransfer`, `Error.CreateAccount` | the status, for example `debit_account_not_found` | 400 | each Ash input in `fields` | `status`, `index`, `operation`, `id`, `chain` (`[first, last]` or `null`) |
| `Error.AccountNotFound` | `account_not_found` | 400 | the attribute or argument in `field` | `account_id` |
| `Error.TenantCheck` | `tenant_check` | 403 | none | none |
| `Error.Client` | `tigerbeetle_request_failed` | 500 | none | `operation` |

Some rules for each package and each error:

* **The code is stable**, and a client can match it. Translate the code (the status), not the
  message: the message is for a developer. See "Translating status messages with Gettext".
* **A status with two inputs gives two errors in JSON:API and in a form.**
  `accounts_must_be_different` names the debit and the credit Account, so JSON:API gives two
  error objects (one source pointer for each), and a form shows the message on both inputs.
  AshGraphql gives one error: `fields` names both inputs, and `path` names the first.
* **A status that no input supplied** (a constant in the change) gives one error with no field:
  JSON:API gives no source pointer, and a form puts it on `:_form`.
* **The tenant check gives a fixed text**: "the tenant check refused the call". The `reason`
  of your function stays in the error for your logs, and the client never sees it or the
  resource module: a reason can name the ledgers of another tenant, because a read checks the
  records that TigerBeetle returned. For a text of your own, use the error handler of
  AshJsonApi (`error_handler` in the domain) or AshGraphql (`error_handler` in the domain or
  the resource).
* **A failed request** (`Error.Client`) gives no reason and no results: they are details of the
  server. The message says that a retry with the same ids is safe.
* **AshGraphql does not show a failed request.** AshGraphql looks for the protocol only on the
  errors inside an `invalid` or a `forbidden` error class. `Error.Client` has the class
  `framework`, so a GraphQL client gets "something went wrong" for it. AshJsonApi looks inside
  every class, so a JSON:API client gets the error.
* **AshGraphql names a field by its Ash name in `fields`** (`debit_account_id`), as it does
  for its own errors. The `path` has the GraphQL name (`debitAccountId`).
* **A row action gives one error for a failed chain**, on the event that caused it, with `chain`
  (a row action sends one linked chain). Only a chain that a lookup settles can give several
  errors, one for each event that does not match, in index order.
* **A list argument:** the error names the struct field (`debit_account_id`) and its `path` is
  the argument and the index (`[:transfers, 0]`). JSON:API gives the pointer
  `/data/attributes/transfers/0/debit_account_id`, and GraphQL the path
  `["input", "transfers", "0", "debitAccountId"]`.
* **A form does not show the error of a list element.** AshPhoenix keeps an error with a path
  only for a nested form at that path, and it builds no nested form for a list of typed structs.
  The form then shows no error; `AshPhoenix.Form.raw_errors/1` has it. Use a row action with
  attributes and arguments for a form, or show the raw errors.
* **The vars of a form:** AshPhoenix turns each value into a string and drops the var `index`
  (the message has it). The form gets `chain` as text: `"0..1"` for an event of a linked chain,
  and `""` for an event that is not linked.
* `Error.BulkNotSupported` and `Error.DatedWrite` have no protocol: each is a fault of the
  application's code, and a client cannot correct it.

## AshAdmin

AshAdmin shows the types of the extension with no code from the extension and no setting. These
are its inputs and what it shows (AshAdmin 1.5.2):

| Type | Input of a form | Shown |
| --- | --- | --- |
| `AshTigerBeetle.Type.ID` | text: the UUID string | the UUID string |
| `AshTigerBeetle.Type.Amount` | text: the decimal digits | the exact digits |
| `Unsigned64`, `Unsigned32` (arguments of the read actions) | a number input | the exact digits |
| A ledger or code name type | text: a name or an integer | the name |
| A list of `Transfer` or `Account` (an argument) | a JSON editor for each item | |

The result of a generic action (`create_transfers`, `lookup_transfers`, `query_transfers`) is
written by the server, field by field, and each number is exact. A refused event shows its
`status` and "None" for its `timestamp`. A missing id of a lookup shows "None".

Some limits:

* **The show page rounds a large number in a typed struct.** AshAdmin shows a typed struct (the
  Account calculation, an attribute of type `AshTigerBeetle.Account`) through a script in the
  browser that reads the JSON and writes it again. JavaScript is exact only up to
  9007199254740991, so a balance above that loses its last digits, and every `timestamp` does.
  The page that the server sends is exact. A generic action does not have this limit: its result
  page is written by the server.
* **A calculation shows only when you list it.** Add it to `show_calculations` in the `admin`
  section of the resource; the show page then has a "Calculate" button for it.
* **A refused event in a list argument shows no message.** A row action with a list of
  `Transfer` (for example `transfers: {:argument, :transfers}`) that TigerBeetle refuses gives
  the form back with no error and stores no row. This is the limit of an AshPhoenix form in
  "Errors". A refused event of a static Transfer shows on its input.
* **An item of a list argument is JSON.** "Add item" starts with an empty item and the message
  "no nil values"; the message goes when you write the item. Write an id as a string. An
  amount can be a JSON number or a string: the editor sends the text as you write it, and the
  server writes the item back with the exact digits.
* **An id as primary key** is not one of the types that AshAdmin puts in a URL as it is, so the
  URL of a record has an encoded term instead of the id. The page works.
