#!/usr/bin/env sh
# Policy packs (#744): the PreToolUse engine with deny, ask, warn and audit,
# count mode, tool classifiers, and the organization and personal layers, on
# Claude (with and without the JSON block reply) and Codex. The organization
# layer is read from a fixed root-owned path, so its cases run a copy of the
# plugin whose path, owner and timer constants are rewritten; the unmodified
# CLI is checked to read no variable that would move either layer.
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
GUARD=${AGENT_GUARD_TEST_BIN:-"$ROOT/plugins/agent-guard/bin/agent-guard"}
MOCK_GITLEAKS="$ROOT/tests/fixtures/mock-gitleaks"
CASE=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-policy-packs.XXXXXX") || exit 1
[ -n "$CASE" ] && [ -d "$CASE" ] || exit 1
CASE=$(CDPATH= cd -- "$CASE" && pwd -P) || exit 1
trap 'chmod -R u+rwx "$CASE" 2>/dev/null; rm -rf "$CASE"' 0
# A reader that stops at the first failing row (tests/mutation-check.sh) ends
# this script with SIGPIPE; exiting runs the cleanup, so no directory left
# unsearchable outlives it.
trap 'exit 1' HUP INT TERM PIPE
unset AI_AGENT CLAUDE_CODE_ENTRYPOINT AGENT_GUARD_INFRA_FAILURE_MODE AGENT_GUARD_LOG_MODE AGENT_GUARD_SCAN_CACHE \
  AGENT_GUARD_SESSION_ID XDG_CONFIG_HOME XDG_STATE_HOME AGENT_GUARD_GITLEAKS_HELPER
export HOME="$CASE/home"
export AGENT_GUARD_GITLEAKS_BIN="$MOCK_GITLEAKS"
# A call the shim leaves to the environment alone (a relative HOME, or one in a
# Git work tree) finds the scanner on PATH instead.
mkdir -p "$CASE/scanner-bin" && ln -s "$MOCK_GITLEAKS" "$CASE/scanner-bin/gitleaks" || exit 1
PATH="$CASE/scanner-bin:$PATH"
# A looser setting reaches agent-facing commands only from the personal
# settings file; the shim writes each call's settings under this HOME.
export AG_TEST_CLI="$GUARD" AG_TEST_HOME_ROOT="$CASE"
GUARD="$ROOT/tests/helpers/agent-guard-personal"
pass=0; fail=0
ok() { pass=$((pass + 1)); printf 'ok - %s\n' "$1"; }
bad() {
  fail=$((fail + 1))
  printf 'not ok - %s\n' "$1"
  sed 's/^/  stdout: /' "$CASE/out" 2>/dev/null
  sed 's/^/  stderr: /' "$CASE/err" 2>/dev/null
}
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

W="$CASE/work"
PERSONAL="$HOME/.config/agent-guard/policies"
ORG="$CASE/org/policies"
STATE="$HOME/.local/state/agent-guard"
AUDIT="$STATE/policy-audit.jsonl"
mkdir -p "$W" "$PERSONAL"
chmod 700 "$HOME" "$HOME/.config" "$HOME/.config/agent-guard" "$PERSONAL"

