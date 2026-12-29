# The tenant check is one module for each resource

TigerBeetle has ledgers and no tenants. Ash has tenants. Which ledgers and codes belong to a
tenant is a fact about the domain: a tenant can have one ledger or ten, and the list can sit
in the code or in a table. The extension is general, so it does not decide this. It gives
the implementer one hook, and the hook decides. Decided on 2026-12-10.

- **One module, one callback.** The implementer writes a module with
  `@behaviour AshTigerBeetle.TenantCheck` and the function `check(tenant, pairs)`. It returns
  `:ok` or `{:error, reason}`. The body is the implementer's: a map in the code, or a query.
- **Declared once for each resource**, in a `tigerbeetle` section: `tenant_check MyApp.Ledgers`.
  This is the first section of the extension. Every building block of the resource reads
  the one declaration. A resource with no declaration is not checked, and nothing changes.
- **Called after the events are built and before the first request.** A row action calls it
  in the `after_action` hook, inside the transaction, and a refusal rolls the row back. A
  generic action calls it after it builds the list and before it splits the list into
  requests, so one call checks the whole list. It is called once for each change or each
  call, never with no events.
- **The pairs are `{kind, ledger, code}`, distinct, in the order of the first event.** The
  kind (`:account` or `:transfer`) is in the pair, because the codes of Accounts and the
  codes of Transfers are two separate spaces.
- **The tenant is the value that the caller gave.** It is `changeset.tenant`, `input.tenant` and
  `context.tenant`, a string or a struct that implements `Ash.ToTenant`, whatever the
  strategy. Ash adds the converted value only on a changeset, and the function does not get it.
- **A missing tenant goes to the function, as `nil`.** Ash refuses a missing tenant on a row
  action of a multitenant resource unless the action allows it (`:allow_global`, `:bypass`).
  It does not refuse it on a generic action, and a generic action has no `multitenancy`
  option, so an action cannot say that a global call is intended. The extension does not
  decide for the domain: the function refuses `nil` or allows it.
- **A post or a void with ledger 0 or code 0 is refused before the function runs.**
  TigerBeetle takes both from the pending Transfer, and the caller names it by id, so an event
  with 0 can post or void a pending Transfer of another tenant, and the function would see
  ledger 0. TigerBeetle 0.18.1 accepts such an event, and rejects a post or void with a
  different non-zero ledger or code, so the refusal closes the hole when tenants share no
  ledger. The error is an input error, and its message says to write the ledger and the code of
  the pending Transfer.
- **A refusal is a forbidden error.** `AshTigerBeetle.Error.TenantCheck` has the resource and
  the reason, and a write sends no request. A function that raises, or returns another value,
  fails the call. Ash raises the exception again as `Ash.Error.Unknown`, from a change, a generic
  action and a calculation. A write fails before its first request; a read has fetched already.
- **The reads call it too** (see the update below).

## Considered options

- **A function, written as a remote capture** (`tenant_check &MyApp.Ledgers.check/2`).
  Rejected. A test in a scratch project showed that Elixir counts a remote capture in a module
  body as a compile-time dependency (`mix xref graph --label compile` lists it). The resource
  would compile again each time the module of the function changes. The section refuses a
  capture and an anonymous function, and the message says why.
- **A module name, with Spark's default.** Not enough alone. `mix xref graph` on the test
  fixtures labelled the edge from a resource to its check module `compile`: Spark makes a module
  name in an option a compile-time dependency too. The section lists the option in
  `no_depend_modules`, and the same command then shows no edge. A test pins the list. A first
  test that looked at the events of the compiler tracer saw nothing in either case, so it
  proved nothing.
- **An option on each change and each generic action.** Rejected. The purpose of the hook is
  to prevent a mistake, and a building block with no option would fail open, with no warning.
- **A function in the application config.** Rejected. It is global state, the resource does not
  show it, and every resource gets the same function.
