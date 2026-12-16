#!/usr/bin/env sh
# Policy pack mask rules (#744): a PostToolUse rule with "effect": "mask" and
# a "match" regex hides the text it matches in the tool output the model
# sees, on Claude (updatedToolOutput in the tool's shape) and Codex (block
# and a masked copy). The built-in passes run first and a pack only adds to
# what they hid; fields the host checks keep their values; too many spans
# mask every string; a rule that cannot run never passes the output through;
# count mode and the audit record hold counts only.
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
GUARD=${AGENT_GUARD_TEST_BIN:-"$ROOT/plugins/agent-guard/bin/agent-guard"}
MOCK_GITLEAKS="$ROOT/tests/fixtures/mock-gitleaks"
CASE=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-pack-mask.XXXXXX") || exit 1
[ -n "$CASE" ] && [ -d "$CASE" ] || exit 1
CASE=$(CDPATH= cd -- "$CASE" && pwd -P) || exit 1
trap 'rm -rf "$CASE"' 0
trap 'exit 1' HUP INT TERM PIPE
unset AI_AGENT CLAUDE_CODE_ENTRYPOINT AGENT_GUARD_INFRA_FAILURE_MODE AGENT_GUARD_LOG_MODE AGENT_GUARD_SCAN_CACHE \
  AGENT_GUARD_SESSION_ID XDG_CONFIG_HOME XDG_STATE_HOME AGENT_GUARD_GITLEAKS_HELPER AGENT_GUARD_OUTPUT_REDACT \
  AGENT_GUARD_PII_HOOK_MODE
