#!/usr/bin/env sh
# Personal exceptions (allow rules of a personal policy pack): a deny-read
# entry on a file tool's path, and a heuristic secret finding by rule and
# exact value in what a file tool writes. Each must-pass control has
# must-fail neighbours: another repository, path, value, rule or deny entry,
# an expired or forbidden exception, an organization deny, packs that pose as
# personal ones or allow too much, and an audit that cannot be written. A
# mock scanner reports fx_* words as generic-api-key findings and pv_* words
# as github-pat ones; tests/personal-exceptions-gitleaks.sh repeats the
# secret cases against the real scanner.
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
CASE=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-personal-exceptions.XXXXXX") || exit 1
[ -n "$CASE" ] && [ -d "$CASE" ] || exit 1
CASE=$(CDPATH= cd -- "$CASE" && pwd -P) || exit 1
trap 'chmod -R u+rwx "$CASE" 2>/dev/null; rm -rf "$CASE"' 0
trap 'exit 1' HUP INT TERM PIPE
unset AI_AGENT AGENT_GUARD_INFRA_FAILURE_MODE AGENT_GUARD_LOG_MODE AGENT_GUARD_SCAN_CACHE \
  AGENT_GUARD_SESSION_ID XDG_CONFIG_HOME XDG_STATE_HOME AGENT_GUARD_GITLEAKS_HELPER \
  AGENT_GUARD_DENY_READ_MODE AGENT_GUARD_TRACKED_FILE_EXCEPTION
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export HOME="$CASE/home"
mkdir -p "$CASE/scanner"
cat >"$CASE/scanner/gitleaks" <<EOF
#!/bin/sh
# stdin: fx_* words are generic-api-key findings, rx_* words
# agent-guard-reference-id-concatenation ones and pv_* words github-pat ones.
[ "\${1:-}" = stdin ] || exec "$ROOT/tests/fixtures/mock-gitleaks" "\$@"
report= redact=
while [ "\$#" -gt 0 ]; do
  case "\$1" in
    --report-path) shift; report=\$1 ;;
    --redact) redact=1 ;;
  esac
  shift
done
found=\$(grep -oE '(fx|rx|pv)_[A-Za-z0-9]+' | jq -Rsc --arg r "\$redact" 'split("\n") | map(select(length > 0)
  | {RuleID: (if startswith("fx_") then "generic-api-key" elif startswith("rx_") then "agent-guard-reference-id-concatenation"
             else "github-pat" end),
     Secret: (if \$r == "" then . else "REDACTED" end)})')
[ -z "\$report" ] || printf '%s\n' "\$found" >"\$report"
[ "\$found" = '[]' ] && exit 0
printf 'Finding: REDACTED\n'
exit 1
EOF
chmod 755 "$CASE/scanner/gitleaks"
export AGENT_GUARD_GITLEAKS_BIN="$CASE/scanner/gitleaks"
# A call the shim leaves to the environment alone (a HOME in a Git work tree)
# finds the scanner on PATH instead.
PATH="$CASE/scanner:$PATH"
printf '%s\n' '*.pem' '*secret*' '.env' >"$CASE/deny-read.txt"
export AGENT_GUARD_DENY_READ_PATHS="$CASE/deny-read.txt"
export AG_TEST_CLI="$ROOT/plugins/agent-guard/bin/agent-guard" AG_TEST_HOME_ROOT="$CASE"
GUARD="$ROOT/tests/helpers/agent-guard-personal"
pass=0; fail=0
EMPTY={}
ok() { pass=$((pass + 1)); printf 'ok - %s\n' "$1"; }
bad() {
  fail=$((fail + 1))
  printf 'not ok - %s\n' "$1"
  sed 's/^/  stdout: /' "$CASE/out" 2>/dev/null
  sed 's/^/  stderr: /' "$CASE/err" 2>/dev/null
}
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }
err_has() { grep -Fq -- "$1" "$CASE/err"; }

