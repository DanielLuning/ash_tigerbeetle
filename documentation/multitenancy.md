# Multitenancy: a check that ledgers and codes belong to a tenant

TigerBeetle has no tenants. It has ledgers: two Accounts move money between each other only on
the same ledger. Ash has tenants, and a multitenant resource scopes its rows to one. The
extension does not know which ledgers belong to which tenant, because that is a fact about
your domain: a tenant can have one ledger or ten, and the list can sit in your code or in a
table. So you write one function that tells the extension, and the extension calls it before
it sends events, and on what it reads.

The check is a convenience for a mistake that is easy to make: an action that takes a ledger
from a caller, and a caller of one tenant that names a ledger of another. It is not a
replacement for the policies of Ash (see the guide "Policies").

## Declare it once for each resource

A resource names the module in its `tigerbeetle` section:

```elixir
defmodule MyApp.Wallet do
  use Ash.Resource,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshTigerBeetle.Resource]

  tigerbeetle do
    tenant_check MyApp.TenantLedgers
  end

  multitenancy do
    strategy :attribute
    attribute :org_id
  end

  # ... the changes and the actions
end
```

Every building block of the resource reads this one declaration, so none can be forgotten.
A resource with no `tenant_check` is not checked, and nothing changes for it.

The option takes the name of a module, not a function. A function capture (`&MyApp.Ledgers.check/2`)
in the body of a resource is a compile-time dependency on its module: the resource compiles again
each time the module changes. The section refuses a capture and an anonymous function, and says
why. The module name itself is no dependency of the resource, so the module can use the resource.

## Write the function

The module implements `AshTigerBeetle.TenantCheck`, which has one callback,
`check(tenant, pairs)`. The body is yours. This one holds the ledgers in a map in the code:

```elixir
defmodule MyApp.TenantLedgers do
  @behaviour AshTigerBeetle.TenantCheck

  @ledgers %{"acme" => [1, 2], "globex" => [3]}

  @impl true
  def check(tenant, pairs) do
    allowed = Map.get(@ledgers, tenant, [])

    case Enum.reject(pairs, fn {_kind, ledger, _code} -> ledger in allowed end) do
      [] -> :ok
      outside -> {:error, "not a ledger of the tenant: #{inspect(outside)}"}
    end
  end
end
```

This one reads a table. The extension calls the function once for each change or each call, so
the body costs one query:

```elixir
def check(tenant, pairs) do
  wanted = pairs |> Enum.map(fn {_kind, ledger, _code} -> ledger end) |> Enum.uniq()

  case MyApp.Tenants.ledgers_outside(tenant, wanted) do
    [] -> :ok
    outside -> {:error, "not a ledger of the tenant: #{inspect(outside)}"}
  end
end
```

The function gets:

* `tenant`: the value that the caller gave with `tenant:`, as Ash holds it in `changeset.tenant`,
  `input.tenant` and `context.tenant` (the calculation). It is a string, or a struct that implements `Ash.ToTenant`, whatever the
  strategy (`:attribute` or `:context`). The extension passes it on as it is.
* `pairs`: the distinct `{kind, ledger, code}` of the events of one call, in the order of
  their first event. `kind` is `:account` or `:transfer`. The kind is in the pair because the
  codes of Accounts and the codes of Transfers are two separate spaces: the code 10 can mean
  one thing on an Account and another on a Transfer.

It returns `:ok`, or `{:error, reason}`. The function is not called when a call has no events.

## When the extension calls it

**A write** calls it before the first request of the call, and after the events are built, so
the check sees the real ledger and code of each event, whatever their source was (a literal, an
attribute, an argument, a function, or a record in a list). A refusal sends no request and writes
no row.

* A row action with `create_accounts` or `create_transfers`: in the `after_action` hook, inside
  the transaction. A refusal rolls the row back.
* The generic actions `create_accounts` and `create_transfers`: after the list is built and
  before it is split into requests, so one call checks the whole list.

**A read** calls it on what it got from TigerBeetle, before it converts and returns it:

* The read actions `lookup_accounts`, `lookup_transfers`, `get_account_transfers`,
  `query_accounts` and `query_transfers`: on the records of the reply. An id that a lookup did not find is skipped,
  and a reply with no record makes no call.