# pack NAME JSON writes a personal pack with mode 0600.
pack() { printf '%s\n' "$2" >"$PERSONAL/$1"; chmod 600 "$PERSONAL/$1"; }
clear_packs() { rm -f "$PERSONAL"/* "$ORG"/* 2>/dev/null; }
n=0
# hook HOST JSON [VAR=VALUE...] runs hook-pre-tool from WORK with its own
# warning directory, so every case gets its own once-per-session markers.
hook() {
  hook_host=$1 hook_json=$2
  shift 2
  n=$((n + 1))
  (
    cd "${RUN_DIR:-$W}" || exit 99
    printf '%s' "$hook_json" | env AGENT_GUARD_HOOK_HOST="$hook_host" \
      AGENT_GUARD_WARNING_DIR="$CASE/warn-$n" "$@" AG_TEST_CLI="${BIN:-$AG_TEST_CLI}" "$GUARD" hook-pre-tool
  ) >"$CASE/out" 2>"$CASE/err"
  status=$?
}
call() {
  jq -nc --arg t "$1" --argjson i "${2:-{\}}" --arg d "$W" --arg extra "${3:-}" \
    '{tool_name:$t, tool_input:$i, cwd:$d, session_id:"policy-packs"}
     + (if $extra == "" then {} else ($extra | fromjson) end)'
}
PUBLISH=$(call mcp__example__publish '{"doc":"draft","visibility":"public"}')
PUBLISH_SUB=$(call mcp__example__publish '{"doc":"draft"}' '{"agent_id":"sub-1","agent_type":"general-purpose"}')
READ_TOOL=$(call mcp__example__read '{"doc":"draft"}')
BASH_LS=$(call Bash '{"command":"ls"}')
AI=AI_AGENT=claude-code_2-1-300_test
out_lines() { wc -l <"$CASE/out" | tr -d ' '; }
err_has() { grep -Fq -- "$1" "$CASE/err"; }
out_has() { grep -Fq -- "$1" "$CASE/out"; }
quiet() { [ ! -s "$CASE/out" ] && [ ! -s "$CASE/err" ]; }

DEMO='{"id":"demo","version":3,
  "classifiers":{"tool.kind=publish":[{"tool_name":"^mcp__example__publish$"}]},
  "rules":[
    {"id":"no-subagent-publish","events":["PreToolUse"],
     "when":{"all":[{"fact":"tool.kind","eq":"publish"},{"fact":"agent.is_subagent","eq":true}]},
     "effect":"deny","message":"publish from the main session"},
    {"id":"publish-notice","events":["PreToolUse"],
     "when":{"fact":"tool.kind","eq":"publish"},"effect":"warn","message":"this publishes a document"},
    {"id":"publish-audit","events":["PreToolUse"],
     "when":{"fact":"tool.input.visibility","eq":"public"},"effect":"audit"}]}'

# --- No pack: the engine never runs -----------------------------------------
hook claude "$PUBLISH"
check 'no policy directory: the call passes with no output' '[ "$status" -eq 0 ] && quiet'
printf 'notes\n' >"$PERSONAL/README.md"
hook claude "$PUBLISH"
check 'a policy directory without *.json: the call passes with no output' '[ "$status" -eq 0 ] && quiet'
check 'no pack: no policy audit file is created' '[ ! -e "$AUDIT" ]'
rm -f "$PERSONAL/README.md"
pack .hidden.json '{"id":"hidden","version":1,"rules":[{"id":"r","events":["PreToolUse"],"when":{"tool_name":"."},"effect":"deny"}]}'
hook claude "$PUBLISH"
check 'a pack name that starts with a dot is not read' '[ "$status" -eq 0 ] && quiet'
rm -f "$PERSONAL/.hidden.json"

# --- Personal layer: deny, warn, audit ----------------------------------------
pack demo.json "$DEMO"
for host in claude codex; do
  hook "$host" "$PUBLISH_SUB"
  check "$host: a subagent publish is denied with the pack, rule, layer and message" \
    '[ "$status" -eq 2 ] && err_has "agent-guard: blocked by policy pack demo rule no-subagent-publish (personal layer): publish from the main session"'
  check "$host: a deny writes no stdout" '[ ! -s "$CASE/out" ]'
  hook "$host" "$READ_TOOL"
  check "$host: a tool no classifier names passes with no output" '[ "$status" -eq 0 ] && quiet'
done
hook claude "$PUBLISH_SUB" AI_AGENT=claude-code_2-1-300_test
check 'claude with AI_AGENT: the deny is a permissionDecision deny carrying the reason' \
  '[ "$status" -eq 2 ] && jq -e ".hookSpecificOutput.permissionDecision == \"deny\" and (.hookSpecificOutput.permissionDecisionReason | contains(\"policy pack demo rule no-subagent-publish\"))" "$CASE/out" >/dev/null'

# Claude Code sends agent_id since 2.1.69, and a hook can tell the version
# only from AI_AGENT: without it a missing agent_id is unknown.
hook claude "$PUBLISH"
check 'claude without AI_AGENT: a missing agent_id is unknown, so the deny applies and says so' \
  '[ "$status" -eq 2 ] && err_has "publish from the main session (a fact the rule tests could not be read)"'
hook claude "$PUBLISH" "$AI"
check 'claude with AI_AGENT: a main-session publish warns once on stdout as systemMessage and additionalContext' \
  '[ "$status" -eq 0 ] && [ "$(out_lines)" = 1 ] && jq -e "(.systemMessage | contains(\"policy pack demo rule publish-notice (personal layer) warns: this publishes a document\")) and .hookSpecificOutput.hookEventName == \"PreToolUse\" and .hookSpecificOutput.additionalContext == .systemMessage" "$CASE/out" >/dev/null'
pack demo.json "$(printf '%s' "$DEMO" | jq -c '.rules[0].on_unknown = "skip"')"
hook claude "$PUBLISH"
check 'claude without AI_AGENT: with on_unknown skip the warning is the single response' \
  '[ "$status" -eq 0 ] && [ "$(out_lines)" = 1 ] && jq -e ".systemMessage | contains(\"warns: this publishes a document\")" "$CASE/out" >/dev/null'
pack demo.json "$DEMO"

# Codex has no agent_id contract: is_subagent is unknown there, and a rule
# without on_unknown applies its own effect.
hook codex "$PUBLISH"
check 'codex: an unknown subagent fact applies the deny and says so' \
  '[ "$status" -eq 2 ] && err_has "(personal layer): publish from the main session (a fact the rule tests could not be read)"'
pack demo.json "$(printf '%s' "$DEMO" | jq -c '.rules[0].on_unknown = "skip"')"
hook codex "$PUBLISH"
check 'codex: on_unknown skip lets the warn rule answer, in additionalContext only' \
  '[ "$status" -eq 0 ] && [ "$(out_lines)" = 1 ] && jq -e "(has(\"systemMessage\") | not) and (.hookSpecificOutput.additionalContext | contains(\"warns: this publishes a document\"))" "$CASE/out" >/dev/null'
pack demo.json "$(printf '%s' "$DEMO" | jq -c '.rules[0].on_unknown = "warn"')"
hook codex "$PUBLISH"
check 'codex: on_unknown warn turns the unknown deny into a warning' \
  '[ "$status" -eq 0 ] && jq -e ".hookSpecificOutput.additionalContext | contains(\"rule no-subagent-publish (personal layer) warns: publish from the main session (a fact the rule tests could not be read)\")" "$CASE/out" >/dev/null'

# Delegation is checked too: the Agent tool call itself.
pack deleg.json '{"id":"deleg","version":1,"rules":[{"id":"no-delegate","events":["PreToolUse"],
  "when":{"any":[{"tool_name":"^(Agent|Task)$"}]},"effect":"deny"}]}'
for tool in Agent Task; do
  hook claude "$(call "$tool" '{"prompt":"do it","subagent_type":"general-purpose"}')"
  check "a $tool delegation call is evaluated like any tool" \
    '[ "$status" -eq 2 ] && err_has "policy pack deleg rule no-delegate (personal layer)"'
done
rm -f "$PERSONAL/deleg.json"

# --- Audit records -------------------------------------------------------------
pack demo.json "$DEMO"
rm -f "$AUDIT"
hook claude "$PUBLISH" "$AI"
check 'audit: the log is private' '[ -f "$AUDIT" ] && [ ! -L "$AUDIT" ] && [ "$(ls -l "$AUDIT" | cut -c1-10)" = "-rw-------" ]'
check 'audit: one record per rule that applied, with the final decision' \
  '[ "$(wc -l <"$AUDIT" | tr -d " ")" = 2 ] && jq -se "map(.rule) == [\"publish-notice\",\"publish-audit\"] and all(.[]; .decision == \"warn\" and .layer == \"personal\" and .pack == \"demo\" and .pack_version == 3 and .tool == \"mcp__example__publish\" and .subagent == false and .host == \"claude\" and .event == \"PreToolUse\")" "$AUDIT" >/dev/null'
check 'audit: no tool input value is recorded' '! grep -q draft "$AUDIT" && ! grep -q public "$AUDIT"'
rm -f "$AUDIT"
hook claude "$(call 'mcp__example__publish"x' '{"visibility":"public"}')"
check 'audit: a tool name outside the plain character set is recorded as other' \
  '[ "$status" -eq 0 ] && jq -se "all(.[]; .tool == \"other\")" "$AUDIT" >/dev/null'
rm -f "$STATE"/event-*
hook claude "$PUBLISH_SUB"
check 'audit: the metadata log names the block reason policy-pack, and export keeps it' \
  '[ "$status" -eq 2 ] && "$GUARD" logs export 2>/dev/null | jq -se "map(select(.command == \"hook-pre-tool\" and .phase == \"finished\")) | length == 1 and .[0].outcome == \"blocked\" and .[0].reason == \"policy-pack\"" >/dev/null'
rm -f "$AUDIT"
hook claude "$PUBLISH" "$AI" AGENT_GUARD_LOG_MODE=off
check 'audit: nothing is written with AGENT_GUARD_LOG_MODE=off, and the warning still shows' \
  '[ ! -e "$AUDIT" ] && [ "$status" -eq 0 ] && out_has "warns: this publishes a document"'
# Past 1 MiB the log moves to .1, one hook at a time. Lines of filler, written
# by a bounded loop (a runner can ignore SIGPIPE, so no endless producer).
filler() {
  rm -f "$AUDIT" "$AUDIT.1"
  (umask 077; awk 'BEGIN { for (i = 0; i < 12000; i++) print "{\"filler\":\"0123456789012345678901234567890123456789012345678901234567890123456789012345678\"}" }' >"$AUDIT")
  chmod 600 "$AUDIT"
}
filler
mkdir "$STATE/policy-audit.lock"
hook claude "$PUBLISH" "$AI"
check 'audit: with the rotation lock taken the log does not move and the record is still written' \
  '[ ! -e "$AUDIT.1" ] && [ -d "$STATE/policy-audit.lock" ] && tail -n 1 "$AUDIT" | jq -e ".rule == \"publish-audit\"" >/dev/null'
touch -t 202001010000 "$STATE/policy-audit.lock"
filler
hook claude "$PUBLISH" "$AI"
check 'audit: a lock left by a killed hook is broken and the log moves' \
  '[ -f "$AUDIT.1" ] && [ ! -e "$STATE/policy-audit.lock" ] && [ "$(wc -l <"$AUDIT" | tr -d " ")" = 2 ] && [ "$(wc -c <"$AUDIT.1" | tr -d " ")" -gt 1048576 ]'
mkdir "$STATE/policy-audit.lock" "$STATE/policy-audit.lock.break"
touch -t 202001010000 "$STATE/policy-audit.lock" "$STATE/policy-audit.lock.break"
filler
hook claude "$PUBLISH" "$AI"
check 'audit: a breaking lock left by a killed hook is reclaimed too' \
  '[ -f "$AUDIT.1" ] && [ ! -e "$STATE/policy-audit.lock" ] && [ ! -e "$STATE/policy-audit.lock.break" ]'
# A log that cannot move (here .1 is a directory) stops at 2 MiB, batch and all.
filler
rm -f "$AUDIT.1"
mkdir "$AUDIT.1"
hook claude "$PUBLISH" "$AI"
check 'audit: a log that cannot move still takes records below 2 MiB' \
  '[ -d "$AUDIT.1" ] && tail -n 1 "$AUDIT" | jq -e ".rule == \"publish-audit\"" >/dev/null'
(umask 077; awk 'BEGIN { for (i = 0; i < 22549; i++) print "{\"filler\":\"0123456789012345678901234567890123456789012345678901234567890123456789012345678\"}" }' >"$AUDIT")
chmod 600 "$AUDIT"
hook claude "$PUBLISH" "$AI"
check 'audit: a batch that would pass 2 MiB is not written' \
  '[ "$status" -eq 0 ] && [ "$(wc -c <"$AUDIT" | tr -d " ")" -le 2097152 ] && ! grep -q publish-audit "$AUDIT"'
rmdir "$AUDIT.1"
rm -f "$AUDIT" "$AUDIT.1"

# --- Facts and operators ---------------------------------------------------------
clear_packs
pack ops.json '{"id":"ops","version":1,
  "params":{"blocked_docs":["secret-plan","draft"]},
  "classifiers":{"tool.kind=publish":[{"tool_name":"^mcp__example__publish$"},
                                      {"tool_input_matches":"\"visibility\":\"public\""}]},
  "rules":[
    {"id":"param","events":["PreToolUse"],"when":{"all":[
       {"fact":"tool.kind","in":["publish"]},{"fact":"tool.input.doc","in_param":"blocked_docs"}]},"effect":"deny"},
    {"id":"nested","events":["PreToolUse"],"when":{"all":[
       {"fact":"tool.input.meta.owner","eq":"bot"},{"not":{"fact":"host.name","eq":"codex"}}]},"effect":"deny"}]}'
hook claude "$(call mcp__example__publish '{"doc":"draft"}')"
check 'in_param: a value in the params list matches' '[ "$status" -eq 2 ] && err_has "rule param"'
hook claude "$(call mcp__example__publish '{"doc":"final"}')"
check 'in_param: a value outside the list does not' '[ "$status" -eq 0 ] && quiet'
hook claude "$(call mcp__other__send '{"doc":"draft","visibility":"public"}')"
check 'a classifier matches by input shape as well as by name' '[ "$status" -eq 2 ] && err_has "rule param"'
hook claude "$(call mcp__other__send '{"meta":{"owner":"bot"}}')"
check 'a nested tool.input path and not: matches on claude' '[ "$status" -eq 2 ] && err_has "rule nested"'
hook codex "$(call mcp__other__send '{"meta":{"owner":"bot"}}')"
check 'host.name under not: does not match on codex' '[ "$status" -eq 0 ] && quiet'
hook claude "$(call mcp__other__send '{"meta":"flat"}')"
check 'a tool.input path through a non-object is absent, not unknown' '[ "$status" -eq 0 ] && quiet'

# Reserved vocabulary of later phases is skipped, so default masking applies.
clear_packs
pack later.json '{"id":"later","version":1,
  "classifiers":{"value.kind=media-token":[{"all":[{"fact":"value.shape","eq":"jwt"},
                   {"fact":"value.key_path","matches":"(^|\\.)mediaToken\\.token$"}]}],
                 "tool.kind=media-sink":[{"tool_name":"^mcp__example__upload$"}]},
  "rules":[{"id":"by-ref","events":["PostToolUse"],"when":{"fact":"value.kind","eq":"media-token"},
            "effect":"pass-by-ref","sinks":["media-sink"],"ttl":"claim:exp"},
           {"id":"show-cursor","events":["PreToolUse"],"when":{"fact":"tool.kind","eq":"media-sink"},"effect":"show"}]}'
hook claude "$(call mcp__example__upload '{"x":1}')"
check 'a pack of later-phase effects and events is accepted and changes nothing yet' '[ "$status" -eq 0 ] && quiet'

# --- Invalid packs stop the call and never quote pack text -----------------------
MARK=zq-pack-text-marker
invalid() {
  clear_packs
  pack bad.json "$2"
  hook claude "$BASH_LS"
  want=$3
  check "invalid: $1" '[ "$status" -eq 2 ] && err_has "policy packs could not be used: " && err_has "$want" && ! grep -q "$MARK" "$CASE/err"'
}
invalid 'not JSON' 'not json' 'pack bad.json is not one JSON object'
invalid 'two JSON values' '{"id":"a","version":1,"rules":[]} {}' 'personal pack bad.json is not a valid policy pack: the file is not one JSON object'
invalid 'an unknown top-level key' "{\"id\":\"a\",\"version\":1,\"$MARK\":1,\"rules\":[]}" 'the pack has an unknown key'
invalid 'a bad pack id' "{\"id\":\"$MARK!\",\"version\":1,\"rules\":[]}" 'the pack id is missing'
invalid 'no rules' '{"id":"a","version":1,"rules":[]}' 'rules must list 1 to 128 rules'
invalid 'an unknown effect' "{\"id\":\"a\",\"version\":1,\"rules\":[{\"id\":\"r\",\"events\":[\"PreToolUse\"],\"when\":{\"tool_name\":\"x\"},\"effect\":\"$MARK\"}]}" 'rule r: unknown effect'
invalid 'an unknown fact' "{\"id\":\"a\",\"version\":1,\"rules\":[{\"id\":\"r\",\"events\":[\"PreToolUse\"],\"when\":{\"fact\":\"tool.$MARK\",\"eq\":1},\"effect\":\"deny\"}]}" 'a condition names an unknown fact'
invalid 'a broken regular expression' "{\"id\":\"a\",\"version\":1,\"rules\":[{\"id\":\"r\",\"events\":[\"PreToolUse\"],\"when\":{\"tool_name\":\"($MARK\"},\"effect\":\"deny\"}]}" 'tool_name is not a valid regular expression'
invalid 'a kind no classifier defines' '{"id":"a","version":1,"rules":[{"id":"r","events":["PreToolUse"],"when":{"fact":"tool.kind","eq":"publish"},"effect":"deny"}]}' 'tool.kind is compared with a kind no classifier defines'
invalid 'a missing param list' '{"id":"a","version":1,"rules":[{"id":"r","events":["PreToolUse"],"when":{"fact":"tool.name","in_param":"nope"},"effect":"deny"}]}' 'names no list in params'
invalid 'two rules with one id' '{"id":"a","version":1,"rules":[{"id":"r","events":["PreToolUse"],"when":{"tool_name":"x"},"effect":"deny"},{"id":"r","events":["PreToolUse"],"when":{"tool_name":"y"},"effect":"warn"}]}' 'two rules share an id'
invalid 'a control character in a message' '{"id":"a","version":1,"rules":[{"id":"r","events":["PreToolUse"],"when":{"tool_name":"x"},"effect":"deny","message":"a\u0007b"}]}' 'rule r: message must be text of up to 200 characters'
invalid 'an unknown event' '{"id":"a","version":1,"rules":[{"id":"r","events":["Stop"],"when":{"tool_name":"x"},"effect":"deny"}]}' 'rule r: events must list PreToolUse or PostToolUse'
invalid 'deny on PostToolUse' '{"id":"a","version":1,"rules":[{"id":"r","events":["PostToolUse"],"when":{"tool_name":"x"},"effect":"deny"}]}' 'rule r: deny, ask, warn and audit apply only to PreToolUse'
invalid 'warn on both events' '{"id":"a","version":1,"rules":[{"id":"r","events":["PreToolUse","PostToolUse"],"when":{"tool_name":"x"},"effect":"warn"}]}' 'rule r: deny, ask, warn and audit apply only to PreToolUse'
invalid 'ask on PostToolUse' '{"id":"a","version":1,"rules":[{"id":"r","events":["PostToolUse"],"when":{"tool_name":"x"},"effect":"ask"}]}' 'rule r: deny, ask, warn and audit apply only to PreToolUse'
invalid 'ask written in capitals' '{"id":"a","version":1,"rules":[{"id":"r","events":["PreToolUse"],"when":{"tool_name":"x"},"effect":"ASK"}]}' 'rule r: unknown effect'
invalid 'ask with sinks' '{"id":"a","version":1,"rules":[{"id":"r","events":["PreToolUse"],"when":{"tool_name":"x"},"effect":"ask","sinks":["s"]}]}' 'rule r: sinks and ttl belong to pass-by-ref'
invalid 'ask without when' '{"id":"a","version":1,"rules":[{"id":"r","events":["PreToolUse"],"effect":"ask"}]}' 'rule r: when is missing'
invalid 'an unknown on_unknown' '{"id":"a","version":1,"rules":[{"id":"r","events":["PreToolUse"],"when":{"tool_name":"x"},"effect":"deny","on_unknown":"prompt"}]}' 'rule r: on_unknown must be deny, ask, warn, audit or skip'
invalid 'a classifier testing tool.kind' '{"id":"a","version":1,"classifiers":{"tool.kind=k":[{"fact":"tool.kind","eq":"k"}]},"rules":[{"id":"r","events":["PreToolUse"],"when":{"fact":"tool.kind","eq":"k"},"effect":"deny"}]}' 'a classifier cannot test tool.kind'
clear_packs
pack one.json '{"id":"same","version":1,"rules":[{"id":"r","events":["PreToolUse"],"when":{"tool_name":"x"},"effect":"deny"}]}'
pack two.json '{"id":"same","version":2,"rules":[{"id":"r","events":["PreToolUse"],"when":{"tool_name":"y"},"effect":"deny"}]}'
hook claude "$BASH_LS"
check 'invalid: two packs of one layer with one id' '[ "$status" -eq 2 ] && err_has "two personal packs share an id"'
clear_packs
ln -s "$CASE/nowhere.json" "$PERSONAL/dangling.json"
hook claude "$BASH_LS"
check 'a dangling pack link counts as installed and stops the call' '[ "$status" -eq 2 ] && err_has "policy packs could not be used"'
clear_packs

# --- Count mode: evaluated and recorded, never applied ---------------------------
# A rule or a whole pack in count mode is evaluated as usual and recorded with
# the effect it would have had; the call goes on as if the rule did not exist.
clear_packs
# records JQ_FILTER: the audit file holds records and the filter holds for them.
records() { [ -f "$AUDIT" ] && jq -se "$1" "$AUDIT" >/dev/null; }
pack count.json "$(printf '%s' "$DEMO" | jq -c '.mode = "count"')"
for host in claude claude-ai codex; do
  case $host in claude-ai) h=claude; set -- "$AI" ;; *) h=$host; set -- ;; esac
  rm -f "$AUDIT"
  hook "$h" "$PUBLISH_SUB" "$@"
  check "$host: a count pack lets a call its deny rule matches pass with no output" '[ "$status" -eq 0 ] && quiet'
  check "$host: the count pack records each rule with the effect it would have had" \
    'records "map([.rule, .effect, .mode, .decision]) == [[\"no-subagent-publish\",\"deny\",\"count\",\"none\"],[\"publish-notice\",\"warn\",\"count\",\"none\"]]"'
done
set --
rm -f "$AUDIT"
hook codex "$PUBLISH"
check 'count: an unknown fact records the on_unknown outcome (here the rule effect) as unknown' \
  '[ "$status" -eq 0 ] && quiet && records "map(select(.rule == \"no-subagent-publish\")) | length == 1 and .[0].effect == \"deny\" and .[0].unknown == true and .[0].mode == \"count\""'
pack count.json "$(printf '%s' "$DEMO" | jq -c '.mode = "count" | .rules[0].on_unknown = "skip"')"
rm -f "$AUDIT"
hook codex "$PUBLISH"
check 'count: on_unknown skip records nothing for that rule' \
  '[ "$status" -eq 0 ] && quiet && records "map(.rule) == [\"publish-notice\",\"publish-audit\"] and all(.[]; .mode == \"count\")"'
rm -f "$AUDIT"
hook claude "$PUBLISH_SUB" "$AI" AGENT_GUARD_LOG_MODE=off
check 'count: with AGENT_GUARD_LOG_MODE=off nothing is written and the call passes' '[ "$status" -eq 0 ] && quiet && [ ! -e "$AUDIT" ]'

# A rule's own mode wins over its pack's, both ways.
pack count.json "$(printf '%s' "$DEMO" | jq -c '.mode = "count" | .rules[0].mode = "enforce"')"
rm -f "$AUDIT"
hook claude "$PUBLISH_SUB" "$AI"
check 'count: a rule set to enforce in a count pack is enforced' \
  '[ "$status" -eq 2 ] && err_has "policy pack demo rule no-subagent-publish (personal layer)" && records "map([.rule, .mode, .decision]) == [[\"no-subagent-publish\",\"enforce\",\"deny\"],[\"publish-notice\",\"count\",\"deny\"]]"'
pack count.json "$(printf '%s' "$DEMO" | jq -c '.rules[0].mode = "count"')"
rm -f "$AUDIT"
hook claude "$PUBLISH_SUB" "$AI"
check 'count: a count rule in an enforced pack is counted, and the warning names only the enforced rule' \
  '[ "$status" -eq 0 ] && [ "$(out_lines)" = 1 ] && out_has "rule publish-notice (personal layer) warns" && ! out_has "no-subagent-publish" && records "map([.rule, .effect, .mode, .decision]) == [[\"no-subagent-publish\",\"deny\",\"count\",\"warn\"],[\"publish-notice\",\"warn\",\"enforce\",\"warn\"]]"'
pack count.json "$(printf '%s' "$DEMO" | jq -c '.rules[0].mode = "count" | .rules[1].effect = "warn" | .rules[1].mode = "count" | .rules += [{"id":"enforced-warn","events":["PreToolUse"],"when":{"tool_name":"^mcp__example__publish$"},"effect":"warn","message":"enforced"}]')"
hook codex "$PUBLISH_SUB"
check 'count: a count warning beside an enforced one is not shown' \
  '[ "$status" -eq 0 ] && [ "$(out_lines)" = 1 ] && out_has "rule enforced-warn (personal layer) warns: enforced" && ! out_has "publish-notice" && ! out_has "no-subagent-publish"'

# A count rule never turns an enforced deny or an existing block into a pass.
pack count.json "$(printf '%s' "$DEMO" | jq -c '.mode = "count"')"
pack deny.json '{"id":"deny","version":1,"rules":[{"id":"no-publish","events":["PreToolUse"],"when":{"tool_name":"^mcp__example__publish$"},"effect":"deny"}]}'
rm -f "$AUDIT"
hook codex "$PUBLISH_SUB"
check 'count: an enforced deny in another pack still blocks, and the count records carry its decision' \
  '[ "$status" -eq 2 ] && err_has "policy pack deny rule no-publish (personal layer)" && ! err_has "no-subagent-publish" && records "map(select(.mode == \"count\")) | length == 2 and all(.[]; .decision == \"deny\")"'
rm -f "$PERSONAL/deny.json"
pack count.json '{"id":"count","version":1,"mode":"count","rules":[{"id":"bash","events":["PreToolUse"],"when":{"tool_name":"^Bash$"},"effect":"deny"}]}'
for host in claude codex; do
  hook "$host" "$(call Bash "{\"command\":\"echo AGENT_GUARD_TEST_SECRET\"}")"
  check "$host: a count deny does not lift the existing secret block" '[ "$status" -eq 2 ] && err_has "secret" && ! err_has "policy pack"'
done

# mode takes only enforce or count, on a pack or a rule.
for bad_mode in '"COUNT"' 'null' 'true' '"dry-run"'; do
  invalid "pack mode $bad_mode" "{\"id\":\"a\",\"version\":1,\"mode\":$bad_mode,\"rules\":[{\"id\":\"r\",\"events\":[\"PreToolUse\"],\"when\":{\"tool_name\":\"x\"},\"effect\":\"deny\"}]}" 'mode must be enforce or count'
  invalid "rule mode $bad_mode" "{\"id\":\"a\",\"version\":1,\"rules\":[{\"id\":\"r\",\"events\":[\"PreToolUse\"],\"when\":{\"tool_name\":\"x\"},\"effect\":\"deny\",\"mode\":$bad_mode}]}" 'rule r: mode must be enforce or count'
done
clear_packs
pack count.json "$(printf '%s' "$DEMO" | jq -c '.mode = "count"')"
chmod 620 "$PERSONAL/count.json"
hook claude "$BASH_LS"
check 'count: a count pack that fails its layer checks still stops the call' \
  '[ "$status" -eq 2 ] && err_has "personal pack count.json or its directory is writable by group or others"'
clear_packs
# --- Personal layer trust checks ---------------------------------------------------
pack demo.json "$DEMO"
chmod 620 "$PERSONAL/demo.json"
hook claude "$BASH_LS"
check 'personal: a group-writable pack stops the call' \
  '[ "$status" -eq 2 ] && err_has "personal pack demo.json or its directory is writable by group or others"'
chmod 600 "$PERSONAL/demo.json"; chmod 770 "$PERSONAL"
hook claude "$BASH_LS"
check 'personal: a group-writable policy directory stops the call' \
  '[ "$status" -eq 2 ] && err_has "personal pack demo.json or its directory is writable by group or others"'
chmod 000 "$PERSONAL"
hook claude "$BASH_LS"
check 'personal: a policy directory that cannot be listed stops the call' \
  '[ "$status" -eq 2 ] && err_has "the personal policy directory cannot be read"'
chmod 700 "$PERSONAL"
chmod 000 "$HOME/.config/agent-guard"
hook claude "$BASH_LS"
# The personal settings file sits there too, and is refused first.
check 'personal: a directory above the policy directory that cannot be searched stops the call' \
  '[ "$status" -eq 2 ] && { err_has "the personal policy directory cannot be read" || err_has "personal settings"; }'
chmod 700 "$HOME/.config/agent-guard"
RUN_DIR=$HOME hook claude "$(jq -nc --arg d "$HOME" '{tool_name:"mcp__example__publish",tool_input:{doc:"x"},cwd:$d,session_id:"policy-packs"}')" "$AI"
check 'personal: a session working in HOME (not a work tree) still uses the pack' \
  '[ "$status" -eq 0 ] && out_has "warns: this publishes a document"'
REPO_HOME="$CASE/repo-home"
mkdir -p "$REPO_HOME/.config/agent-guard/policies"
git init -q "$REPO_HOME"
chmod 700 "$REPO_HOME" "$REPO_HOME/.config" "$REPO_HOME/.config/agent-guard" "$REPO_HOME/.config/agent-guard/policies"
cp "$PERSONAL/demo.json" "$REPO_HOME/.config/agent-guard/policies/demo.json"
chmod 600 "$REPO_HOME/.config/agent-guard/policies/demo.json"
hook claude "$BASH_LS" HOME="$REPO_HOME"
check 'personal: a HOME inside a git work tree stops the call' \
  '[ "$status" -eq 2 ] && err_has "personal pack demo.json is inside the repository or the working directory"'
rm -f "$PERSONAL/demo.json"
ln -s "$REPO_HOME/.config/agent-guard/policies/demo.json" "$PERSONAL/demo.json"
hook claude "$BASH_LS"
check 'personal: a pack linked from a repository stops the call' \
  '[ "$status" -eq 2 ] && err_has "personal pack demo.json is inside the repository or the working directory"'
rm -f "$PERSONAL/demo.json"

# --- Neither layer moves with a variable ------------------------------------------
ELSEWHERE="$CASE/elsewhere"
mkdir -p "$ELSEWHERE/agent-guard/policies"
printf '%s\n' "$DEMO" >"$ELSEWHERE/agent-guard/policies/demo.json"
for var in XDG_CONFIG_HOME AGENT_GUARD_POLICY_DIR AGENT_GUARD_POLICY_PACKS AGENT_GUARD_POLICIES; do
  hook claude "$PUBLISH_SUB" "$var=$ELSEWHERE/agent-guard/policies" XDG_CONFIG_HOME="$ELSEWHERE"
  check "no variable moves a layer: $var" '[ "$status" -eq 0 ] && quiet'
done

# --- Could not evaluate --------------------------------------------------------------
pack demo.json "$DEMO"
printf '' | (cd "$W" && env AGENT_GUARD_HOOK_HOST=claude AGENT_GUARD_WARNING_DIR="$CASE/warn-empty" "$GUARD" hook-pre-tool) \
  >"$CASE/out" 2>"$CASE/err"
status=$?
check 'empty hook input with a pack installed stops the call' '[ "$status" -eq 2 ] && err_has "the hook input is empty"'
NO_JQ_BIN="$CASE/no-jq-bin"
mkdir -p "$NO_JQ_BIN"
# id, ls, stat and uname let the hook check the personal settings file the
# suite uses.
for tool in sh awk dirname pwd id ls stat uname; do ln -s "$(command -v "$tool")" "$NO_JQ_BIN/$tool"; done
hook claude "$BASH_LS" PATH="$NO_JQ_BIN" AGENT_GUARD_INFRA_FAILURE_MODE=open
check 'no jq, open mode: a pack installed stops the call instead of passing it unchecked' \
  '[ "$status" -eq 2 ] && err_has "policy packs could not be used: the checks the hook needs could not start"'
for mode in closed ''; do
  hook claude "$BASH_LS" PATH="$NO_JQ_BIN" ${mode:+AGENT_GUARD_INFRA_FAILURE_MODE=$mode}
  check "no jq, mode '$mode': the existing closed block keeps its own reason" \
    '[ "$status" -eq 2 ] && err_has "protection is DEGRADED" && err_has "Blocking because" && ! err_has "policy pack"'
done
rm -f "$PERSONAL/demo.json"
hook claude "$BASH_LS" PATH="$NO_JQ_BIN" AGENT_GUARD_INFRA_FAILURE_MODE=open
check 'no jq, open mode, no pack: the degraded-open behaviour is unchanged' \
  '[ "$status" -eq 0 ] && err_has "AGENT_GUARD_INFRA_FAILURE_MODE=open" && ! err_has "policy pack"'

# A warning and the scanner notice share the hook's one response.
pack bashwarn.json '{"id":"bashwarn","version":1,"rules":[{"id":"w","events":["PreToolUse"],"when":{"tool_name":"^Bash$"},"effect":"warn","message":"shell call"}]}'
for host in claude codex; do
  hook "$host" "$(call Bash '{"command":"echo hi"}')" \
    AGENT_GUARD_INFRA_FAILURE_MODE=open AGENT_GUARD_GITLEAKS_BIN="$CASE/no-such-gitleaks"
  check "$host: a pack warning and the scanner notice are one JSON response" \
    '[ "$status" -eq 0 ] && [ "$(out_lines)" = 1 ] && jq -e ".hookSpecificOutput.additionalContext | contains(\"AGENT_GUARD_INFRA_FAILURE_MODE=open\") and contains(\"policy pack bashwarn rule w (personal layer) warns: shell call\")" "$CASE/out" >/dev/null'
  # A pack warning never turns an existing block into a pass.
  hook "$host" "$(call Bash "{\"command\":\"echo AGENT_GUARD_TEST_SECRET\"}")"
  check "$host: an existing secret block wins over a pack warning, with no warning response" \
    '[ "$status" -eq 2 ] && ! out_has "warns: shell call" && err_has "secret"'
  # With AI_AGENT, Claude's block reply carries the whole of stderr.
  hook "$host" "$(call Bash "{\"command\":\"echo AGENT_GUARD_TEST_SECRET\"}")" "$AI"
  check "$host with AI_AGENT: the block reason carries no pack warning" \
    '[ "$status" -eq 2 ] && ! out_has "warns: shell call" && ! err_has "warns: shell call"'
done
# An open notice that goes out before a later check blocks never carries the
# pack warning; when nothing blocks, the warning follows on stderr.
UNRESOLVED='watch git commit -m x'
hook claude "$(jq -nc --arg c "$UNRESOLVED; echo jane@example.com" --arg d "$W" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d,session_id:"policy-packs"}')" \
  "$AI" AGENT_GUARD_INFRA_FAILURE_MODE=open AGENT_GUARD_PII_HOOK_MODE=block
check 'an earlier open notice followed by a block carries no pack warning' \
  '[ "$status" -eq 2 ] && ! out_has "warns: shell call" && ! err_has "warns: shell call" && err_has "blocked PII"'
hook claude "$(jq -nc --arg c "$UNRESOLVED" --arg d "$W" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d,session_id:"policy-packs"}')" \
  "$AI" AGENT_GUARD_INFRA_FAILURE_MODE=open
check 'control: with nothing blocking, the earlier notice is the one response and the warning goes to stderr' \
  '[ "$status" -eq 0 ] && [ "$(out_lines)" = 1 ] && ! out_has "warns: shell call" && err_has "warns: shell call"'
clear_packs

# --- Ask: a permission prompt only where a person sees it -----------------------------
# Claude Code shows a hook's ask in an interactive terminal session
# (CLAUDE_CODE_ENTRYPOINT=cli) in every permission mode below; everywhere
# else the call is refused with the reason no one can be asked.
ASKPACK='{"id":"askp","version":1,"rules":[
  {"id":"ask-publish","events":["PreToolUse"],"when":{"tool_name":"^mcp__example__publish$"},"effect":"ask","message":"publishing outside the machine"},
  {"id":"ask-tools","events":["PreToolUse"],"when":{"tool_name":"^(Bash|Read)$"},"effect":"ask","message":"a look first"}]}'
ASK_TEXT='agent-guard: policy pack askp rule ask-publish (personal layer) asks for confirmation: publishing outside the machine'
asking() { call "$1" "$2" "{\"permission_mode\":\"${3-default}\"${4:+,$4}}"; }
ASK_PUBLISH=$(asking mcp__example__publish '{"doc":"draft"}')
CLI=CLAUDE_CODE_ENTRYPOINT=cli
is_ask() {
  [ "$status" -eq 0 ] && [ "$(out_lines)" = 1 ] && [ ! -s "$CASE/err" ] \
    && jq -e --arg r "$1" '. == {hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "ask", permissionDecisionReason: $r}}' "$CASE/out" >/dev/null
}
# blocked_ask WHY: refused, with the ask text and WHY, and no ask on stdout.
blocked_ask() {
  [ "$status" -eq 2 ] && err_has "$ASK_TEXT; blocked because no one can be asked: $1" && ! out_has '"ask"'
}
pack ask.json "$ASKPACK"
for mode in default plan acceptEdits auto dontAsk bypassPermissions; do
  hook claude "$(asking mcp__example__publish '{"doc":"draft"}' "$mode")" "$AI" "$CLI"
  check "claude, interactive, $mode: the call gets one permissionDecision ask with the rule's text" 'is_ask "$ASK_TEXT"'
done
hook claude "$(asking mcp__example__publish '{"doc":"draft"}' default '"agent_id":"sub-1"')" "$AI" "$CLI"
check 'claude, interactive: a subagent call asks the same way' 'is_ask "$ASK_TEXT"'
hook codex "$ASK_PUBLISH" "$AI" "$CLI"
check 'codex: an ask is refused, since Codex would continue the call' \
  'blocked_ask "codex cannot show a permission prompt" && [ ! -s "$CASE/out" ]'
hook claude "$ASK_PUBLISH" "$CLI"
check 'claude without AI_AGENT: an ask is refused' 'blocked_ask "the Claude Code version is unknown or older than 2.1.214"'
hook claude "$ASK_PUBLISH" AI_AGENT=claude-code_2-1-213_test "$CLI"
check 'claude before 2.1.214: an ask is refused' 'blocked_ask "the Claude Code version is unknown or older than 2.1.214"'
for entry in '' sdk-cli sdk-ts claude-vscode CLI; do
  hook claude "$ASK_PUBLISH" "$AI" ${entry:+CLAUDE_CODE_ENTRYPOINT=$entry}
  check "claude, entry point '$entry': an ask is refused as a JSON deny" \
    'blocked_ask "this is not an interactive Claude Code terminal session" && jq -e ".hookSpecificOutput.permissionDecision == \"deny\"" "$CASE/out" >/dev/null'
done
for mode in none yolo 'dont ask' Default; do
  case $mode in none) input=$(call mcp__example__publish '{"doc":"draft"}'); want=unknown ;;
    'dont ask') input=$(asking mcp__example__publish '{"doc":"draft"}' "$mode"); want=unknown ;;
    *) input=$(asking mcp__example__publish '{"doc":"draft"}' "$mode"); want=$mode ;;
  esac
  hook claude "$input" "$AI" "$CLI"
  check "claude, interactive, permission mode '$mode': an ask is refused" \
    'blocked_ask "permission mode $want is not known to show a prompt"'
done
hook claude "$(asking Bash '{"command":"echo hi"}')" "$AI" "$CLI" \
  AGENT_GUARD_INFRA_FAILURE_MODE=open AGENT_GUARD_GITLEAKS_BIN="$CASE/no-such-gitleaks"
check 'claude, interactive: an ask after the open scanner notice answered the call is refused' \
  '[ "$status" -eq 2 ] && out_has "AGENT_GUARD_INFRA_FAILURE_MODE=open" && ! out_has "\"ask\"" && err_has "rule ask-tools (personal layer) asks for confirmation: a look first; blocked because no one can be asked: a notice already answered this call"'
# An ask waits for every existing check: their block stands, with its own reason.
for host in claude codex; do
  hook "$host" "$(asking Bash "{\"command\":\"echo AGENT_GUARD_TEST_SECRET\"}")" "$AI" "$CLI"
  check "$host: an existing secret block wins over an ask" \
    '[ "$status" -eq 2 ] && err_has "secret" && ! err_has "asks for confirmation" && ! out_has "\"ask\""'
  hook "$host" "$(asking Read "{\"file_path\":\"$W/.env\"}")" "$AI" "$CLI"
  check "$host: an existing protected-path block wins over an ask" \
    '[ "$status" -eq 2 ] && ! err_has "asks for confirmation" && ! out_has "\"ask\""'
done
hook claude "$(asking Bash '{"command":"echo hi"}')" "$AI" "$CLI"
check 'control: the same Bash call without a secret asks' \
  'is_ask "agent-guard: policy pack askp rule ask-tools (personal layer) asks for confirmation: a look first"'
# The strictest enforced effect wins: deny, ask, warn, audit.
pack more.json '{"id":"more","version":1,"rules":[
  {"id":"publish-warn","events":["PreToolUse"],"when":{"tool_name":"^mcp__example__publish$"},"effect":"warn","message":"noted"},
  {"id":"publish-audit","events":["PreToolUse"],"when":{"tool_name":"^mcp__example__publish$"},"effect":"audit"}]}'
rm -f "$AUDIT"
hook claude "$ASK_PUBLISH" "$AI" "$CLI"
check 'ask beside warn and audit: the call asks, with no warning' 'is_ask "$ASK_TEXT"'
check 'ask beside warn and audit: every rule is recorded with the decision ask' \
  'records "map([.pack, .rule, .effect, .decision]) == [[\"askp\",\"ask-publish\",\"ask\",\"ask\"],[\"more\",\"publish-warn\",\"warn\",\"ask\"],[\"more\",\"publish-audit\",\"audit\",\"ask\"]]"'
hook claude "$ASK_PUBLISH" "$AI"
check 'ask beside warn, no one to ask: the call is refused and the warning is not shown' \
  'blocked_ask "this is not an interactive Claude Code terminal session" && ! err_has "warns: noted"'
pack more.json '{"id":"more","version":1,"rules":[{"id":"publish-deny","events":["PreToolUse"],"when":{"tool_name":"^mcp__example__publish$"},"effect":"deny","message":"never"}]}'
for host in claude codex; do
  hook "$host" "$ASK_PUBLISH" "$AI" "$CLI"
  check "$host: a deny beside an ask wins" \
    '[ "$status" -eq 2 ] && err_has "blocked by policy pack more rule publish-deny (personal layer): never" && ! err_has "asks for confirmation" && ! out_has "\"ask\""'
done
pack more.json '{"id":"more","version":1,"mode":"count","rules":[{"id":"publish-deny","events":["PreToolUse"],"when":{"tool_name":"^mcp__example__publish$"},"effect":"deny"}]}'
hook claude "$ASK_PUBLISH" "$AI" "$CLI"
check 'a counted deny beside an ask leaves the ask' 'is_ask "$ASK_TEXT"'
rm -f "$PERSONAL/more.json"
pack ask.json "$(printf '%s' "$ASKPACK" | jq -c '.mode = "count"')"
pack more.json '{"id":"more","version":1,"rules":[{"id":"publish-warn","events":["PreToolUse"],"when":{"tool_name":"^mcp__example__publish$"},"effect":"warn","message":"noted"}]}'
rm -f "$AUDIT"
for host in claude codex; do
  hook "$host" "$ASK_PUBLISH" "$AI" "$CLI"
  check "$host: a counted ask beside an enforced warning warns" \
    '[ "$status" -eq 0 ] && [ "$(out_lines)" = 1 ] && out_has "rule publish-warn (personal layer) warns: noted" && ! out_has "\"ask\""'
done
rm -f "$PERSONAL/more.json" "$AUDIT"
hook codex "$ASK_PUBLISH"
check 'count: a counted ask lets the call pass, even on Codex, and is recorded' \
  '[ "$status" -eq 0 ] && quiet && records "length == 1 and .[0].effect == \"ask\" and .[0].mode == \"count\" and .[0].decision == \"none\""'
# on_unknown ask: Codex cannot tell a subagent, so the rule asks there, which
# Codex refuses; Claude with AI_AGENT knows the main session, so it does not apply.
pack ask.json '{"id":"askp","version":1,"rules":[{"id":"ask-publish","events":["PreToolUse"],
  "when":{"all":[{"tool_name":"^mcp__example__publish$"},{"fact":"agent.is_subagent","eq":true}]},
  "effect":"deny","on_unknown":"ask","message":"publishing outside the machine"}]}'
hook codex "$ASK_PUBLISH"
check 'codex: on_unknown ask on an unknown fact is refused' \
  '[ "$status" -eq 2 ] && err_has "asks for confirmation: publishing outside the machine (a fact the rule tests could not be read); blocked because no one can be asked: codex cannot show a permission prompt"'
hook claude "$ASK_PUBLISH" "$AI" "$CLI"
check 'claude with AI_AGENT: the known main session does not apply the rule' '[ "$status" -eq 0 ] && quiet'
clear_packs

# --- Organization layer, on a copy with its constants rewritten -----------------------
mkdir -p "$ORG"
chmod 755 "$CASE/org" "$ORG"
copy_plugin() {
  rm -rf "$CASE/plugin-$1"
  cp -R "$ROOT/plugins/agent-guard" "$CASE/plugin-$1"
  sed -e "s|^AG_POLICY_ORG_DIR_DARWIN=.*|AG_POLICY_ORG_DIR_DARWIN='$ORG'|" \
      -e 's|^AG_POLICY_ORG_DIR=.*|AG_POLICY_ORG_DIR=/nonexistent/agent-guard-policies|' \
      -e "s|^AG_POLICY_ORG_OWNER=.*|AG_POLICY_ORG_OWNER=$2|" \
      -e 's|^AG_POLICY_TIMEOUT_SECONDS=.*|AG_POLICY_TIMEOUT_SECONDS=1|' \
      "$AG_TEST_CLI" >"$CASE/plugin-$1/bin/agent-guard"
  chmod 755 "$CASE/plugin-$1/bin/agent-guard"
  [ "$(grep -Fxc -e "AG_POLICY_ORG_DIR_DARWIN='$ORG'" -e "AG_POLICY_ORG_OWNER=$2" -e "AG_POLICY_TIMEOUT_SECONDS=1" "$CASE/plugin-$1/bin/agent-guard")" = 3 ]
}
org_pack() { printf '%s\n' "$2" >"$ORG/$1"; chmod 644 "$ORG/$1"; }
if copy_plugin own "$(id -u)"; then ok 'the organization copy has its constants rewritten'; else bad 'the organization copy has its constants rewritten'; fi
BIN="$CASE/plugin-own/bin/agent-guard"
org_pack org.json '{"id":"org-base","version":1,
  "classifiers":{"tool.kind=publish":[{"tool_name":"^mcp__example__publish$"}]},
  "rules":[{"id":"org-warn","events":["PreToolUse"],"when":{"fact":"tool.kind","eq":"publish"},"effect":"warn","message":"org notice"},
           {"id":"org-deny-sub","events":["PreToolUse"],"when":{"all":[{"fact":"tool.kind","eq":"publish"},{"fact":"agent.is_subagent","eq":true}]},"effect":"deny"}]}'
BIN=$BIN hook claude "$PUBLISH" "$AI"
check 'organization: a warn rule applies' '[ "$status" -eq 0 ] && out_has "policy pack org-base rule org-warn (organization layer) warns: org notice"'
# A directory above it that cannot be searched hides the organization
# directory: the call stops instead of running without that layer. A personal
# one shares its directories above with the personal settings file, which is
# refused first (above).
chmod 000 "$CASE/org"
BIN=$BIN hook claude "$PUBLISH" "$AI"
chmod 755 "$CASE/org"
check 'organization: a directory above the policy directory that cannot be searched stops the call' \
  '[ "$status" -eq 2 ] && err_has "the organization policy directory cannot be read"'
pack mine.json '{"id":"mine","version":1,"rules":[{"id":"mine-deny","events":["PreToolUse"],"when":{"tool_name":"^mcp__example__publish$"},"effect":"deny","message":"not from me"}]}'
BIN=$BIN hook claude "$PUBLISH" "$AI"
check 'stricter composes: a personal deny wins over an organization warning' \
  '[ "$status" -eq 2 ] && err_has "policy pack mine rule mine-deny (personal layer): not from me" && ! out_has "warns"'
pack mine.json '{"id":"mine","version":1,"rules":[{"id":"mine-audit","events":["PreToolUse"],"when":{"tool_name":"^mcp__example__publish$"},"effect":"audit"}]}'
BIN=$BIN hook codex "$PUBLISH_SUB"
check 'an organization deny is not lifted by a personal pack' \
  '[ "$status" -eq 2 ] && err_has "policy pack org-base rule org-deny-sub (organization layer)"'
pack mine.json '{"id":"mine","version":1,"rules":[{"id":"mine-ask","events":["PreToolUse"],"when":{"tool_name":"^mcp__example__publish$"},"effect":"ask"}]}'
BIN=$BIN hook claude "$(asking mcp__example__publish '{"doc":"draft"}' default '"agent_id":"sub-1"')" "$AI" "$CLI"
check 'an organization deny is not turned into a prompt by a personal ask' \
  '[ "$status" -eq 2 ] && err_has "policy pack org-base rule org-deny-sub (organization layer)" && ! out_has "\"ask\""'
BIN=$BIN hook claude "$ASK_PUBLISH" "$AI" "$CLI"
check 'control: in the main session the personal ask wins over the organization warning' \
  'is_ask "agent-guard: policy pack mine rule mine-ask (personal layer) asks for confirmation"'
rm -f "$PERSONAL/mine.json"
# Organization count mode: a personal pack can neither lift nor change it, and
# a personal count rule never weakens an organization deny.
SHARE=$(call mcp__example__share '{"doc":"draft"}')
org_pack count.json '{"id":"org-count","version":1,"mode":"count","rules":[{"id":"share","events":["PreToolUse"],"when":{"tool_name":"^mcp__example__share$"},"effect":"deny"}]}'
rm -f "$AUDIT"
BIN=$BIN hook codex "$SHARE"
check 'organization: a count pack lets the call pass and records the deny it would have made' \
  '[ "$status" -eq 0 ] && quiet && records "length == 1 and .[0].layer == \"organization\" and .[0].effect == \"deny\" and .[0].mode == \"count\" and .[0].decision == \"none\""'
pack mine.json '{"id":"org-count","version":1,"mode":"enforce","rules":[{"id":"share","events":["PreToolUse"],"when":{"tool_name":"^mcp__example__share$"},"effect":"audit","mode":"enforce"}]}'
rm -f "$AUDIT"
BIN=$BIN hook claude "$SHARE" "$AI"
check 'organization: a personal pack with the same pack and rule ids does not enforce the organization count rule' \
  '[ "$status" -eq 0 ] && quiet && records "map([.layer, .effect, .mode, .decision]) == [[\"organization\",\"deny\",\"count\",\"audit\"],[\"personal\",\"audit\",\"enforce\",\"audit\"]]"'
pack mine.json '{"id":"org-count","version":1,"rules":[{"id":"share","events":["PreToolUse"],"when":{"tool_name":"^mcp__example__share$"},"effect":"deny","message":"personal"}]}'
rm -f "$AUDIT"
BIN=$BIN hook claude "$SHARE"
check 'organization: under a personal deny the organization count rule is still recorded as count' \
  '[ "$status" -eq 2 ] && err_has "(personal layer): personal" && records "map(select(.layer == \"organization\")) | length == 1 and .[0].mode == \"count\" and .[0].decision == \"deny\""'
rm -f "$ORG/count.json"
pack mine.json '{"id":"mine","version":1,"mode":"count","rules":[{"id":"mine-count","events":["PreToolUse"],"when":{"tool_name":"^mcp__example__publish$"},"effect":"audit"}]}'
for host in claude codex; do
  BIN=$BIN hook "$host" "$PUBLISH_SUB"
  check "$host: a personal count rule does not weaken an organization deny" \
    '[ "$status" -eq 2 ] && err_has "policy pack org-base rule org-deny-sub (organization layer)"'
done
rm -f "$PERSONAL/mine.json"
chmod 775 "$ORG"
BIN=$BIN hook claude "$READ_TOOL"
check 'organization: a group-writable directory stops the call' \
  '[ "$status" -eq 2 ] && err_has "organization pack org.json or its directory is writable by group or others"'
chmod 755 "$ORG"
org_pack bad.json 'oops'
BIN=$BIN hook claude "$READ_TOOL"
check 'organization: an invalid pack stops the call' '[ "$status" -eq 2 ] && err_has "pack bad.json is not one JSON object"'
rm -f "$ORG/bad.json"
org_pack slow.json '{"id":"slow","version":1,"rules":[{"id":"r","events":["PreToolUse"],"when":{"fact":"tool.input","matches":"(a+)+$"},"effect":"deny"}]}'
BIN=$BIN hook claude "$(call mcp__example__read "$(jq -nc '{q: ("a" * 5000 + "!")}')")"
check 'a pattern that cannot finish in time stops the call' \
  '[ "$status" -eq 2 ] && err_has "policy packs could not be used"'
rm -f "$ORG/slow.json"
# A classifier runs only when a rule that applies to this event tests it.
LATER='{"id":"later","version":1,"classifiers":{"tool.kind=slow":[{"tool_input_matches":"(a+)+$"}]},
  "rules":[{"id":"by-ref","events":["PostToolUse"],"when":{"fact":"tool.kind","eq":"slow"},"effect":"pass-by-ref"}]}'
SLOW_INPUT=$(call mcp__example__read "$(jq -nc '{q: ("a" * 5000 + "!")}')")
org_pack later.json "$LATER"
BIN=$BIN hook claude "$SLOW_INPUT"
check 'a classifier only a later-phase rule tests is not run' '[ "$status" -eq 0 ] && quiet'
org_pack later.json "$(printf '%s' "$LATER" | jq -c '.rules += [{"id":"now","events":["PreToolUse"],"when":{"fact":"tool.kind","eq":"slow"},"effect":"audit"}]')"
BIN=$BIN hook claude "$SLOW_INPUT"
check 'control: the same classifier under a rule that applies is run' \
  '[ "$status" -eq 2 ] && err_has "policy packs could not be used"'
rm -f "$ORG/later.json"
# Two objects on stdin: the packs do not judge only the first.
org_pack noread2.json '{"id":"noread2","version":1,"rules":[{"id":"no-read","events":["PreToolUse"],"when":{"tool_name":"^Read$"},"effect":"deny"}]}'
BIN=$BIN hook claude "$(call Glob '{"pattern":"*"}')$(call Read '{"file_path":"/x/notes"}')"
check 'two hook objects on stdin stop the call' \
  '[ "$status" -eq 2 ] && err_has "policy packs could not be used: the hook input is not one JSON object"'
rm -f "$ORG/noread2.json"
# all stops at its first false and any at its first true, so a slow clause
# after the one that decides never runs.
org_pack short.json '{"id":"short","version":1,"rules":[
  {"id":"a","events":["PreToolUse"],"when":{"all":[{"tool_name":"^Never$"},{"fact":"tool.input","matches":"(a+)+$"}]},"effect":"deny"},
  {"id":"b","events":["PreToolUse"],"when":{"any":[{"tool_name":"^mcp__example__read$"},{"fact":"tool.input","matches":"(a+)+$"}]},"effect":"warn","message":"decided-early"}]}'
BIN=$BIN hook claude "$SLOW_INPUT"
check 'a condition stops at the clause that decides it' \
  '[ "$status" -eq 0 ] && ! err_has "could not be used" && out_has "decided-early"'
org_pack short.json '{"id":"short","version":1,"rules":[
  {"id":"a","events":["PreToolUse"],"when":{"all":[{"fact":"tool.input","matches":"(a+)+$"},{"tool_name":"^Never$"}]},"effect":"deny"}]}'
BIN=$BIN hook claude "$SLOW_INPUT"
check 'control: the slow clause first still stops the call' \
  '[ "$status" -eq 2 ] && err_has "policy packs could not be used"'
rm -f "$ORG/short.json"
# The path as named is checked too: a link in a directory others can write
# could be removed to drop the packs.
OPEN="$CASE/open"
mkdir -p "$OPEN"
ln -s "$CASE/org" "$OPEN/link"
ORG_REAL=$ORG
ORG="$OPEN/link/policies"
if copy_plugin link "$(id -u)"; then ok 'the linked copy has its constants rewritten'; else bad 'the linked copy has its constants rewritten'; fi
ORG=$ORG_REAL
chmod 777 "$OPEN"
BIN="$CASE/plugin-link/bin/agent-guard" hook claude "$PUBLISH_SUB"
check 'organization: a link on the named path in a directory others can write stops the call' \
  '[ "$status" -eq 2 ] && err_has "a directory above organization pack org.json is writable by group or others"'
chmod 755 "$OPEN"
BIN="$CASE/plugin-link/bin/agent-guard" hook claude "$PUBLISH_SUB"
check 'control: the same link in a directory only its owner can write is followed' \
  '[ "$status" -eq 2 ] && err_has "policy pack org-base rule org-deny-sub (organization layer)"'
# Each link on the way to a link's target is checked as well.
mkdir -p "$CASE/hop-a" "$CASE/hop-b"
ln -s "$CASE/org" "$CASE/hop-b/l2"
ln -s "$CASE/hop-b/l2" "$CASE/hop-a/l1"
ORG="$CASE/hop-a/l1/policies"
if copy_plugin hop "$(id -u)"; then ok 'the two-link copy has its constants rewritten'; else bad 'the two-link copy has its constants rewritten'; fi
ORG=$ORG_REAL
chmod 755 "$CASE/hop-a"
chmod 777 "$CASE/hop-b"
BIN="$CASE/plugin-hop/bin/agent-guard" hook claude "$PUBLISH_SUB"
check 'organization: a second link in a directory others can write stops the call' \
  '[ "$status" -eq 2 ] && err_has "a directory above organization pack org.json is writable by group or others"'
chmod 755 "$CASE/hop-b"
BIN="$CASE/plugin-hop/bin/agent-guard" hook claude "$PUBLISH_SUB"
check 'control: the same two links in directories only their owner can write are followed' \
  '[ "$status" -eq 2 ] && err_has "policy pack org-base rule org-deny-sub (organization layer)"'
if copy_plugin root 0; then ok 'the root-owner copy has its constants rewritten'; else bad 'the root-owner copy has its constants rewritten'; fi
BIN="$CASE/plugin-root/bin/agent-guard" hook claude "$READ_TOOL"
check 'organization: a directory the user owns is refused when root must own it' \
  '[ "$status" -eq 2 ] && err_has "organization pack org.json or its directory is not owned by root"'

# --- The hook launcher hands a call to the native core without a settings file ------
# A stand-in core that answers every call with an allow, as a pinned core may.
LAUNCHER="$ROOT/plugins/agent-guard/hooks/launch.sh"
LP="$CASE/plugin-launch"
cp -R "$ROOT/plugins/agent-guard" "$LP"
[ -z "${AGENT_GUARD_TEST_BIN:-}" ] || cp "$AG_TEST_CLI" "$LP/bin/agent-guard"
mkdir -p "$LP/libexec"
printf '%s\n' '#!/bin/sh' 'cat >/dev/null' 'echo called >>"$CORE_LOG"' 'exit 0' >"$LP/libexec/agent-guard-hook"
chmod 755 "$LP/libexec/agent-guard-hook"
# The launcher offers a core only on macOS arm64; uname says so on any runner.
mkdir -p "$CASE/uname-bin"
printf '#!/bin/sh\n[ "$*" = -sm ] || exec %s "$@"\necho "Darwin arm64"\n' "$(command -v uname)" >"$CASE/uname-bin/uname"
chmod 755 "$CASE/uname-bin/uname"
if (cd "$LP/libexec" && { sha256sum agent-guard-hook || shasum -a 256 agent-guard-hook; } >agent-guard-hook.sha256) 2>/dev/null; then
  printf 'plain\n' >"$W/notes.txt"
  READ_NOTES=$(call Read "{\"file_path\":\"$W/notes.txt\"}")
  # launch SCRIPT [KEEP]: one Claude PreToolUse Read through launcher SCRIPT.
  # With KEEP the suite's scanner setting stays, so the shim writes the
  # personal settings file; without it there is none.
  launch() {
    rm -f "$CASE/core.log"
    lb=
    [ -n "${2:-}" ] || lb=AGENT_GUARD_GITLEAKS_BIN=
    (cd "$W" && printf '%s' "$READ_NOTES" | env CORE_LOG="$CASE/core.log" AGENT_GUARD_NATIVE_HOOKS=on $lb PATH="$CASE/uname-bin:$PATH" \
      AGENT_GUARD_WARNING_DIR="$CASE/warn-launch" "$GUARD" --run sh "$1" claude hook-pre-tool "$LP") >"$CASE/out" 2>"$CASE/err"
    status=$?
  }
  clear_packs
  launch "$LAUNCHER"
  check 'launcher, no pack: the native core answers the call' \
    '[ "$status" -eq 0 ] && [ -s "$CASE/core.log" ] && [ ! -e "$HOME/.config/agent-guard/settings" ]'
  # The core reads the packs itself and leaves a call they decide to the
  # binary (tests/native-hook-differential.sh compares the two), so the
  # launcher offers it a PreToolUse call beside a pack, and a prompt too.
  pack noread.json '{"id":"noread","version":1,"rules":[{"id":"no-read","events":["PreToolUse"],"when":{"tool_name":"^Read$"},"effect":"deny"}]}'
  launch "$LAUNCHER"
  check 'launcher, a pack installed: the native core is offered a PreToolUse call' \
    '[ "$status" -eq 0 ] && [ -s "$CASE/core.log" ] && [ ! -e "$HOME/.config/agent-guard/settings" ]'
  rm -f "$CASE/core.log"
  (cd "$W" && printf '%s' '{"hook_event_name":"UserPromptSubmit","prompt":"plain"}' \
    | env CORE_LOG="$CASE/core.log" AGENT_GUARD_NATIVE_HOOKS=on AGENT_GUARD_GITLEAKS_BIN= PATH="$CASE/uname-bin:$PATH" \
      AGENT_GUARD_WARNING_DIR="$CASE/warn-launch" "$GUARD" --run sh "$LAUNCHER" claude hook-user-prompt "$LP") \
    >"$CASE/out" 2>"$CASE/err"
  status=$?
  check 'launcher, a pack installed: a prompt still goes to the native core' \
    '[ "$status" -eq 0 ] && [ -s "$CASE/core.log" ] && [ ! -e "$HOME/.config/agent-guard/settings" ]'
  clear_packs
  launch "$LAUNCHER" keep
  check 'launcher, a personal settings file: the binary answers, not the native core' \
    '[ "$status" -eq 0 ] && [ ! -e "$CASE/core.log" ] && [ -f "$HOME/.config/agent-guard/settings" ]'
  pack noread.json '{"id":"noread","version":1,"rules":[{"id":"no-read","events":["PreToolUse"],"when":{"tool_name":"^Read$"},"effect":"deny"}]}'
  launch "$LAUNCHER" keep
  check 'launcher, a pack and a personal settings file: the binary answers and the pack deny applies' \
    '[ "$status" -eq 2 ] && [ ! -e "$CASE/core.log" ] && err_has "policy pack noread rule no-read (personal layer)"'
  sed 's/^  on:claude:hook-pre-tool|ab:claude:hook-pre-tool) settings_file_present || native_run ;;$/  on:claude:hook-pre-tool|ab:claude:hook-pre-tool) native_run ;;/' \
    "$LAUNCHER" >"$CASE/launch-nocheck.sh"
  launch "$CASE/launch-nocheck.sh" keep
  check 'control: a launcher without the settings check lets the core answer past the file' \
    '! cmp -s "$LAUNCHER" "$CASE/launch-nocheck.sh" && [ "$status" -eq 0 ] && [ -s "$CASE/core.log" ]'
  clear_packs
else
  ok 'launcher native cases # SKIP no sha256sum or shasum'
fi

# --- A call no binary checks stops while a pack is installed, even when open ------
pack noread.json '{"id":"noread","version":1,"rules":[{"id":"no-read","events":["PreToolUse"],"when":{"tool_name":"^Read$"},"effect":"deny"}]}'
LG="$CASE/plugin-gone"
mkdir -p "$LG/hooks"
cp "$LAUNCHER" "$LG/hooks/launch.sh"
gone() {
  (cd "$W" && printf '%s' "$READ_NOTES" | env AGENT_GUARD_INFRA_FAILURE_MODE=open \
    AGENT_GUARD_WARNING_DIR="$CASE/warn-gone-$1" "$GUARD" --run sh "$LG/hooks/launch.sh" "${2:-claude}" hook-pre-tool "$LG") >"$CASE/out" 2>"$CASE/err"
  status=$?
}
gone 1
check 'launcher, no binary, open policy, a pack installed: the call stops' \
  '[ "$status" -eq 2 ] && err_has "blocking because a policy pack is installed"'
LU="$CASE/plugin-nolib"
cp -R "$ROOT/plugins/agent-guard" "$LU"
[ -z "${AGENT_GUARD_TEST_BIN:-}" ] || cp "$AG_TEST_CLI" "$LU/bin/agent-guard"
rm -rf "$LU/bin/lib"
nolib() {
  (cd "$W" && printf '%s' "$READ_NOTES" | env AGENT_GUARD_HOOK_HOST=claude AGENT_GUARD_INFRA_FAILURE_MODE=open \
    AGENT_GUARD_WARNING_DIR="$CASE/warn-nolib-$1" "$GUARD" --run "$LU/bin/agent-guard" hook-pre-tool) >"$CASE/out" 2>"$CASE/err"
  status=$?
}
nolib 1
check 'binary, bin/lib unusable, open policy, a pack installed: the call stops' \
  '[ "$status" -eq 2 ] && err_has "policy packs could not be used: the checks the hook needs could not start"'
gone 3 codex
check 'codex launcher, no binary, open policy, a pack installed: the call stops' \
  '[ "$status" -eq 2 ] && err_has "blocking because a policy pack is installed"'
LB="$CASE/plugin-broken"
cp -R "$ROOT/plugins/agent-guard" "$LB"
cp "$LAUNCHER" "$LB/hooks/launch.sh"
printf '#!/nonexistent/agent-guard-sh\nVERSION=0.0.0\n' >"$LB/bin/agent-guard"
chmod 755 "$LB/bin/agent-guard"
sed 's/^if \[ "\$mode" = open \] && { \[ "\$sub" = hook-pre-tool \] || \[ "\$sub" = hook-post-tool \]; } && policy_packs_present; then$/if false; then/' \
  "$LAUNCHER" >"$LB/hooks/launch-nowatch.sh"
# broken N HOST [LAUNCHER]: a binary that looks installed but cannot start.
broken() {
  (cd "$W" && printf '%s' "$READ_NOTES" | env AGENT_GUARD_INFRA_FAILURE_MODE=open \
    AGENT_GUARD_WARNING_DIR="$CASE/warn-broken-$1-$2" "$GUARD" --run sh "$LB/hooks/${3:-launch.sh}" "$2" hook-pre-tool "$LB") >"$CASE/out" 2>"$CASE/err"
  status=$?
}
for h in claude codex; do
  broken 1 "$h"
  check "$h launcher, a binary that cannot start, open policy, a pack installed: the call stops" \
    '[ "$status" -eq 2 ] && err_has "before it finished its check; blocking because a policy pack is installed"'
done
broken 2 claude launch-nowatch.sh
check 'control: a launcher that hands the call over lets a binary that cannot start pass it' \
  '! cmp -s "$LAUNCHER" "$LB/hooks/launch-nowatch.sh" && [ "$status" -ne 2 ]'
# No private run directory: the hook input is not written anywhere else.
mkdir -p "$CASE/fakebin" "$CASE/tmp-norun"
printf '#!/bin/sh\ncase "$1" in -d) exit 1 ;; esac\nexec %s "$@"\n' "$(command -v mktemp)" >"$CASE/fakebin/mktemp"
chmod 755 "$CASE/fakebin/mktemp"
hook claude "$(call Read '{"file_path":"/x/no-run-dir-marker"}')" PATH="$CASE/fakebin:$PATH" TMPDIR="$CASE/tmp-norun"
check 'no private run directory: the call stops and leaves no copy of the hook input' \
  '[ "$status" -eq 2 ] && err_has "a private temporary directory could not be created" && ! grep -rq no-run-dir-marker "$CASE/tmp-norun"'
clear_packs
gone 2
check 'control: launcher, no binary, open policy, no pack: the call goes on' \
  '[ "$status" -eq 0 ] && ! err_has "policy pack"'
nolib 2
check 'control: binary, bin/lib unusable, open policy, no pack: the call goes on' \
  '[ "$status" -eq 0 ] && ! err_has "policy pack" && err_has "protection is DEGRADED"'
broken 3 codex
check 'control: codex launcher, a binary that cannot start, open policy, no pack: the call is not blocked' \
  '[ "$status" -ne 2 ] && ! err_has "policy pack"'

# --- The launcher's pack check is the binary's, line for line ----------------------
fn_of() { awk '/^policy_packs_present\(\) \{$/ { p = 1 } p { print } p && /^\}$/ { exit }' "$1"; }
dirs_of() { grep -E '^AG_POLICY_ORG_DIR(_DARWIN)?=' "$1"; }
fn_of "$AG_TEST_CLI" >"$CASE/fn-bin"
fn_of "$LAUNCHER" >"$CASE/fn-launch"
check 'the launcher and the binary define the same pack check' \
  '[ -s "$CASE/fn-bin" ] && cmp -s "$CASE/fn-bin" "$CASE/fn-launch"'
check 'the launcher and the binary name the same organization directories' \
  '[ "$(dirs_of "$AG_TEST_CLI" | wc -l | tr -d " ")" = 2 ] && [ "$(dirs_of "$AG_TEST_CLI")" = "$(dirs_of "$LAUNCHER")" ]'
# Control: the check without its look at the directory above.
sed 's/\[ -x "\$ag_pp_up" \] || return 0/:/' "$CASE/fn-bin" >"$CASE/fn-flat"
E="$CASE/eq"
# present FILE: the answer of the check in FILE for the fixture under E.
present() {
  (
    AG_POLICY_ORG_DIR_DARWIN="$E/org-a/policies" AG_POLICY_ORG_DIR="$E/org-b/policies" HOME=$EQ_HOME
    . "$1"
    if policy_packs_present; then echo yes; else echo no; fi
  )
}
flat_misses=0
# eq_case NAME WANT SETUP: SETUP runs in a fresh fixture, then both checks answer.
eq_case() {
  chmod -R u+rwx "$E" 2>/dev/null
  rm -rf "$E"
  mkdir -p "$E/home" "$E/org-a" "$E/org-b"
  EQ_HOME="$E/home"
  EQ_P="$E/home/.config/agent-guard/policies"
  eval "$3"
  eq_want=$2
  eq_bin=$(present "$CASE/fn-bin")
  eq_launch=$(present "$CASE/fn-launch")
  [ "$(present "$CASE/fn-flat")" = "$2" ] || flat_misses=$((flat_misses + 1))
  chmod -R u+rwx "$E" 2>/dev/null
  check "same answer ($2): $1" '[ "$eq_bin" = "$eq_want" ] && [ "$eq_launch" = "$eq_want" ]'
}
eq_case 'nothing installed' no ':'
eq_case 'a personal *.json' yes 'mkdir -p "$EQ_P" && : >"$EQ_P/x.json"'
eq_case 'an organization *.json' yes 'mkdir -p "$E/org-b/policies" && : >"$E/org-b/policies/x.json"'
eq_case 'only other names' no 'mkdir -p "$EQ_P" && : >"$EQ_P/README.md"'
eq_case 'a name that starts with a dot' no 'mkdir -p "$EQ_P" && : >"$EQ_P/.x.json"'
eq_case 'a dangling *.json link' yes 'mkdir -p "$EQ_P" && ln -s "$E/nowhere" "$EQ_P/x.json"'
eq_case 'a policy path that is a file' yes 'mkdir -p "${EQ_P%/*}" && : >"$EQ_P"'
eq_case 'a policy directory that cannot be listed' yes 'mkdir -p "$EQ_P" && chmod 000 "$EQ_P"'
eq_case 'a personal directory above that cannot be searched' yes 'mkdir -p "$EQ_P" && chmod 000 "${EQ_P%/*}"'
eq_case 'an organization directory above that cannot be searched' yes 'mkdir -p "$E/org-a/policies" && chmod 000 "$E/org-a"'
eq_case 'an empty HOME is not read' no 'mkdir -p "$EQ_P" && : >"$EQ_P/x.json" && EQ_HOME='
eq_case 'a HOME that does not exist' no 'EQ_HOME="$E/gone"'
check 'control: a check that does not look above the directory misses both unsearchable cases' '[ "$flat_misses" -eq 2 ]'

# --- A HOME that is not an absolute path still ends the pack check ----------------
# The walk to the nearest directory above once kept a relative name with no slash
# for ever. A relative HOME is read from the working directory, as elsewhere.
HOME_READ=$(call Read "{\"file_path\":\"$W/notes.txt\"}")
# odd_home HOME CMD...: one PreToolUse Read from WORK with that HOME; a call
# still running after 15 seconds is killed (status 137).
odd_home() {
  oh_home=$1
  shift
  printf '%s' "$HOME_READ" >"$CASE/in"
  (cd "$W" && exec env HOME="$oh_home" AGENT_GUARD_WARNING_DIR="$CASE/warn-home" "$@" <"$CASE/in") \
    >"$CASE/out" 2>"$CASE/err" &
  oh_pid=$!
  (
    oh_sleep=
    trap '[ -z "$oh_sleep" ] || kill "$oh_sleep" 2>/dev/null; exit 0' TERM
    sleep 15 &
    oh_sleep=$!
    wait "$oh_sleep" 2>/dev/null || exit 0
    kill -KILL "$oh_pid" 2>/dev/null
  ) </dev/null >/dev/null 2>&1 &
  oh_dog=$!
  wait "$oh_pid"
  status=$?
  kill -TERM "$oh_dog" 2>/dev/null
  wait "$oh_dog" 2>/dev/null
}
printf 'plain\n' >"$W/notes.txt"
clear_packs
for oh in nohome nohome/ nohome/sub nohome// . .. / ''; do
  odd_home "$oh" env AGENT_GUARD_HOOK_HOST=claude "$GUARD" hook-pre-tool
  check "HOME=[$oh], no pack: the binary answers and the call goes on" \
    '[ "$status" -eq 0 ] && ! err_has "policy pack"'
  odd_home "$oh" sh "$LAUNCHER" claude hook-pre-tool "$ROOT/plugins/agent-guard"
  check "HOME=[$oh], no pack: the launcher answers and the call goes on" \
    '[ "$status" -eq 0 ] && ! err_has "policy pack"'
done
mkdir -p "$W/rel/.config/agent-guard/policies"
printf '%s\n' '{"id":"noread","version":1,"rules":[{"id":"no-read","events":["PreToolUse"],"when":{"tool_name":"^Read$"},"effect":"deny"}]}' \
  >"$W/rel/.config/agent-guard/policies/noread.json"
chmod 600 "$W/rel/.config/agent-guard/policies/noread.json"
odd_home rel env AGENT_GUARD_HOOK_HOST=claude "$GUARD" hook-pre-tool
check 'HOME=[rel], a pack under the working directory: its deny applies' \
  '[ "$status" -eq 2 ] && err_has "policy pack noread rule no-read (personal layer)"'
rm -rf "$W/rel"
# With an organization pack the check also walks the missing personal directory.
org_pack noread.json '{"id":"org-noread","version":1,"rules":[{"id":"no-read","events":["PreToolUse"],"when":{"tool_name":"^Read$"},"effect":"deny"}]}'
odd_home nohome env AGENT_GUARD_HOOK_HOST=claude "$CASE/plugin-own/bin/agent-guard" hook-pre-tool
check 'HOME=[nohome], an organization pack: its deny applies' \
  '[ "$status" -eq 2 ] && err_has "policy pack org-noread rule no-read (organization layer)"'
clear_packs

printf '# passed: %s, failed: %s\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
