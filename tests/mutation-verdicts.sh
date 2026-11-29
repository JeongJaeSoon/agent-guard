#!/usr/bin/env sh
# What tests/mutation-check.sh decides, on a small tree of its own: a rules
# file, one test that reads it and a few mutants. A mutant is caught only by
# a failing row of a listed test. One no row fails for survives, and a test
# that ends for another reason (a non-zero exit, a signal) with no failing row
# is an error, never a catch. A caught test stops at its first failing row,
# also where the caller starts with SIGPIPE ignored, as a CI runner does; and
# where that cannot be reset it runs to its end and the verdict is the same.
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
CASE=$(mktemp -d "${TMPDIR:-/tmp}/mutation-verdicts.XXXXXX") || exit 2
trap 'rm -rf "$CASE"' EXIT
F=$CASE/repo
mkdir -p "$F/tests" "$F/plugins/agent-guard/bin" || exit 2
cp "$ROOT/tests/mutation-check.sh" "$F/tests/mutation-check.sh" || exit 2
printf '%s\n' rule_first=strict rule_unread=strict rule_exit=strict rule_signal=strict rule_last=strict \
  >"$F/plugins/agent-guard/bin/agent-guard"
# The test: one row per rule it reads. After a failing first row it writes
# more than a pipe holds, so that it cannot go on while its reader is still
# there: it is past that only once the reader has left. Each run that gets to
# its end leaves a file beside MARK, made by another program: a shell whose
# writes failed may still hold their text and put it into the next file it
# writes (bash 3.2).
cat >"$F/tests/rules.sh" <<'EOF'
#!/bin/sh
rules=$(dirname "$0")/../plugins/agent-guard/bin/agent-guard
row() {
  if grep -qx "$1=strict" "$rules"; then echo "ok - $1"; else echo "not ok - $1"; return 1; fi
}
if ! row rule_first; then
  i=0
  while [ "$i" -lt 4000 ]; do echo "# filler $i, more of it than a pipe holds ......................"; i=$((i + 1)); done
fi
grep -qx 'rule_exit=strict' "$rules" || exit 7
grep -qx 'rule_signal=strict' "$rules" || kill -TERM $$
row rule_last
mktemp "$MARK.XXXXXX" >/dev/null
EOF
printf '      - tests/rules.sh\n' >"$F/workflow.yml"
jq -n '[["caught-first", "rule_first"], ["caught-last", "rule_last"], ["survives", "rule_unread"],
        ["stops-exit", "rule_exit"], ["stops-signal", "rule_signal"]]
  | map({id: .[0], rule: "the fixture reads \(.[1])", old: "\(.[1])=strict\n", new: "\(.[1])=loose\n", tests: ["tests/rules.sh"]})' \
  >"$F/tests/mutations.json" || exit 2
(cd "$F" && git init -q) || exit 2

n=0 fail=0
ok() { n=$((n + 1)); echo "ok $n - $1"; }
bad() { n=$((n + 1)); fail=1; echo "not ok $n - $1"; sed 's/^/#   /' "$CASE/out" "$CASE/err"; }
MARK=$CASE/mark
export MARK
# run IDS...: the checker on the fixture; its status in rc, the times the
# test ran to its end in ends.
run() {
  rm -f "$MARK".*
  AGENT_GUARD_MUTATION_LIST=$F/tests/mutations.json AGENT_GUARD_MUTATION_WORKFLOW=$F/workflow.yml \
    AGENT_GUARD_MUTATION_JOBS=2 \
    sh "$F/tests/mutation-check.sh" "$@" >"$CASE/out" 2>"$CASE/err"
  rc=$?
  ends=$(find "$CASE" -name 'mark.*' | grep -c .)
}
says() { grep -Fq -- "$1" "$CASE/out" "$CASE/err"; }

echo "TAP version 13"
run caught-first caught-last
if [ "$rc" -eq 0 ] && says 'caught caught-first tests/rules.sh: not ok - rule_first' \
  && says 'caught caught-last tests/rules.sh: not ok - rule_last' && says 'all 2 mutations were caught'; then
  ok "a failing row catches a mutant, the first row or the last"
