# Names for ledgers and codes

A ledger is a u32 and a code is a u16. TigerBeetle stores the integer, and its meaning lives
in your application: ledger 1 is euros, code 7 is a deposit. This guide shows how to write
the name in the resource, so that a typo does not compile and an action reads clearly.

The names suit an application with a few ledgers and a few codes. A ledger that belongs to a
tenant, or a ledger that you read from a table, stays an integer that your code supplies. The
guide "Multitenancy" shows a check that the ledgers and codes of the events belong to the tenant.

The [glossary](glossary.md) defines "name type".

## Make a type for each kind

An Account `code` is the category of the Account, and a Transfer `code` is the reason of a
Transfer. One integer means two things in the two fields, so there are three kinds and three
macros:

```elixir
defmodule MyApp.Ledger do
  use AshTigerBeetle.Type.Ledger, values: [eur: 1, usd: 2]
end

defmodule MyApp.AccountCode do
  use AshTigerBeetle.Type.AccountCode, values: [customer: 1, liquidity: 2]
end

defmodule MyApp.TransferCode do
  use AshTigerBeetle.Type.TransferCode, values: [deposit: 1, withdrawal: 2]
end
```

The macro stops the compile of your module when a name or an integer is given twice, when an
integer is 0 or out of range, and when a name looks like an integer (`:"77"`). On the
JSON:API and GraphQL wire, the string `"77"` is the integer, so it cannot be a name too.

## Write the name in a change

Write the name with `integer!/1` in the spec:

```elixir
change create_accounts(
         accounts: [
           [
             id: {:attribute, :id},
             ledger: MyApp.Ledger.integer!(:eur),
             code: MyApp.AccountCode.integer!(:customer)
           ]
         ]
       )

change create_transfers(
         transfers: [[id: {:attribute, :transfer_id}, debit_account_id: ..., credit_account_id: ..., amount: 100]],
         defaults: [ledger: MyApp.Ledger.integer!(:eur), code: MyApp.TransferCode.integer!(:deposit)]
       )
```

The call runs when the resource compiles. So:

* A name that does not exist stops the build, and the message lists the names.
* The plan holds the integer, so the action does no lookup when it runs.
* The resource compiles again when you change the integers of the type. Elixir treats a call in
  the module body of a resource as a compile-time dependency.

An atom (`ledger: :eur`) is an error, and the message shows the call to write. The extension
does not look an atom up in a table that it keeps: it has no global config for names.

## A row that stores its ledger

An attribute or an argument can have the name type. The row then holds a name, and the API
shows it:

```elixir
attributes do
  attribute :ledger, MyApp.Ledger, allow_nil?: false, public?: true
end

actions do
  create :open do
    accept [:ledger]
    change create_accounts(accounts: [[id: {:attribute, :account_id}, ledger: {:attribute, :ledger}, code: MyApp.AccountCode.integer!(:customer)]])
  end
end
```

The extension asks the type for the integer when the action runs. The compile step checks the
kind: a type of Account codes as the source of `ledger`, or a type of Transfer codes as the
`code` of an Account, is a compile error.

The type is a full Ash type. The database column is an integer (a `bigint` for the ledger,
because a u32 does not fit the default `integer` column). A filter takes a name, an integer or
a string, and a sort uses the integer. A value that has no name is valid and stays an integer
when you read it.

## Input and the wire

A value is a name (`:eur`), the string of a name (`"eur"`), an integer, or the string of an
integer (`"77"`). An integer that has a name becomes the name.

* **AshJsonApi:** a name is a JSON string and an integer that has no name is a JSON number.
  The schema lists the names, an integer in range, and the string of an integer.
* **AshGraphql:** the type is `String`, for a name and for an integer. An integer that has no
  name is the string `"77"`.

## Read a name back

A result record and a read action give the integer that TigerBeetle stores. Turn it into a
name when you need one:

```elixir
MyApp.Ledger.from_integer(account.ledger)
#=> :eur
```

An integer that has no name comes back as the integer, so a read never fails on a value that
TigerBeetle accepted. To show names in an API, write a calculation or an attribute with the
name type.

## What the extension does not do

* The list argument of typed records (`AshTigerBeetle.Account`, `AshTigerBeetle.Transfer`)
  takes integers for `ledger` and `code`. Write `MyApp.Ledger.integer!(:eur)` where you build
  the record.
* A function source that returns a name is an error at run time. Return the integer.
* The filter arguments of the read actions take integers. Write the call there too.
