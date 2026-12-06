#!/usr/bin/env sh
set -u

# Personal secret exceptions against the real scanner and the shipped config:
# the judgment reads the rule and value of each finding from gitleaks' own
# JSON report. A fixed UUID after an apiKey name, the case that asked for the
# exceptions, passes in the one file pattern and repository a personal pack
# names, by value and by value_sha256, and leaves one audit record. Another
# UUID beside it, one behind a gitleaks:allow comment, a repository
# .gitleaksignore, a GitHub token beside it, a pack that tries to allow the
# GitHub token rule, and the same file written in a gitignored path with one
# more UUID keep their findings. tests/personal-exceptions.sh covers the rest
# with a mock scanner.

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
GUARD="$ROOT/plugins/agent-guard/bin/agent-guard"
CASE=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-personal-exceptions-gitleaks.XXXXXX") || exit 1
[ -n "$CASE" ] || exit 1
CASE=$(CDPATH= cd -- "$CASE" && pwd -P) || exit 1
trap 'rm -rf "$CASE"' EXIT INT TERM
GITLEAKS=${AGENT_GUARD_TEST_REAL_GITLEAKS-$(command -v gitleaks 2>/dev/null || true)}
if [ -z "$GITLEAKS" ]; then
  printf 'skip - real gitleaks is not installed\n'
  exit 0
fi
export HOME="$CASE/home" AGENT_GUARD_RELEASE_CHECK=off
export AGENT_GUARD_PII_HOOK_MODE=off AGENT_GUARD_INFRA_FAILURE_MODE=closed AGENT_GUARD_WARNING_DIR="$CASE/warnings"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
unset AGENT_GUARD_GITLEAKS_BIN AGENT_GUARD_GITLEAKS_CONFIG AGENT_GUARD_LOG_MODE AGENT_GUARD_GITLEAKS_HELPER \
  AI_AGENT XDG_STATE_HOME XDG_CONFIG_HOME
PATH="$(dirname "$GITLEAKS"):$PATH"
pass=0
fail=0
ok() { pass=$((pass + 1)); printf 'ok - %s\n' "$1"; }
not_ok() {
  fail=$((fail + 1))
  printf 'not ok - %s\n' "$1"
  cut -c1-200 "$CASE/err" | sed 's/^/  stderr: /'
}
check() { if eval "$2"; then ok "$1"; else not_ok "$1"; fi; }

# Fixed, not random, and built from pieces so this file holds no finding.
U1=$(printf '%s-%s-%s-%s-%s' 3f2a9c1e 7b4d 4e8a 9c21 5d7e0b6a4f13)
U2=$(printf '%s-%s-%s-%s-%s' 8c41d07b 2e9f 4a63 b815 0f6c9d2e7a54)
GH=$(printf '%s_%s%s%s' ghp Xk7mQ2vR9tLw4ZpB 8nYc3HdJ6sFgK1aE 5uWr)
K=api; K="${K}Key"
SUM=$(printf '%s' "$U1" | { sha256sum 2>/dev/null || shasum -a 256; } | cut -c1-64)

W="$CASE/werft"
mkdir -p "$W/src" "$W/local" "$HOME/.config/agent-guard/policies"
chmod 700 "$HOME" "$HOME/.config" "$HOME/.config/agent-guard" "$HOME/.config/agent-guard/policies"
git -C "$W" init -q && git -C "$W" remote add origin https://github.com/example-org/werft.git || exit 1
printf 'local/\n' >"$W/.gitignore"
AUDIT="$HOME/.local/state/agent-guard/policy-audit.jsonl"
pack() {
  jq -nc --argjson f "$1" '{id: "werft", version: 1, rules: [{id: "uuid", events: ["PreToolUse", "PostToolUse"],
    effect: "allow", check: "secret",
    scope: {repository: {remote: "github.com/example-org/werft"}, path: "*.test.ts", finding: $f}}]}' \
    >"$HOME/.config/agent-guard/policies/werft.json"
  chmod 600 "$HOME/.config/agent-guard/policies/werft.json"
}
lines() { if [ -f "$AUDIT" ]; then wc -l <"$AUDIT" | tr -d ' '; else echo 0; fi; }
hook() {
  (cd "$W" && printf '%s' "$2" | "$GUARD" "hook-$1") >"$CASE/out" 2>"$CASE/err"
  status=$?
}
write() {
  jq -nc --arg p "$W/$1" --arg c "$2" --arg d "$W" '{tool_name: "Write", tool_input: {file_path: $p, content: $c}, cwd: $d, session_id: "pe-gitleaks"}'
}
code() { printf 'const client = { %s: "%s" };\n' "$K" "$1"; }
found() { [ "$status" -eq 2 ] && grep -Fq 'contains secret-like values' "$CASE/err"; }

