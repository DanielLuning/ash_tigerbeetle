# Creating Accounts and Transfers

This guide shows how to create several Accounts or Transfers in one action, how to make
them all-or-nothing, and which patterns can leave TigerBeetle records without a row.

TigerBeetle cannot undo an Account or a Transfer. When the row rolls back after
TigerBeetle stored an event, the event stays, with no row that points to it. The patterns
below keep that case rare.

The [glossary](glossary.md) defines the TigerBeetle terms and the Ash terms that this guide
uses.

The examples write the changes with `create_transfers/1` and `create_accounts/1`. The
extension imports them from `AshTigerBeetle.Resource.Builtins`.

## A row action or a generic action

The extension has two entry points. They are two different ways to use it, and each gives
you different things.

**A row action** works together with a transactional data layer (AshPostgres). It limits
what you can do, and in return it does work for you:

* The row and the TigerBeetle events succeed or fail together. When TigerBeetle refuses an
  event, the transaction rolls back the row.
* The row can hold the ids of what the action created. The action reads an id from the row
  that the same transaction saves, so the id is recorded with the events. The extension
  never chooses an id: you supply it.
* The extension checks your field specs when the resource compiles, and it returns the
  results of the events on the record.

The limits: an action takes one Transfer change and one Account change, and the Transfer
change comes last. Several Transfers go as one linked chain in one request. Only create and
update actions can have them, and bulk actions are not supported.

**A generic action** works with any data layer, or none. It is open: you send any list of
Accounts or Transfers, with independent and linked events mixed, and you can read from
TigerBeetle. The extension records nothing for you:

* You decide where to save the ids of the Accounts and Transfers that you created. No row
  exists unless you make one.
* You read each result to see which events TigerBeetle stored, and you retry with the same
  ids.
* You keep any row of your own in step with the events. Nothing rolls back.

```elixir
# A row action: saves a row and sends the Transfer in the same database transaction.
create :pay_out do
  accept [:id, :amount]
  change create_transfers(transfers: [[id: {:attribute, :id}, ...]])
end

# A generic action: sends Transfers from a list, and saves no row.
tigerbeetle_create_transfers :send_transfers
```

`:pay_out` and `:send_transfers` are example names. `create_transfers` and
`tigerbeetle_create_transfers` are names of the extension.

| | Row action | Generic action |
|---|---|---|
| **What it does** | Saves a row and, in the same transaction, sends the events | Sends the events, or reads from TigerBeetle. It saves no row and opens no transaction |
| **Data layer** | AshPostgres | Any, or none |
| **Who records the ids** | The row, when you keep them in attributes | You |
| **Input** | The row's attributes and arguments. Each TigerBeetle field has a source, for example `{:attribute, :id}` | A list argument of Transfers or Accounts, a list of ids, or filter fields |
| **Success returns** | The saved row. The results of the events are in its metadata | A list with one result for each event |
| **TigerBeetle refuses an event** | The action returns `{:error, _}`, and the row is rolled back | The refusal is one element of the list, and the action still returns `{:ok, results}`. Match each element: a stored event is an `AshTigerBeetle.CreateTransferResult`, a refused event is an `AshTigerBeetle.Error.CreateTransfer` |
| **Several events** | One linked chain, in one request | Any list, in requests of at most `request_events_max` events. Independent events are allowed |
| **Retry** | With the same ids. A failed action rolls back its row, so keep the ids in the caller | With the same ids |

To choose, ask: must a row exist exactly when the events exist? If it must, for example a
deposit with its wallet row, use a row action. If no row is involved, the events are
independent, the list is longer than one request, or you read from TigerBeetle, use a
generic action. A generic action leaves the records to you. See "Many events without a
row".

## Results on the record

When every event is stored, the record's metadata holds one result for each event, in
list order: `:tigerbeetle_transfers` holds `AshTigerBeetle.CreateTransferResult` structs,
`:tigerbeetle_accounts` holds `AshTigerBeetle.CreateAccountResult` structs. Each has the
event's `id`, and TigerBeetle's `timestamp` and `status` (`:created`, or `:exists` for a
retry with the same fields).

```elixir
[%AshTigerBeetle.CreateTransferResult{id: id, timestamp: timestamp, status: :created}] =
  payment.__metadata__.tigerbeetle_transfers
```