PERSONAL="$HOME/.config/agent-guard/policies"
STATE="$HOME/.local/state/agent-guard"
AUDIT="$STATE/policy-audit.jsonl"
mkdir -p "$PERSONAL"
chmod 700 "$HOME" "$HOME/.config" "$HOME/.config/agent-guard" "$PERSONAL"

# Two work trees with the same layout; only the first is the one exceptions name.
repo() {
  mkdir -p "$1/src" "$1/test/fixtures" "$1/local" &&
  git -C "$1" init -q && git -C "$1" remote add origin "$2" &&
  printf 'local/\n' >"$1/.gitignore" &&
  git -C "$1" add -A && git -C "$1" -c user.email=t@example.invalid -c user.name=t commit -qm init &&
  # Untracked, so the tracked-file exception does not let them through first.
  printf 'x\n' >"$1/test/fixtures/dummy-a.pem" &&
  printf 'x\n' >"$1/test/fixtures/dummy-secret.pem" &&
  printf 'x\n' >"$1/other.pem"
}
W="$CASE/w/werft"
OTHER="$CASE/w/werft-copy"
repo "$W" git@github.com:example-org/werft.git || exit 1
repo "$OTHER" https://github.com/example-org/other.git || exit 1

pack() { printf '%s\n' "$2" >"$PERSONAL/$1"; chmod 600 "$PERSONAL/$1"; }
clear_packs() { rm -f "$PERSONAL"/* 2>/dev/null; rm -f "$ORG"/* 2>/dev/null; }
# A pack of rules $1 (a JSON array).
rules() { jq -nc --argjson r "$1" '{id: "werft", version: 1, rules: $r}'; }
# secret_rule ID [JSON merged into the rule]
secret_rule() {
  jq -nc --arg id "$1" --argjson more "${2:-$EMPTY}" '{id: $id, events: ["PreToolUse", "PostToolUse"],
    effect: "allow", check: "secret",
    scope: {repository: {remote: "github.com/example-org/werft"}, path: "*.test.ts",
            finding: {rule: "generic-api-key", value: "fx_fixture1"}}} * $more'
}
read_rule() {
  jq -nc --arg id "$1" --arg root "$W" --argjson more "${2:-$EMPTY}" '{id: $id, events: ["PreToolUse"],
    effect: "allow", check: "read",
    scope: {repository: {root: $root}, path: "test/fixtures/dummy-*.pem", deny_rule: "*.pem"}} * $more'
}

n=0
# hook EVENT JSON [VAR=VALUE...] runs hook-EVENT from the first work tree.
hook() {
  hook_event=$1 hook_json=$2
  shift 2
  n=$((n + 1))
  (
    cd "$W" || exit 99
    printf '%s' "$hook_json" | env AGENT_GUARD_WARNING_DIR="$CASE/warn-$n" "$@" \
      AG_TEST_CLI="${BIN:-$AG_TEST_CLI}" "$GUARD" "hook-$hook_event"
  ) >"$CASE/out" 2>"$CASE/err"
  status=$?
}
call() {
  jq -nc --arg t "$1" --argjson i "$2" --arg d "${3:-$W}" '{tool_name: $t, tool_input: $i, cwd: $d, session_id: "personal-exceptions"}'
}
write() { call Write "$(jq -nc --arg p "$1" --arg c "$2" '{file_path: $p, content: $c}')" "${3:-$W}"; }
edit() { call Edit "$(jq -nc --arg p "$1" --arg c "$2" '{file_path: $p, old_string: "x", new_string: $c}')"; }
multi() { call MultiEdit "$(jq -nc --arg p "$1" --arg c "$2" '{file_path: $p, edits: [{old_string: "a", new_string: "b"}, {old_string: "c", new_string: $c}]}')"; }
read_of() { call Read "$(jq -nc --arg p "$1" '{file_path: $p}')" "${2:-$W}"; }
lines() { if [ -f "$AUDIT" ]; then wc -l <"$AUDIT" | tr -d ' '; else echo 0; fi; }
# audited CHECK DECISION: the last audit line is one more than before.
mark() { before=$(lines); }
audited() {
  [ "$(lines)" -eq $((before + 1)) ] \
    && tail -n 1 "$AUDIT" | jq -e --arg c "$1" --arg d "$2" '.check == $c and .decision == $d and .effect == "allow"
      and .layer == "personal" and .pack == "werft"' >/dev/null
}
unaudited() { [ "$(lines)" -eq "$before" ]; }
passed() { [ "$status" -eq 0 ] && [ ! -s "$CASE/out" ]; }
refused() { [ "$status" -eq 2 ] && err_has 'policy packs could not be used'; }
# Blocked by the check the exception would have let through, not by a pack.
sblocked() { [ "$status" -eq 2 ] && err_has 'contains secret-like values' && ! refused; }
rblocked() { [ "$status" -eq 2 ] && err_has 'blocked sensitive file access' && ! refused; }

# --- Secret findings in Write, Edit and MultiEdit ----------------------------------
pack werft.json "$(rules "[$(secret_rule uuid)]")"
mark; hook pre-tool "$(write "$W/src/client.test.ts" 'id fx_fixture1')"
check 'control: Write of the allowed value into a matching file passes with one audit record' \
  'passed && audited secret allow && tail -n 1 "$AUDIT" | jq -e ".finding_rule == \"generic-api-key\" and .expires == null and .tool == \"Write\"" >/dev/null'
check 'the audit record holds no value and no path' '! grep -Fq fx_fixture1 "$AUDIT" && ! grep -Fq "$W" "$AUDIT"'
mark; hook pre-tool "$(write src/client.test.ts 'id fx_fixture1')"
check 'control: a relative path is placed in the event cwd' 'passed && audited secret allow'
mark; hook pre-tool "$(edit "$W/src/client.test.ts" 'id fx_fixture1')"
check 'control: Edit of the allowed value passes' 'passed && audited secret allow'
mark; hook pre-tool "$(multi "$W/src/client.test.ts" 'id fx_fixture1')"
check 'control: MultiEdit of the allowed value passes' 'passed && audited secret allow'
mark; hook pre-tool "$(write "$W/src/client.ts" 'id fx_fixture1')"
check 'another path in the same repository stays blocked' 'sblocked && err_has "proposed Write contains secret-like values" && unaudited'
mark; hook pre-tool "$(write "$OTHER/src/client.test.ts" 'id fx_fixture1' "$OTHER")"
check 'the same path in a repository with another remote stays blocked' 'sblocked && unaudited'
hook pre-tool "$(write "$W/src/client.test.ts" 'id fx_other')"
check 'another value stays blocked' 'sblocked'
hook pre-tool "$(write "$W/src/client.test.ts" 'id fx_fixture1 and fx_other')"
check 'the allowed value beside one more finding stays blocked' 'sblocked'
hook pre-tool "$(edit "$W/src/client.test.ts" 'id fx_fixture1 and fx_other')"
check 'Edit: the allowed value beside one more finding stays blocked' 'sblocked'
hook pre-tool "$(multi "$W/src/client.test.ts" 'id fx_other')"
check 'MultiEdit: another value in any edit stays blocked' 'sblocked'
hook pre-tool "$(write "$W/src/client.test.ts" 'id fx_fixture1 // gitleaks:allow agent-guard: allow fx_other // gitleaks:allow')"
check 'markers in the content allow nothing' 'sblocked'
pack werft.json "$(rules "[$(secret_rule uuid '{"scope":{"finding":{"value":"pv_fixture1"}}}')]")"
hook pre-tool "$(write "$W/src/client.test.ts" 'id pv_fixture1')"
check 'the allowed value found by a provider rule stays blocked' 'sblocked'
pack werft.json "$(rules "[$(secret_rule uuid '{"scope":{"finding":{"value":"rx_fixture1"}}}')]")"
hook pre-tool "$(write "$W/src/client.test.ts" 'id rx_fixture1')"
check 'the allowed value found by another heuristic rule stays blocked' 'sblocked'
pack werft.json "$(rules "[$(secret_rule uuid)]")"
ln -s ../local/real.ts "$W/src/link.test.ts"
hook pre-tool "$(write "$W/src/link.test.ts" 'id fx_fixture1')"
check 'a link named like the path pattern does not carry the exception to its file' 'sblocked'
rm -f "$W/src/link.test.ts"
hook pre-tool "$(write "$W/src/client.test.ts" 'id fx_x' "$W")" AGENT_GUARD_LOG_MODE=off
check 'a value no exception names stays blocked with logging off' 'sblocked'
SUM=$(printf '%s' fx_fixture1 | { sha256sum 2>/dev/null || shasum -a 256; } | cut -c1-64)
pack werft.json "$(rules "[$(secret_rule uuid | jq -c --arg s "$SUM" '.scope.finding = {rule: "generic-api-key", value_sha256: $s}')]")"
mark; hook pre-tool "$(write "$W/src/client.test.ts" 'id fx_fixture1')"
check 'control: value_sha256 names the value by its SHA-256' 'passed && audited secret allow'
hook pre-tool "$(write "$W/src/client.test.ts" 'id fx_fixture2')"
check 'value_sha256: another value stays blocked' 'sblocked'
pack werft.json "$(rules "[$(secret_rule uuid "{\"scope\":{\"repository\":{\"root\":\"$W\"}}}")]")"
mark; hook pre-tool "$(write "$W/src/client.test.ts" 'id fx_fixture1')"
check 'control: root and remote together both have to match' 'passed && audited secret allow'
git -C "$OTHER" remote set-url origin git@github.com:example-org/werft.git
hook pre-tool "$(write "$OTHER/src/client.test.ts" 'id fx_fixture1' "$OTHER")"
check 'a matching remote in another root stays blocked' 'sblocked'
pack werft.json "$(rules "[$(secret_rule uuid | jq -c --arg r "$CASE/w/werft-*" '.scope.repository = {root: $r}')]")"
mark; hook pre-tool "$(write "$OTHER/src/client.test.ts" 'id fx_fixture1' "$OTHER")"
check 'control: a pattern in the last name of root takes a sibling work tree' 'passed && audited secret allow'
mkdir -p "$W/sub/werft-nested" && git -C "$W/sub/werft-nested" init -q
hook pre-tool "$(write "$W/sub/werft-nested/a.test.ts" 'id fx_fixture1')"
check 'the root pattern takes no work tree further down' 'sblocked'
git -C "$OTHER" remote set-url origin https://github.com/example-org/other.git

pack werft.json "$(rules "[$(secret_rule uuid '{"expires":"2020-01-01"}')]")"
mark; hook pre-tool "$(write "$W/src/client.test.ts" 'id fx_fixture1')"
check 'an expired exception is not applied, and the block says so' \
  'sblocked && err_has "personal exception werft/uuid expired on 2020-01-01" && tail -n 1 "$AUDIT" | jq -e ".decision == \"expired\"" >/dev/null'
pack werft.json "$(rules "[$(secret_rule uuid '{"expires":"2999-12-31"}')]")"
mark; hook pre-tool "$(write "$W/src/client.test.ts" 'id fx_fixture1')"
check 'control: an exception before its expiry date applies and the audit names the date' \
  'passed && audited secret allow && tail -n 1 "$AUDIT" | jq -e ".expires == \"2999-12-31\"" >/dev/null'
pack werft.json "$(rules "[$(secret_rule uuid '{"events":["PostToolUse"]}')]")"
hook pre-tool "$(write "$W/src/client.test.ts" 'id fx_fixture1')"
check 'an exception for PostToolUse only does not apply to PreToolUse' 'sblocked'
pack werft.json "$(rules "[$(secret_rule uuid)]" | jq -c '.mode = "count"')"
hook pre-tool "$(write "$W/src/client.test.ts" 'id fx_fixture1')"
check 'a pack in count mode applies no exception' 'sblocked'

# --- The audit comes first ----------------------------------------------------------
pack werft.json "$(rules "[$(secret_rule uuid)]")"
hook pre-tool "$(write "$W/src/client.test.ts" 'id fx_fixture1')" AGENT_GUARD_LOG_MODE=off
check 'with logging off nothing records the use, so the exception is not applied' 'sblocked'
mv "$AUDIT" "$CASE/audit.keep"
ln -s "$CASE/audit.keep" "$AUDIT"
hook pre-tool "$(write "$W/src/client.test.ts" 'id fx_fixture1')"
check 'an audit file that is a link is not written, so the exception is not applied' 'sblocked'
rm -f "$AUDIT"; mv "$CASE/audit.keep" "$AUDIT"
chmod 644 "$AUDIT"
hook pre-tool "$(write "$W/src/client.test.ts" 'id fx_fixture1')"
check 'an audit file others can read is not written, so the exception is not applied' 'sblocked'
chmod 600 "$AUDIT"
mv "$AUDIT" "$CASE/audit.keep"
dd if=/dev/zero bs=1024 count=2100 2>/dev/null | tr '\0' 'x' >"$AUDIT"
chmod 600 "$AUDIT"
mkdir "$STATE/policy-audit.lock"
hook pre-tool "$(write "$W/src/client.test.ts" 'id fx_fixture1')"
check 'an audit file past its limit that cannot move takes no record, so the exception is not applied' 'sblocked'
rmdir "$STATE/policy-audit.lock"; rm -f "$AUDIT" "$AUDIT.1"; mv "$CASE/audit.keep" "$AUDIT"
mv "$AUDIT" "$CASE/audit.keep"
chmod 500 "$STATE"
hook pre-tool "$(write "$W/src/client.test.ts" 'id fx_fixture1')"
check 'a state directory where the audit file cannot be created keeps the block' 'sblocked'
chmod 700 "$STATE"; mv "$CASE/audit.keep" "$AUDIT"
mark; hook pre-tool "$(write "$W/src/client.test.ts" 'id fx_fixture1')"
check 'control: with the audit file back the exception applies' 'passed && audited secret allow'

# --- PostToolUse: the file the tool wrote --------------------------------------------
post() { jq -nc --arg p "$1" --arg d "$W" '{tool_name: "Write", tool_input: {file_path: $p, content: "-"},
  tool_response: {filePath: $p, success: true}, cwd: $d, session_id: "personal-exceptions"}'; }
printf 'id fx_fixture1\n' >"$W/local/notes.test.ts"
mark; hook post-tool "$(post "$W/local/notes.test.ts")"
check 'control: an ignored file the tool wrote with the allowed value passes PostToolUse' \
  '[ "$status" -eq 0 ] && ! err_has "secret-like" && audited secret allow && tail -n 1 "$AUDIT" | jq -e ".event == \"PostToolUse\"" >/dev/null'
printf 'id fx_fixture1 fx_other\n' >"$W/local/notes.test.ts"
hook post-tool "$(post "$W/local/notes.test.ts")"
check 'PostToolUse: one more finding in the written file is still reported' '[ "$status" -eq 2 ] && err_has "the file this tool call wrote contains secret-like values"'
printf 'id fx_fixture1\n' >"$W/local/notes.ts"
hook post-tool "$(post "$W/local/notes.ts")"
check 'PostToolUse: a written file out of the path scope is still reported' '[ "$status" -eq 2 ]'
printf 'id fx_fixture1\n' >"$W/src/tracked.test.ts"
hook post-tool "$(post "$W/src/tracked.test.ts")"
check 'PostToolUse: the working-tree backstop is a repository scan and still reports the change' \
  '[ "$status" -eq 2 ] && err_has "changed files contain secret-like values"'
rm -f "$W/src/tracked.test.ts"
PATCH=$(printf '*** Begin Patch\n*** Add File: local/patch.test.ts\n+id fx_fixture1\n*** End Patch\n')
hook pre-tool "$(call apply_patch "$(jq -nc --arg p "$PATCH" '{input: $p}')")" AGENT_GUARD_HOOK_HOST=codex
check 'apply_patch takes no exception' 'sblocked'

# --- Read: deny-read entries --------------------------------------------------------
pack werft.json "$(rules "[$(read_rule pem)]")"
mark; hook pre-tool "$(read_of "$W/test/fixtures/dummy-a.pem")"
check 'control: Read of a file the read exception names passes with one audit record' \
  'passed && audited read allow && tail -n 1 "$AUDIT" | jq -e ".finding_rule == null and .tool == \"Read\"" >/dev/null'
mark; hook pre-tool "$(read_of test/fixtures/dummy-a.pem)"
check 'control: a relative Read path is placed in the event cwd' 'passed && audited read allow'
mark; hook pre-tool "$(call Grep "$(jq -nc --arg p "$W/test/fixtures/dummy-a.pem" '{pattern: "x", path: $p}')")"
check 'control: the path of a Grep passes' 'passed && audited read allow'
hook pre-tool "$(call Grep '{"pattern":"x","path":".","glob":"test/fixtures/dummy-a.pem"}')"
check 'a Grep glob is no path the exception takes, even one that names the file' 'rblocked'
hook pre-tool "$(read_of "$W/other.pem")"
check 'Read of another file stays blocked' 'rblocked'
# The host opens x/../dummy-a.pem by name, at the work tree top; through
# the link it is the file the exception names.
mkdir -p "$W/test/fixtures/deeper" && ln -s test/fixtures/deeper "$W/x" && printf 'x\n' >"$W/dummy-a.pem"
hook pre-tool "$(read_of "$W/x/../dummy-a.pem")"
check 'a path with a .. part stays blocked' 'rblocked'
ln -s ../../other.pem "$W/test/fixtures/dummy-link.pem"
hook pre-tool "$(read_of "$W/test/fixtures/dummy-link.pem")"
check 'a link the pattern names whose file is outside it stays blocked' 'rblocked'
hook pre-tool "$(read_of "$W/test/fixtures/dummy-secret.pem")"
check 'a path another deny entry also matches stays blocked' 'rblocked'
pack werft.json "$(rules "[$(read_rule pem),$(read_rule secret '{"scope":{"deny_rule":"*secret*"}}')]")"
mark; hook pre-tool "$(read_of "$W/test/fixtures/dummy-secret.pem")"
check 'control: exceptions for every matching entry let it through' 'passed && [ "$(lines)" -eq $((before + 2)) ]'
pack werft.json "$(rules "[$(read_rule pem '{"scope":{"deny_rule":"*.PEM"}}')]")"
hook pre-tool "$(read_of "$W/test/fixtures/dummy-a.pem")"
check 'deny_rule must name the entry exactly' 'rblocked'
pack werft.json "$(rules "[$(read_rule pem)]")"
hook pre-tool "$(read_of "$OTHER/test/fixtures/dummy-a.pem" "$OTHER")"
check 'the same path in another root stays blocked' 'rblocked'
git -C "$OTHER" remote set-url origin git@github.com:example-org/werft.git
hook pre-tool "$(read_of "$OTHER/test/fixtures/dummy-a.pem" "$OTHER")"
check 'a read exception ignores a remote the agent could set' 'rblocked'
git -C "$OTHER" remote set-url origin https://github.com/example-org/other.git
pack werft.json "$(rules "[$(read_rule pem '{"expires":"2020-01-01"}')]")"
hook pre-tool "$(read_of "$W/test/fixtures/dummy-a.pem")"
check 'an expired read exception is not applied, and the block says so' 'rblocked && err_has "personal exception werft/pem expired on 2020-01-01"'
pack werft.json "$(rules "[$(read_rule pem)]")"
hook pre-tool "$(read_of "$W/test/fixtures/dummy-a.pem")" AGENT_GUARD_LOG_MODE=off
check 'a read exception whose use cannot be recorded is not applied' 'rblocked'
mark; hook pre-tool "$(read_of "$W/test/fixtures/dummy-a.pem")" AGENT_GUARD_DENY_READ_MODE=mask
check 'control: the exception lets a read through in mask mode too' 'passed && audited read allow'

# --- Packs that cannot hold an exception ----------------------------------------------
invalid() {
  pack werft.json "$(rules "[$2]")"
  hook pre-tool "$(read_of "$W/src/x.ts")"
  check "$1" 'refused && err_has "is not a valid policy pack"'
}
for r in github-pat aws-access-token slack-bot-token private-key jwt generic-api-key-2; do
  invalid "an exception for the $r rule makes the pack invalid" \
    "$(secret_rule p | jq -c --arg r "$r" '.scope.finding.rule = $r')"
done
for p in '*' '' '/abs/*.ts' 'a/../b.ts' '**' '*/*' '?*' './a.ts' '[a-z]*'; do
  invalid "scope.path '$p' makes the pack invalid" "$(secret_rule p | jq -c --arg p "$p" '.scope.path = $p')"
done
for r in relative '/' '/*' '/a/*/b' '/a/b/*' '/a/../b'; do
  invalid "scope.repository.root '$r' makes the pack invalid" "$(read_rule p | jq -c --arg r "$r" '.scope.repository.root = $r')"
done
invalid 'a read exception with only a remote makes the pack invalid' \
  "$(read_rule p | jq -c '.scope.repository = {remote: "github.com/example-org/werft"}')"
invalid 'an exception with no repository makes the pack invalid' "$(secret_rule p | jq -c 'del(.scope.repository)')"
invalid 'an exception with both value and value_sha256 makes the pack invalid' \
  "$(secret_rule p | jq -c --arg s "$SUM" '.scope.finding.value_sha256 = $s')"
invalid 'an exception with neither value nor value_sha256 makes the pack invalid' "$(secret_rule p | jq -c 'del(.scope.finding.value)')"
invalid 'an allow rule with a condition makes the pack invalid' "$(secret_rule p | jq -c '.when = {tool_name: "."}')"
invalid 'an exception with an impossible date makes the pack invalid' "$(secret_rule p '{"expires":"2027-02-30"}')"
invalid 'a remote that is a pattern makes the pack invalid' \
  "$(secret_rule p | jq -c '.scope.repository.remote = "github.com/example-org/*"')"
invalid 'a read exception that names a finding makes the pack invalid' "$(read_rule p | jq -c '.scope.finding = {rule: "generic-api-key", value: "x"}')"
pack werft.json "$(rules '[]' | jq -c '.rules = [{id: "d", events: ["PreToolUse"], when: {tool_name: "^x$"}, effect: "deny"}] | .personal_exceptions = "forbid"')"
hook pre-tool "$(read_of "$W/src/x.ts")"
check 'personal_exceptions in a personal pack makes the pack invalid' 'refused'

# --- Packs that pose as personal ones -------------------------------------------------
pack werft.json "$(rules "[$(secret_rule uuid)]")"
chmod 660 "$PERSONAL/werft.json"
hook pre-tool "$(write "$W/src/client.test.ts" 'id fx_fixture1')"
check 'a group-writable personal pack stops the call' 'refused'
chmod 600 "$PERSONAL/werft.json"
mv "$PERSONAL/werft.json" "$W/werft.json"
ln -s "$W/werft.json" "$PERSONAL/werft.json"
hook pre-tool "$(write "$W/src/client.test.ts" 'id fx_fixture1')"
check 'a personal pack that links into a work tree stops the call' 'refused'
rm -f "$PERSONAL/werft.json" "$W/werft.json"
INNER="$W/home"
mkdir -p "$INNER/.config/agent-guard/policies"
chmod 700 "$INNER" "$INNER/.config" "$INNER/.config/agent-guard" "$INNER/.config/agent-guard/policies"
rules "[$(secret_rule uuid)]" >"$INNER/.config/agent-guard/policies/werft.json"
chmod 600 "$INNER/.config/agent-guard/policies/werft.json"
hook pre-tool "$(write "$W/src/client.test.ts" 'id fx_fixture1')" HOME="$INNER"
check 'a pack in a HOME inside the work tree stops the call' 'refused'
rm -rf "$INNER"

# --- doctor ---------------------------------------------------------------------
pack werft.json "$(rules "[$(secret_rule uuid),$(read_rule pem '{"expires":"2020-01-01"}')]")"
(cd "$W" && AGENT_GUARD_RELEASE_CHECK=off "$GUARD" doctor) >"$CASE/out" 2>"$CASE/err"
check 'doctor names the exceptions without an expiry date and the expired ones, and no value or scope' \
  'err_has "personal exceptions  2  (1 read, 1 secret)" && err_has "no expiry date: werft/uuid;" \
   && err_has "expired, no longer applied: werft/pem (2020-01-01)" && ! grep -F "personal exceptions" "$CASE/err" | grep -Fq -e fx_fixture1 -e "$W" -e "*.test.ts"'

# --- The organization layer ---------------------------------------------------------
ORG="$CASE/org/policies"
mkdir -p "$ORG"
chmod 755 "$CASE/org" "$ORG"
rm -rf "$CASE/plugin"
cp -R "$ROOT/plugins/agent-guard" "$CASE/plugin"
sed -e "s|^AG_POLICY_ORG_DIR_DARWIN=.*|AG_POLICY_ORG_DIR_DARWIN='$ORG'|" \
    -e 's|^AG_POLICY_ORG_DIR=.*|AG_POLICY_ORG_DIR=/nonexistent/agent-guard-policies|' \
    -e "s|^AG_POLICY_ORG_OWNER=.*|AG_POLICY_ORG_OWNER=$(id -u)|" \
    "$AG_TEST_CLI" >"$CASE/plugin/bin/agent-guard"
chmod 755 "$CASE/plugin/bin/agent-guard"
org_pack() { printf '%s\n' "$2" >"$ORG/$1"; chmod 644 "$ORG/$1"; }
BIN="$CASE/plugin/bin/agent-guard"
pack werft.json "$(rules "[$(secret_rule uuid),$(read_rule pem)]")"
mark; hook pre-tool "$(write "$W/src/client.test.ts" 'id fx_fixture1')"
check 'control: on the organization copy with no organization pack the exception applies' 'passed && audited secret allow'
org_pack org.json '{"id":"org","version":1,"rules":[{"id":"no-tests","events":["PreToolUse"],"when":{"tool_name":"^Write$"},"effect":"deny","message":"org says no"}]}'
hook pre-tool "$(write "$W/src/client.test.ts" 'id fx_fixture1')"
check 'an organization deny wins over a personal exception' '[ "$status" -eq 2 ] && err_has "org says no"'
org_pack org.json '{"id":"org","version":1,"personal_exceptions":"forbid","rules":[{"id":"r","events":["PreToolUse"],"when":{"tool_name":"^never$"},"effect":"deny"}]}'
mark; hook pre-tool "$(write "$W/src/client.test.ts" 'id fx_fixture1')"
check 'an organization that forbids personal exceptions keeps the secret block, and says so' \
  'sblocked && err_has "an organization policy pack forbids personal exceptions" && tail -n 1 "$AUDIT" | jq -e ".decision == \"forbidden\"" >/dev/null'
hook pre-tool "$(read_of "$W/test/fixtures/dummy-a.pem")"
check 'an organization that forbids personal exceptions keeps the read block' 'rblocked && err_has "forbids personal exceptions"'
org_pack org.json "$(rules "[$(secret_rule uuid)]" | jq -c '.id = "org"')"
hook pre-tool "$(write "$W/src/client.test.ts" 'id fx_fixture1')"
check 'an allow rule in an organization pack makes the pack invalid' 'refused && err_has "allow rules belong to personal packs"'
org_pack org.json '{"id":"org","version":1,"personal_exceptions":"allow","rules":[{"id":"r","events":["PreToolUse"],"when":{"tool_name":"^never$"},"effect":"deny"}]}'
hook pre-tool "$(write "$W/src/client.test.ts" 'id fx_fixture1')"
check 'personal_exceptions takes only forbid' 'refused'
rm -f "$ORG/org.json"
BIN=

printf '1..%s\n' "$((pass + fail))"
[ "$fail" -eq 0 ]
