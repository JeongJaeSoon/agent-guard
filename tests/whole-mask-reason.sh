#!/usr/bin/env sh
set -u

# An output masked whole because of its size was never scanned, so its notice
# must name the size and the scan limit rather than read as a found secret.
# Controls: a small output with a secret-like assignment keeps the in-place
# mask and the existing secret notice on both hosts, and the whole-mask paths
# still replace the output exactly as before.

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
GUARD=${AGENT_GUARD_TEST_BINARY:-$ROOT/plugins/agent-guard/bin/agent-guard}
CASE=$(mktemp -d "${TMPDIR:-/tmp}/ag-wmr.XXXXXX") || exit 1
[ -n "$CASE" ] || exit 1
CASE=$(CDPATH= cd -- "$CASE" && pwd -P) || exit 1
trap 'rm -rf "$CASE"' 0
trap 'exit 130' INT
trap 'exit 143' TERM
mkdir "$CASE/home" "$CASE/state" || exit 1
cd "$CASE" || exit 1
export HOME="$CASE/home" XDG_STATE_HOME="$CASE/state" AGENT_GUARD_LOG_MODE=off
export AGENT_GUARD_RELEASE_CHECK=off AGENT_GUARD_PII_HOOK_MODE=off
export AGENT_GUARD_WARNING_DIR="$CASE/warnings"
export AGENT_GUARD_GITLEAKS_BIN="$ROOT/tests/fixtures/mock-gitleaks"
unset AGENT_GUARD_OUTPUT_REDACT AGENT_GUARD_INFRA_FAILURE_MODE AI_AGENT
export AG_TEST_CLI="$GUARD" AG_TEST_HOME_ROOT="$CASE"
GUARD="$ROOT/tests/helpers/agent-guard-personal"
LIMIT=327680
passed=0
failed=0

check() {  # LABEL CONDITION-STATUS
  if [ "$2" -eq 0 ]; then
    passed=$((passed + 1))
    printf 'ok - %s\n' "$1"
  else
    failed=$((failed + 1))
    printf 'not ok - %s\n' "$1"
    [ ! -s "$CASE/err" ] || sed 's/^/  stderr: /' "$CASE/err"
    [ ! -s "$CASE/out" ] || head -c 400 "$CASE/out" | sed 's/^/  stdout: /'
  fi
}

run_post() {  # HOST
  AGENT_GUARD_HOOK_HOST=$1 "$GUARD" hook-post-tool \
    <"$CASE/event" >"$CASE/out" 2>"$CASE/err"
}

# Over the cap, digits only: nothing secret-like in it.
awk 'BEGIN { while (n < 340000) { printf "%d", n % 10; n++ } }' >"$CASE/digits" || exit 1
jq -nc --rawfile d "$CASE/digits" '{session_id: "wmr-size", hook_event_name: "PostToolUse",
  tool_name: "Bash", tool_input: {command: "seq"},
  tool_response: {stdout: $d, stderr: "", interrupted: false}}' >"$CASE/size-bash" || exit 1
# A response with no string at all takes the quote-free branch.
jq -nc '{session_id: "wmr-numbers", hook_event_name: "PostToolUse",
  tool_name: "mcp__demo__numbers", tool_input: {},
  tool_response: [range(0; 70000)]}' >"$CASE/size-numbers" || exit 1
# The notice counts the compact JSON response the scan would have read.
response_bytes() {
  jq -c .tool_response "$1" | tr -d '\n' | LC_ALL=C wc -c | tr -d ' '
}
digits_bytes=$(response_bytes "$CASE/size-bash")
numbers_bytes=$(response_bytes "$CASE/size-numbers")
exec_bytes=$(LC_ALL=C wc -c <"$CASE/digits" | tr -d ' ')
[ "$digits_bytes" -gt "$LIMIT" ] && [ "$numbers_bytes" -gt "$LIMIT" ] \
  && [ "$exec_bytes" -gt "$LIMIT" ] || exit 1

size_notice() {  # TOOL BYTES
  grep -Fq "masked the whole $1 output without scanning it: it is $2 bytes, over the $LIMIT-byte scan limit, so no secret was necessarily found." "$CASE/err" \
    && grep -Fq 'exclude generated or vendored files' "$CASE/err" \
    && ! grep -q 'masked secret-like values' "$CASE/err"
}

cp "$CASE/size-bash" "$CASE/event"
run_post claude
status=$?
jq -e '.hookSpecificOutput.updatedToolOutput == {stdout: "[REDACTED]", stderr: "", interrupted: false}' \
  "$CASE/out" >/dev/null 2>&1 && [ "$status" -eq 0 ] && size_notice Bash "$digits_bytes"
