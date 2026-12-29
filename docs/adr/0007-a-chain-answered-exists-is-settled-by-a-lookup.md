# A linked chain answered with `exists` is settled by a lookup

When a linked chain fails and its cause (the first event that failed) is `exists`, the
extension looks up the events after the cause and compares each one with its input by
TigerBeetle's `exists` rules. If all of them are stored with the same fields, the chain is
a success. If not, each event that does not match gets its own error. This is the one case
where the extension does not pass TigerBeetle's reply to the application as it is. Decided
on 2026-11-27. The maintainer's reason: "Its important that we don't loose money."

This is surprising because the design otherwise says "TigerBeetle's answer is final" and
avoids hidden calls. It is also not obvious, because inside one request a linked chain is
all or nothing.

## The fact behind it

TigerBeetle checks a chain in order and stops at the first event that fails. A probe
against 0.17.9 on 2026-11-27 showed that after the chain `[10L, 11]` is stored, these
three requests get the same reply, `[exists, linked_event_failed]` (the same on 0.18.1,
checked on 2026-12-16):

| Request | What is true |
|---|---|
| `[10L, 11]`, a true retry | all stored |
| `[10L, 12]`, id 10 reused with a new event 2 | 12 not stored |
| `[10L, 11 amount=99]`, a "retry" with a changed amount | 11 stored with amount 7 |

Timestamps do not help: `exists` carries the original timestamp, and
`linked_event_failed` carries the validation time, also for a stored event. So a true
retry of a stored chain never gets a success reply, and an id reuse after the first event
of a chain is never reported. For a single event, TigerBeetle reports an id reuse as
`exists_with_different_<field>`; in a chain it cannot.

## Considered options

- **Report the reply as an error, with no lookup.** Rejected: every true retry of a chain
  fails, and an app that then sends the chain again with new ids moves the money twice.
  Each app must write the comparison itself, and the comparison is hard (below).
- **Report the reply as a success, with no lookup, and trust that a retry is identical**
  (ADR 0004: the implementer supplies every id). Rejected: an id-reuse defect then becomes
  a silent success, and the app thinks money moved that did not move, or moved a
  different amount.
- **A public comparison function that the app calls after its own lookup.** Rejected: it
  is the same work as the lookup, but every app must remember to do it.
- **A lookup only when the cause is `exists`.** Chosen. It gives chains the same id check
  that TigerBeetle gives single events. It adds one request, and only on the retry path.
  For `exists_with_different_*` the id points to a different event, which is an error
  without a lookup. For every other cause (for example `exceeds_credits`) no earlier
  request stored the chain, so a lookup would add a request to each normal refusal.

## Consequences

- The rule applies to the Account change, the Transfer change, `CreateAccounts` and
  `CreateTransfers`. All failed chains of one request share one lookup request, split
  above `request_events_max` ids (ADR 0011; until 2026-12-04, above 8189 ids). The lookup also fetches the pending Transfer of each post or void after
  the cause: the comparison needs it for a zero field and for a void with amount 0.
- A true retry always gets `exists` on its first event, also after the state changed (a
  closed Account, a changed balance, a posted pending Transfer; probe of 2026-11-27).
  Every status above `exists` in TigerBeetle's precedence order is stateless, so the
  rule "a lookup only when the cause is `exists`" catches every true retry.
- The events before the cause are proved not stored (each one passed its checks), so a
  chain whose cause is not its first event is never a success.
- A failed lookup gives `Error.Client` with the lookup operation. The Postgres transaction
  rolls back, and a retry with the same ids is safe.
- The comparison must copy TigerBeetle's `exists` rules exactly. The rules are not
  simple: a post or a void sent with zero fields matches the inherited stored values; a
  post with `AMOUNT_MAX` matches only a full post; a balancing Transfer matches any input
  amount equal to or larger than the stored amount; an Account closed by a closing
  Transfer gives `exists_with_different_flags`. The first attempt at this library had a
  defect in this comparison. The rule for this one: read the full rule set in TigerBeetle's
  source before the comparison is written.
- The copied rules belong to one TigerBeetle version (0.18.1). They are tests in the
  TigerBeetle facts suite (`test/tigerbeetle_facts/`). Each change of the TigerBeetle
  version runs that suite first, reads the rules again and runs the tests that compare
  the lookup's answer with TigerBeetle's own answer. Without that check, a changed rule
  could make the lookup report success for a chain that does not match.
- The tests that count the requests of each action, and the property suite, cover the
  retry path.
