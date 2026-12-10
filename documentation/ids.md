# Filling the id attribute

AshTigerBeetle never generates an id. Every Account and Transfer id comes from a source
you name, usually an attribute of the row. This guide shows the ways to fill that
attribute.

The [glossary](glossary.md) defines the TigerBeetle terms and the Ash terms that this guide
uses.

## The id type

An attribute that supplies an id field (`id`, `debit_account_id`, `credit_account_id`,
`pending_id`, `user_data_128`) must have the type `AshTigerBeetle.Type.ID`. The value is a
lower-case UUID string; the column is Postgres `uuid`. The build fails when the attribute
has another type.

## The helper: `tigerbeetle_id`

The `AshTigerBeetle.Resource` extension adds `tigerbeetle_id` to the `attributes`
section:

```elixir
attributes do
  tigerbeetle_id :id, primary_key?: true
  tigerbeetle_id :account_id
end
```

Add `:ash_tigerbeetle` to `import_deps` in `.formatter.exs`, so `mix format` writes it
without parentheses.

`tigerbeetle_id :account_id` is the same attribute as:

```elixir
attribute :account_id, AshTigerBeetle.Type.ID,
  allow_nil?: false,
  default: &AshTigerBeetle.ID.generate/0,
  public?: true
```

Its defaults:

```elixir
public? true
writable? true
primary_key? false
default &AshTigerBeetle.ID.generate/0
```

It takes the other options of `attribute` too (`default`, `public?`, `writable?`,
`description`, ...), but not `type` and `allow_nil?`: the type is always
`AshTigerBeetle.Type.ID`, and the id is never nil. The attribute is writable, so an
action that accepts it can take the same id on a retry (see "Store the id before the send"
below). It is also public, so `default_accept :*` takes it into every action
without its own `accept`, an update included. A changed id leaves the row without its
Transfer or Account, and a stored event cannot change. Set `writable?: false` on an id that no
action may take, or give each update action its own `accept`.

For an id that may be nil, or that has no default (an Account id that the caller always
passes), write `attribute` with the type:

```elixir
attribute :reopen_transfer_id, AshTigerBeetle.Type.ID, public?: true
attribute :source_account_id, AshTigerBeetle.Type.ID, allow_nil?: false, public?: true
```

### An Account that has a row

