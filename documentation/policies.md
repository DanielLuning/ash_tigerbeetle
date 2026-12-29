# Policies

The extension adds no policy check, no bypass and no `authorize?` override. Your policies on
your actions are the only authorisation. This guide shows what Ash does with them when an
action sends to TigerBeetle or reads from it, and what to write.

The reason for the care: TigerBeetle cannot undo an Account or a Transfer. A check that Ash
runs after the Transfer is stored cannot take it back. The [glossary](glossary.md) defines the
terms.

`Ash.Policy.Authorizer` needs a SAT solver. Add `simple_sat` (or `picosat_elixir`) to your
dependencies.

The code blocks that show `policy` lines belong in a `policies do ... end` block of your
resource. A resource that uses `Ash.Policy.Authorizer` needs a read policy too.

## A policy that needs the saved row

On a create, Ash decides a filter check that needs the inserted row **after** the insert and
after the `after_action` hooks. The Transfer change is a side effect that Ash cannot roll back
(it counts as a `before_transaction` hook), so Ash refuses the action before it writes
anything. Take this policy:

```elixir
policy action(:pay) do
  authorize_if expr(organization.owner_id == ^actor(:id))
end
```

`Ash.create/2` raises `Ash.Error.Forbidden` with `Ash.Error.Forbidden.CannotFilterCreates` for
every actor, also for the owner and for a missing actor: Ash refuses the action, not the actor.
No request is sent, and no row is written. The refusal
comes at run time, so a test finds it.

`allow_post_action_authorization? true` is not a way out. It would send the Transfer before the
check, and the Transfer would stay when the row rolls back. So it does not compile on an action
with the Transfer change. An action with only the Account change keeps it: an Account that no
row refers to is normal.

Rewrite the policy as a check that Ash can decide before the write. There are two ways.

### A check on the changeset

A policy on the record's **own attributes** can be a check on the changeset. Ash's built-in
checks that read the changeset, such as `changing_attributes/1`, are described in Ash's
policies guide. This guide tests a simple check of your own that reads the changeset:

```elixir
# The filter form: Ash defers it to after the insert, so it is refused.
policy action(:pay_capped) do
  authorize_if expr(amount <= 1000)
end

# The check form: Ash decides it before the write.
policy action(:pay_capped_checked) do
  authorize_if {MyApp.AmountAtMost, max: 1000}
end
```

```elixir
defmodule MyApp.AmountAtMost do
  use Ash.Policy.SimpleCheck

  @impl true
  def describe(opts), do: "the amount is at most #{opts[:max]}"

  @impl true
  def match?(_actor, %{subject: %Ash.Changeset{} = changeset}, opts) do
    case Ash.Changeset.get_attribute(changeset, :amount) do
      nil -> false
      amount -> amount <= opts[:max]
    end
  end

  def match?(_actor, _context, _opts), do: false
end
```

A refused call sends no request and writes no row.

### A simple check with its own lookup

A policy on **related data** (the owner of an organization) cannot be a check on the changeset.
Write a simple check that looks the data up before the action. Ash decides it before the write:

```elixir
policy action(:pay_checked) do
  authorize_if MyApp.OwnsOrganization
end
```

```elixir
defmodule MyApp.OwnsOrganization do
  use Ash.Policy.SimpleCheck

  @impl true
  def describe(_opts), do: "the actor owns the organization"

  @impl true
  def match?(%{id: actor_id}, %{subject: subject}, _opts) do
    # The lookup is not authorised itself: this check is the authorisation.
    with id when not is_nil(id) <- organization_id(subject),
         {:ok, org} <- Ash.get(MyApp.Organization, id, authorize?: false) do
      org.owner_id == actor_id
    else
      _ -> false
    end
  end

  def match?(_actor, _context, _opts), do: false

  defp organization_id(%Ash.Changeset{} = changeset),
    do: Ash.Changeset.get_attribute(changeset, :organization_id)

  defp organization_id(%Ash.ActionInput{} = input),
    do: Ash.ActionInput.get_argument(input, :organization_id)

  defp organization_id(_subject), do: nil
end
```

The owner writes the row and the Transfer. Another actor, and no actor, send no request and
write no row.

### An update action

A policy on related data works on an update:

```elixir
policy action_type(:update) do
  authorize_if expr(organization.owner_id == ^actor(:id))
end
```

Ash decides the check before the Transfer is sent. An actor that the policy refuses makes no
request to TigerBeetle and changes no row. The owner updates the row and sends the Transfer.

## Generic actions and read actions

A generic action has no record, and Ash checks it once for each call, before it runs. Use
simple checks on the actor and on the arguments. This holds for the generic actions that send
(`tigerbeetle_create_transfers` and `tigerbeetle_create_accounts`) and for the six read
actions:

```elixir
actions do
  tigerbeetle_lookup_accounts :lookup_accounts
end

policies do
  policy action(:lookup_accounts) do
    authorize_if actor_attribute_equals(:role, :auditor)
  end
end
```

An allowed actor reads. A refused actor gets `Ash.Error.Forbidden` and sends no request.

The extension does not check which ids an actor may read or write. That rule is yours.

## Which Accounts an actor may use

The extension ships no check for "this actor may debit this Account", because the rule is the
application's. Write a simple check that reads the input before the action runs. This one
requires that every Transfer debits an Account of the actor (the actor has a list
`account_ids`):