hook pre-tool "$(write src/client.test.ts "$(code "$U1")")"
check 'ground truth: with no pack the UUID after an apiKey name is a finding' 'found'
pack "$(jq -nc --arg v "$U1" '{rule: "generic-api-key", value: $v}')"
before=$(lines)
hook pre-tool "$(write src/client.test.ts "$(code "$U1")")"
check 'control: the pack lets that UUID through in the file pattern and repository it names, with one audit record' \
  '[ "$status" -eq 0 ] && [ "$(lines)" -eq $((before + 1)) ] && tail -n 1 "$AUDIT" | jq -e ".decision == \"allow\" and .finding_rule == \"generic-api-key\"" >/dev/null'
check 'the audit record holds neither the value nor the path' '! grep -Fq "$U1" "$AUDIT" && ! grep -Fq "$W" "$AUDIT"'
hook pre-tool "$(write src/client.ts "$(code "$U1")")"
check 'another file keeps the finding' 'found'
hook pre-tool "$(write src/client.test.ts "$(code "$U1")$(code "$U2")")"
check 'another UUID beside it keeps the finding' 'found'
hook pre-tool "$(write src/client.test.ts "$(code "$U1")$(code "$U2") // gitleaks:allow")"
check 'a gitleaks:allow comment allows nothing' 'found'
printf '%s\n' ":generic-api-key:1" ":generic-api-key:2" "src/client.test.ts:generic-api-key:2" >"$W/.gitleaksignore"
hook pre-tool "$(write src/client.test.ts "$(code "$U1")$(code "$U2")")"
check 'a repository .gitleaksignore allows nothing' 'found'
rm -f "$W/.gitleaksignore"
hook pre-tool "$(write src/client.test.ts "$(code "$U1")const token = \"$GH\";")"
check 'a GitHub token beside it keeps the finding' 'found'
pack "$(jq -nc --arg v "$GH" '{rule: "github-pat", value: $v}')"
hook pre-tool "$(write src/client.test.ts "const token = \"$GH\";")"
check 'a pack that tries to allow the GitHub token rule cannot be used' \
  '[ "$status" -eq 2 ] && grep -Fq "is not a valid policy pack" "$CASE/err"'
pack "$(jq -nc --arg s "$SUM" '{rule: "generic-api-key", value_sha256: $s}')"
hook pre-tool "$(write src/client.test.ts "$(code "$U1")")"
check 'control: value_sha256 lets the UUID through' '[ "$status" -eq 0 ]'
hook pre-tool "$(write src/client.test.ts "$(code "$U2")")"
check 'value_sha256: another UUID keeps the finding' 'found'
post() {
  jq -nc --arg p "$W/$1" --arg d "$W" '{tool_name: "Write", tool_input: {file_path: $p, content: "-"},
    tool_response: {filePath: $p, success: true}, cwd: $d, session_id: "pe-gitleaks"}'
}
code "$U1" >"$W/local/notes.test.ts"
hook post-tool "$(post local/notes.test.ts)"
check 'control: PostToolUse lets the written gitignored file through' '[ "$status" -eq 0 ]'
{ code "$U1"; code "$U2"; } >"$W/local/notes.test.ts"
hook post-tool "$(post local/notes.test.ts)"
check 'PostToolUse: one more UUID in the written file is still reported' \
  '[ "$status" -eq 2 ] && grep -Fq "the file this tool call wrote contains secret-like values" "$CASE/err"'

printf '1..%s\n' "$((pass + fail))"
[ "$fail" -eq 0 ]