The resource declares the metadata on each action with a change, so
`Ash.Resource.Info.action/2` lists it. A `metadata` declaration you write yourself with
the same name stays as you wrote it.

## Several Transfers from a list argument

An action can take its Transfers from a list argument of `AshTigerBeetle.Transfer`
structs. Each element is one Transfer, in list order. On a row action, the elements go in
one request, and several elements must form one linked chain (see the next section):

```elixir
create :pay_out do
  accept [:reference]
  argument :transfers, {:array, AshTigerBeetle.Transfer}, allow_nil?: false

  change create_transfers(transfers: {:argument, :transfers})
end
```

Each element needs an `id` and an `amount`. To send an amount of 0, write 0. A key that
is not a Transfer field is refused, so a misspelled key cannot send its field as 0. The
same works for Accounts with `AshTigerBeetle.Account` and `create_accounts/1`.

An error on an element has the path `[:transfers, index]` and the struct field in
`fields`, so a nested form can show it on the right row.

## Several Transfers on a row action: one linked chain

TigerBeetle processes each event on its own, unless the events are linked. Without links,
a refused second Transfer would leave the first one stored while the row rolls back. The
extension does not allow that state: a row action (create or update) sends several
Transfers only as one linked chain, which TigerBeetle stores all or nothing. Set `linked`
on every event except the last:

```elixir
Payout
|> Ash.Changeset.for_create(:pay_out, %{
  reference: "order-17",
  transfers: [
    %{id: id_1, debit_account_id: buyer, credit_account_id: seller, amount: 950,
      ledger: 1, code: 1, flags: [:linked]},
    %{id: id_2, debit_account_id: buyer, credit_account_id: fees, amount: 50,
      ledger: 1, code: 2}
  ]
})
|> Ash.create()
```

The extension does not set `linked` for you; it refuses a list that is not one chain,
before any request:

* a list argument: `Ash.Error.Changes.InvalidArgument` on the argument, before the row is
  written;
* static specs with literal flags: a compile error;
* static specs whose flags come from an argument or a template: `Ash.Error.Changes.InvalidChanges`
  before the row is written; from an attribute or a function: the same error after the
  write and before the request, so the row rolls back and nothing reaches TigerBeetle.

One event without `linked`, and an empty or `nil` list, are allowed. An action takes one
Transfer change: two changes would send two requests, which cannot be one chain (a compile
error). An action also takes one Account change. Independent Transfers, where each may succeed
or fail on its own, go through the generic action `AshTigerBeetle.Actions.CreateTransfers`, which writes no row.

## Fields that every Transfer shares: defaults

The Transfers of one chain often share a ledger and a code. The `defaults` option sets
them once; each static spec takes the fields it does not set itself:

```elixir
create :pay do
  accept [:ledger, :amount, :fee, :seller_account_id, :fee_account_id]
  argument :from_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
  argument :fee_transfer_id, AshTigerBeetle.Type.ID, allow_nil?: false

  change create_transfers(
           transfers: [
             [id: {:attribute, :id}, credit_account_id: {:attribute, :seller_account_id},
              amount: {:attribute, :amount}, flags: [:linked]],
             [id: {:argument, :fee_transfer_id}, credit_account_id: {:attribute, :fee_account_id},
              amount: {:attribute, :fee}, code: 2]
           ],
           defaults: [
             debit_account_id: {:argument, :from_account_id},
             ledger: {:attribute, :ledger},
             code: 1
           ]
         )
end
```

The second Transfer sets its own `code`, so it sends code 2. A default takes the same
sources as a spec field, and the same compile-time checks run on the result. A warning
about a field from `defaults` names each spec that receives it (`transfers[0]`,
`transfers[1]`, ...).

* Only `debit_account_id`, `credit_account_id`, `ledger`, `code`, `user_data_128`,
  `user_data_64` and `user_data_32` take a default. `id`, `amount`, `flags`, `pending_id`,
  `timeout` and `timestamp` stay on each spec: a default for one of them is a compile
  error.
* A post or void spec takes the defaults too. Its `ledger`, `code` and account ids must
  then equal those of the pending Transfer. TigerBeetle 0.18.1 accepts equal values, also
  in one linked chain with the pending Transfer.
* A list argument (`transfers: {:argument, name}`) takes no defaults: a compile error. Set
  the fields on each element. `defaults: []` is the same as no defaults.

