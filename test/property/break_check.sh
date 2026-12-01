#!/usr/bin/env bash
# Break check for the property suite (build plan S6, research-6je.6.7). A development tool,
# not CI: run it after a change to the property suite, to the lookup and `exists` rules, or to the
# ADR 0005 hook of the Transfer change.
#
# It plants one known break at a time in lib/ (a one-line patch), runs the property suite
# with known gaps reported (PROPERTY_GAPS=report) and the coverage check off
# (PROPERTY_COVERAGE=0), so only a real problem can fail it, and expects the suite to FAIL.
# With the coverage check on, a run that only missed a rare outcome would count as caught.
# A break whose run passes is a hole in the suite. The patched files are restored after
# each break and on any exit.
#
#     test/property/break_check.sh                      # every break, 50 runs each
#     RUNS=100 test/property/break_check.sh plain_amount void_zero
#
# Needs the test replica and Postgres (as `mix test`). Writes one log per break to
# $OUT (default: a new temporary directory). PropEr 1.5.0 takes no seed, so each run is a
# new sample; run it more than once before trusting a pass.
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

R=lib/ash_tigerbeetle/changes/results.ex
E=lib/ash_tigerbeetle/exists.ex
T=lib/ash_tigerbeetle/changes/create_transfers.ex

if ! git diff --quiet -- "$R" "$E" "$T"; then
  echo "refusing to run: $R, $E or $T has uncommitted changes" >&2
  exit 2
fi

trap 'git checkout -q -- "$R" "$E" "$T"' EXIT

OUT=${OUT:-$(mktemp -d)}
RUNS=${RUNS:-50}

# name|file|perl substitution (each must change the file, or the break is reported as not applied)
BREAKS='
exists_as_error|R|s/\{settled, to_look_up\} = Enum.split_with\(groups, &\(not exists_caused\?\(&1\)\)\)/{settled, to_look_up} = {groups, []}/
lookup_skipped|R|s/true -> \{item, compare\(kind, item.struct, stored\)\}/true -> {item, :exists}/
before_cause_as_stored|R|s/item.index < cause.index -> \{item, :linked_event_failed\}/item.index < cause.index -> {item, :exists}/
plain_amount|E|s/\{amount_differs\?, :exists_with_different_amount\}/{false, :exists_with_different_amount}/
post_amount_max|E|s/do: if\(t.amount == \@amount_max, do: e.amount != p.amount, else: t.amount != e.amount\)/do: t.amount != e.amount/
void_zero|E|s/do: if\(t.amount == 0, do: e.amount != p.amount, else: t.amount != e.amount\)/do: t.amount != e.amount/
user_data_inherit|E|s/do: stored != pending/do: input != stored/
account_flags|E|s/\{input.flags != stored.flags, :exists_with_different_flags\},/{false, :exists_with_different_flags},/
zero_field_inherit|E|s/defp set_and_differs\?\(input, _stored\) when input in \[0, <<0::128>>\], do: false/defp set_and_differs?(input, stored) when input in [0, <<0::128>>], do: input != stored/
no_deferred_filter_guard|T|s/do: Ash.Changeset.before_transaction\(changeset, &no_op\/1\)/do: changeset/
'

names="$*"
if [ -z "$names" ]; then
  names=$(echo "$BREAKS" | sed '/^$/d' | cut -d'|' -f1)
fi

holes=0
for name in $names; do
  line=$(echo "$BREAKS" | grep "^$name|" || true)
  if [ -z "$line" ]; then echo "$name: unknown break" >&2; exit 2; fi
  file_key=$(echo "$line" | cut -d'|' -f2)
  pattern=$(echo "$line" | cut -d'|' -f3-)
  case "$file_key" in R) file=$R ;; E) file=$E ;; T) file=$T ;; esac

  git checkout -q -- "$R" "$E" "$T"
  perl -0pi -e "$pattern" "$file"
  if git diff --quiet -- "$file"; then
    echo "$name: PATCH DID NOT APPLY (the code changed; update the pattern)"
    holes=$((holes + 1))
    continue
  fi

  start=$(date +%s)
  if PROPERTY_GAPS=report PROPERTY_COVERAGE=0 PROPERTY_RUNS=$RUNS mix test test/property >"$OUT/$name.log" 2>&1; then
    echo "$name: NOT CAUGHT in $RUNS runs ($(( $(date +%s) - start )) s) - a hole in the suite"
    holes=$((holes + 1))
  else
    echo "$name: caught, $(grep -m1 -oE 'After [0-9]+ test' "$OUT/$name.log" || echo 'failed') ($(( $(date +%s) - start )) s)"
  fi
done

echo "logs: $OUT"
exit $(( holes > 0 ))
