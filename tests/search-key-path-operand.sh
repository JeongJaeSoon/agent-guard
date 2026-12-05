#!/usr/bin/env sh
set -u

# A search for a key name ends its quoted pattern with the key and a colon or
# an equals sign, and the next shell word is the path to search
# (rg -n '"<key>":' <path>). generic-api-key reads past the closing quote and
# takes the path as the value, and a lowercase path with digits clears its
# entropy floor. Only that shape passes: a path of lowercase letters, digits
# and at least one slash, in its own shell word after the quote that ends the
# pattern. A value in the same word as its key, a quoted value, an
# assignment, a value with no slash or with base64 characters, and every
# vendor token keep their findings, through the Bash PreToolUse check on
# Claude and Codex and through scan-path with the real scanner.

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
GUARD="$ROOT/plugins/agent-guard/bin/agent-guard"
CASE=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-search-key-path.XXXXXX") || exit 1
[ -n "$CASE" ] || exit 1
CASE=$(CDPATH= cd -- "$CASE" && pwd -P) || exit 1
trap 'rm -rf "$CASE"' EXIT INT TERM
mkdir "$CASE/cwd" "$CASE/home" "$CASE/scan"
# A host that passes the variable empty means "no real gitleaks".
GITLEAKS=${AGENT_GUARD_TEST_REAL_GITLEAKS-$(command -v gitleaks 2>/dev/null || true)}
if [ -z "$GITLEAKS" ]; then
  printf 'skip - real gitleaks is not installed\n'
  exit 0
fi
export HOME="$CASE/home" AGENT_GUARD_LOG_MODE=off AGENT_GUARD_RELEASE_CHECK=off
export AGENT_GUARD_GITLEAKS_CONFIG=${SEARCH_KEY_TEST_CONFIG:-$ROOT/plugins/agent-guard/config/gitleaks.toml}
export AGENT_GUARD_PII_HOOK_MODE=off AGENT_GUARD_PROMPT_GUARD_MODE=block
export AGENT_GUARD_INFRA_FAILURE_MODE=closed AGENT_GUARD_WARNING_DIR="$CASE/warnings"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
unset AGENT_GUARD_GITLEAKS_BIN AGENT_GUARD_OUTPUT_REDACT AI_AGENT
PATH="$(dirname "$GITLEAKS"):$PATH"
pass=0
fail=0
n=0

ok() { pass=$((pass + 1)); printf 'ok - %s\n' "$1"; }
not_ok() {
  fail=$((fail + 1))
  printf 'not ok - %s\n' "$1"
  cut -c1-200 "$CASE/err" | sed 's/^/  stderr: /'
}

# Fixed, not random: a value under generic-api-key's 3.5 entropy floor would
# turn a must-keep-finding row into a silent pass. Built from pieces at run
# time so this file holds no literal finding.
K=acc$(printf ess)
T=tok$(printf en)
AK=api_$(printf key)
UK=API_$(printf KEY)
P=apps/web/src/i$(printf 18n)
L1=$(printf '%s%s' k7q2m9x4 w8z1v6r3)
L2=$(printf '%s%s' j5t0n8b2 y4c6h1f9)
LOW="$L1$L2"
MIX=$(printf '%s%s%s%s' Zq8RkT2w Lm4Xp9Vb N7cJ3sHd F6gY1aQe)
GH=$(printf '%s%s' gh p_)$(printf '%s%s%s' Zq8RkT2wLm4X p9VbN7cJ3sHd F6gY1aQeU2iO)
if [ "${#LOW}" -ne 32 ] || [ "${#MIX}" -ne 32 ] || [ "${#GH}" -ne 40 ]; then
  printf 'not ok - fixed value lengths\n'
  exit 1
fi