`create_accounts/1` takes `defaults` too, for `ledger`, `code` and the three user data
fields.

To write a ledger or a code as a name and not as an integer, see the
[names guide](names.md).

## Amounts and Money

An amount is a u128 count of the smallest unit of the ledger's asset (euro cents, for
example). The extension has no Money form for `amount`. When your application holds `Money`
values (the `ex_money` package), `AshTigerBeetle.Amount` converts both ways with the asset
scale, which you give to each call:

```elixir
AshTigerBeetle.Amount.from_money(Money.new(:EUR, "10.50"), :EUR, 2)
#=> {:ok, 1050}

AshTigerBeetle.Amount.to_money(1050, :EUR, 2)
#=> {:ok, Money.new(:EUR, "10.50")}
```

The conversion is exact. An amount with more places than the scale gives is an error and not
a rounding, and so are a negative amount, an amount above 2^128 - 1, and a `Money` in another
currency. The module exists only when `ex_money` is a dependency of your application; the
extension needs neither it nor `ash_money` for anything else.

In a change, call `from_money!/3` in a function source (a capture, with the changeset and the
record as arguments):

```elixir
change create_transfers(
         transfers: [
           [
             id: {:attribute, :id},
             debit_account_id: {:argument, :from_account_id},
             credit_account_id: {:attribute, :account_id},
             amount: &__MODULE__.price_amount/2,
             ledger: MyApp.Ledger.integer!(:eur),
             code: MyApp.TransferCode.integer!(:deposit)
           ]
         ]
       )

def price_amount(_changeset, record),
  do: AshTigerBeetle.Amount.from_money!(record.price, :EUR, 2)
```

To show a balance as `Money`, write a calculation of your own over the Account calculation
and call `to_money/3` in it. The extension has no option for this: what a "balance" is
depends on how your application uses its Accounts.

## The rollback needs the transaction of the action

The changes call TigerBeetle inside the database transaction of the action. When
TigerBeetle refuses an event, the action fails, and the transaction rolls back the row.
This is why an action that saves a row and creates Accounts or Transfers needs the
AshPostgres data layer. On a data layer with no transaction, such as ETS, the row stays
(measured with ETS). Two Ash settings remove that rollback:

* **`transaction? false` on the action** does not compile on an action with an
  AshTigerBeetle change. With no transaction, the row stays when TigerBeetle refuses an
  event. To record a failure on a row, use a second action, or an `after_transaction` hook,
  which runs after the rollback.
* **`rollback_on_error?: false` on the call**, for example
  `Ash.create(changeset, rollback_on_error?: false)`. Ash then commits the transaction and
  returns the error of the refused event. The row stays, with no Transfer or no Account
  behind it (measured with Ash 3.38.1). The extension cannot see this option, and it is
  your explicit choice: use it only when your code handles such a row.

### Why the call is inside the transaction

Ash's guide "Multi-Step Actions" says when each hook runs. It names `before_transaction`
and `after_transaction` for work with external services, and its third example calls a
service in `before_transaction` so that the transaction stays short. For compensation
across services it names Reactor, and for durable work Oban. The same example also calls a
service in `after_action`, inside the transaction.

The changes call TigerBeetle in an `after_action` hook, inside the transaction. The reason
is the rollback. In `before_transaction`, the row is not saved yet, so an insert that fails
after the call leaves events with no row. In `after_transaction`, the row is committed, so
a refusal of TigerBeetle leaves a row with no events. Inside the transaction, a refusal
rolls back the row.

