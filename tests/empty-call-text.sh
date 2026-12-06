#!/usr/bin/env sh
# Synthetic hook inputs only: none of the fixture commands is executed.
# Inside quoted text, a dotted name glued to empty parentheses is a call,
# not a file name, so a method named like a protected extension
# (`T.sec.<ext>()`) does not block the command. A protected name in any other
# form stays blocked: a quoted file name, a redirect, a glob, a call with an
# argument (a zsh glob qualifier), spacing before or after the parentheses,
# and a call whose name or quoted word is an existing file (the row's
# "files", created in its working directory). Fixture commands spell the
# extension as @E@, filled in at run time.
# Every row runs in Claude's native event shape; the rows marked
# "both_hosts", one that passes and one that blocks, also run in Codex's.
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
GUARD=${AGENT_GUARD_TEST_BINARY:-$ROOT/plugins/agent-guard/bin/agent-guard}
FIXTURE=${AGENT_GUARD_TEST_FIXTURE:-$ROOT/tests/fixtures/empty-call-text.json}
CASE_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-empty-call.XXXXXX") || exit 1
trap 'rm -rf "$CASE_ROOT"' EXIT HUP INT TERM
export HOME="$CASE_ROOT/home" AGENT_GUARD_LOG_MODE=off AGENT_GUARD_RELEASE_CHECK=off
export AGENT_GUARD_GITLEAKS_BIN="$ROOT/tests/fixtures/mock-gitleaks"
# A looser setting reaches agent-facing commands only from the personal
# settings file; the shim writes each call's settings under this HOME.
export AG_TEST_CLI="$GUARD" AG_TEST_HOME_ROOT="$CASE_ROOT"
GUARD="$ROOT/tests/helpers/agent-guard-personal"
mkdir -p "$HOME"
EXT=p$(printf em)
failed=0
checked=0
jq -e 'type == "array" and length > 0' "$FIXTURE" >/dev/null || {
  printf 'not ok - %s is not a non-empty array\n' "$FIXTURE"
  exit 1
}
jq -e 'all(.[]; ((has("both_hosts") | not) or (.both_hosts | type == "boolean"))
         and ((has("files") | not) or (.files | type == "array" and all(.[]; type == "string" and length > 0 and (startswith("/") | not) and (contains("..") | not)))))' "$FIXTURE" >/dev/null || {
  printf 'not ok - %s: both_hosts must be a boolean and files relative names where a row sets them\n' "$FIXTURE"
  exit 1
}
# The bundled fixture keeps rows for Codex; one given through
# AGENT_GUARD_TEST_FIXTURE may hold a single row.
if [ -z "${AGENT_GUARD_TEST_FIXTURE:-}" ]; then
  jq -e 'any(.[]; .both_hosts == true and .expected_status == 0)
         and any(.[]; .both_hosts == true and .expected_status == 2)' "$FIXTURE" >/dev/null || {
    printf 'not ok - %s needs a both_hosts row that passes and one that blocks\n' "$FIXTURE"
    exit 1
  }
fi
jq -c --arg e "$EXT" '.[] | .command |= gsub("@E@"; $e) | .files = ((.files // []) | map(gsub("@E@"; $e)))' "$FIXTURE" >"$CASE_ROOT/cases" || exit 1
n=0
while IFS= read -r row; do
  n=$((n + 1))
  work="$CASE_ROOT/work$n"
  mkdir -p "$work/sub" || exit 1
  printf '%s' "$row" | jq -r '.files[]' >"$CASE_ROOT/files" || exit 1
  while IFS= read -r f; do
    mkdir -p "$work/$(dirname -- "$f")" && : >"$work/$f" || exit 1
  done <"$CASE_ROOT/files"
  expected=$(printf '%s' "$row" | jq -r '.expected_status')
  name=$(printf '%s' "$row" | jq -r '.id + " (" + .classification + "): " + .description')
  # An empty host list would skip the row without a failure.
  hosts=$(printf '%s' "$row" | jq -r 'if .both_hosts == true then "claude codex" else "claude" end') \
    && [ -n "$hosts" ] || {
      printf 'not ok - %s: cannot read which hosts run the row\n' "$name"
      exit 1
    }
  for host in $hosts; do
    case "$host" in
      codex) shape='{tool_name:"Bash",tool_input:{command:.command,workdir:$d}}' ;;
      *) shape='{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:.command},cwd:$d}' ;;
    esac
    checked=$((checked + 1))
    printf '%s' "$row" | jq -c --arg d "$work" "$shape" \
      | (cd "$work" && AGENT_GUARD_HOOK_HOST=$host "$GUARD" hook-pre-tool) >"$CASE_ROOT/out" 2>"$CASE_ROOT/err"
    status=$?
    if [ "$status" -eq "$expected" ]; then
      printf 'ok - [%s] %s\n' "$host" "$name"
    else
      printf 'not ok - [%s] %s: expected %s got %s\n' "$host" "$name" "$expected" "$status"
      sed 's/^/#   /' "$CASE_ROOT/err"
      failed=$((failed + 1))
    fi
  done
done <"$CASE_ROOT/cases"
printf '%s empty call text checks, %s failed\n' "$checked" "$failed"
[ "$failed" -eq 0 ]