export HOME="$CASE/home"
export AGENT_GUARD_GITLEAKS_BIN="$MOCK_GITLEAKS"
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
AUDIT="$HOME/.local/state/agent-guard/policy-audit.jsonl"
mkdir -p "$W" "$PERSONAL"
chmod 700 "$HOME" "$HOME/.config" "$HOME/.config/agent-guard" "$PERSONAL"
pack() { printf '%s\n' "$1" >"$PERSONAL/p.json"; chmod 600 "$PERSONAL/p.json"; }
clear_packs() { rm -f "$PERSONAL"/*; }
n=0
# hook HOST SUB JSON [VAR=VALUE...] runs one hook with its own warning
# directory, so every case gets its own once-per-session markers.
hook() {
  hook_host=$1 hook_sub=$2 hook_json=$3
  shift 3
  n=$((n + 1))
  (
    cd "$W" || exit 99
    printf '%s' "$hook_json" | env AGENT_GUARD_HOOK_HOST="$hook_host" \
      AGENT_GUARD_WARNING_DIR="$CASE/warn-$n" "$@" "$GUARD" "$hook_sub"
  ) >"$CASE/out" 2>"$CASE/err"
  status=$?
}
post() { post_host=$1 post_json=$2; shift 2; hook "$post_host" hook-post-tool "$post_json" "$@"; }
# event TOOL RESPONSE [INPUT [EXTRA]] prints a PostToolUse event.
event() {
  ev_input=${3:-} ev_extra=${4:-}
  jq -nc --arg t "$1" --argjson r "$2" --argjson i "${ev_input:-null}" --arg d "$W" --argjson extra "${ev_extra:-null}" \
    '{hook_event_name:"PostToolUse", session_id:"pack-mask", cwd:$d, tool_name:$t, tool_input:($i // {}),
      tool_response:$r} + ($extra // {})'
}
bash_out() { jq -nc --arg o "$1" '{stdout:$o, stderr:"", interrupted:false, isImage:false}'; }
replaced() { jq -c '.hookSpecificOutput.updatedToolOutput' "$CASE/out"; }
quiet() { [ ! -s "$CASE/out" ]; }
err_has() { grep -Fq -- "$1" "$CASE/err"; }
out_has() { grep -Fq -- "$1" "$CASE/out"; }
# The mask records of the audit file, with the fields these checks compare.
audit_rows() {
  [ -f "$AUDIT" ] && jq -c 'select(.effect == "mask")
    | {pack, rule, tool, effect, mode, masked, whole_output, decision}' "$AUDIT"
}
audit_clean() { ! grep -q 'CUST-\|123456' "$AUDIT"; }

S=AGENT_GUARD_TEST_SECRET
CUST='{"id":"m","version":1,"rules":[{"id":"cust","events":["PostToolUse"],"when":{"tool_name":"^Bash$"},"effect":"mask","match":"CUST-[0-9]{6}"}]}'
REPORT=$(event Bash "$(bash_out "customer CUST-123456 paid
ok CUST-000001
")" '{"command":"./report"}')

# --- Both hosts ---------------------------------------------------------------
pack "$CUST"
post claude "$REPORT"
check 'claude: the matches become [REDACTED] inside the Bash output shape' \
  '[ "$status" -eq 0 ] && [ "$(replaced)" = "$(bash_out "customer [REDACTED] paid
ok [REDACTED]
")" ] && err_has "masked text that policy pack rules name in Bash output"'
post codex "$REPORT"
check 'codex: the original output is blocked and the masked copy is the context' \
  '[ "$status" -eq 0 ] && jq -e ".decision == \"block\" and (.hookSpecificOutput.additionalContext
     | contains(\"customer [REDACTED] paid\") and contains(\"ok [REDACTED]\"))" "$CASE/out" >/dev/null &&
   ! out_has CUST-'
hook claude hook-pre-tool "$(jq -nc --arg d "$W" '{tool_name:"Bash",tool_input:{command:"ls"},cwd:$d}')"
check 'a mask rule does not touch PreToolUse' '[ "$status" -eq 0 ] && quiet'
post claude "$(event Read "$(jq -nc --arg p "$W/a.txt" '{type:"text",file:{filePath:$p,content:"CUST-123456\n",numLines:1,startLine:1,totalLines:1}}')" \
  "$(jq -nc --arg p "$W/a.txt" '{file_path:$p}')")"
check 'a tool the rule does not name keeps its output' '[ "$status" -eq 0 ] && quiet'
pack '{"id":"w","version":1,"rules":[{"id":"warn-fetch","events":["PreToolUse"],"when":{"tool_name":"^WebFetch$"},"effect":"warn"}]}'
post claude "$REPORT"
check 'a pack without a mask rule leaves the output as it was' '[ "$status" -eq 0 ] && quiet'
clear_packs
post claude "$REPORT"
check 'no pack: the output is unchanged' '[ "$status" -eq 0 ] && quiet'

# --- The built-in passes run first and are never undone -----------------------
# overlap TEXT REGEX: the output with the pack must be the output without
# it with REGEX applied to every string afterwards, and must not hold the
# planted value or any part of it the built-in pass hid.
SECRET_OUT=$(event Bash "$(bash_out "auth id=$S end
")" '{"command":"./login"}')
clear_packs
post claude "$SECRET_OUT"
BASELINE=$(replaced)
check 'control: the built-in pass alone hides the planted value' \
  '[ "$status" -eq 0 ] && printf "%s" "$BASELINE" | jq -e ".stdout == \"auth id=[REDACTED] end\n\"" >/dev/null'
for re in 'id=AGENT_GUARD_TEST' 'auth id=AGENT_GUARD_TEST_SEC' 'id=\\S+' 'REDACTED' '_SECRET|auth'; do
  pack "{\"id\":\"m\",\"version\":1,\"rules\":[{\"id\":\"o\",\"events\":[\"PostToolUse\"],\"when\":{\"tool_name\":\"^Bash$\"},\"effect\":\"mask\",\"match\":\"$re\"}]}"
  post claude "$SECRET_OUT"
  want=$(printf '%s' "$BASELINE" | jq -c --arg re "$(printf '%s' "\"$re\"" | jq -r .)" \
    'walk(if type == "string" then gsub($re; "[REDACTED]") else . end)')
  check "a pack regex ($re) only adds to what the built-in pass hid" \
    '[ "$status" -eq 0 ] && [ "$(replaced)" = "$want" ] && ! out_has "$S" && ! out_has _SECRET && ! out_has TEST_SEC'
done
# Without the order a literal rewrite would take the longer pack match first
# and leave the tail of the value: this is the leak the order prevents.
check 'control: a longest-first literal rewrite of both leaves part of the value' \
  '[ "$(printf "%s" "auth id=$S end" | jq -Rr --arg p "auth id=AGENT_GUARD_TEST_SEC" --arg s "$S" "split(\$p) | join(\"[REDACTED]\") | split(\$s) | join(\"[REDACTED]\")")" = "[REDACTED]RET end" ]'
pack "{\"id\":\"m\",\"version\":1,\"rules\":[{\"id\":\"o\",\"events\":[\"PostToolUse\"],\"when\":{\"tool_name\":\"^Bash$\"},\"effect\":\"mask\",\"match\":\"CUST-[0-9]{6}\"}]}"
post codex "$SECRET_OUT"
check 'codex: the built-in pass still hides the value beside a pack' \
  '[ "$status" -eq 0 ] && out_has "auth id=[REDACTED] end" && ! out_has "$S"'
post claude "$SECRET_OUT" AGENT_GUARD_OUTPUT_REDACT=off
check 'control: with built-in masking off, a pack that matches nothing changes nothing' \
  '[ "$status" -eq 0 ] && quiet'
post claude "$REPORT" AGENT_GUARD_OUTPUT_REDACT=off
check 'the switch that turns built-in masking off does not turn off a pack' \
  '[ "$status" -eq 0 ] && [ "$(replaced | jq -r .stdout)" = "customer [REDACTED] paid
ok [REDACTED]" ]'

# --- Fields the host checks ------------------------------------------------------
pack '{"id":"m","version":1,"rules":[{"id":"f","events":["PostToolUse"],"when":{"tool_name":"."},"effect":"mask","match":"text|files_with_matches|CUST-[0-9]{6}"}]}'
READ_PATH="$W/CUST-123456.txt"
post claude "$(event Read "$(jq -nc --arg p "$READ_PATH" '{type:"text",file:{filePath:$p,content:"plain text CUST-123456\n",numLines:1,startLine:1,totalLines:1}}')" \
  "$(jq -nc --arg p "$READ_PATH" '{file_path:$p}')")"
check 'Read: type and filePath keep their values, the content is masked, the shape holds' \
  '[ "$status" -eq 0 ] && replaced | jq -e --arg p "$READ_PATH" ".type == \"text\" and .file.filePath == \$p
     and .file.content == \"plain [REDACTED] [REDACTED]\n\" and .file.numLines == 1" >/dev/null &&
   ! err_has "host may reject"'
# A checked field whose value no walk keeps: masking it would make Claude
# Code reject the replacement and pass the original, planted value and all.
post claude "$(event Read "$(jq -nc --arg p "$READ_PATH" --arg s "$S" '{type:"CUST-123456",file:{filePath:$p,content:("key " + $s + " CUST-123456\n"),numLines:1,startLine:1,totalLines:1}}')" \
  "$(jq -nc --arg p "$READ_PATH" '{file_path:$p}')")"
check 'Read: a checked field keeps a value the regex matches, so the built-in masking beside it stands' \
  '[ "$status" -eq 0 ] && replaced | jq -e ".type == \"CUST-123456\" and .file.content == \"key [REDACTED] [REDACTED]\n\"" >/dev/null &&
   ! out_has "$S" && ! err_has "host may reject"'
post codex "$(event Read "$(jq -nc --arg p "$READ_PATH" '{type:"CUST-123456",file:{filePath:$p,content:"x",numLines:1,startLine:1,totalLines:1}}')" \
  "$(jq -nc --arg p "$READ_PATH" '{file_path:$p}')")"
check 'codex checks no shape: the same field is masked there' \
  '[ "$status" -eq 0 ] && jq -e ".decision == \"block\"" "$CASE/out" >/dev/null && out_has "[REDACTED]" && ! out_has CUST-'
post claude "$(event Grep "$(jq -nc --arg p "$W/CUST-123456.txt" '{mode:"files_with_matches",filenames:[$p],numFiles:1}')" '{"pattern":"x"}')"
check 'Grep: mode keeps its value while a file name is masked' \
  '[ "$status" -eq 0 ] && replaced | jq -e ".mode == \"files_with_matches\" and (.filenames[0] | contains(\"CUST-\") | not)" >/dev/null &&
   ! err_has "host may reject"'
post claude "$(event mcp__example__lookup '{"type":"CUST-123456","note":"text"}')"
check 'an MCP tool has no checked shape: a type value is masked too' \
  '[ "$status" -eq 0 ] && [ "$(replaced)" = "{\"type\":\"[REDACTED]\",\"note\":\"[REDACTED]\"}" ]'
post claude "$(event mcp__example__lookup '"한글 CUST-123456 é"')"
check 'a string output, with characters outside ASCII around the match' \
  '[ "$status" -eq 0 ] && [ "$(replaced)" = "\"한글 [REDACTED] é\"" ]'
pack '{"id":"m","version":1,"rules":[
  {"id":"a","events":["PostToolUse"],"when":{"tool_name":"."},"effect":"mask","match":"CUST-[0-9]{3}"},
  {"id":"b","events":["PostToolUse"],"when":{"tool_name":"."},"effect":"mask","match":"[0-9]{6}"}]}'
post claude "$(event mcp__example__lookup '"x CUST-123456 y"')"
check 'overlapping matches of two rules become one span with nothing left between' \
  '[ "$status" -eq 0 ] && [ "$(replaced)" = "\"x [REDACTED] y\"" ]'
# Empty text is refused at load, but a word boundary matches only inside text.
pack '{"id":"m","version":1,"rules":[{"id":"z","events":["PostToolUse"],"when":{"tool_name":"."},"effect":"mask","match":"\\b"}]}'
post claude "$(event mcp__example__lookup '"x CUST-123456 y"')"
check 'a regex whose every match is empty masks nothing' '[ "$status" -eq 0 ] && quiet'

# --- Too much to mask ---------------------------------------------------------------
pack '{"id":"m","version":1,"rules":[{"id":"broad","events":["PostToolUse"],"when":{"tool_name":"^Bash$"},"effect":"mask","match":"[a-z]"}]}'
post claude "$(event Bash "$(jq -nc '{stdout:("a " * 300), stderr:"warn", interrupted:false, isImage:false}')")"
check 'more than 256 spans mask every string and keep the shape' \
  '[ "$status" -eq 0 ] && [ "$(replaced)" = "{\"stdout\":\"[REDACTED]\",\"stderr\":\"[REDACTED]\",\"interrupted\":false,\"isImage\":false}" ]'
pack '{"id":"m","version":1,"rules":[{"id":"long","events":["PostToolUse"],"when":{"tool_name":"^Bash$"},"effect":"mask","match":"x{1000,}"}]}'
post claude "$(event Bash "$(jq -nc '{stdout:("x" * 70000), stderr:"other text", interrupted:false, isImage:false}')")"
check 'more than 64 KiB of matched text masks every string' \
  '[ "$status" -eq 0 ] && [ "$(replaced | jq -r .stderr)" = "[REDACTED]" ] && [ "$(replaced | jq -r .stdout)" = "[REDACTED]" ]'
post claude "$(event Bash "$(jq -nc '{stdout:("x" * 2000), stderr:"other text", interrupted:false, isImage:false}')")"
check 'control: one span under both limits masks only itself' \
  '[ "$status" -eq 0 ] && [ "$(replaced | jq -r .stderr)" = "other text" ] && [ "$(replaced | jq -r .stdout)" = "[REDACTED]" ]'

# --- Count mode and the audit record ---------------------------------------------
rm -f "$AUDIT"
pack "$(printf '%s' "$CUST" | jq -c '.mode = "count"')"
post claude "$REPORT"
check 'count mode leaves the output as it was' '[ "$status" -eq 0 ] && quiet'
check 'count mode records how many spans the rule would mask, and no text' \
  '[ "$(audit_rows)" = "{\"pack\":\"m\",\"rule\":\"cust\",\"tool\":\"Bash\",\"effect\":\"mask\",\"mode\":\"count\",\"masked\":2,\"whole_output\":false,\"decision\":\"none\"}" ] && audit_clean'
rm -f "$AUDIT"
pack "$CUST"
post claude "$REPORT"
check 'an enforced rule records its count and the mask decision, and no text' \
  '[ "$(audit_rows)" = "{\"pack\":\"m\",\"rule\":\"cust\",\"tool\":\"Bash\",\"effect\":\"mask\",\"mode\":\"enforce\",\"masked\":2,\"whole_output\":false,\"decision\":\"mask\"}" ] && audit_clean'
rm -f "$AUDIT"
post claude "$(event Bash "$(bash_out "nothing here")")"
check 'a rule that matched nothing writes no record' '[ "$status" -eq 0 ] && quiet && [ -z "$(audit_rows)" ]'

# --- Unknown facts ----------------------------------------------------------------
UNKNOWN='{"id":"m","version":1,"rules":[{"id":"u","events":["PostToolUse"],"when":{"fact":"agent.type","eq":"planner"},"effect":"mask","match":"CUST-[0-9]{6}"}]}'
pack "$UNKNOWN"
post claude "$REPORT"
check 'a fact that cannot be read applies the mask' '[ "$status" -eq 0 ] && [ "$(replaced | jq -r .stdout | grep -c "\[REDACTED\]")" = 2 ]'
pack "$(printf '%s' "$UNKNOWN" | jq -c '.rules[0].on_unknown = "skip"')"
post claude "$REPORT"
check 'with on_unknown skip it does not' '[ "$status" -eq 0 ] && quiet'

# --- A pack that cannot be used, and a rule that cannot run ---------------------
withheld() {
  [ "$status" -eq 2 ] && ! out_has CUST- && [ "$(replaced | jq -r .stdout)" = "[REDACTED]" ]
}
for bad_rule in \
  'invalid:{"id":"r","events":["PostToolUse"],"when":{"tool_name":"."},"effect":"mask","match":"("}:rule r: match is not a valid regular expression' \
  'empty:{"id":"r","events":["PostToolUse"],"when":{"tool_name":"."},"effect":"mask","match":"x*"}:rule r: match must not match empty text' \
  'missing:{"id":"r","events":["PostToolUse"],"when":{"tool_name":"."},"effect":"mask"}:rule r: a mask rule needs match' \
  'pre:{"id":"r","events":["PreToolUse"],"when":{"tool_name":"."},"effect":"mask","match":"x"}:rule r: mask applies only to PostToolUse' \
  'deny-match:{"id":"r","events":["PreToolUse"],"when":{"tool_name":"."},"effect":"deny","match":"x"}:rule r: match belongs to mask' \
  'on-unknown:{"id":"r","events":["PostToolUse"],"when":{"tool_name":"."},"effect":"mask","match":"x","on_unknown":"deny"}:rule r: on_unknown of a mask rule must be mask or skip'; do
  name=${bad_rule%%:*}
  rest=${bad_rule#*:}
  reason=${rest##*\}:}
  pack "{\"id\":\"m\",\"version\":1,\"rules\":[${rest%:"$reason"}]}"
  post claude "$REPORT"
  check "$name: the pack is invalid, so the output is withheld and the reason named" \
    'withheld && err_has "personal pack p.json is not a valid policy pack: $reason"'
  hook claude hook-pre-tool "$(jq -nc --arg d "$W" '{tool_name:"Bash",tool_input:{command:"ls"},cwd:$d}')"
  check "$name: the same pack stops a PreToolUse call" '[ "$status" -eq 2 ] && err_has "$reason"'
done
long=$(awk 'BEGIN { while (n < 513) { printf "a"; n++ } }')
pack "{\"id\":\"m\",\"version\":1,\"rules\":[{\"id\":\"r\",\"events\":[\"PostToolUse\"],\"when\":{\"tool_name\":\".\"},\"effect\":\"mask\",\"match\":\"$long\"}]}"
post claude "$REPORT"
check 'a match over 512 characters is refused' 'withheld && err_has "match must be a regular expression of 1 to 512 characters"'
post claude "$REPORT" AGENT_GUARD_OUTPUT_REDACT=off
check 'the switch that turns built-in masking off does not let an invalid pack pass the output' 'withheld'
post codex "$REPORT"
check 'codex: an invalid pack blocks with the reason and prints nothing of the output' \
  '[ "$status" -eq 2 ] && ! out_has CUST- && err_has "is not a valid policy pack"'

# A jq that fails on the mask program alone.
mkdir -p "$CASE/badjq"
real_jq=$(command -v jq)
cat >"$CASE/badjq/jq" <<EOF
#!/bin/sh
for a do case \$a in *pm_merge*) exit 5 ;; esac; done
exec "$real_jq" "\$@"
EOF
chmod +x "$CASE/badjq/jq"
rm -f "$AUDIT"
pack "$CUST"
post_badjq() { hook claude hook-post-tool "$REPORT" PATH="$CASE/badjq:$PATH"; }
post_badjq
check 'a mask program that fails masks every string instead of passing the output' \
  '[ "$status" -eq 0 ] && [ "$(replaced | jq -r .stdout)" = "[REDACTED]" ] && ! out_has CUST-'
check 'and records that it could not count' \
  '[ "$(audit_rows)" = "{\"pack\":\"m\",\"rule\":\"cust\",\"tool\":\"Bash\",\"effect\":\"mask\",\"mode\":\"enforce\",\"masked\":null,\"whole_output\":true,\"decision\":\"mask\"}" ] && audit_clean'
pack "$(printf '%s' "$CUST" | jq -c '.mode = "count"')"
post_badjq
check 'a count rule whose program fails leaves the output as it was' '[ "$status" -eq 0 ] && quiet'

# --- Infrastructure failure under the open policy ---------------------------------
pack "$CUST"
hook claude hook-post-tool "$REPORT" AGENT_GUARD_GITLEAKS_BIN="$CASE/missing-gitleaks" AGENT_GUARD_INFRA_FAILURE_MODE=open
check 'open policy, scanner missing: a mask rule that applies withholds the output' \
  'withheld && err_has "the output could not be checked before the mask rules ran"'
hook claude hook-post-tool "$(event Read '{"type":"text","file":{"filePath":"x","content":"CUST-123456","numLines":1,"startLine":1,"totalLines":1}}')" \
  AGENT_GUARD_GITLEAKS_BIN="$CASE/missing-gitleaks" AGENT_GUARD_INFRA_FAILURE_MODE=open
check 'open policy, scanner missing: a call no mask rule covers continues' \
  '[ "$status" -eq 0 ] && ! out_has "[REDACTED]"'

# --- The launcher, when no binary can answer ---------------------------------------
# The binary is missing (gone) or cannot start (broken): under the open policy
# a PostToolUse call no longer passes while a pack is installed.
LAUNCHER="$ROOT/plugins/agent-guard/hooks/launch.sh"
mkdir -p "$CASE/gone/hooks" "$CASE/broken/hooks" "$CASE/broken/bin"
cp "$LAUNCHER" "$CASE/gone/hooks/launch.sh"
cp -R "$ROOT/plugins/agent-guard/bin/lib" "$CASE/broken/bin/lib"
cp "$LAUNCHER" "$CASE/broken/hooks/launch.sh"
printf '#!/nonexistent/agent-guard-sh\nVERSION=0.0.0\n' >"$CASE/broken/bin/agent-guard"
chmod 755 "$CASE/broken/bin/agent-guard"
launch() {
  n=$((n + 1))
  (cd "$W" && printf '%s' "$REPORT" | env AGENT_GUARD_INFRA_FAILURE_MODE=open \
    AGENT_GUARD_WARNING_DIR="$CASE/warn-$n" "$GUARD" --run sh "$CASE/$1/hooks/launch.sh" "$2" hook-post-tool "$CASE/$1") \
    >"$CASE/out" 2>"$CASE/err"
  status=$?
}
pack "$CUST"
for plugin in gone broken; do
  for host in claude codex; do
    launch "$plugin" "$host"
    check "$host launcher, $plugin binary, open policy, a pack installed: PostToolUse stops" \
      '[ "$status" -eq 2 ] && err_has "blocking because a policy pack is installed"'
  done
done
mkdir -p "$CASE/old/hooks"
sed 's/ || \[ "\$sub" = hook-post-tool \]//' "$LAUNCHER" >"$CASE/old/hooks/launch.sh"
launch old claude
check 'control: a launcher that watches PreToolUse alone lets the PostToolUse call pass' \
  '! cmp -s "$LAUNCHER" "$CASE/old/hooks/launch.sh" && [ "$status" -eq 0 ]'
clear_packs
launch gone claude
check 'control: launcher, no binary, open policy, no pack: PostToolUse goes on' \
  '[ "$status" -eq 0 ] && ! err_has "policy pack"'

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
