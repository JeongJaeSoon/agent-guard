#!/usr/bin/env sh
# AGENT_GUARD_WRITE_SECRET_MODE=suggest with the real gitleaks and the bundled
# rules: AGENT_GUARD_REDACTED, the placeholder the block shows, is no finding
# in the assignment shapes the rules look for, a token-shaped value is
# (control), and a Write holding such a token blocks and shows text the real
# scanner finds nothing in. Started by tests/real-gitleaks-rules.sh.
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
GUARD_BIN="$ROOT/plugins/agent-guard/bin/agent-guard"
GITLEAKS=${AGENT_GUARD_TEST_REAL_GITLEAKS-$(command -v gitleaks 2>/dev/null || true)}
if [ -z "$GITLEAKS" ]; then
  printf 'skip - real gitleaks is not installed\n'
  exit 0
fi
CASE=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-suggest-real.XXXXXX") || exit 1
[ -n "$CASE" ] || exit 1
CASE=$(CDPATH= cd -- "$CASE" && pwd -P) || exit 1
trap 'rm -rf "$CASE"' 0
trap 'exit 1' HUP INT TERM PIPE
mkdir -p "$CASE/home" "$CASE/work" "$CASE/clean" "$CASE/control" "$CASE/gt"
export HOME="$CASE/home" AGENT_GUARD_LOG_MODE=off AGENT_GUARD_RELEASE_CHECK=off
export AGENT_GUARD_GITLEAKS_CONFIG=${AGENT_GUARD_GITLEAKS_CONFIG:-$ROOT/plugins/agent-guard/config/gitleaks.toml}
export AGENT_GUARD_PII_HOOK_MODE=off AGENT_GUARD_WARNING_DIR="$CASE/warnings"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
unset AGENT_GUARD_GITLEAKS_BIN AGENT_GUARD_OUTPUT_REDACT AI_AGENT AGENT_GUARD_WRITE_SECRET_MODE
PATH="$(dirname "$GITLEAKS"):$PATH"
export AG_TEST_CLI="$GUARD_BIN" AG_TEST_HOME_ROOT="$CASE"
GUARD="$ROOT/tests/helpers/agent-guard-personal"
pass=0; fail=0
ok() { pass=$((pass + 1)); printf 'ok - %s\n' "$1"; }
bad() {
  fail=$((fail + 1))
  printf 'not ok - %s\n' "$1"
  sed 's/^/  out: /' "$CASE/out" 2>/dev/null | cut -c1-300
  sed 's/^/  err: /' "$CASE/err" 2>/dev/null | cut -c1-300
}
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

P=AGENT_GUARD_REDACTED
{
  printf 'api_key = "%s"\n' "$P"
  printf 'password: %s\n' "$P"
  printf "const token = '%s';\n" "$P"
  printf 'export SECRET_KEY=%s\n' "$P"
  printf 'Authorization: Bearer %s\n' "$P"
  printf 'aws_secret_access_key = %s\n' "$P"
  printf 'client_secret: "%s"\n' "$P"
  printf '{"apiKey": "%s", "private_key": "%s"}\n' "$P" "$P"
  printf 'DATABASE_URL=postgres://app:%s@db.internal:5432/app\n' "$P"
  printf 'STRIPE_SECRET_KEY=%s\n' "$P"
} >"$CASE/clean/config.txt"
# A GitHub-token shape, built at run time so this file holds none.
tok=$(od -An -N18 -tx1 /dev/urandom | tr -d ' \n')
prefix=gh; prefix="${prefix}p_"
value=$prefix$tok
printf 'token = "%s"\n' "$value" >"$CASE/control/config.txt"

"$GUARD_BIN" scan-path "$CASE/clean" >"$CASE/out" 2>"$CASE/err"
status=$?
check 'the placeholder in secret assignment shapes is no finding' '[ "$status" -eq 0 ]'
"$GUARD_BIN" scan-path "$CASE/control" >"$CASE/out" 2>"$CASE/err"
status=$?
check 'control: a token-shaped value in the same shape is a finding' '[ "$status" -eq 1 ]'

in=$(jq -nc --arg f "$CASE/work/config.js" --arg v "$value" --arg d "$CASE/work" \
  '{hook_event_name:"PreToolUse", session_id:"suggest-real", cwd:$d, tool_name:"Write",
    tool_input:{file_path:$f, content:("const token = \"" + $v + "\";\n")}}')
( cd "$CASE/work" && printf '%s' "$in" | env AGENT_GUARD_HOOK_HOST=claude \
    AI_AGENT=claude-code_2-1-337_harness AGENT_GUARD_WRITE_SECRET_MODE=suggest "$GUARD" hook-pre-tool
) >"$CASE/out" 2>"$CASE/err"
status=$?
shown=$(jq -r .hookSpecificOutput.permissionDecisionReason "$CASE/out" 2>/dev/null \
  | sed -n 's/^content: //p' | jq -r . 2>/dev/null)
check 'a Write with a token blocks and shows the content with the placeholder' \
  '[ "$status" -eq 2 ] && [ "$shown" = "const token = \"$P\";" ]'
printf '%s\n' "$shown" >"$CASE/gt/config.js"
"$GUARD_BIN" scan-path "$CASE/gt" >/dev/null 2>&1
status=$?
check 'the shown text is clean for the real scanner and the block holds no token' \
  '[ "$status" -eq 0 ] && ! grep -Fq -- "$value" "$CASE/out" && ! grep -Fq -- "$value" "$CASE/err"'

printf '1..%s\n' "$((pass + fail))"
[ "$fail" -eq 0 ]