# $1 host, $2 expected status, $3 label, $4 Bash command.
pre_case() {
  n=$((n + 1))
  jq -nc --arg c "$4" --arg d "$CASE/cwd" --arg s "search-key-$n" \
    '{session_id:$s,hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c},cwd:$d}' |
    (cd "$CASE/cwd" && AGENT_GUARD_HOOK_HOST=$1 "$GUARD" hook-pre-tool) >"$CASE/out" 2>"$CASE/err"
  status=$?
  if [ "$status" -ne "$2" ]; then
    not_ok "$1 PreToolUse: $3 (expected $2, got $status)"
  elif [ "$2" -eq 2 ] && ! grep -q 'secret-like value detected in shell command' "$CASE/err"; then
    not_ok "$1 PreToolUse: $3 (blocked without the expected message)"
  else
    ok "$1 PreToolUse: $3"
  fi
}

# The scanner alone: the hook's other checks cannot pass or block the row.
scan_case() {
  rm -f "$CASE/scan/"*
  printf '%s\n' "$3" >"$CASE/scan/fixture.txt"
  "$GUARD" scan-path "$CASE/scan" >"$CASE/out" 2>"$CASE/err"
  status=$?
  if [ "$status" -eq "$1" ]; then
    ok "scan-path: $2"
  else
    not_ok "scan-path: $2 (expected $1, got $status)"
  fi
}

# Exit status 2 blocks the hook and 1 is a scan-path finding.
both() {
  pre_case claude "$1" "$2" "$3"
  scan_case "$(($1 / 2))" "$2" "$3"
}

both 0 'quoted JSON key and colon, then a path' "rg -n '\"$K\":' $P"
both 0 'key and colon, then a path' "rg -n '$K:' $P"
both 0 'another keyword' "rg -n '\"$T\":' $P"
both 0 'blank after the colon inside the pattern' "rg -n '\"$K\": ' $P"
both 0 'double-quoted pattern' "rg -n \"$K:\" $P"
both 0 'single quotes inside a double-quoted pattern' "rg -n \"'$T':\" $P"
both 0 'alternation, then a pipe' "rg -n 'agent\\.tabs\\.$K|\"$K\":' $P | head -20"
both 0 'grep, then another command' "grep -rn '\"$T\":' $P; echo done"
both 0 'key and equals sign' "rg -n '$UK=' $P"
both 0 'two path operands' "rg -n '$K:' $P $P/en1"

both 2 'assignment' "$UK=$LOW"
both 2 'export' "export $UK=$MIX"
both 2 'authorization header' "curl -H \"Authorization: Bearer $MIX\" https://example.invalid"
both 2 'key and value in one echo word' "echo \"$AK: $MIX\""
both 2 'key and path-shaped value in one echo word' "echo \"$T: $L1/$L2\""
both 2 'inline JSON body' "curl -d '{\"$T\": \"$MIX\"}' https://example.invalid"
both 2 'inline JSON body with a path-shaped value' "curl -d '{\"$T\": \"$L1/$L2\"}' https://example.invalid"
both 2 'unquoted key and path-shaped value' "echo $T: $L1/$L2"
both 2 'value glued to the closing quote' "echo '$T:'$L1/$L2"
both 2 'value ended by a quote' "echo $T:' $L1/$L2'"
both 2 'value in a quoted word of its own' "rg -n '$T:' ' $LOW'"
both 2 'quoted blank between key and value' "rg -n '$T:'' '$L1/$L2"
both 2 'lowercase value with no slash' "rg -n '$T:' $LOW"
both 2 'mixed-case value' "rg -n '$T:' $MIX"
both 2 'base64 plus sign' "rg -n '$T:' $L1+/$L2"
both 2 'base64 padding' "rg -n '$T:' $L1/$L2=="
both 2 'escaped newline after the value' "rg -n '$T:' $L1/$L2\\n"
both 2 'value continued by a quoted part' "rg -n '$T:' $L1/$L2'x'"
both 2 'vendor token as the operand' "rg -n '$T:' $GH"
both 2 'vendor token after a path operand' "rg -n '$K:' $P $GH"

pre_case codex 0 'key and colon, then a path' "rg -n '\"$K\":' $P"
pre_case codex 2 'assignment' "$UK=$LOW"

printf '1..%s\n' "$((pass + fail))"
[ "$fail" -eq 0 ]
