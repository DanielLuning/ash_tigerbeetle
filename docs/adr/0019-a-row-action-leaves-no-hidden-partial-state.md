# A row action leaves no hidden partial state

The extension does not model what an application builds with Accounts and Transfers. It states
only the requirements that it needs to work: the application supplies every id (ADR 0004), an id
is never used again for other content, the ledger is immutable, and a row action leaves **no
hidden partial state**: when a row action fails and its row rolls back, no Transfer of that action
stays stored. Decided on 2026-11-30.

TigerBeetle cannot undo a stored Transfer, and the database can roll back the row. So the rule is
kept by the shape of what an action may send, before the request, and not by a repair after it.

## Consequences

- **Several Transfers go as one linked chain.** A row action sends several Transfers only as one
  linked chain, which TigerBeetle stores all or nothing: every Transfer except the last has
  `linked`. The extension does not set `linked` itself; it refuses a list that is not one chain.
  An empty list sends nothing and is allowed.
- **One Transfer change for each action.** Two Transfer changes would send two requests, and two
  requests cannot be one chain: a refusal of the second would leave the first stored behind a
  rolled-back row. An action also takes one Account change: two Account changes would send two
  requests.
- **The Transfer change runs last.** A step that runs after the Transfer request and fails would
  roll back the row and leave the Transfer stored (ADR 0002).
- **An Account that a rolled-back row leaves is allowed.** An Account with no Transfers holds no
  value, and no row refers to it.
- **The generic actions are not checked.** `CreateTransfers` and `CreateAccounts` write no row, so
  they send independent Transfers with their own result for each event.
- **Later events are the application's business.** A post after a hold, a correction, or a
  Transfer on a row that already exists are new actions with new ids.

## Where each check runs

The rule is checked as early as the flags are known:

- at compile time, for a static list whose flags are literal, for a second Transfer change or
  Account change in one action, and for an action change after the Transfer change (also an `emit`
  in its default phase `:after_action`);
- as a compile warning, for a resource-level change that runs after the Transfer change of an
  action;
- in the change, before the row is written, for a list argument and for static flags from an
  argument or a filled template (`Ash.Error.Changes.InvalidArgument` or `InvalidChanges`);
- in the `after_action` hook, before the request, for every case: flags from an attribute or a
  function are known only there.

Not checked: an `after_action` hook that is added at run time and runs after the Transfer
change's hook (one that a `before_action` hook adds, or one that the caller adds after
`for_create`). When it fails, the Transfer stays stored. This is the gap that is left of ADR
0002; its update of 2026-12-29 gives the order and the safe forms, and a test holds them.

Not covered: several actions in one outer transaction. The rule holds for each action alone.
When `Ash.create` calls inside `Ash.transaction/3`, or `manage_relationship` without
`bulk?: true`, share one database transaction and a later action fails, every row rolls back,
but the Transfers of the earlier actions stay stored. The change cannot see the outer
transaction; ADR 0002 accepts this trigger and documents it, and a test holds the
`manage_relationship` case.

## Considered Options

- **An unlinked list on a row action, with a result for each Transfer.** Rejected. A row stands
  for one business transaction: one Transfer, or one linked chain of Transfers that make one
  business transaction together. An unlinked list cannot give each Transfer its own row, and the
  application could not keep the ids of the single Transfers. Independent Transfers go through
  `CreateTransfers`, which writes no row.
- **Accounts under the same rule.** Not chosen. An Account and a Transfer in one row action stay
  allowed, because the application needs the Account of its row, and an Account that a
  rolled-back row leaves holds no value.