The cost: the transaction stays open while TigerBeetle answers, and each create holds a
database connection for that time (see [Throughput](#throughput)). Three other forms
change what the cost and the gap are:

* A generic action opens no transaction and holds no database connection while it waits.
  It writes no row, so nothing rolls back (see
  [One event on a hot path](#one-event-on-a-hot-path)).
* A background job sends the events after the request: the request commits the row, and
  the job runs the action with the change later. The call is then inside the transaction
  of the job, not of the request, and a failed job runs again with the same ids (see
  [A background job with AshOban](#a-background-job-with-ashoban)). The extension has no
  outbox of its own.
* A pending Transfer with a `timeout` does not shorten the transaction. It limits the gap:
  when the row rolls back after TigerBeetle stored the reservation, the `timeout` releases
  it (see [Reserve, then post or void](ledger-patterns.md#reserve-then-post-or-void)).

## Patterns that are not all-or-nothing

These patterns can still leave stored events without a row. The extension detects only
the order of changes in the second one, and not a hook that is added at run time.

* **Several creates in one transaction.** `Ash.create` calls inside `Ash.transaction/3`
  or `Repo.transaction/2` share one database transaction. When a later call fails, every
  row rolls back, but the Transfers of the earlier calls stay. Put the events in one
  record and link them instead. `manage_relationship` without `bulk?: true` is this
  pattern too: it creates each related record with its own create, inside the transaction
  of the parent's action.
* **A step after the Transfer change.** When a change or an `after_action` hook that runs
  after the Transfer change fails, the Transfer stays and the row rolls back. Put the
  Transfer change last in the action. A change in the action after the Transfer change
  does not compile; a validation after it is allowed. Ash turns a non-dynamic `emit` into a
  change in its place. After the Transfer change, an `emit` in phase `:after_action` (Ash's
  default) does not compile: its listener runs after TigerBeetle stored the Transfer, and a
  failed listener rolls back the row. An `emit` in phase `:before_action` (it runs before
  the Transfer is sent) or `:after_transaction` (it runs after the commit) compiles in any
  position. An `emit` with `dynamic?: true` is not in the list of changes, so the check
  does not see it: it runs where the hook that calls it runs. A change in the
  resource-level `changes` section runs after the
  action's changes, so one whose `on` covers the action gives a compile warning. To state
  that it stays out of the action, add `where: [negate(action_is(:name))]` with the action's
  name (Ash then never runs it there), or move it into the action before the Transfer
  change. The check reads the order of the changes, the phase of an `emit`, and this
  `where` form only.
* **An `after_action` hook added at run time.** Ash runs the `after_action` hooks in the
  order in which they were added, and the Transfer change adds its hook when the change
  runs. A hook that a `before_action` hook adds, and a hook that the caller adds with
  `Ash.Changeset.after_action/2` after `for_create`, run after the Transfer request:
  when they fail, the Transfer stays and the row rolls back (checked for a create
  action). No check sees them. Add such a hook in `change/3` of a change before the Transfer change, or add
  it with `prepend?: true`: then it runs before the request.
* **A listener of an Ash signal that writes events.** The rows of the emitter and the
  listener can roll back while the events stay. See "Ash signals".
* **A commit that fails** after TigerBeetle answered. TigerBeetle cannot roll back, so the
  Transfer stays and the row is gone. This is rare.

## Bulk actions are not supported yet

Ash bulk actions refuse the AshTigerBeetle changes with
`AshTigerBeetle.Error.BulkNotSupported`, before any TigerBeetle request. In a bulk create,
Ash rolls back the rows of the whole Ash batch when one record fails, while TigerBeetle keeps
the events it stored for the other records.

The refusal also covers a code interface called with a list of inputs, and
`manage_relationship` with its option `bulk?: true`. Use `Ash.create` for each record, or
`manage_relationship` without `bulk?: true` (see "Several creates in one transaction"
above).

### A background job with AshOban

An AshOban trigger runs an update action in one of two ways. On an atomic update action
(the default of Ash), it calls `Ash.bulk_update`, and the changes refuse it: the job fails at
each attempt. On an action with `require_atomic? false`, it calls `Ash.update` for each
record, and the changes work. So for a trigger that sends events:

* give its update action `require_atomic? false`;
* give the trigger no `chunks`, which also run as bulk calls;
* take the ids of the events from attributes of the record, not from an argument default.
  Oban runs a failed job again. When TigerBeetle stored an event and the database commit
  failed, the next run sends the same id, TigerBeetle answers `exists`, and the extension
  counts it as stored. A new id for each run would store a second event;
* give the trigger more than one attempt (`max_attempts`; AshOban's default is one), so a
  short network problem does not fail the record;
* stop the job after a refusal that depends on the state (a transient status, such as
  `exceeds_credits`). It burns the id: each later attempt gets `id_already_failed`. Give
  the trigger an `on_error` action that marks the record. To send it again, use a new id
  only after a burned id, when TigerBeetle stored nothing for it; after any other error,
  use the same id, because the event may be stored.

A trigger on a generic action, and a scheduled action, call `Ash.run_action` once for each
job, not a bulk call, so the refusal does not apply to them. The recipes in `examples/recipes` have
a payout that a trigger sends (`Recipes.Payout`), with tests of the three rules.

### Reactor

`Ash.Reactor` runs the actions of the extension in its steps:

* A `create`, `update` or `action` step calls `Ash.create`, `Ash.update` or
  `Ash.run_action` once, and the changes run as in any other call.
* A `bulk_create` or `bulk_update` step is a bulk call, and the changes refuse it.
* A stored event cannot be deleted, so the undo of a step adds events. Name an update
  action as the step's `undo_action`; it sends the reversing Transfer (debit and credit
  swapped). Take the id of the reversing Transfer from an attribute that the row stored
  when it was created, so that a retried undo sends the same id. Ash passes the changeset
  of the step as the argument `changeset`, so the action declares it.
* A `transaction` block rolls back the rows of its steps when a later step fails, but not
  the events that TigerBeetle stored: each Transfer of an earlier step stays, with no row.
  The `undo` option `:outside_transaction` runs no undo inside the block, on the reason
  that the rollback undoes the work; for an event it does not. Inside a `transaction` block,
  use `undo :always`: Reactor runs the undo before the rollback, so the reversing Transfer
  is stored, and the two Transfers cancel out. Or put the events in one action as a linked
  chain, which TigerBeetle stores or refuses as a whole.

### Ash signals

An action with the Account change or the Transfer change cannot listen to an Ash signal.
Ash runs a create or update listener as a bulk action, and the changes refuse bulk actions,
so such a listener does not compile. The check does not depend on the delivery: Ash tells
a delivery that runs listeners later, in a job for example, to run them with the same
function as the default delivery. Listen with a generic action, and write the events in it:

```elixir
signals_in do
  from MyApp.Shop.Signals do
    on :order_paid, :record_payment
  end
end

actions do
  action :record_payment do
    argument :signal, MyApp.Shop.Signals.OrderPaid, allow_nil?: false

    run fn input, context ->
      signal = input.arguments.signal
      payment = %{id: signal.payment_id, amount: signal.amount, from: signal.customer_account_id}

      MyApp.Payment
      |> Ash.Changeset.for_create(:pay, payment, Ash.Context.to_opts(context))
      |> Ash.create()
      |> case do
        {:ok, _payment} -> :ok
        {:error, error} -> {:error, error}
      end
    end
  end
end
```

* `Ash.Context.to_opts(context)` gives the call the actor and the tenant of the emitter, so
  the tenant check runs on the events of the listener.
* A listener can also send the events with a generic create action. That action gives a
  refused event as a result, not as an error (see "Many events without a row"), so the
  listener must find it in the results and return an error. A listener that returns `:ok`
  for any `{:ok, results}` hides the refusal, and the emit succeeds. With `batch?: true`, the
  listener gets every signal of one `Ash.Signals.emit_many/5` call at once, and can send
  their events in one request.
* The emitter and the listener are never one all-or-nothing write. A signal of phase
  `:after_action` (Ash's default) runs the listener inside the emitter's transaction: a
  refused event in the listener fails the emitter, and its row rolls back. When the emitter
  fails after the listener ran, for example in a later change or in a second listener of the
  same signal, the rows roll back and the events of the listener stay. A signal of phase
  `:after_transaction` runs the listener after the commit: a refused event gives the
  emitter an error, and its row stays. Inside an outer transaction, that listener runs
  while the outer transaction is still open, so a rollback of it leaves the events. A
  signal of phase `:before_action` runs the listener before the emitter writes its row,
  so when that write fails, the events of the listener stay.
* Take the ids of the events from the signal's data, which the emitter fills from its row
  or its arguments. A retry of the emitter then sends the same ids, and a stored event
  answers `exists`, which is a success. Do not take an id from `signal_id`: Ash makes a new
  one for each emit, so a retry stores a second event.

## Update actions

The changes also work in update actions, which stay atomic:

```elixir
update :top_up do
  argument :transfer_id, AshTigerBeetle.Type.ID, allow_nil?: false
  argument :from_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
  argument :amount, AshTigerBeetle.Type.Amount, allow_nil?: false
  change atomic_update(:deposit, expr(deposit + ^arg(:amount)))

  change create_transfers(
           transfers: [
             [id: {:argument, :transfer_id}, debit_account_id: {:argument, :from_account_id},
              credit_account_id: {:attribute, :account_id}, amount: {:argument, :amount},
              ledger: {:attribute, :ledger}, code: 3]
           ]
         )
end
```

The change runs after the write, so an `atomic_update` expression has already run and an
`{:attribute, name}` source reads the new value. A refused event rolls back the update. Give
each event a new id, usually from an argument: the row's own id is taken by
the event of its create action.

Keep a value that money depends on in the database: use an `atomic_update` expression,
not a change that computes the value in Elixir from the row it read. Ash refuses such a
change on an atomic action, which protects against two updates at once overwriting each
other. A bulk update is refused before any request.

An `AshTigerBeetle.Type.Amount` attribute checks the result of an `atomic_update` expression
in the database: a value below 0 or above 2^128 - 1 fails the action as invalid input
before the write and before any request. The check needs `"ash-functions"` in the repo's
`installed_extensions/0` (AshPostgres's installer adds it); without it, set
`constraints: [atomic_range_check?: false]` on the attribute. Ash skips this check for an
expression given as `{:atomic, expr}` (`cast_atomic?: false`); the type's moduledoc shows a
check constraint for that case.

## Temporal resources: writes at now only

On a temporal resource (the `temporal` section of Ash), every row is valid for a period,
and a write takes effect as of an instant, its `as_of`. Both changes declare
`temporal_safe?/1`, so Ash runs them there, with one limit: they let only a write at now
through.

TigerBeetle stores each event at the time of its cluster, when the request arrives. A write
with no `as_of` gets the time of now from Ash, so the row and its events have the same time,
to within the duration of the request. A write with an `as_of` of its own (an instant more
than 5 seconds in the past, an instant in the future, or a period) would make the row valid
from another time than its events. The changes refuse it with
`AshTigerBeetle.Error.DatedWrite` (class `invalid`), before any request, and the row rolls
back:

```elixir
MyApp.Wallet
|> Ash.Changeset.for_create(:open, input, as_of: ~U[2026-03-01 00:00:00Z])
|> Ash.create()
#=> {:error, %Ash.Error.Invalid{errors: [%AshTigerBeetle.Error.DatedWrite{...}, ...]}}
```

The check covers create and update actions, atomic or not, and an `as_of` that the caller
sets after Ash built the changeset (`Ash.Changeset.as_of/2`).

An `as_of` at most 5 seconds before now counts as now, and so does `as_of: :now`. A write
nested in an action at now, for example an `Ash.create` in the hook of a create with the
context of that create, gets the instant of that action as its `as_of`, and Ash does not
mark it as now. A deliberate back-dated write is days or months old. A write that was
back-dated on purpose by less than 5 seconds gives a row and events at most 5 seconds
apart. A nested write that starts more than 5 seconds after its parent action is refused.

The generic actions and the calculations are not checked by Ash for temporal safety, and
they ignore `as_of`. The Account calculation gives the balance of now on a read as of
another time (see [the reading guide](reading.md#the-account-of-a-row)).

A temporal resource on AshPostgres needs PostgreSQL 18 or later and the `btree_gist`
extension.

## No destroy actions

A stored event is immutable: TigerBeetle never deletes an Account or a Transfer. A destroy
action would delete the row that holds the ids of its events, so the changes do not compile
in a destroy action, a soft destroy included. To close a row, use an update action that marks it
closed and sends the closing events:

```elixir
update :close do
  argument :transfer_id, AshTigerBeetle.Type.ID, allow_nil?: false
  argument :to_account_id, AshTigerBeetle.Type.ID, allow_nil?: false
  change set_attribute(:closed, true)

  change create_transfers(
           transfers: [
             [id: {:argument, :transfer_id}, debit_account_id: {:attribute, :account_id},
              credit_account_id: {:argument, :to_account_id}, amount: {:attribute, :deposit},
              ledger: {:attribute, :ledger}, code: 4]
           ]
         )
end
```

The `closed` attribute is the app's marker. To close the TigerBeetle Account too, send a
pending Transfer with `closing_debit` or `closing_credit`: TigerBeetle then refuses new
Transfers on that Account until the closing Transfer is voided.

A destroy action without these changes is the app's business: the extension does not look
at it.

## Many events without a row

`AshTigerBeetle.Actions.CreateTransfers` and `AshTigerBeetle.Actions.CreateAccounts` are
generic actions. They send a list argument in requests of the configured size (see
"Size"), write no row and open no transaction. Declare one in one line:

```elixir
actions do
  tigerbeetle_create_transfers :send_transfers
  tigerbeetle_create_accounts :open_accounts
end
```

`tigerbeetle_create_transfers` adds the argument `transfers`, a list of
`AshTigerBeetle.Transfer` that is never nil (an empty list sends nothing), the return type
and the run module. It takes a `do` block with every option and entity of an Ash `action`,
for example a `description`, a `prepare` or an argument of your own. It is the short form
of this action. Write the action out when the list argument needs another name:
`run {AshTigerBeetle.Actions.CreateTransfers, argument: :payouts}`.

```elixir
action :send_transfers, {:array, AshTigerBeetle.CreateTransferResult} do
  argument :transfers, {:array, AshTigerBeetle.Transfer}, allow_nil?: false
  run AshTigerBeetle.Actions.CreateTransfers
end
```

A resource that only has generic actions saves no row, so it needs no data layer: a
`use Ash.Resource` with your domain and `extensions: [AshTigerBeetle.Resource]` is enough.
The long form needs the extension too: on a resource without it, the action raises when it
runs. An action that saves a row and creates Accounts or Transfers in the same action needs
AshPostgres, because only a database transaction can roll back the row when TigerBeetle
refuses an event.

The action sends every Transfer in its list, between any Accounts. Unless the app means
to offer that, make the action private (`public? false` in its `do` block), so an API
extension such as AshJsonApi or AshGraphql does not expose it, or guard it with a policy (see
the [policies guide](policies.md)).
The same holds for the long form, and for an Account create.

The example does not name the action `:create_transfers`. A code interface
`define :create_transfers` on the resource would define `create_transfers/1` in the
resource module, where the extension already imports `create_transfers/1`. A call to it
without a module name then does not compile ("imported
AshTigerBeetle.Resource.Builtins.create_transfers/1 conflicts with local function"). Give
the action or the code interface another name, or call the function as
`__MODULE__.create_transfers(...)`. `AshTigerBeetle.Resource.Builtins` lists the fixes.

The action returns one result for each event, in list order. A stored event gives an
`AshTigerBeetle.CreateTransferResult` (`id`, `timestamp`, `status` `:created` or
`:exists`); a refused event gives the `AshTigerBeetle.Error.CreateTransfer` that names it
(`id`, `status`, `index`, `chain`, `path`). A refusal is a result, not an action error, so
match each result's struct: some events can be stored while others are refused, unless
they are linked.

```elixir
refused = for %AshTigerBeetle.Error.CreateTransfer{} = error <- results, do: error
```

The action returns `{:error, _}` only when nothing was sent or the outcome is unknown; retry
then with the same ids: a stored event answers `exists`, which is a success. A retry with
new ids creates the stored events a second time.

The action opens no transaction and records nothing: your app saves the ids of the
Accounts and Transfers that it created, and keeps any row of its own in step with the
events. A list of one event is also a use: see
[One event on a hot path](#one-event-on-a-hot-path). The recipes in `examples/recipes` show a hold with a status that the app reads back
from TigerBeetle.

## Size

The replica sets how many events one request can hold. The extension cannot read that
limit: the TigerBeetle client learns it when it connects, but it does not give it to the
application. So you set it in the app config:

```elixir
config :ash_tigerbeetle, request_events_max: 8189
```

Two limits are measured with TigerBeetle 0.18.1:

* A replica in the default configuration takes 8189 Accounts or Transfers in one request.
  8190 get `:too_much_data`. This is the default of `request_events_max`.
* A replica started with `--development` uses a smaller TigerBeetle batch size: it takes
  253, and 254 get `:too_much_data`. `mix ash_tigerbeetle.start` always passes
  `--development`, so set 253 in the config of the environments that use it (dev and
  test).

Set the limit of the smallest replica that the environment uses. With the value:

* the generic actions split their list into requests of at most that many events, one
  request after another. A linked chain is never cut over two requests, so a chain longer
  than the value is an input error before any request.
* a row action sends its events in one request. More events than the value is an input
  error before any request.
* a lookup is split in the same way.

A value higher than the limit of the replica gets `AshTigerBeetle.Error.Client` with the
reason `:too_much_data`, and nothing of that request is stored. That is a configuration
error: lower the value. The error gives the count of events of the request in its field
`events` and in its message:

    TigerBeetle create_transfers failed: too_much_data (8190 events in one request)

When a generic action splits its list, a later request can fail as a whole after an
earlier one was stored, for example when the client stops. The action then returns
`{:error, _}`. Retry the same list with the same ids: the stored events answer `exists`.

## One event on a hot path

A generic action also suits one event that runs often, for example a rate limiter that
reserves a unit for each request with a pending Transfer (TigerBeetle's recipe "Rate
Limiting"). It writes no row and opens no transaction, so no database connection waits for
TigerBeetle, and the size of the Ecto pool does not limit how many calls the client can
merge (see [Throughput](#throughput)).

The action takes a list, so build the list in a function of your own:

```elixir
def take(user_account_id, units) do
  transfer = %{
    id: AshTigerBeetle.ID.generate(),
    debit_account_id: user_account_id,
    credit_account_id: @operator_account_id,
    amount: units,
    ledger: @limit_ledger,
    code: 1,
    flags: [:pending],
    timeout: 60
  }

  case MyApp.RateLimit
       |> Ash.ActionInput.for_action(:send_transfers, %{transfers: [transfer]})
       |> Ash.run_action() do
    {:ok, [%AshTigerBeetle.CreateTransferResult{}]} -> :ok
    {:ok, [%AshTigerBeetle.Error.CreateTransfer{status: :exceeds_credits}]} -> :limited
    other -> other
  end
end
```

`MyApp.RateLimit`, `@operator_account_id` and `@limit_ledger` are examples. The user
Account has the flag `debits_must_not_exceed_credits` and got its limit from the operator
Account once. Nothing posts or voids the reservation: when the `timeout` ends, the units
return.

* A new id on each call is safe here because the reservation expires. A retry after a lost
  reply then reserves the units twice, until the `timeout` ends. For an event that must
  happen once, store the id before the send (see
  [Store the id before the send](ids.md#store-the-id-before-the-send)).
* The recipes in `examples/recipes` have this limiter for the request rate and for
  bandwidth (`Recipes.RateLimit`).

## Throughput

TigerBeetle's client merges calls that wait at the same time into one request. So
concurrent single creates, for example with `Task.async_stream/3`, can share requests.

TigerBeetle's client never splits one call, and a merged request stays within the limit
of the replica: 600 concurrent single calls to a replica with a limit of 253 are all stored, in 3
or more requests.

Each create holds a database connection while it waits for TigerBeetle, because the call
runs inside the action's transaction. The size of the Ecto pool therefore limits how many
calls can wait at the same time, and so how many can be merged. One benchmark (one
developer machine, TigerBeetle 0.17.9, 100 concurrent single creates with one Transfer
each) gave these numbers:

| Pool size | Largest request | Added cost of TigerBeetle for 100 creates |
|---|---|---|
| 10 | 9 events | 13 to 16 ms |
| 50 | 49 events | not recorded |
| 100 | 86 to 95 events | 2 to 3 ms |

The client merges at most about the pool size minus 1 calls. Set the pool size for the
concurrency that you need, and measure on your own hardware.

### A long list

A list argument of `AshTigerBeetle.Transfer` or `AshTigerBeetle.Account` is cast as one
list: each element once, field by field. Ash's usual cast of a list of typed structs
checks each element several times, and a long list then spends most of its time in
garbage collection.

A generic action with a list of more than one request still costs a little more than
twice as much when the list doubles. The cause is garbage collection in the process that
calls the action: the list, the events and the results are all live at the same time, so
the process collects a large heap several times. One benchmark (one developer machine,
TigerBeetle 0.17.9, a replica that takes 8189 events in one request, each call in a new
process) gave these numbers:

| Transfers | Whole call | Whole call, `min_heap_size` 4M words | Same action without TigerBeetle |
|---|---|---|---|
| 8189 (1 request) | 68 ms | 69 ms | 16 ms |
| 16378 (2 requests) | 169 ms | 147 ms | 37 ms |

If your process sends such lists and each millisecond counts, raise the minimum heap size
of that process, for example with `Process.flag(:min_heap_size, 4_000_000)` before the
call (4M words is 32 MB on a 64-bit system), and set it back after the call. The process
keeps the large heap until its next major garbage collection. Or send lists of at most
one request in each call.