* The Account calculation (`lookup_account`): on the Accounts of every row of the read, in one
  call. The formulas over it follow it. A `tigerbeetle_*` aggregate reads the Accounts through the
  Account calculation of the related resource, so it follows the function of the **related**
  resource, not the function of the resource that holds the aggregate. A resource with no function
  is not checked, whatever its parent declares. A read of every tenant does not call it (see "A
  read of every tenant").
* `get_account_balances`: the result of TigerBeetle has no ledger, so with a function the action
  looks the Account up first and calls the function with the Account. It reads the balances only
  if the function allows. That is one more request for a call that finds balances, and for an
  empty reply with `check_empty: false`. An empty reply with `check_empty: true` makes the same
  two requests as without a function. A missing Account gives `AccountNotFound`, or `[]` with
  `check_empty: false`, with no read; the function is not called. An action with no function
  sends the requests of before.

The records that the function sees are the raw integers of TigerBeetle. The function is the same
for reads and writes: it cannot tell them apart, so it cannot allow a read of a shared ledger and
refuse a write.

## A refusal

The call fails with an `AshTigerBeetle.Error.TenantCheck` (class `forbidden`), and the reason
of the function is in its message. A caller handles it as it handles a refusal by a policy.
The extension drops no single event, because what to do with an event outside the tenant is a
decision of your domain.

A function that raises, or returns something other than `:ok` or `{:error, reason}`, fails the
call too. Ash raises the exception again as an `Ash.Error.Unknown`: `Ash.create`, `Ash.read` and
`Ash.run_action` raise it, and do not return `{:error, _}`. A write fails before its first request.
A read has fetched its records already, so it has sent its request.

## A call with no tenant

The extension calls the function in this case too, with `nil`, and the function decides.

Ash refuses a call with no tenant on a row action of a multitenant resource, unless the action
says `multitenancy :allow_global` or `:bypass`. It does **not** refuse it on a generic action,
and a generic action has no `multitenancy` option. So a generic action called with no tenant
reaches your function with `nil`. A function that must refuse such a call refuses `nil`. The
function above does: `Map.get(@ledgers, nil, [])` is `[]`, so every pair is outside. A function
that allows a global call allows `nil` on purpose. An action with `multitenancy :bypass` behaves
the same way: the function gets `nil` when the caller gives no tenant, and the tenant when the
caller gives one, although Ash does not scope the row.

## A read of every tenant

A `tigerbeetle_*` aggregate takes the option `multitenancy: :bypass`, as an aggregate of Ash does.
With it, the aggregate reads the related rows of every tenant, not only the rows of the tenant of
the query:

```elixir
aggregates do
  # The credits of the wallets of every tenant.
  tigerbeetle_sum :all_credits, :wallets, :credits_posted,
    type: AshTigerBeetle.Type.Amount,
    default: 0,
    multitenancy: :bypass
end
```

Those rows point to Accounts on the ledgers of other tenants. Ash marks such a read as reading
every tenant (`:bypass_all`), and the Account calculation **does not call your function** in it:
there is no tenant to check against. Ash sets the same mark for a read action with
`multitenancy :bypass_all`, so its Account calculation does not call your function either. A read
action with `multitenancy :bypass` keeps the check: Ash reads the rows of every tenant, the loads
keep the tenant of the caller, and your function gets that tenant.

You declare a bypass in your code, so decide in your policies who may load such an aggregate or
call such an action. The tenant check does not protect it. The aggregate reads the related rows
with the read policies of their resource, and a field policy on the aggregate decides who may
load it at all. A field policy needs `Ash.Policy.Authorizer` on the resource of the aggregate,
and that resource then needs a read policy too:

```elixir
use Ash.Resource,
  # ...
  authorizers: [Ash.Policy.Authorizer]

field_policies do
  field_policy :all_credits do
    authorize_if actor_attribute_equals(:role, :admin)
  end

  field_policy :* do
    authorize_if always()
  end
end
```

Ash refuses `multitenancy :bypass` on an aggregate when the resource, or a resource on the
relationship path, has the `:context` strategy: the tenant of such a resource is a schema, and
one read cannot reach every schema. The extension gives the same error
(`Ash.Error.Query.InvalidQuery`) when the aggregate is loaded.

## A post or a void with ledger 0 or code 0

A post or void Transfer can leave `ledger` and `code` at 0, and TigerBeetle then takes them from
the pending Transfer. The caller names the pending Transfer by its id. So an event with 0 can
post or void a pending Transfer of another tenant, and your function cannot see it: the ledger
of the event is 0.

A resource with a tenant check therefore refuses such an event before it asks your function,
with an input error. Write the ledger and the code of the pending Transfer in the event. A
`defaults` option of the change can give them to every spec. TigerBeetle rejects a different
value (`pending_transfer_has_different_ledger`, `pending_transfer_has_different_code`), so
your function checks a real ledger, and the post or void reaches only a pending Transfer on that
ledger.

## What the check does not do

* **It separates two tenants only if they share no ledger.** If two tenants use ledger 3, an
  event on ledger 3 belongs to both, and no function can tell them apart.
* **Two changes in one action are two calls.** An action with a `create_accounts` change and a
  `create_transfers` change calls the function twice. The first change sends its Accounts before
  the second change builds its Transfers. If the check of the Transfers refuses, the row rolls
  back, but TigerBeetle does not: the Accounts stay. No building block sends Accounts and
  Transfers in one call, so the extension cannot check them together.
* **A read fetches before it checks.** Every read except `get_account_balances` gets its records
  from TigerBeetle first. A record of another tenant reaches the memory of the process, and the
  caller gets nothing: one record outside the tenant fails the whole read.
* **A refusal and a missing record differ.** A refusal says that the id exists and is not the
  caller's. A lookup of a missing id gives `nil`, and `get_account_balances` gives `AccountNotFound`.
  The ids that the extension generates are hard to guess, and your function chooses its reason,
  but a caller can tell the two cases apart.
* **A refusal fails the whole read.** A read of many rows with the Account calculation fails
  for all rows when one row points to an Account outside the tenant.
* **It does not scope rows.** Ash does that, with the `multitenancy` of the resource.

## Testing a tenant check

The function is plain Elixir, so test it as a function. To test a resource, give each test a
tenant and ledgers of its own: a test that queries by ledger also sees the records of other tests
(the guide "Testing with TigerBeetle"). Let the function read the ledgers of the tenant from a
place that the test sets.

The extension calls the function in the process that runs the change, the generic action or the
calculation. For a row action, a generic action and a plain read that is the process of the caller
(the tests of this package read the process dictionary of the test process, and send what the
function got to the test process). Ash can run a calculation in another process: with
`async?: true` and another calculation in the same read, the function ran in a task (the caller is
in `$callers`). A function that reads the process dictionary then sees nothing and refuses, so
keep the ledgers of a test in a place that all processes can read.