When each Account has a row of its own (an Account resource whose primary key is the
Account's id), hold a reference to it as a `belongs_to` with the id type. The attribute
keeps its name, so a spec reads it as before (`{:attribute, :source_account_id}`), and
the database gets a foreign key:

```elixir
relationships do
  belongs_to :source_account, MyApp.Account,
    attribute_type: AshTigerBeetle.Type.ID,
    attribute_public?: true,
    allow_nil?: false
end
```

`MyApp.Account` is an example. A reference to an Account that has no row then stops the
action at the insert, with an `Ash.Error.Changes.InvalidAttribute` "does not exist" on the
attribute. The insert comes before the Transfer change's `after_action` hook, so nothing
is sent. `attribute_public?: true` lets an action accept the attribute; `belongs_to` makes
it private by default. The recipes in `examples/recipes` hold every Account reference
this way.

## A default: `AshTigerBeetle.ID.generate/0`

`tigerbeetle_id` defaults to `AshTigerBeetle.ID.generate/0`. It gives TigerBeetle's
time-based id: unique, and ordered by millisecond, so the ids also sort by time in
Postgres. Inside one millisecond, under concurrency, they are not strictly increasing.

The default is a building block of the app: the extension itself never fills an id.

## The primary key

The row's own key can be the Transfer id. Then the row and its Transfer share one id:

```elixir
tigerbeetle_id :id, primary_key?: true

change create_transfers(transfers: [[id: {:attribute, :id}, ...]])
```

A UUIDv7 key works the same way, with no conversion: its high 48 bits are the
millisecond, as in TigerBeetle's own ids.

```elixir
tigerbeetle_id :id, primary_key?: true, default: &Ash.UUIDv7.generate/0
```

Do not use an integer primary key from a database sequence as an id in tests: the
sequence starts again after a database reset, but the TigerBeetle records stay.

## Store the id before the send

The change reads the id from the written row, inside the database transaction, before it
calls TigerBeetle. So the id is known before the request. When a request has an unknown
outcome (for example `AshTigerBeetle.Error.Client` with `:connection_stopped`), a retry with
the same id is safe: TigerBeetle answers `exists`, which is a success, and stores nothing
twice.

A failed action rolls back its row, so the row cannot hold the id for the retry: the
extension never chooses an id, so only the caller can keep it. And when the reply was lost
after the commit, the caller does not have the row. So keep the id where the retry can
find it: generate it in the caller and pass it as an argument or an accepted attribute,
for example from an idempotency key of the request. A retry passes every id again, never
through the default: a default makes a new id, and a new id is a new event. The same holds
for the elements of a list argument: give each element its id before the call, and send
the same ids again.

## Retries

When you do not know whether a request was stored, retry with the same ids and the same
input, never with new ids. TigerBeetle answers `exists` for an event it stored, and
`exists` is a success. A retry with new ids stores the events a second time.

`exists` means that the event was stored, not that its effect is still in place: a
pending Transfer may have been posted, voided or expired since. The extension cannot know
what a retry means to the app (a catch-up after a lost reply, or a new attempt), so the
app decides whether the current state matters, and reads it when it does.

The rule for a retry: the same ids and the same input give the stored result. Other input
gives an error and changes nothing.

* `AshTigerBeetle.Error.Client` with `:not_running`, `:too_much_data`, `:invalid_operation`,
  `:invalid_data_size` or a release status: nothing of that request was stored. A generic
  action that splits its list into several requests may have stored an earlier request, so
  retry it with the same ids.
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
* An Account that `exists` together with a Transfer that is `created` or `exists` is a
  success. This happens when the first try stored the Account, TigerBeetle refused the
  Transfer, and the row rolled back.

### A create whose row may be saved

The first try may have saved its row and its events, and only the reply was lost. Then a
plain retry fails on the row key (`Ash.Error.Changes.InvalidAttribute`, "has already been
taken"), and no request goes to TigerBeetle. The caller sees an error, although the events
are stored.

The extension has no retry code. The app writes the retry as an upsert with its own
comparison:

```elixir
create :open do
  accept [:id, :account_id, :ledger, :amount, :note]
  argument :from_account_id, AshTigerBeetle.Type.ID, allow_nil?: false

  upsert? true
  upsert_fields []

  upsert_condition expr(
                     id == upsert_conflict(:id) and
                       account_id == upsert_conflict(:account_id) and
                       ledger == upsert_conflict(:ledger) and
                       amount == upsert_conflict(:amount) and
                       note == upsert_conflict(:note)
                   )

  change create_accounts(accounts: [...])
  change create_transfers(transfers: [...])
end
```

* `upsert_fields []` keeps the stored values, also the update timestamp. Postgres still
  writes a new version of the row.
* The `upsert_condition` compares every stored input: the stored row on the left,
  `upsert_conflict(:field)` (the retry's value) on the right. `upsert_conflict` takes an
  atom.
* The same input: the changes run, and TigerBeetle answers `exists` for each event. The
  action succeeds.
* Other stored input: Ash refuses the upsert with `Ash.Error.Changes.StaleRecord`, before
  any request. The error names no field. The row keeps its values.
* A field missing from the condition is not checked: with `upsert_fields []` the retry
  keeps the stored value and drops the new one without an error.
* A nullable field needs the nil-safe form, because `nil == nil` is not true in the
  database:

  ```elixir
  ((is_nil(owner_id) and is_nil(upsert_conflict(:owner_id))) or
     owner_id == upsert_conflict(:owner_id))
  ```

* An argument that the row does not store is not in the condition. TigerBeetle checks it:
  a Transfer field gives an `exists_with_different_*` refusal, and the row rolls back. A
  linked chain is checked by the lookup.
* The same options work on the call, without an action of its own:
  `Ash.create(changeset, upsert?: true, upsert_fields: [], upsert_condition: condition)`
  (with `require Ash.Expr`).

Do not combine the comparison with `return_skipped_upsert?`. With it, Ash returns the
stored row instead of `StaleRecord`: the changes build their requests from the stored row,
TigerBeetle answers `exists`, and the changed input is dropped without an error.

A plain `upsert? true` with no comparison writes every given field onto the saved row. A
field that TigerBeetle never sees is overwritten, and the action succeeds.

#### By another identity

With `upsert_identity` (for example an app key `:ref`), compare the id attributes as well.
Without that comparison, a retry with the same key and a new id rewrites the row's primary
key, TigerBeetle creates a second Transfer under the new id, and the action succeeds. The
money moves twice. TigerBeetle deduplicates by id only; it cannot see the app's key.

### An update

Ash has no upsert for an update. A retry of a committed update runs the update again:
TigerBeetle answers `exists`, but an expression such as `amount + ^arg(:by)` changes the
row a second time. Then the row and TigerBeetle disagree.

So keep one row for each Transfer that moves money: a money move that changes row values is
a create of its own row, and the create pattern above covers its retry. Use an update only
for a row change that gives the same result when it runs twice.

When an update must move money, the app can keep the last Transfer id on the row and skip
the change when the update repeats it:

```elixir
change atomic_update(
         :amount,
         expr(
           if is_nil(last_transfer_id) or last_transfer_id != ^arg(:transfer_id) do
             amount + ^arg(:by)
           else
             amount
           end
         )
       )

change set_attribute(:last_transfer_id, arg(:transfer_id))
```

A field that TigerBeetle never sees needs an `error/2` expression for a repeat with other
input. This guard covers only the immediate retry: after a later update with another
Transfer id, a retry of the first update changes the row again.

### Policies

A simple policy check works on the retry, and a refused actor sends no request. A filter
check that needs the row is refused before any write, as on a plain create: Ash runs that
check after TigerBeetle stored the Transfer, so a failed check would leave the Transfer
without a row. The [policies guide](policies.md) shows the rewrites.

## Several Accounts

Use one id attribute for each Account of a row, or a related resource with one row for
each Account. An `{:array, AshTigerBeetle.Type.ID}` attribute is not supported.
