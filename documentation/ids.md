# Filling the id attribute

AshTigerBeetle never generates an id. Every Account and Transfer id comes from a source
you name, usually an attribute of the row. This guide shows the ways to fill that
attribute.

## The id type

An attribute that supplies an id field (`id`, `debit_account_id`, `credit_account_id`,
`pending_id`, `user_data_128`) must have the type `AshTigerBeetle.Type.ID`. The value is a
lower-case UUID string; the column is Postgres `uuid`. The build fails when the attribute
has another type.

## A default: `AshTigerBeetle.ID.generate/0`

```elixir
attribute :account_id, AshTigerBeetle.Type.ID,
  allow_nil?: false,
  default: &AshTigerBeetle.ID.generate/0
```

`AshTigerBeetle.ID.generate/0` gives TigerBeetle's time-based id: unique, and ordered by
millisecond, so the ids also sort by time in Postgres. Inside one millisecond, under
concurrency, they are not strictly increasing.

## The primary key

The row's own key can be the Transfer id. Then the row and its Transfer share one id:

```elixir
attribute :id, AshTigerBeetle.Type.ID,
  primary_key?: true,
  allow_nil?: false,
  default: &AshTigerBeetle.ID.generate/0

change {AshTigerBeetle.Changes.CreateTransfers,
        transfers: [[id: {:attribute, :id}, ...]]}
```

A UUIDv7 key works the same way, with no conversion: its high 48 bits are the
millisecond, as in TigerBeetle's own ids.

```elixir
attribute :id, AshTigerBeetle.Type.ID,
  primary_key?: true,
  allow_nil?: false,
  default: &Ash.UUIDv7.generate/0
```

Do not use an integer primary key from a database sequence as an id in tests: the
sequence starts again after a database reset, but the TigerBeetle records stay.

## Store the id before the send

The change reads the id from the written row, inside the database transaction, before it
calls TigerBeetle. So the id is known before the request. When a request has an unknown
outcome (for example `AshTigerBeetle.Error.Client` with `:connection_stopped`), a retry with
the same id is safe: TigerBeetle answers `exists`, which is a success, and stores nothing
twice.

The failed action rolls back its row, so the row cannot hold the id for the retry (ADR
0004). Keep the id where the retry can find it: generate it in the caller and pass it as
an argument or an accepted attribute, for example from an idempotency key of the request.
The same holds for the elements of a list argument: give each element its id before the
call, and send the same ids again.

## Retries

When you do not know whether a request was stored, retry with the same ids, never with new
ones. TigerBeetle answers `exists` for an event it stored, and `exists` is a success. A
retry with new ids stores the events a second time.

* `AshTigerBeetle.Error.Client` with `:not_running`, `:too_much_data`, `:invalid_operation`,
  `:invalid_data_size` or a release status: nothing was stored.
* `AshTigerBeetle.Error.Client` with `:connection_stopped`, `:client_evicted`,
  `:client_closed`, `:client_shutdown` or `:out_of_memory`: the request may be stored. Retry
  with the same ids.
* A refusal that depends on the state (for example `exceeds_credits` or
  `debit_account_not_found`) burns the event's id: a retry with the same id gets
  `id_already_failed`. Fix the cause, then send a new id. A refusal of the input itself (for
  example `ledger_must_not_be_zero`) burns no id.
* A linked chain sent again unchanged is a success, also when the state has changed since
  (a closed Account, a changed balance, a posted pending Transfer): the extension checks the
  stored events with one lookup. A chain sent again with other events is not a retry; each
  event that does not match gets its own error.

## Several Accounts

Use one id attribute for each Account of a row, or a related resource with one row for
each Account. An `{:array, AshTigerBeetle.Type.ID}` attribute is not supported.
