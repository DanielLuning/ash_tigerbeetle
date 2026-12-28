# Glossary

The extension joins two systems, TigerBeetle and Ash, and uses their words. This page
lists the TigerBeetle terms and the Ash terms that the documentation uses, each with the
definition of its own system. It also marks where the two systems use one word for two
things. Where they collide, the documentation puts the system name before the word
("TigerBeetle batch", "Ash batch"). The documentation adds only the few words in the
section "Words of this documentation".

## TigerBeetle

**Account**:
A TigerBeetle record that holds debit and credit balances on one `ledger`. Nothing owns an
Account in TigerBeetle; how an Ash resource refers to Accounts is your choice.
[TigerBeetle docs: Account](https://docs.tigerbeetle.com/reference/account/)

**Transfer**:
An immutable TigerBeetle record that moves `amount` from a debit Account to a credit Account
on the same `ledger`.
[TigerBeetle docs: Transfer](https://docs.tigerbeetle.com/reference/transfer/)

**AccountBalance**:
A record of an Account's four balance fields at the timestamp of the Transfer that changed
them. TigerBeetle keeps it only for Accounts with `flags.history`.
[TigerBeetle docs: AccountBalance (0.18.1)](https://github.com/tigerbeetle/tigerbeetle/blob/0.18.1/docs/reference/account-balance.md)

**id**:
A u128 that the client supplies. It identifies an Account or a Transfer and is its
idempotency key: a re-send with the same id returns `exists`. An id must not be zero or
2^128 - 1. The other u128 fields that hold an id (`pending_id`, `user_data_128`, the account
ids of a post or void Transfer) use zero for "none" or "inherit".
[TigerBeetle docs: reliable transaction submission](https://docs.tigerbeetle.com/coding/reliable-transaction-submission/)

**ledger**:
A non-zero u32 field that partitions Accounts. A Transfer moves value only between Accounts
on the same ledger. The documentation does not say "the ledger" for the whole database;
that is the fintech sense of the word, not this field.
[TigerBeetle docs: data modeling](https://docs.tigerbeetle.com/coding/data-modeling/)

**code**:
A non-zero u16 field that the application defines: on an Account, the category of the
Account; on a Transfer, the reason of the Transfer. On a post or void Transfer, `ledger`
and `code` can be 0, which means "the same as the pending Transfer".
[TigerBeetle docs: data modeling](https://docs.tigerbeetle.com/coding/data-modeling/)

**amount**:
A u128 count of the smallest useful unit of the ledger's asset. TigerBeetle stores no
currency and no decimal point.
[TigerBeetle docs: Transfer](https://docs.tigerbeetle.com/reference/transfer/)

**asset scale**:
The power of ten between an asset's unit and `amount` (USD cents: 2, JPY: 0; it can be
negative). It is not a TigerBeetle field: the application keeps it for each ledger, and it
cannot change later without a new ledger. The documentation does not say "digits",
"precision" or "exponent" for it: ex_money uses those words for settings that are related
but different.
[TigerBeetle docs: data modeling](https://docs.tigerbeetle.com/coding/data-modeling/)

**flags**:
The bit field on an Account or a Transfer (`linked`, `pending`, `history`, `imported`,
`closing_debit`, ...). The extension writes it as a list of TigerBeetle flag atoms.

**user_data_128 / user_data_64 / user_data_32**:
Optional indexed fields that TigerBeetle stores and does not interpret.
[TigerBeetle docs: data modeling](https://docs.tigerbeetle.com/coding/data-modeling/)

**pending Transfer**:
A Transfer with `flags.pending` that reserves an amount until a post or void Transfer
resolves it, or its `timeout` expires.
[TigerBeetle docs: two-phase transfers](https://docs.tigerbeetle.com/coding/two-phase-transfers/)

**balancing Transfer**:
A Transfer with `flags.balancing_debit` or `flags.balancing_credit`. TigerBeetle moves at
most `amount`, and less where needed so that the Account stays within its balance; the
stored Transfer has the amount that it moved.
[TigerBeetle docs: Transfer reference](https://docs.tigerbeetle.com/reference/transfer/)

**closing Transfer**:
A pending Transfer with `flags.closing_debit` or `flags.closing_credit`. It closes its debit
or credit Account; a void of it opens the Account again.
[TigerBeetle docs: closing accounts](https://docs.tigerbeetle.com/coding/recipes/close-account/)

**credit balance / debit balance**:
The two ways to read the balance of an Account: credits minus debits, or debits minus
credits, of the posted amounts. Which one applies depends on what the Account stands for.
TigerBeetle stores the four fields, not a balance. "Net balance" is the same number.
[TigerBeetle docs: data modeling](https://docs.tigerbeetle.com/coding/data-modeling/)

**control Account**:
An Account that only passes amounts through or checks them inside a chain, for example the
target of a balancing Transfer when an Account closes. It is a term of TigerBeetle's
recipes, not a flag.
[TigerBeetle docs: recipes](https://docs.tigerbeetle.com/coding/recipes/)

**linked events**:
Events chained by `flags.linked` inside one request. The chain succeeds or fails as a whole.
This documentation also says "linked chain" or "chain".
[TigerBeetle docs: linked events](https://docs.tigerbeetle.com/coding/linked-events/)

**imported**:
A flag that lets the application set the `timestamp` of an Account or a Transfer, for a
migration.

**timestamp**:
A u64 count of nanoseconds of cluster time. TigerBeetle sets it, unless the event is
`imported`.
[TigerBeetle docs: time (0.18.1)](https://github.com/tigerbeetle/tigerbeetle/blob/0.18.1/docs/coding/time.md)

**event**:
One Account or Transfer inside a request.
[TigerBeetle docs: requests](https://docs.tigerbeetle.com/coding/requests/)

**request**:
One operation (`create_transfers`, `lookup_accounts`, ...) with its events. One request
holds at most as many events as the replica accepts: 8189 in TigerBeetle's default
configuration, and 253 on a replica that runs with `--development`. A client has one
request in flight at a time, and it merges calls of the same operation that wait at the
same time into one request.
[TigerBeetle docs: requests](https://docs.tigerbeetle.com/coding/requests/) ·
[TigerBeetle docs: sessions](https://docs.tigerbeetle.com/reference/sessions/)

**reply**:
The answer to one request. One reply holds at most 8189 results, also on a replica that
runs with `--development`: that flag makes a request smaller, not a reply. A read's
`limit` is therefore at most 8189.

**filter (of a read)**:
The fields of `get_account_transfers`, `get_account_balances`, `query_accounts` and
`query_transfers` that select records (`account_id`, `user_data_*`, `ledger`, `code`, a
timestamp range, `limit`, `flags`). A field with the value 0 does not filter.
[TigerBeetle docs: AccountFilter](https://docs.tigerbeetle.com/reference/account-filter/) ·
[TigerBeetle docs: QueryFilter](https://docs.tigerbeetle.com/reference/query-filter/)

**status**:
The outcome of one create event (`created`, `exists`, `exceeds_credits`, ...). TigerBeetle
answers with one status for each event of a request. The documentation does not say
"result code" or "result" for a status; see "result" below.
[TigerBeetle docs: create_transfers](https://docs.tigerbeetle.com/reference/requests/create_transfers/)

**transient status**:
One of seven Transfer statuses that depend on the state of the database at that moment:
`debit_account_not_found`, `credit_account_not_found`, `pending_transfer_not_found`,
`exceeds_credits`, `exceeds_debits`, `debit_account_already_closed` and
`credit_account_already_closed`. After such a status, the same id cannot succeed later:
TigerBeetle answers `id_already_failed`. A new try needs a new id.
[TigerBeetle docs: create_transfers](https://docs.tigerbeetle.com/reference/requests/create_transfers/)

**client**:
The TigerBeetle client library (`tb_client`), reached from Elixir through tigerbeetlex. One
client is one session with the cluster.

## Ash

**resource**:
An Ash module that declares attributes, actions, calculations and a data layer.

**data layer**:
The module that stores the records of a resource. An action that saves a row and creates
Accounts or Transfers in the same action (a create or update action with the Transfer
change or the Account change) needs AshPostgres. A resource with no such action takes any
data layer, also none.

**action**:
A named operation on a resource: create, read, update, destroy, or generic.
[Ash docs: actions](https://hexdocs.pm/ash/actions.html)

**generic action**:
An action with typed arguments and a `run` function, and no record of its own.

**bulk action**:
An action that runs over many inputs or records at once (`Ash.bulk_create/4`, ...), in Ash
batches of `batch_size`.

**change**:
A module that alters a changeset or adds hooks to it (`change/3`, `batch_change/3`,
`after_batch/3`, `atomic/3`).

**calculation**:
A value that Ash computes when a record is loaded. A module calculation gets many records
in one `calculate/3` call.

**aggregate**:
A value over the related records of a record (`count`, `sum`, `first`, ...), which the data
layer computes as SQL. A `tigerbeetle_*` aggregate is computed in memory instead, because
the database does not have a TigerBeetle value.
[Ash docs: aggregates](https://hexdocs.pm/ash/aggregates.html)

**extension**:
A Spark DSL module that adds sections, transformers and verifiers to a resource.
[Spark docs](https://hexdocs.pm/spark/get-started-with-spark.html)

**transformer / verifier**:
Compile-time steps of an extension. A transformer error stops the build; a verifier error is
a warning.
[Spark docs: transformer](https://hexdocs.pm/spark/Spark.Dsl.Transformer.html)

**error class**:
One of Ash's four classes (`forbidden`, `invalid`, `framework`, `unknown`); Splode groups
errors by it.
[Ash docs: error handling](https://hexdocs.pm/ash/error-handling.html)

**typed struct**:
`Ash.TypedStruct`, a type for a struct with typed fields.
[Ash docs: Ash.TypedStruct](https://hexdocs.pm/ash/Ash.TypedStruct.html)

**policy / check**:
An authorisation rule of `Ash.Policy.Authorizer` on a resource or a domain. A check is
simple (decided before the action), filter (a filter on the data) or manual (`check/4`).
[Ash docs: policies](https://hexdocs.pm/ash/policies.html)

**filter check on create (post-insert authorisation)**:
A filter check on a create that needs the inserted row. Ash defers it: it runs inside the
transaction after the insert and after the `after_action` hooks, and a miss rolls back with
`Ash.Error.Forbidden`.
[Ash docs: policies](https://hexdocs.pm/ash/policies.html#filter-checks-on-create-actions)

**allow_post_action_authorization?**:
An option of a create action. Without it, Ash refuses a deferred filter check on a create
that has a `before_transaction` or `around_transaction` hook (`CannotFilterCreates`). With
it, the hook runs before the check. The Transfer change counts as such a hook, because
TigerBeetle cannot undo a Transfer when the check fails afterwards. For the same reason
the option does not compile on an action with the Transfer change. An action with only the
Account change can use it.
[Ash docs: policies](https://hexdocs.pm/ash/policies.html#filter-checks-on-create-actions)

**field policy**:
A policy on a field or a calculation of a resource. It restricts what a calculation shows,
as `%Ash.ForbiddenField{}`. Ash does not authorise what a calculation reads, so a formula needs
a field policy of its own. A `tigerbeetle_*` aggregate is hidden when a value that it reads is hidden.
[Ash docs: policies](https://hexdocs.pm/ash/policies.html#field-policies)

**template**:
A placeholder in the options of a change, which Ash fills when the action runs: `arg/1`,
`actor/1`, `context/1` and `tenant/0`. As the source of a field of an event, the extension
takes `actor/1` and `context/1`. It refuses `arg/1` (write `{:argument, name}`) and
`tenant/0` (write a function that returns `changeset.tenant`) when the resource compiles.

**tenant**:
The value that an Ash caller gives with `tenant:`. AshPostgres turns it into a column filter
(`:attribute`) or a schema (`:context`). TigerBeetle has no tenant.
[Ash docs: multitenancy](https://hexdocs.pm/ash/multitenancy.html)

**tenant check**:
A module that a resource names in its `tigerbeetle` section. It tells the extension which ledgers
and codes belong to a tenant, and the extension calls it before it sends events and on what it
reads. See the guide
[Multitenancy](multitenancy.md).

## Words of this documentation

**row action**:
A create action or an update action. It writes a row of the resource, in contrast to a
generic action, which writes none. With the Transfer change or the Account change it also
sends to TigerBeetle, inside the same database transaction. See "A row action or a generic
action" in the creating guide.

**the Transfer change / the Account change**:
The changes `AshTigerBeetle.Changes.CreateTransfers` and
`AshTigerBeetle.Changes.CreateAccounts`.

**the Account calculation**:
`AshTigerBeetle.Calculations.LookupAccount`, written `lookup_account(account_id: ...)`. It
gives the whole TigerBeetle Account of each record, with one lookup for all records.

**read action**:
A generic action with one of the six read modules, `AshTigerBeetle.Actions.LookupAccounts`
to `AshTigerBeetle.Actions.QueryTransfers`. It reads TigerBeetle and writes no row.

**short form / long form**:
The two ways to declare the generic action of a TigerBeetle operation. The short form is
an entity of the extension in the `actions` section, for example
`tigerbeetle_create_transfers :send_transfers`, which sets the return type, the run module
and the operation's arguments. The long form is an Ash `action` that declares them by
hand, with `run AshTigerBeetle.Actions.CreateTransfers`. Both give the same action.

**name type**:
An Ash type that gives names to the integers of the `ledger` field or of a `code` field:
`use AshTigerBeetle.Type.Ledger`, `AshTigerBeetle.Type.AccountCode` or
`AshTigerBeetle.Type.TransferCode`, with `values: [name: integer]`. The value is a name or an
integer. Ash holds the name, the database holds the integer, and an integer that has no name
stays an integer. An Account `code` and a Transfer `code` have two types, because one integer
means two things in the two fields.

**wire form**:
The way that an API shows a value to a client: a JSON number, a JSON string, or a GraphQL `String`
or `ID`. A type declares its wire form with plain functions (`json_schema/1`,
`graphql_type/1`), and its Elixir value does not change. See the guide "JSON:API and GraphQL".

**formula**:
An expression calculation over the Account calculation, for example
`expr(account[:credits_posted] - account[:debits_posted])`. The application writes it.

**result**:
The entry that an action returns for one event, for example an
`AshTigerBeetle.CreateTransferResult`. The status is one field of it.

**action span**:
The span for the TigerBeetle work of one call of a change, a generic action or the Account
calculation: the telemetry span `[:ash_tigerbeetle, :action]` and an `Ash.Tracer` span.
Each request span inside it names it. See "Telemetry" in `AshTigerBeetle.Client`.

## Collisions

**batch**:
A TigerBeetle batch is the events of one request. An Ash batch is the `batch_size` records
that a bulk action handles at once. Always put the system name before the word.

**transaction**:
In Ash and Postgres, a database transaction. TigerBeetle has no transaction in this sense; a
linked chain is the closest TigerBeetle concept. A Transfer is never called a transaction.

**account**:
Always a TigerBeetle Account. An Ash resource that refers to Accounts keeps its own name,
which you choose.

**pending**:
In TigerBeetle, a two-phase Transfer that reserves an amount. The word is never used for a
Transfer that is not yet sent.

**action**:
Always an Ash action. TigerBeetle calls its calls "requests" or "operations".

**event**:
A TigerBeetle event is one Account or Transfer in a request. "Event" is used only in this
sense.

## Rejected terms

The documentation does not use these words:

- **account holder, system account, chart of accounts, transfer action.** They describe an
  imagined application. The extension gives building blocks, and the application chooses
  its own names.
- **`balance`, `available_balance`** as the name of a field. The extension has no such
  field: it gives the four balance fields of a TigerBeetle Account (`debits_pending`,
  `debits_posted`, `credits_pending`, `credits_posted`), and the application computes the
  number that it needs from them.
- **result code** for a status.
