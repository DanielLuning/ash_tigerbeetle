# Ledger patterns

This guide shows three patterns built from TigerBeetle features: reserve an amount and
post or void it later, close an Account (also with its balance moved in the same chain),
and migrate existing balances with `imported`.
The extension adds no mode for them; each is an ordinary list of events.

The [glossary](glossary.md) defines the TigerBeetle terms and the Ash terms that this guide
uses.

## Reserve, then post or void

A pending Transfer reserves an amount: it counts in `debits_pending` and
`credits_pending`, and the Accounts' limits see it. Later a post moves it, or a void
releases it.

```elixir
create :hold do
  accept [:ledger, :amount, :debit_account_id, :credit_account_id]

  change create_transfers(
           transfers: [
             [id: {:attribute, :id}, debit_account_id: {:attribute, :debit_account_id},
              credit_account_id: {:attribute, :credit_account_id}, amount: {:attribute, :amount},
              ledger: {:attribute, :ledger}, code: 2, flags: [:pending], timeout: 3600]
           ]
         )
end

update :capture do
  argument :post_id, AshTigerBeetle.Type.ID, allow_nil?: false
  argument :amount, AshTigerBeetle.Type.Amount, allow_nil?: false

  change create_transfers(
           transfers: [
             [id: {:argument, :post_id}, pending_id: {:attribute, :id},
              amount: {:argument, :amount}, flags: [:post_pending_transfer]]
           ]
         )
end
```

* A post or void can leave the accounts, `ledger` and `code` at 0: TigerBeetle takes them
  from the pending Transfer.
* To post the whole amount, send `amount: AshTigerBeetle.Type.Amount.amount_max()`. An
  amount of 0 posts 0 and still resolves the hold. A void with amount 0 voids the whole amount.
* **The timeout is the backstop.** The hold is stored when the action that wrote it
  commits. If the row rolls back after TigerBeetle stored the hold (for example, the commit
  fails), the hold stays, because TigerBeetle does not roll back with the row, and nothing
  posts or voids it. A `timeout` (in seconds) releases it then. Choose it longer than your
  slowest normal capture. A post after the timeout gets `pending_transfer_expired`.
  A static pending Transfer with no `timeout` source gives a compile warning, unless it
  is a closing or an imported Transfer, or a later Transfer of the same list posts or voids
  it. For a hold with no timeout, write `timeout: 0`.
* A second post or void of the same hold gets `pending_transfer_already_posted` or
  `pending_transfer_already_voided`.

## Close an Account

A pending Transfer with `closing_debit` or `closing_credit` closes its debit or credit
Account. Afterwards TigerBeetle refuses new Transfers on it with
`debit_account_already_closed` or `credit_account_already_closed`.

```elixir
[id: closing_id, debit_account_id: account_id, credit_account_id: other_id,
 amount: 0, ledger: 1, code: 9, flags: [:pending, :closing_debit]]
```

* The closing Transfer must be pending. It can move an amount too, or 0.
* To open the Account again, void the closing Transfer:
  `[id: new_id, pending_id: closing_id, amount: 0, flags: [:void_pending_transfer]]`.
* Give the closing Transfer no `timeout` unless the Account should open again by itself.
* A retry of the identical Account create after the close gets
  `exists_with_different_flags`: the stored Account has the `closed` flag.

### Move the balance, then close

TigerBeetle's recipe "Closing Accounts" moves the net balance to a control Account in the
same chain as the close. A balancing Transfer with the largest amount moves what the
Account has, so the application needs no lookup of the balance first. The closing
Transfer, linked after it, moves 0. For an Account with a credit balance (credits are more
than debits):

```elixir
create :close_credit_balance do
  accept [:id, :balancing_transfer_id, :account_id, :control_account_id, :ledger]

  change create_transfers(
           defaults: [ledger: {:attribute, :ledger}, code: 9],
           transfers: [
             [id: {:attribute, :balancing_transfer_id},
              debit_account_id: {:attribute, :account_id},
              credit_account_id: {:attribute, :control_account_id},
              amount: AshTigerBeetle.Type.Amount.amount_max(),
              flags: [:linked, :balancing_debit]],
             [id: {:attribute, :id},
              debit_account_id: {:attribute, :account_id},
              credit_account_id: {:attribute, :control_account_id},
              amount: 0, flags: [:pending, :closing_debit]]
           ]
         )
end
```

* `balancing_debit` makes TigerBeetle move less than `amount`: at most what keeps the
  debits of the Account at or below its credits. After the chain the Account has a net
  balance of zero and is closed.
* For an Account with a debit balance, swap the two Accounts and use `balancing_credit`
  and `closing_credit`.
* The stored balancing Transfer has the amount that TigerBeetle moved. The result of the
  create has no amount, so look the Transfer up to read it (see
  [The amount of a balancing Transfer](reading.md#the-amount-of-a-balancing-transfer)).
* The two Transfers are one chain. A close of an Account that is already closed fails at
  the balancing Transfer with `debit_account_already_closed` (or
  `credit_account_already_closed`), and TigerBeetle stores neither Transfer.
* A void of the closing Transfer opens the Account again and does not move the balance
  back.

The recipes in `examples/recipes` have both sides and the void (`Recipes.AccountClosing`).

## Migrate balances with `imported`

`imported` events keep the `timestamp` you give them, so a migration can keep the history
of another system. Send them through the generic actions
(`AshTigerBeetle.Actions.CreateAccounts`, `AshTigerBeetle.Actions.CreateTransfers`): Ash
bulk actions are not supported yet.

* Every event of one request must be imported, or none:
  `imported_event_not_expected` or `imported_event_expected` otherwise. A generic action
  splits a long list into several requests (see "Size" in the creating-events guide), so do
  not mix imported and normal events in one list: the result then depends on where a
  request ends.
* A timestamp must be in the past, and **must not go back** before the newest Account (for
  Accounts) or Transfer (for Transfers) on the cluster:
  `imported_event_timestamp_must_not_regress`. So import in time order, before the cluster
  takes new events, or with timestamps after its newest event.
* A Transfer's timestamp must be after both of its Accounts' timestamps.
* An imported Transfer cannot have a `timeout`.
* Each request holds at most the replica's TigerBeetle batch size (8189 events; 253 with
  `--development`). The generic actions split a longer list into requests of
  `request_events_max` events, in list order, so give the events in time order. Keep each
  event's id, so a retry with the same ids is safe.