```elixir
action :pay_from_own_accounts, {:array, AshTigerBeetle.CreateTransferResult} do
  argument :transfers, {:array, AshTigerBeetle.Transfer}, allow_nil?: false
  run AshTigerBeetle.Actions.CreateTransfers
end

policy action(:pay_from_own_accounts) do
  authorize_if MyApp.DebitsOwnAccounts
end
```

```elixir
defmodule MyApp.DebitsOwnAccounts do
  use Ash.Policy.SimpleCheck

  alias AshTigerBeetle.Type.ID

  @impl true
  def describe(_opts), do: "every Transfer debits an Account of the actor"

  @impl true
  def match?(%{account_ids: owned}, %{subject: %Ash.ActionInput{} = input}, _opts) do
    owned = MapSet.new(owned, &ID.to_wire/1)

    case Ash.ActionInput.get_argument(input, :transfers) do
      [_ | _] = transfers ->
        Enum.all?(transfers, fn transfer ->
          transfer.debit_account_id != nil and
            MapSet.member?(owned, ID.to_wire(transfer.debit_account_id))
        end)

      _ ->
        false
    end
  end

  def match?(_actor, _context, _opts), do: false
end
```

One Transfer from an Account of another actor refuses the whole call. The check limits the
debit side. Write the same test for `credit_account_id` when your rule needs it.

## What an actor sees of a value from TigerBeetle

A value that comes from TigerBeetle is not a field of a row. Ash does not authorise what a
calculation reads, so the application protects the three entry points itself. A field policy
shows a hidden value as `%Ash.ForbiddenField{}`. The examples use a role on the actor: an
`:auditor` sees the values, and a `:clerk` does not.

A field policy works on a **public** field. Declare the Account calculation, each formula and
each aggregate with `public?: true`: Ash refuses a field policy that names a private field, and
a private field is shown whatever the policies say. When a resource has any field policy, Ash
needs one for every field, so end the list with a catch-all, as below.

```elixir
field_policies do
  field_policy [:account, :credits_posted] do
    authorize_if actor_attribute_equals(:role, :auditor)
  end

  field_policy :* do
    authorize_if always()
  end
end
```

**The Account calculation.** A field policy on `account` hides the value:

```elixir
calculate :account, AshTigerBeetle.Account, lookup_account(account_id: :account_id),
  public?: true
```

The value is hidden when the policy forbids it. When a simple check
forbids the field for the actor, Ash does not run the calculation, so a refused actor causes no
lookup. A field policy with a filter check (the value depends on the row, such as
`expr(owner_id == ^actor(:id))`) shows the value for the rows that pass the check and hides it
for the others, but the calculation runs for every row: the lookup fetches the Accounts of the
hidden rows too, and an Account that TigerBeetle does not know fails the whole read, also when
the actor would see only a hidden value. No hidden value reaches the actor. For a field that a
refused actor must not cause a lookup for, use a simple check (a role of the actor).

**A formula over the Account calculation.** Give each formula a field policy of its own. Ash
does not apply the policy of a dependency to a calculation: this is Ash's rule for any
calculation (the dependencies of a calculation, also the fields that its expression names, have
no authorisation). In the example, `credits_posted` has a policy and is hidden. A formula
`spendable` with no policy shows its value to the clerk, although `account` is hidden:

```elixir
calculate :credits_posted, AshTigerBeetle.Type.Amount, expr(account[:credits_posted]),
  public?: true, filterable?: false, sortable?: false

calculate :spendable,
          :integer,
          expr(account[:credits_posted] - account[:debits_posted] - account[:debits_pending]),
          public?: true,
          filterable?: false,
          sortable?: false
```

Add `:spendable` to the list of the first field policy to hide it.

**A `tigerbeetle_*` aggregate.** It reads the related rows with the policies of their resource.
The read policies decide which rows count. A field policy can hide a value that the aggregate
reads: its field, a field of its `filter`, its `sort` or a `join_filter`. The aggregate is then
an `Ash.ForbiddenField` for that record, for every kind of aggregate. One hidden row hides the
aggregate of its parent. There is no error and no wrong number for these cases. A row that
the aggregate `filter` drops still hides the aggregate. The `default` option does not apply to
a hidden aggregate. An Ash `count` of rows runs as SQL, and it shows its number.

Two limits. First, a filter that reaches a field through a relationship path
(`expr(holder.name == "x")`), `exists/2` or `parent/1` is evaluated by Ash over the real value,
as Ash does for its own aggregates: the aggregate is not hidden, and its result depends on a
field that the actor may not see. Second, Ash applies its own hiding after a calculation has run,
so a formula or an aggregate over a hidden aggregate gets the marker as an input, and Ash
evaluates it to `nil`. Give each formula over an aggregate a field policy of its own.

Ash computes an aggregate over a Postgres column (`sum :total, :wallets, :deposit`) over the real
values: it authorises the related rows, but not the field that the aggregate reads (Ash's
security guide says so). If the field has a field policy, protect that aggregate with a field
policy of its own.

To show the value of an aggregate to every actor, declare it with `authorize? false`. This turns
the read policies of the related resource off too, so protect the aggregate itself with a field
policy.

## Not covered

* A bulk action: the extension refuses each Ash bulk action.
* A destroy action: it cannot hold the changes.
* The check that a ledger belongs to a tenant is a separate function that you write: see the guide
  "Multitenancy". It checks the events that the extension writes and the records that it reads. A
  policy does not see the events.
