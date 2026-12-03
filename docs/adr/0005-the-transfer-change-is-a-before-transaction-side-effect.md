# The Transfer change marks itself as a before_transaction side effect

On the single-record path (`change/3`), the Transfer change adds a `before_transaction` hook
that does nothing. With that hook on the changeset, Ash refuses a deferred filter check on a
create action at pre-flight with `Ash.Error.Forbidden.CannotFilterCreates`, unless the action
sets `allow_post_action_authorization? true`. The bulk path (`batch_change/3` with
`after_batch/3`) adds no hook. Decided on 2026-11-25.

We chose this because Ash runs a deferred filter check on a create after every `after_action`
hook. Ash treats `after_action` as transactional, but our TigerBeetle write is not: when the
check fails, the row rolls back and the Transfer stays, so an actor without permission moves
money. Ash already refuses this case for the hooks it knows to be side effects, and the hook
makes our change one of them. The refusal comes before any write, uses only public Ash API,
and gives users one rule they already know.

## Considered options

- **Document only**: leaves a silent money move for any user who writes a filter policy.
- **Our own run-time error**: needs the `@doc false` changeset field `authorize_results`.
- **Run the write as an `authorize_results` function, after the check**: a private Ash
  mechanism used for a side effect.
- **A build-time refusal**: not reliable. Policies also come from the domain, and a filter
  check defers only when it needs the row, which depends on the actor at run time.

## Consequences

- A create action with the Transfer change and a filter check that needs the row is refused,
  also for an actor who would pass. Many real policies check the saved row, so this is the
  case users meet most. The refusal comes at run time, not at build time. Ash's message
  names `before_transaction` hooks; the module documentation of the Transfer change says
  that the change counts as one, and says how to write such a policy instead.
- With `allow_post_action_authorization? true`, the Transfer is written before the check,
  also for an actor who then fails it. The docs say this, as Ash's docs do for
  `before_transaction`.
- The test suite pins the Ash order (no Ash test does): a refusal with no TigerBeetle call,
  and with the opt-in a call and a rolled-back row.
- The Account change gets no hook: an Account left by a refused create is normal.

## Create actions only (2026-11-29)

The hook is added on create actions only. On an update action it would make the action
non-atomic, because Ash allows only `after_action` and `after_transaction` hooks in an
atomic update ([ADR 0009](0009-a-bulk-update-is-refused-by-ashs-atomic-query-marker.md)).
Update and destroy policies run as filters on the write itself, and a probe in the same
work showed that an update the policy refuses makes no TigerBeetle call.

## Update 2026-12-01: the opt-in is refused with the Transfer change

By a decision of 2026-11-30, `allow_post_action_authorization? true` does not compile on an
action with the Transfer change: with it, the Transfer is written before the check and stays when
the row rolls back. The second consequence above no longer applies to the Transfer change,
and the suite pins the compile error instead of the opt-in order. An action with only the
Account change keeps the opt-in. The property suite runs commands with an actor on a
resource with policies.

## Update 2026-12-03: the bulk path and destroy actions

Two sentences above describe paths that do not exist now. Ash bulk actions are refused
since 2026-11-28 (ADR 0008), so the changes have no bulk path. The changes do not compile
in a destroy action
([ADR 0009](0009-a-bulk-update-is-refused-by-ashs-atomic-query-marker.md)), so only the
policies of create and update actions apply.
