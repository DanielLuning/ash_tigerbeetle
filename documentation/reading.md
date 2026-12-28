# Reading Accounts and Transfers

This guide shows how to read TigerBeetle records from an Ash resource: the Account of a
row with its balances, the read actions, and some patterns that use them.

TigerBeetle stores the records; the database stores your rows. A read of a TigerBeetle
value always goes to TigerBeetle, so the database cannot filter, sort or aggregate by it.
An aggregate over such a value runs in memory instead (see
[Aggregates over Accounts](#aggregates-over-accounts)).

The [glossary](glossary.md) defines the TigerBeetle terms and the Ash terms that this guide
uses.
The [DSL reference](dsls/DSL-AshTigerBeetle.Resource.md) lists every option of the read
actions and the aggregates that this guide names, such as `check_empty` and `type`.

## The Account of a row

The Account calculation gives the TigerBeetle Account of each record, as an
`AshTigerBeetle.Account` with every field that TigerBeetle stores:

```elixir
attributes do
  tigerbeetle_id :id, primary_key?: true
  tigerbeetle_id :account_id
end

calculations do
  calculate :account, AshTigerBeetle.Account, lookup_account(account_id: :account_id)
end
```

`lookup_account/1` names the attribute that holds the Account id. The attribute must have
the type `AshTigerBeetle.Type.ID`; the resource checks this when it compiles. The resource
must list the `AshTigerBeetle.Resource` extension, as for each building block of the
extension: without it, the calculation raises when it runs.

```elixir
wallets = MyApp.Wallet |> Ash.Query.load(:account) |> Ash.read!()
hd(wallets).account.credits_posted
```

* One load for any number of records sends one `lookup_accounts` request with the distinct
  ids, or several when there are more ids than `request_events_max` (see
  [Size](creating-events.md#size)).
* A record whose attribute is `nil` gets `nil`.
* An id that TigerBeetle does not know fails the whole read with one
  `AshTigerBeetle.Error.AccountNotFound` for each missing id. The error has the id
  (`account_id`) and the attribute that gave it (`field`). Ash has no way to give an error
  to one record of a read.
* A zero `user_data_128`, `ledger` or `code` is `nil` in the result.
* The Account is the Account of now. On a temporal resource, a read with an `as_of` gets the
  row as of that time, and the balances of now: TigerBeetle keeps no balance for an earlier
  time, except for an Account with the `history` flag (see
  [The Transfers and balances of one Account](#the-transfers-and-balances-of-one-account)).

### A row with no Account

One row whose id TigerBeetle does not know fails the read for each record of that read: a
page, a load through a relationship, and a `tigerbeetle_*` aggregate of another parent in
the same load. A missing Account is an error and not "no value", because in a ledger it is
a data defect. A row has an id of no Account in these cases:

* An action created the row without the Account change. The default of `tigerbeetle_id`
  gives the row an id in each create action, also in one that creates no Account.
* An update changed the id attribute (see
  [The helper: `tigerbeetle_id`](ids.md#the-helper-tigerbeetle_id)).
* The rows and the Accounts are not from the same data: another cluster, a database
  restored from a backup, or a replica that was reset (`mix ash_tigerbeetle.reset`).
* The application wrote the row itself and created the Account with a generic action,
  and TigerBeetle refused the Account or the request was never sent.

To find the rows, read them without the calculation and look up their ids. A lookup
action gives `nil` for an id that TigerBeetle does not know, and no error.
`:lookup_accounts` is a lookup action, for example
`tigerbeetle_lookup_accounts :lookup_accounts`:

```elixir
wallets = Ash.read!(MyApp.Wallet)
ids = Enum.map(wallets, & &1.account_id)

{:ok, accounts} =
  MyApp.Wallet
  |> Ash.ActionInput.for_action(:lookup_accounts, %{ids: ids})
  |> Ash.run_action()

no_account = for {wallet, nil} <- Enum.zip(wallets, accounts), do: wallet
```

## Balances are your formulas

TigerBeetle stores four balance fields for each Account: `debits_pending`,
`debits_posted`, `credits_pending` and `credits_posted`. It has no field "balance", and
the extension adds none: which number is a balance depends on how your application uses
the Account. Write each number that you need as an expression on the Account calculation.
Ash runs the Account calculation once for all of them, so they cost one lookup together.

Each example names the ledger model that it assumes. To hide a value from some actors, the
calculation and each formula need `public?: true` and a field policy of its own: see the
[policies guide](policies.md).

```elixir
calculations do
  calculate :account, AshTigerBeetle.Account, lookup_account(account_id: :account_id)

  # A field as it is.
  calculate :credits_posted, AshTigerBeetle.Type.Amount, expr(account[:credits_posted]),
    filterable?: false,
    sortable?: false

  # Model: money that the row holds comes in as credits and goes out as debits (for
  # example a customer wallet). Posted Transfers only.
  calculate :balance, :integer,
    expr(account[:credits_posted] - account[:debits_posted]),
    filterable?: false,
    sortable?: false

  # Same model; a pending debit (a reservation) already counts as spent.
  calculate :spendable, :integer,
    expr(account[:credits_posted] - account[:debits_posted] - account[:debits_pending]),
    filterable?: false,
    sortable?: false

  # Model: the Account holds what the row owns as debits (for example cash at a bank).
  calculate :held, :integer,
    expr(account[:debits_posted] - account[:credits_posted]),
    filterable?: false,
    sortable?: false
end
```

Each load gives the current balance. `Ash.load/3` on records that already hold their
Account reads them again and looks up the Accounts again. To use the Accounts that the
records already hold, with no database query and no lookup, pass `reuse_values?: true`:

```elixir
Ash.load!(wallets, :spendable, reuse_values?: true)
```

Give a difference the type `:integer`, not `AshTigerBeetle.Type.Amount`: a difference can
be negative, and an amount cannot. An Account with the flag
`debits_must_not_exceed_credits` or `credits_must_not_exceed_debits` keeps one side
from going below the other; without such a flag, TigerBeetle lets either side be larger.

### No filter or sort

The value comes from TigerBeetle, so the database cannot filter or sort by it.

* The extension always makes the Account calculation `filterable? false` and
  `sortable? false`. Ash refuses a filter or a sort by it with a clear error.
* Declare each formula over it with `filterable? false` and `sortable? false`, as in the
  examples. Without them, a filter or a sort by the formula fails on AshPostgres with
  `Ash.Error.Unknown` (`LookupAccount.expression/2 is undefined`). The resource gives a
  compile warning for each formula that does not set both. The warning follows other
  formulas and relationships: `expr(wallet.account[:credits_posted])` on another
  resource gets it too.
* The warning runs only on a resource that uses the `AshTigerBeetle.Resource` extension.
  A formula is an Ash expression, so a resource without the extension can have one over
  the Account of a related resource. Set both options there yourself.
* An Ash aggregate over the Account calculation or a formula over it runs as SQL and
  fails. Use a `tigerbeetle_*` aggregate instead (see
  [Aggregates over Accounts](#aggregates-over-accounts)).

To show the rows in balance order, read them and sort the list in Elixir. With pages this
orders one page only: the database gives the rows of a page in its own order, so a correct
order by balance needs every row.

## Several Accounts for one row

A row with a fixed set of Accounts has one id attribute and one Account calculation for
each. A row with any number of Accounts uses a related resource with one row for each
Account:

```elixir
defmodule MyApp.Customer do
  # ...
  relationships do
    has_many :accounts, MyApp.CustomerAccount
  end
end

defmodule MyApp.CustomerAccount do
  use Ash.Resource,
    domain: MyApp.Ledger,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource]

  attributes do
    tigerbeetle_id :id, primary_key?: true
  end

  relationships do
    belongs_to :customer, MyApp.Customer
  end

  calculations do
    calculate :account, AshTigerBeetle.Account, lookup_account(account_id: :id)
  end
end
```

`MyApp.Customer |> Ash.Query.load(accounts: [:account]) |> Ash.read!()` reads the related
rows of all customers in one database query, and their Accounts with one lookup. An
`{:array, AshTigerBeetle.Type.ID}` attribute is not supported.

### Aggregates over Accounts

An Ash aggregate runs as SQL, and the database does not have a TigerBeetle value. For an
aggregate over one, the extension adds an entity for each kind to the `aggregates`
section: `tigerbeetle_count`, `tigerbeetle_sum`, `tigerbeetle_min`, `tigerbeetle_max`,
`tigerbeetle_avg`, `tigerbeetle_exists`, `tigerbeetle_first` and `tigerbeetle_list`.

```elixir
defmodule MyApp.Customer do
  # ...
  aggregates do
    # Runs as SQL: the database has the field.
    count :account_count, :accounts

    # Runs in memory: the balance comes from TigerBeetle.
    tigerbeetle_sum :total_balance, :accounts, :balance, type: :integer

    tigerbeetle_exists :overdrawn?, :accounts do
      filter expr(balance < 0)
    end
  end
end
```

The example assumes that `MyApp.CustomerAccount` has a formula `balance` of type
`:integer`, as in [Balances are your formulas](#balances-are-your-formulas).

* Each entity takes the arguments and options of the Ash aggregate of the same kind:
  `filter`, `sort`, `uniq?`, `include_nil?`, `default`, `join_filter`, `read_action` and
  `authorize?`. The filter can use a value from TigerBeetle.
* `tigerbeetle_sum`, `tigerbeetle_min`, `tigerbeetle_max`, `tigerbeetle_first` and
  `tigerbeetle_list` need `type`: the type of the field that they read. A list gets an
  array of that type. The other kinds have a fixed type.
* The aggregate becomes a calculation with the same name. A load reads the related rows
  of all records in one database query and their Accounts with one lookup, then computes
  the value as Ash computes the aggregate. The read policies of the related resource apply,
  as for an Ash aggregate, unless the aggregate has `authorize? false`. A field policy of the
  related resource can hide a value that the aggregate reads (its field, a field of its
  filter or sort, or a field of a join filter). The aggregate is then an `Ash.ForbiddenField`
  for that record: see the [policies guide](policies.md).
* An aggregate over no rows is `nil`, as in Ash, also a `tigerbeetle_sum`. `nil` sorts
  before each number in Elixir. Give a total `default: 0`:
  `tigerbeetle_sum :total_balance, :accounts, :balance, type: :integer, default: 0`.
* No data layer has the value, so Ash refuses a filter or a sort by the aggregate with a
  clear error.
* Each load reads every related row into memory. The cost grows with the number of
  related rows. Use it for a relationship with a moderate number of rows. Measured on a
  local replica, over the same aggregate as SQL:

  | Related rows in one load | Added time | Peak heap of the caller |
  |---|---|---|
  | 1000 | about 8 ms | 3 MB |
  | 10000 | about 90 ms | 17 MB |
  | 50000 | about 0.55 s | 90 MB |

  The rows of many parents count together: 1000 parents with 10 rows each cost about as
  much as one parent with 10000. Most of the heap is the Ash records of the related rows
  (about 1.1 KB each), which the load reads before any TigerBeetle value.
* A read that loads the aggregate and the same relationship, for example
  `load([:total_balance, accounts: [:balance]])`, reads the related rows and looks up their
  Accounts twice when it runs with authorization. A read runs with authorization by
  default, also on a resource with no policies. Ash shares a relationship that a
  calculation needs with the query's own load of it only when the read has
  `authorize?: false`. To read the rows once, load the relationship and compute the total
  from the loaded rows, or read with `authorize?: false` where that is allowed. A third
  way, where a load without authorization is allowed: read with
  `load(accounts: [:balance])`, then call
  `Ash.load!(customers, :total_balance, reuse_values?: true, authorize?: false)`. The
  aggregate then uses the loaded rows, with no database query and no lookup. With
  authorization, Ash reads the related rows again, so that their policies apply.
* An aggregate that a query adds at run time, with `Ash.Query.aggregate/5` or a function
  such as `Ash.sum/3`, runs as SQL, so over a TigerBeetle value it fails. The error is an
  `Ash.Error.Unknown` with this text:
  `function AshTigerBeetle.Calculations.LookupAccount.expression/2 is undefined or private`.

The resource warns when it compiles:

* about an Ash aggregate, or an inline aggregate in a formula such as
  `expr(sum(accounts, field: :balance))`, that reads a TigerBeetle value. The warning names
  the `tigerbeetle_*` entity to use;
* about a `tigerbeetle_*` aggregate that reads no TigerBeetle value: an Ash aggregate is
  faster and can be filtered and sorted;
* about a `type` that is not the type of the field.

### The `user_data_128` back-reference

An Account or a Transfer can hold the id of its row in `user_data_128`:

```elixir
change create_accounts(
         accounts: [
           [
             id: {:attribute, :account_id},
             ledger: {:attribute, :ledger},
             code: 10,
             user_data_128: {:attribute, :id}
           ]
         ]
       )
```

Then a query action finds the records of a row in TigerBeetle, with no database (see
[the query actions](#find-records-by-their-fields)). The extension does not keep the two in
step: a back-reference is a value that you write when you create the record.

A `nil` back-reference is no filter. A query with `user_data_128: nil` does not find "the
records with no row": it returns the records of every row, up to `limit`. Check the value
before the call, or declare the argument again with `allow_nil?: false`.

## The read actions

Six generic actions read TigerBeetle directly. You declare each one on a resource, with
the arguments that it uses:

| Module | TigerBeetle operation | Returns |
|---|---|---|
| `AshTigerBeetle.Actions.LookupAccounts` | `lookup_accounts` | Accounts by id |
| `AshTigerBeetle.Actions.LookupTransfers` | `lookup_transfers` | Transfers by id |
| `AshTigerBeetle.Actions.GetAccountTransfers` | `get_account_transfers` | the Transfers of one Account |
| `AshTigerBeetle.Actions.GetAccountBalances` | `get_account_balances` | the balances of one Account after each Transfer |
| `AshTigerBeetle.Actions.QueryAccounts` | `query_accounts` | Accounts by their fields |
| `AshTigerBeetle.Actions.QueryTransfers` | `query_transfers` | Transfers by their fields |

The results are `AshTigerBeetle.Account`, `AshTigerBeetle.Transfer` and
`AshTigerBeetle.AccountBalance` structs.

A resource with only these actions reads, so it needs no data layer. It must list the
`AshTigerBeetle.Resource` extension: an action on a resource without it raises when it
runs. Each operation has a short form, an entity in the `actions` section named after the
operation:

```elixir
actions do
  tigerbeetle_lookup_transfers :lookup_transfers
  tigerbeetle_get_account_transfers :account_transfers
  tigerbeetle_query_accounts :find_accounts
end
```

The entity sets the return type and the run module, and adds the operation's arguments
with TigerBeetle's names (see "Filter arguments"). It takes a `do` block with every option
and entity of an Ash `action`. The long form below declares the same action by hand;
declare `returns` on it. The return type is not checked.

### Lookups by id

`tigerbeetle_lookup_transfers :lookup_transfers` is the short form of:

```elixir
action :lookup_transfers, {:array, AshTigerBeetle.Transfer} do
  argument :ids, {:array, AshTigerBeetle.Type.ID}, allow_nil?: false
  run AshTigerBeetle.Actions.LookupTransfers
end
```

A lookup returns one entry for each id, in the order of the ids, with `nil` for an id that
TigerBeetle does not know. Remove the `nil` entries with `Enum.reject(list, &is_nil/1)`.
Long lists are split at `request_events_max`.

### The amount of a balancing Transfer

A Transfer with `balancing_debit` or `balancing_credit` can move less than its `amount`.
The result of the create has no amount, so look the Transfer up:

```elixir
transfer = %{
  id: id,
  debit_account_id: a,
  credit_account_id: b,
  amount: 100,
  ledger: 1,
  code: 1,
  flags: [:balancing_debit]
}

{:ok, [%AshTigerBeetle.CreateTransferResult{status: :created}]} =
  MyApp.Wallet
  |> Ash.ActionInput.for_action(:send_transfers, %{transfers: [transfer]})
  |> Ash.run_action()

{:ok, [%AshTigerBeetle.Transfer{amount: moved}]} =
  MyApp.Wallet
  |> Ash.ActionInput.for_action(:lookup_transfers, %{ids: [id]})
  |> Ash.run_action()
```

`:send_transfers` is a generic action with `AshTigerBeetle.Actions.CreateTransfers` (see
[Many events without a row](creating-events.md#many-events-without-a-row)).

`moved` is the amount that TigerBeetle stored, for example 30 when the debit Account had
only 30 to give.

### Filter arguments

The other four actions take one argument for each TigerBeetle filter field that they use,
with the field's name.

The short form declares every filter field of its operation with the field's base type.
`limit` and, on the Account reads, `account_id` and `flags` are never nil and have no
default: TigerBeetle returns nothing without them. The other fields may be `nil`, which is
no filter. To give an argument a default, another type or `allow_nil?`, declare it again in
the `do` block; it replaces the generated one:

```elixir
tigerbeetle_get_account_transfers :account_transfers do
  argument :code, MyApp.TransferCode
  argument :limit, :integer, allow_nil?: false, default: 100
  argument :flags, {:array, :atom}, allow_nil?: false, default: [:debits, :credits]
end
```

`MyApp.TransferCode` is an example: an `Ash.Type.NewType` of `:integer`.

Ash checks a required argument before a preparation runs. When a preparation sets
`account_id` from an argument of the action's own, declare `account_id` again without
`allow_nil?: false`:

```elixir
tigerbeetle_get_account_transfers :wallet_transfers do
  argument :wallet_id, AshTigerBeetle.Type.ID, allow_nil?: false
  argument :account_id, AshTigerBeetle.Type.ID
  prepare MyApp.Preparations.WalletAccount
end
```

`:wallet_id` and `MyApp.Preparations.WalletAccount` are examples. The read still refuses a
call without `account_id` before the send.

A preparation module for a generic action must say that it takes an `Ash.ActionInput`.
Without `supports/1`, Ash refuses the module when the action runs ("Attempted to supply an
Ash.ActionInput to ..., but it does not support that subject"):

```elixir
defmodule MyApp.Preparations.WalletAccount do
  use Ash.Resource.Preparation

  @impl true
  def supports(_opts), do: [Ash.ActionInput]

  @impl true
  def prepare(input, _opts, _context) do
    wallet = Ash.get!(MyApp.Wallet, Ash.ActionInput.get_argument(input, :wallet_id))
    Ash.ActionInput.set_argument(input, :account_id, wallet.account_id)
  end
end
```

The long form declares only the arguments that it uses:

```elixir
action :account_transfers, {:array, AshTigerBeetle.Transfer} do
  argument :account_id, AshTigerBeetle.Type.ID, allow_nil?: false
  argument :code, :integer
  argument :limit, :integer, default: 100
  argument :flags, {:array, :atom}, default: [:debits, :credits]
  run AshTigerBeetle.Actions.GetAccountTransfers
end
```

* The extension sets no defaults. Set a fixed value with the argument's `default`.
* A field with no argument, or with `nil` or 0, does not filter. TigerBeetle cannot filter
  for the value 0.
* The type of an argument is the type of its field, or an `Ash.Type.NewType` of it (a
  typed `code`, for example). `flags` can also be an array of an `Ash.Type.Enum`.
* `limit` is required on all four. `account_id` and `flags` are also required on
  `GetAccountTransfers` and `GetAccountBalances`. Without them TigerBeetle returns
  nothing, so an action without them does not compile.
* An action can have arguments of its own, for example for a policy or for a
  preparation that sets `account_id` from another value. The read does not use them. The
  resource warns when such a name looks like a field with a typo, such as
  `user_data128`.

Before the send, the action refuses a filter for which TigerBeetle returns nothing, with
an `Ash.Error.Changes.InvalidArgument` on the argument: no `account_id`, an `account_id`
of 0 or of 2^128 - 1 (no Account can have either id), a `limit` outside 1..8189, no
`:debits` or `:credits` flag, a `timestamp_min` after a `timestamp_max` that is not 0, or
a timestamp above 2^63 - 1. The error has the value that the caller gave (`value`). Each
action's module documentation lists its fields.

### The Transfers and balances of one Account

`GetAccountTransfers` returns the Transfers of one Account, oldest first. An empty list is
a normal answer, also for an Account that does not exist: the Account id is part of the
filter. To check that an Account exists, look it up.

`GetAccountBalances` returns one `AshTigerBeetle.AccountBalance` for each Transfer of an
Account with the flag `history`. TigerBeetle gives an empty list in three cases: no
Transfer matched, the Account has no `history` flag, or the Account does not exist. On an
empty list the action sends one lookup to tell them apart: a missing Account gives
`AshTigerBeetle.Error.AccountNotFound`, an Account without `history` gives an
`InvalidArgument` on `account_id`. The option `check_empty: false` turns that lookup off,
for a call that often matches nothing, such as a poll for new Transfers:

```elixir
tigerbeetle_get_account_balances :balance_poll, check_empty: false
```

In the long form, the option goes on the run module:
`run {AshTigerBeetle.Actions.GetAccountBalances, check_empty: false}`.

A statement joins the two reads: each Transfer with the balance of the Account after it.
A balance has the `timestamp` of its Transfer, so `timestamp` is the key of the join. Read
the Transfers first, then the balances with the oldest and the newest timestamp of that
page as `timestamp_min` and `timestamp_max`. The same filter for both reads is not enough:
a Transfer that arrives between the two reads moves a page with no upper bound by one.
Read the balances only for a page with Transfers: a page past the last Transfer is empty,
and an empty balance read sends the lookup. The recipes in `examples/recipes` have a statement page by page
(`Recipes.Statement`).

A resource with a tenant check (the guide "Multitenancy") looks the Account up before it reads the
balances, because the balances have no ledger to check. That is one lookup for every call, and a
missing Account then gives `AccountNotFound` before any read (`[]` with `check_empty: false`).

### Find records by their fields

`QueryAccounts` and `QueryTransfers` find records by `user_data_128`, `user_data_64`,
`user_data_32`, `ledger`, `code` and a timestamp range. A field matches only its exact
value, and all given fields must match.

```elixir
tigerbeetle_query_accounts :find_accounts do
  argument :limit, :integer, allow_nil?: false, default: 100
end
```

The `do` block gives `limit` a default of the app's own, so a call can leave it out.

With the back-reference above, this finds the Account of a wallet:

```elixir
{:ok, [account]} =
  MyApp.Wallet
  |> Ash.ActionInput.for_action(:find_accounts, %{user_data_128: wallet.id})
  |> Ash.run_action()
```

### Pages

One reply holds at most 8189 results, so `limit` is at most 8189. This is the reply size
of the TigerBeetle client, measured with a replica in the default configuration and with
a replica started with `--development`. It does not depend on `request_events_max`. To read more, read the next
page from the last timestamp:

* oldest first: set `timestamp_min` to the last record's `timestamp` + 1;
* newest first (`flags: [:reversed]`, with `:debits` or `:credits` on the Account
  reads): set `timestamp_max` to the last record's `timestamp` - 1.

Both bounds are inclusive, so without the + 1 or - 1 the next page starts with the last
record again. A `timestamp_max` of 0 is no upper bound. Stop when a page has fewer records
than `limit`.

## Find what the commit gap left

The Transfer change sends to TigerBeetle inside the database transaction, before the
commit. When the commit fails after TigerBeetle stored the events, the events stay and the
row does not (see [Patterns that are not all-or-nothing](creating-events.md#patterns-that-are-not-all-or-nothing)).
To find such records, give each Transfer the id of its row (as its own id, or in
`user_data_128`) and compare the two sides. `:find_transfers` is a query action, for
example `tigerbeetle_query_transfers :find_transfers`:

```elixir
{:ok, transfers} =
  MyApp.Wallet
  |> Ash.ActionInput.for_action(:find_transfers, %{ledger: ledger, code: 1, limit: 8189})
  |> Ash.run_action()

ids = Enum.map(transfers, & &1.id)

rows =
  MyApp.Wallet
  |> Ash.Query.filter(id in ^ids)
  |> Ash.read!()
  |> MapSet.new(& &1.id)

no_row = Enum.reject(transfers, &(&1.id in rows))
```

Read the Transfers page by page for a time range that you choose. This only reports:
TigerBeetle cannot delete a Transfer, and what to do with one that has no row, for example
a Transfer back, is a decision of your application.

## A read has no timeout

A read sends its request and waits for the answer of TigerBeetle with no timeout, as a
create does. The TigerBeetle client does not give up and reports no network error. While
no replica answers (the cluster is down, or the address or the cluster id is wrong), the
call does not return and gives no error. This applies to the Account calculation, the
formulas and aggregates over it, and the read actions. The extension has no timeout
option for a read.

To limit how long a caller waits, for example a web request, run the read in a task and
stop the task after a time:

```elixir
task = Task.async(fn -> MyApp.Wallet |> Ash.Query.load(:account) |> Ash.read() end)

case Task.yield(task, 2_000) || Task.shutdown(task, :brutal_kill) do
  {:ok, result} -> result
  nil -> {:error, :tigerbeetle_did_not_answer}
end
```

`:tigerbeetle_did_not_answer` is an example.

* This frees the caller only. The client cannot cancel a request: it keeps the request
  until TigerBeetle answers.
* A read stores nothing, so a read that the caller left has no effect.
* Do not limit a create in this way without a plan for the retry. A create that the caller
  left has an unknown outcome; send it again with the same ids (see
  [Store the id before the send](ids.md#store-the-id-before-the-send)).

## Tests

A test that queries by ledger, code or a timestamp range also sees the records of other
tests, because TigerBeetle keeps every record. Give such a test a ledger of its own or a
unique `user_data_*` value (see [Testing](testing.md#fresh-ids-no-cleanup)).