check 'claude: an over-cap digit output is masked whole and the notice names the size' $?

run_post codex
status=$?
jq -e --arg b "$digits_bytes" --arg l "$LIMIT" '.decision == "block"
  and (.reason | startswith("Agent Guard blocked the original tool output and masked it whole without scanning it: it is \($b) bytes, over the \($l)-byte scan limit, so no secret was necessarily found."))
  and (.reason | contains("contained sensitive values") | not)
  and (.hookSpecificOutput.additionalContext
       == "Agent Guard sanitized tool output:\n{\"stdout\":\"[REDACTED]\",\"stderr\":\"\",\"interrupted\":false}")' \
  "$CASE/out" >/dev/null 2>&1 && [ "$status" -eq 0 ]
check 'codex: an over-cap digit output is masked whole and the reason names the size' $?

for host in claude codex; do
  cp "$CASE/size-numbers" "$CASE/event"
  run_post "$host"
  status=$?
  [ "$status" -eq 0 ] && [ -s "$CASE/out" ]
  st=$?
  if [ "$st" -eq 0 ] && [ "$host" = claude ]; then
    ! jq -r '.hookSpecificOutput.updatedToolOutput | tojson' "$CASE/out" | grep -q '69999' \
      && size_notice mcp__demo__numbers "$numbers_bytes"; st=$?
  elif [ "$st" -eq 0 ]; then
    ! jq -r '.hookSpecificOutput.additionalContext' "$CASE/out" | grep -q '69999' \
      && jq -e --arg b "$numbers_bytes" '.reason | contains("without scanning it: it is \($b) bytes")' \
        "$CASE/out" >/dev/null 2>&1; st=$?
  fi
  check "$host: an over-cap output with no strings names the size" "$st"
done

# Control: a small output with a secret-like assignment is masked in place
# with the existing notice and reason.
value=$(od -An -N12 -tx1 /dev/urandom | tr -d ' \n')
[ "${#value}" -eq 24 ] || exit 1
jq -nc --arg v "$value" '{session_id: "wmr-control", hook_event_name: "PostToolUse",
  tool_name: "Bash", tool_input: {command: "env"},
  tool_response: {stdout: ("PASSWORD=" + $v + "\nhello"), stderr: "", interrupted: false}}' \
  >"$CASE/event" || exit 1
run_post claude
status=$?
jq -e '.hookSpecificOutput.updatedToolOutput.stdout == "PASSWORD=[REDACTED]\nhello"' \
  "$CASE/out" >/dev/null 2>&1 && [ "$status" -eq 0 ] \
  && ! grep -Fq "$value" "$CASE/out" \
  && grep -Fq 'masked secret-like values in Bash output' "$CASE/err" \
  && ! grep -q 'masked the whole' "$CASE/err"
check 'claude: a secret-like assignment keeps the in-place mask and the secret notice' $?

run_post codex
status=$?
jq -e '.reason == "Agent Guard blocked the original tool output because it contained sensitive values; use the sanitized replacement in additionalContext."
  and (.hookSpecificOutput.additionalContext | contains("PASSWORD=[REDACTED]\\nhello"))' \
  "$CASE/out" >/dev/null 2>&1 && [ "$status" -eq 0 ] && ! grep -Fq "$value" "$CASE/out"
check 'codex: a secret-like assignment keeps the in-place mask and the secret reason' $?

# exec, the shell integration path: the same cause on stderr, the same
# single [REDACTED] on stdout, and no notice for an output masked in place.
"$GUARD" exec -- cat "$CASE/digits" >"$CASE/out" 2>"$CASE/err"
status=$?
[ "$status" -eq 0 ] && [ "$(cat "$CASE/out")" = '[REDACTED]' ] \
  && grep -Fq "masked the whole command output without scanning it: it is $exec_bytes bytes, over the $LIMIT-byte scan limit" "$CASE/err"
check 'exec: an over-cap output is masked whole and stderr names the size' $?

"$GUARD" exec -- printf 'PASSWORD=%s\nhello\n' "$value" >"$CASE/out" 2>"$CASE/err"
status=$?
[ "$status" -eq 0 ] && [ "$(cat "$CASE/out")" = "$(printf 'PASSWORD=[REDACTED]\nhello')" ] \
  && ! grep -q 'masked the whole' "$CASE/err"
check 'exec: an in-place mask prints no whole-mask notice' $?

printf 'passed: %s\nfailed: %s\n' "$passed" "$failed"
[ "$failed" -eq 0 ]