else
  bad "a failing row catches a mutant, the first row or the last (exit $rc)"
fi
# The same id twice runs on two workers at once; each keeps its own log.
run caught-first caught-first
if [ "$rc" -eq 0 ] && says 'all 2 mutations were caught'; then
  ok "an id given twice is judged twice"
else
  bad "an id given twice is judged twice (exit $rc)"
fi
run caught-first survives
if [ "$rc" -eq 1 ] && says 'SURVIVED survives' && says 'caught caught-first' && ! says 'caught survives' \
  && ! says 'mutations were caught'; then
  ok "a mutant no row fails for survives, and the check fails"
else
  bad "a mutant no row fails for survives, and the check fails (exit $rc)"
fi
for stop in stops-exit stops-signal; do
  run caught-first "$stop"
  if [ "$rc" -eq 2 ] && says "error $stop tests/rules.sh" && says 'caught caught-first' && ! says "caught $stop" \
    && ! says 'mutations were caught'; then
    ok "$stop: a test that ends with no failing row is an error, not a catch"
  else
    bad "$stop: a test that ends with no failing row is an error, not a catch (exit $rc)"
  fi
done
# The same when the test that stops is the only one judged.
run stops-exit
if [ "$rc" -eq 2 ] && ! says 'caught '; then ok "a lone stopped test is no catch"; else bad "a lone stopped test is no catch (exit $rc)"; fi

# The baseline runs the test to its end once. A caught mutant's test stops
# at its first failing row, so it adds no second line. With SIGPIPE ignored,
# as a CI runner starts its steps, that takes an env that can reset it.
NOTE='does not stop at its first failing row'
if env --default-signal=PIPE true 2>/dev/null; then
  (trap '' PIPE; run caught-first; echo "$rc $ends" >"$CASE/got")
  read -r rc ends <"$CASE/got"
  if [ "$rc $ends" = '0 1' ] && says 'caught caught-first' && ! says "$NOTE"; then
    ok "with SIGPIPE ignored, a caught test stops at its first failing row"
  else
    bad "with SIGPIPE ignored, a caught test stops at its first failing row (exit $rc, ran to its end $ends times)"
  fi
else
  ok "skipped, this env cannot reset a signal: with SIGPIPE ignored, a caught test stops at its first failing row"
fi
# Control, and the other branch: an env that cannot reset SIGPIPE. The test
# then runs to its end, which the harness sees, and the verdict is the same.
mkdir "$CASE/bin" || exit 2
real_env=$(command -v env)
printf '#!/bin/sh\ncase ${1-} in --default-signal*) exit 125 ;; esac\nexec %s "$@"\n' "$real_env" >"$CASE/bin/env"
chmod +x "$CASE/bin/env"
(trap '' PIPE; PATH=$CASE/bin:$PATH; export PATH; run caught-first; echo "$rc $ends" >"$CASE/got")
read -r rc ends <"$CASE/got"
if [ "$rc $ends" = '0 2' ] && says 'caught caught-first' && says "$NOTE"; then
  ok "control: where SIGPIPE stays ignored the test runs to its end, a note says so, and the mutant is still caught"
else
  bad "control: where SIGPIPE stays ignored the test runs to its end, a note says so, and the mutant is still caught (exit $rc, ran to its end $ends times)"
fi
(trap '' PIPE; PATH=$CASE/bin:$PATH; export PATH; run survives stops-exit; echo "$rc" >"$CASE/got")
read -r rc <"$CASE/got"
if [ "$rc" -eq 2 ] && says 'SURVIVED survives' && says 'error stops-exit' && ! says 'caught '; then
  ok "where SIGPIPE stays ignored, a survivor and a stopped test are still no catch"
else
  bad "where SIGPIPE stays ignored, a survivor and a stopped test are still no catch (exit $rc)"
fi
echo "1..$n"
exit "$fail"