- **A `{:tenant, name}` source of a field and a table of the modes of Ash multitenancy.**
  Rejected. The extension would own a mapping from tenants to ledgers, and a tenant that has
  several ledgers does not fit one name. The function reads the tenant that Ash gives, so the
  extension maps no tenant to a ledger. (Since the update of 2026-12-28 the extension reads one
  mark of Ash's multitenancy, `:bypass_all`; it still maps no tenant to a ledger.)
- **Pass ledger 0 to the function.** Rejected. If the function allows 0, the hole is open. If
  it refuses 0, a post fails with a message that does not say why.
- **Look up the pending Transfers and pass their real ledger.** Not chosen now. It costs one
  more request for each call that has such events, and it needs a case for a pending Transfer
  in the same call. It can replace the refusal later and break no code: it only accepts what the
  refusal refused.
- **The extension refuses a missing tenant itself.** Rejected. It contradicts
  `multitenancy :allow_global` on a row action, and it blocks every global call on a resource
  that has the hook.

## Consequences

- The extension does not guard a forgotten tenant on a generic action. The function does. The
  guide shows a function that refuses `nil`.
- The check separates two tenants only if they share no ledger.
- An action with an Account change and a Transfer change calls the function twice. The first
  change sends its Accounts before the second builds its Transfers. If the check of the
  Transfers refuses, the row rolls back and the Accounts stay in TigerBeetle.
- A test of a resource gives the function its ledgers from a place that the test sets. The
  function runs in the process that runs the change, the action or the calculation. That is the
  process of the caller for a row action, a generic action and a plain read. Ash can run a
  calculation in another process (measured with `async?: true` and a second calculation in one
  read: a task, with the caller in `$callers`), so a function must not rely on it.

## Update 2026-12-11: the reads

The same function checks what the extension reads. Decided with the same aim: the extension makes
the hook, and the implementer chooses the domain.

- **The check is on the result, not on an argument.** A lookup, `get_account_transfers` and
  `get_account_balances` cannot carry a ledger on the wire, and `query_*` takes one ledger while a
  tenant can have several. So each read checks what it got. A `ledger` scope for `query_*` can come
  later with no break.
- **Where.** The read actions, in one module, and the Account calculation. The formulas and the
  `tigerbeetle_*` aggregates read through the Account calculation, so they follow the function of
  the resource that holds the calculation: for an aggregate, the related resource. The call is on
  the raw records of TigerBeetle, before the conversion, because the conversion turns ledger 0 and
  code 0 into `nil` and the function must see integers. A stored post or void holds the ledger and
  the code of the pending Transfer (a facts test), so a read of one shows real values.
- **The same contract.** `check(tenant, pairs)` with the kind in the pair. One call for each read
  action and each run of the calculation. A record outside the tenant fails the whole read. A
  missing record and an empty reply make no call.
- **`get_account_balances` looks the Account up first.** Its result has no ledger. With a function, the
  action validates its arguments, looks the Account up, calls the function with it, and reads the
  balances only if the function allows. The other option, a lookup after the read only for a reply
  that is not empty, was not chosen: it fetches foreign balances into memory, and it saves one
  request only with `check_empty: false` and an empty reply. With a function, a missing Account is
  `AccountNotFound` or `{:ok, []}` (`check_empty: false`) and makes no read. An action with no
  function sends the requests of before.

Consequences: a read fetches before it checks (every read but `get_account_balances`); a refusal and a
missing record differ, so a caller learns that an id exists; one function answers reads and writes,
so it cannot allow a read of a shared ledger and refuse a write. A third argument that tells the
function which one it is can be added later with no break. The repair load of a `tigerbeetle_*`
aggregate gets the tenant of the read, and the function of the related resource sees it.


## Update 2026-12-28: a read of every tenant

A `tigerbeetle_*` aggregate takes `multitenancy :bypass` from Ash's aggregate, and the extension
now does what Ash does: the aggregate reads the related rows of every tenant. Those rows point to
Accounts on the ledgers of other tenants. The Account calculation of the related resource runs
with the tenant of the query, so the function refused the whole read, and the function cannot see
that the read is a bypass.

- **The Account calculation does not call the function in a read that Ash marks as
  `:bypass_all`.** Ash sets the mark for its own aggregate with `multitenancy :bypass` and for a
  read action with `multitenancy :bypass_all`. A `tigerbeetle_*` aggregate reads its rows in a
  load of its own, and the extension sets the same mark on that load, as Ash does for its own
  aggregate. Such a read has no tenant to check against. The
  developer declares the bypass in the code, and the policies decide who may make the read, as
  for any `:bypass` or global action.
- **The mark is a private value of Ash.** The extension writes it (`%{shared: %{private:
  %{multitenancy: :bypass_all}}}` on the load of a bypass aggregate) and reads it in the Account
  calculation. Ash has no public option for it, and a minor release of Ash can change it. The tests
  of the bypass aggregate (`test/ash_tigerbeetle/aggregate_bypass_test.exs`) fail if Ash changes
  the value or stops reading it, and the job that tests the newest versions runs them every night.
- **An Account calculation declared with `multitenancy :bypass` keeps the check.** Ash writes the
  mark into the context of such a calculation only, not into the read that the calculation sees,
  so the function still runs. A test holds this.
- **A read action with `multitenancy :bypass` keeps the check.** Ash sets no mark for it: it does
  not filter the rows of the action by the tenant, and the loads keep the tenant. The function
  gets the tenant of the caller, as before.
- **Considered options.** Keep the check with the tenant of the query: rejected, because a bypass
  aggregate over Accounts then works only if the function allows every ledger for one tenant, so
  the two features do not work together. Call the function once for each tenant of the rows, with
  the value of the tenant attribute: not chosen. It needs more code, and the function would get the
  attribute value, not the tenant as a caller gives it (a struct that implements `Ash.ToTenant`
  stays a struct only for the caller).

Consequence: a read that Ash marks as `:bypass_all` reads the Accounts of every tenant, and only
the policies protect them.
