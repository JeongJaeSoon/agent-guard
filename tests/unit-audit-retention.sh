#!/bin/sh
# Audit retention must work with awks that do not implement interval expressions.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
SOURCE=${AGENT_GUARD_UNIT_SOURCE:-"$ROOT/plugins/agent-guard/bin/agent-guard"}
CASE=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-retention.XXXXXX")
trap 'rm -rf "$CASE"' 0
{
  sed -n '/^audit_run_id_valid() {$/,/^}/p' "$SOURCE"
  sed -n '/^audit_prune() ($/,/^)/p' "$SOURCE"
} >"$CASE/prune.sh"
sh -n "$CASE/prune.sh"
. "$CASE/prune.sh"
if [ -n "${AGENT_GUARD_TEST_AWK:-}" ]; then
  mkdir "$CASE/bin"
  printf '#!/bin/sh\nexec "$AGENT_GUARD_TEST_AWK" "$@"\n' >"$CASE/bin/awk"
  chmod +x "$CASE/bin/awk"
  PATH="$CASE/bin:$PATH"
  export PATH AGENT_GUARD_TEST_AWK
fi
AG_AUDIT_START=2000000
mkdir "$CASE/age"
: >"$CASE/age/event-1000000-ABC123"
: >"$CASE/age/event-2000000-abc123"
mkdir "$CASE/age/live-probe-1000000-ABC123"
for name in event-1-abc12 event-1-abcdefg event-1000000000000-abc123 event-1-a-bc12 event-x-abc123 event-1-ébc123; do
  : >"$CASE/age/$name"
done
audit_prune "$CASE/age"
test ! -e "$CASE/age/event-1000000-ABC123"
test ! -e "$CASE/age/live-probe-1000000-ABC123"
test -f "$CASE/age/event-2000000-abc123"
for name in event-1-abc12 event-1-abcdefg event-1000000000000-abc123 event-1-a-bc12 event-x-abc123 event-1-ébc123; do
  test -f "$CASE/age/$name"
done
events() { find "$1" -type f -name 'event-*' | wc -l | tr -d ' '; }
# Retention removes in batches, so that most runs remove nothing. A full
# directory is not due: the run adds its own event as the 1000th.
mkdir "$CASE/count"
i=0
while [ "$i" -lt 999 ]; do
  : >"$CASE/count/event-2000000-$(printf '%06d' "$i")"
  i=$((i + 1))
done
audit_prune "$CASE/count"
test "$(events "$CASE/count")" = 999
# Past that, one run leaves room for the next hundred and keeps the newest.
: >"$CASE/count/event-2000001-new001"
: >"$CASE/count/event-2000001-new002"
audit_prune "$CASE/count"
test "$(events "$CASE/count")" = 899
test -f "$CASE/count/event-2000001-new001"
while [ "$i" -lt 1099 ]; do
  : >"$CASE/count/event-2000002-$(printf '%06d' "$i")"
  i=$((i + 1))
done
audit_prune "$CASE/count"
test "$(events "$CASE/count")" = 999
# Age: nothing is due until an event passes the 7 days, so the events of its
# last hour stay. Once one has passed, they go with it, and a run inside the
# next hour finds nothing due.
mkdir "$CASE/slack"
cutoff=$((AG_AUDIT_START - 604800))
for t in "$cutoff" "$((cutoff + 1800))" "$((cutoff + 3600))" "$((cutoff + 7200))"; do
  : >"$CASE/slack/event-$t-abc123"
done
audit_prune "$CASE/slack"
test "$(events "$CASE/slack")" = 4
: >"$CASE/slack/event-$((cutoff - 1))-abc123"
audit_prune "$CASE/slack"
test "$(events "$CASE/slack")" = 2
test -f "$CASE/slack/event-$((cutoff + 3600))-abc123"
test -f "$CASE/slack/event-$((cutoff + 7200))-abc123"
AG_AUDIT_START=$((AG_AUDIT_START + 3600))
audit_prune "$CASE/slack"
test "$(events "$CASE/slack")" = 2
printf 'passed: 18\nfailed: 0\n'
