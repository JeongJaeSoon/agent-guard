#!/usr/bin/env sh
# AGENT_GUARD_WRITE_SECRET_MODE=suggest: a Claude Code Write, Edit, MultiEdit
# or NotebookEdit call that the secret scan blocks still blocks, and the
# block shows the model the new text with each found value replaced by
# AGENT_GUARD_REDACTED, to send again; a systemMessage tells the user. Off
# (the default) blocks as before. Codex, an unknown or old Claude Code
# version and apply_patch block as before. A value the edit replaces or the
# file already holds, a value glued to more word characters, anything the
# scan still finds in the redacted text, too many values and too much text
# block with no redacted text. The text shown is scanned again here, as
# ground truth.
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
GUARD_BIN=${AGENT_GUARD_TEST_BIN:-"$ROOT/plugins/agent-guard/bin/agent-guard"}
MOCK_GITLEAKS="$ROOT/tests/fixtures/mock-gitleaks"
CASE=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-write-suggest.XXXXXX") || exit 1
[ -n "$CASE" ] && [ -d "$CASE" ] || exit 1
CASE=$(CDPATH= cd -- "$CASE" && pwd -P) || exit 1
trap 'rm -rf "$CASE"' 0
trap 'exit 1' HUP INT TERM PIPE
unset AI_AGENT CLAUDE_CODE_ENTRYPOINT AGENT_GUARD_INFRA_FAILURE_MODE AGENT_GUARD_LOG_MODE AGENT_GUARD_SCAN_CACHE \
  AGENT_GUARD_SESSION_ID XDG_CONFIG_HOME XDG_STATE_HOME AGENT_GUARD_GITLEAKS_HELPER AGENT_GUARD_OUTPUT_REDACT \
  AGENT_GUARD_PII_HOOK_MODE AGENT_GUARD_WRITE_SECRET_MODE AGENT_GUARD_GITLEAKS_BIN
export HOME="$CASE/home"
# The scanner is found on PATH, so a call without the settings shim uses it too.
mkdir -p "$CASE/bin" "$HOME"
cp "$MOCK_GITLEAKS" "$CASE/bin/gitleaks" && chmod +x "$CASE/bin/gitleaks" || exit 1
PATH="$CASE/bin:$PATH"
export AG_TEST_CLI="$GUARD_BIN" AG_TEST_HOME_ROOT="$CASE"
GUARD="$ROOT/tests/helpers/agent-guard-personal"
AGENT=claude-code_2-1-337_harness
pass=0; fail=0
ok() { pass=$((pass + 1)); printf 'ok - %s\n' "$1"; }
bad() {
  fail=$((fail + 1))
  printf 'not ok - %s\n' "$1"
  sed 's/^/  stdout: /' "$CASE/out" 2>/dev/null | cut -c1-400
  sed 's/^/  stderr: /' "$CASE/err" 2>/dev/null | cut -c1-400
}
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

W="$CASE/work"
STATE="$HOME/.local/state/agent-guard"
PERSONAL="$HOME/.config/agent-guard/policies"
mkdir -p "$W"
n=0
# pre HOST JSON [VAR=VALUE...] runs one PreToolUse hook through the shim,
# which puts the looser settings into the personal settings file.
pre() {
  pre_host=$1 pre_json=$2
  shift 2
  n=$((n + 1))
  (
    cd "$W" || exit 99
    printf '%s' "$pre_json" | env AGENT_GUARD_HOOK_HOST="$pre_host" \
      AGENT_GUARD_WARNING_DIR="$CASE/warn-$n" "$@" "$GUARD" hook-pre-tool
  ) >"$CASE/out" 2>"$CASE/err"
  status=$?
}
sg() { pre claude "$1" AI_AGENT="$AGENT" AGENT_GUARD_WRITE_SECRET_MODE=suggest; }
# event TOOL INPUT prints a PreToolUse event.
event() {
  jq -nc --arg t "$1" --argjson i "$2" --arg d "$W" --arg s "suggest-$n" \
    '{hook_event_name:"PreToolUse", session_id:$s, cwd:$d, tool_name:$t, tool_input:$i}'
}
err_has() { grep -Fq -- "$1" "$CASE/err"; }
quiet() { [ ! -s "$CASE/out" ]; }
denied() { [ "$(jq -r '.hookSpecificOutput.permissionDecision' "$CASE/out" 2>/dev/null)" = deny ]; }
blocked() { [ "$status" -eq 2 ] && err_has "$1"; }
reason() { jq -r '.hookSpecificOutput.permissionDecisionReason' "$CASE/out" 2>/dev/null; }
sysmsg() { jq -r '.systemMessage // empty' "$CASE/out" 2>/dev/null; }
# The JSON string after "$1: " on a line of the deny reason.
shown() { reason | sed -n "s/^$1: //p" | head -n 1; }
# No redacted text anywhere in the answer.
nothing_shown() { ! grep -Fq 'AGENT_GUARD_REDACTED' "$CASE/out" && ! grep -Fq 'AGENT_GUARD_REDACTED' "$CASE/err"; }
no_marker() { ! grep -Fq -- "$S" "$CASE/out" && ! grep -Fq -- "$S" "$CASE/err"; }
# Field $2 of input $1 as a JSON string with every marker replaced, as the
# block should show it.
redacted() { printf '%s' "$1" | jq -c --arg s "$S" "$2"' | split($s) | join("AGENT_GUARD_REDACTED")'; }
# Ground truth: text sent again, written to a file and scanned by the CLI's
# own path scan, holds no finding and no marker. The same scan of the
# original text must find one (control).
clean_text() {
  rm -rf "$CASE/gt" && mkdir -p "$CASE/gt" || return 1
  printf '%s' "$1" >"$CASE/gt/written" || return 1
  [ -s "$CASE/gt/written" ] && ! grep -Fq -- "$S" "$CASE/gt/written" || return 1
  "$GUARD_BIN" scan-path "$CASE/gt" >/dev/null 2>&1
}
found_text() {
  rm -rf "$CASE/gt" && mkdir -p "$CASE/gt" || return 1
  printf '%s' "$1" >"$CASE/gt/written" || return 1
  "$GUARD_BIN" scan-path "$CASE/gt" >/dev/null 2>&1
  [ "$?" -eq 1 ]
}
HEAD='agent-guard: proposed Write contains secret-like values and was not run. To write it without them, send the same call again with these fields as JSON strings, where 2 found value(s) are AGENT_GUARD_REDACTED, and every other field unchanged. Do not write the real value another way; read it from the environment at run time or ask the user.'
SYS='agent-guard: blocked the Write to config.js: 2 secret-like value(s) found. The model was shown the text with them replaced by AGENT_GUARD_REDACTED to send again.'

S=AGENT_GUARD_TEST_SECRET
# Only what the scan found is replaced: the word after Bearer, which output
# masking would hide, stays.
WRITE_IN=$(jq -nc --arg f "$W/config.js" --arg s "$S" '{file_path:$f, content:("const key = \"" + $s + "\";\nconst other = \"" + $s + "\";\n// sent as Bearer credentials-from-env\n")}')
WRITE=$(event Write "$WRITE_IN")
WRITE_TEXT=$(printf '%s' "$WRITE_IN" | jq -r .content)

# --- Off equals today -----------------------------------------------------------
pre claude "$WRITE" AI_AGENT="$AGENT"
check 'off: the Write blocks with the deny JSON and no redacted text' \
  'blocked "proposed Write contains secret-like values" && denied && nothing_shown && [ -z "$(sysmsg)" ]'
pre claude "$WRITE" AI_AGENT="$AGENT" AGENT_GUARD_WRITE_SECRET_MODE=block
check 'block: the same' 'blocked "proposed Write contains secret-like values" && denied && nothing_shown'
# It protects no less than block, so the environment alone may turn it on.
rm -f "$HOME/.config/agent-guard/settings"
(
  cd "$W" || exit 99
  printf '%s' "$WRITE" | env AGENT_GUARD_HOOK_HOST=claude AI_AGENT="$AGENT" \
    AGENT_GUARD_WARNING_DIR="$CASE/warn-env" AGENT_GUARD_WRITE_SECRET_MODE=suggest \
    "$GUARD_BIN" hook-pre-tool
) >"$CASE/out" 2>"$CASE/err"
status=$?
check 'suggest from the environment alone is taken' '[ "$status" -eq 2 ] && denied && [ -n "$(shown content)" ]'

# --- The block shows the redacted text --------------------------------------------
check 'control: the original Write text is found by the ground-truth scan' 'found_text "$WRITE_TEXT"'
sg "$WRITE"
check 'Write: blocks with one deny JSON object' \
  '[ "$status" -eq 2 ] && denied && [ "$(jq -s length "$CASE/out")" = 1 ]'
check 'Write: the reason tells the model what to send again' '[ "$(reason | head -n 1)" = "$HEAD" ]'
check 'Write: the reason shows the content with each found value replaced' \
  '[ "$(shown content)" = "$(redacted "$WRITE_IN" .content)" ]'
check 'Write: the user is told' '[ "$(sysmsg)" = "$SYS" ]'
check 'Write: no found value is in the answer' 'no_marker'
SHOWN=$(shown content | jq -r .)
check 'Write: the text shown holds no secret (ground-truth scan)' 'clean_text "$SHOWN"'
check 'Write: only what the scan found is replaced' 'printf "%s" "$SHOWN" | grep -Fq "Bearer credentials-from-env"'
RESENT=$(printf '%s' "$WRITE_IN" | jq -c --argjson c "$(shown content)" '.content = $c')
sg "$(event Write "$RESENT")"
check 'Write: the call sent again with the shown content passes with no answer' '[ "$status" -eq 0 ] && quiet'
sg "$WRITE"
check 'audit: the call is recorded as an ordinary block' \
  'jq -se "any(.[]; .phase == \"finished\" and .outcome == \"blocked\" and .exit_code == 2)" "$STATE"/event-* >/dev/null'
check 'audit: no value reaches the state directory' '! grep -rFq -- "$S" "$STATE"'

EDIT_IN=$(jq -nc --arg f "$W/config.js" --arg s "$S" '{file_path:$f, old_string:"const key = 1;", new_string:("const key = \"" + $s + "\";"), replace_all:false}')
sg "$(event Edit "$EDIT_IN")"
check 'Edit: the reason shows new_string redacted' \
  'blocked "proposed Edit contains secret-like values and was not run" && denied \
   && [ "$(shown new_string)" = "$(redacted "$EDIT_IN" .new_string)" ] && no_marker'
RESENT=$(printf '%s' "$EDIT_IN" | jq -c --argjson c "$(shown new_string)" '.new_string = $c')
sg "$(event Edit "$RESENT")"
check 'Edit: sent again, it passes' '[ "$status" -eq 0 ] && quiet'

MULTI_IN=$(jq -nc --arg f "$W/config.js" --arg s "$S" '{file_path:$f, edits:[
  {old_string:"a = 1", new_string:"a = 2"},
  {old_string:"key = 1", new_string:("key = \"" + $s + "\""), replace_all:true}]}')
sg "$(event MultiEdit "$MULTI_IN")"
check 'MultiEdit: the reason shows every new_string by its index' \
  'blocked "was not run" && [ "$(shown "edits\\[0\\].new_string")" = "\"a = 2\"" ] \
   && [ "$(shown "edits\\[1\\].new_string")" = "\"key = \\\"AGENT_GUARD_REDACTED\\\"\"" ] && no_marker'

NB_IN=$(jq -nc --arg f "$W/n.ipynb" --arg s "$S" '{notebook_path:$f, cell_id:"c1", cell_type:"code", edit_mode:"replace", new_source:("token = \"" + $s + "\"")}')
sg "$(event NotebookEdit "$NB_IN")"
check 'NotebookEdit: the reason shows new_source redacted and the user is told the file name' \
  'blocked "was not run" && [ "$(shown new_source)" = "\"token = \\\"AGENT_GUARD_REDACTED\\\"\"" ] \
   && sysmsg | grep -Fq "NotebookEdit to n.ipynb: 1 secret-like value(s)" && no_marker'

sg "$(event Write "$(jq -nc --arg f "$W/config.js" '{file_path:$f, content:"const key = process.env.KEY;\n"}')")"
check 'a clean Write in suggest mode gets no answer' '[ "$status" -eq 0 ] && quiet'

# --- Data-loss guards: block with no redacted text -----------------------------------
KEPT_IN=$(jq -nc --arg f "$W/config.js" --arg s "$S" '{file_path:$f, old_string:("key = \"" + $s + "\""), new_string:("key = \"" + $s + "\" # rotated")}')
sg "$(event Edit "$KEPT_IN")"
check 'Edit: a value that old_string holds blocks with no redacted text' \
  'blocked "no redacted text: a found value is in the text the edit replaces" && denied && nothing_shown'
MKEPT_IN=$(jq -nc --arg f "$W/config.js" --arg s "$S" '{file_path:$f, edits:[
  {old_string:"a = 1", new_string:("a = \"" + $s + "\"")},
  {old_string:("b = \"" + $s + "\""), new_string:"b = 2"}]}')
sg "$(event MultiEdit "$MKEPT_IN")"
check 'MultiEdit: a value that any edit replaces blocks with no redacted text' \
  'blocked "no redacted text: a found value is in the text the edit replaces" && nothing_shown'
printf 'const old = "%s";\n' "$S" >"$W/held.js"
HELD_IN=$(jq -nc --arg f "$W/held.js" --arg s "$S" '{file_path:$f, content:("const key = \"" + $s + "\";\n")}')
sg "$(event Write "$HELD_IN")"
check 'Write: a value the file on disk already holds blocks with no redacted text' \
  'blocked "no redacted text: the file already holds a found value" && nothing_shown'
check 'the file on disk keeps its value' 'grep -Fq -- "$S" "$W/held.js"'
mkdir -p "$W/dir.js"
DIR_IN=$(jq -nc --arg f "$W/dir.js" --arg s "$S" '{file_path:$f, content:("k = \"" + $s + "\"")}')
sg "$(event Write "$DIR_IN")"
check 'a path that is not a regular file blocks with no redacted text' \
  'blocked "no redacted text: the file on disk could not be checked for the values" && nothing_shown'
REL_IN=$(jq -nc --arg s "$S" '{file_path:"config.js", content:("k = \"" + $s + "\"")}')
sg "$(event Write "$REL_IN")"
check 'a relative path blocks with no redacted text' \
  'blocked "no redacted text: the file path is not absolute" && nothing_shown'

# --- Partial detections ----------------------------------------------------------------
GLUED_IN=$(jq -nc --arg f "$W/config.js" --arg s "$S" '{file_path:$f, content:("k = \"" + $s + "abc\"")}')
sg "$(event Write "$GLUED_IN")"
check 'a found value glued to more word characters blocks with no redacted text' \
  'blocked "no redacted text: a found value is part of a longer word" && nothing_shown'
GLUEDB_IN=$(jq -nc --arg f "$W/config.js" --arg s "$S" '{file_path:$f, content:("k = \"x-" + $s + "\"")}')
sg "$(event Write "$GLUEDB_IN")"
check 'a found value with a word character before it blocks with no redacted text' \
  'blocked "no redacted text: a found value is part of a longer word" && nothing_shown'
# The stub reports the marker for a private key block too: replacing the
# marker leaves the key, which the scan of the redacted text still finds.
LEFT_IN=$(jq -nc --arg f "$W/config.js" --arg s "$S" '{file_path:$f, content:("k = \"" + $s + "\"\n-----BEGIN RSA PRIVATE KEY-----\n")}')
sg "$(event Write "$LEFT_IN")"
check 'a finding the replacement did not remove blocks with no redacted text' \
  'blocked "no redacted text: secret-like values remain after the replacement" && nothing_shown'

# --- Bounds: the mask effect's span limit, and the text a reason carries whole ----------
# lines N prints a Write input with N lines that each hold the marker.
lines() {
  jq -nc --arg f "$W/many.js" --arg s "$S" --argjson n "$1" \
    '{file_path:$f, content:([range($n) | "k\(.) = \"" + $s + "\""] | join("\n"))}'
}
sg "$(event Write "$(lines 256)")"
check 'control: 256 values are shown' 'blocked "where 256 found value(s) are" && [ -n "$(shown content)" ] && no_marker'
sg "$(event Write "$(lines 257)")"
check '257 values block with a short notice and no redacted text' \
  'blocked "no redacted text: more than 256 values to replace" && denied && nothing_shown && [ -z "$(sysmsg)" ]'
# pad N prints a Write input with one marker after N bytes of comment.
pad() {
  jq -nc --arg f "$W/big.js" --arg s "$S" --argjson n "$1" \
    '{file_path:$f, content:("// " + ("x" * $n) + "\nk = \"" + $s + "\"\n")}'
}
sg "$(event Write "$(pad 32600)")"
check 'control: text just under 32768 bytes is shown' 'blocked "was not run" && [ -n "$(shown content)" ]'
sg "$(event Write "$(pad 32800)")"
check 'text over 32768 bytes blocks with a short notice and no redacted text' \
  'blocked "no redacted text: the redacted text is over 32768 bytes" && denied && nothing_shown'

# --- Hosts and versions keep the block --------------------------------------------------
pre codex "$WRITE" AGENT_GUARD_WRITE_SECRET_MODE=suggest
check 'Codex: the Write blocks on stderr as before, with no redacted text' \
  'blocked "proposed Write contains secret-like values" && quiet && nothing_shown'
PATCH=$(jq -nc --arg s "$S" --arg d "$W" '{hook_event_name:"PreToolUse", cwd:$d, tool_name:"apply_patch",
  tool_input:{command:("*** Begin Patch\n*** Add File: a.txt\n+k = \"" + $s + "\"\n*** End Patch\n")}}')
pre codex "$PATCH" AGENT_GUARD_WRITE_SECRET_MODE=suggest
check 'Codex apply_patch: blocks as before' 'blocked "proposed apply_patch contains secret-like values" && quiet && nothing_shown'
pre claude "$WRITE" AGENT_GUARD_WRITE_SECRET_MODE=suggest
check 'Claude without a version signal: blocks on stderr with no redacted text' \
  'blocked "proposed Write contains secret-like values" && quiet && nothing_shown'
pre claude "$WRITE" AI_AGENT=claude-code_2-1-200_harness AGENT_GUARD_WRITE_SECRET_MODE=suggest
check 'Claude older than 2.1.214: blocks with no redacted text' \
  'blocked "proposed Write contains secret-like values" && nothing_shown'

# --- Policy packs run first, as for any block ------------------------------------------
mkdir -p "$PERSONAL"
chmod 700 "$HOME/.config" "$HOME/.config/agent-guard" "$PERSONAL"
printf '%s\n' '{"id":"w","version":1,"rules":[{"id":"no","events":["PreToolUse"],"when":{"tool_name":"^Write$"},"effect":"deny","message":"no writes"}]}' >"$PERSONAL/p.json"
chmod 600 "$PERSONAL/p.json"
sg "$WRITE"
check 'a pack deny still wins, with no redacted text' '[ "$status" -eq 2 ] && err_has "no writes" && nothing_shown'
printf '%s\n' '{"id":"w","version":1,"rules":[{"id":"confirm","events":["PreToolUse"],"when":{"tool_name":"^Write$"},"effect":"ask","message":"confirm writes"}]}' >"$PERSONAL/p.json"
sg "$WRITE"
check 'a pack ask does not turn the block into a question' \
  '[ "$status" -eq 2 ] && denied && [ "$(jq -s length "$CASE/out")" = 1 ] && [ -n "$(shown content)" ]'
rm -f "$PERSONAL/p.json"

# --- The placeholder itself ----------------------------------------------------
# Text sent again is read back and quoted in prompts: the assignment
# heuristic must leave exactly AGENT_GUARD_REDACTED alone and still catch a
# value that only contains it next to a real-looking token.
# heuristic LINE sets ph_prompt (the prompt guard status), ph_post (masked or
# kept by PostToolUse) and ph_exec (masked or kept by agent-guard exec).
heuristic() {
  (cd "$W" && printf '%s' "$1" | jq -Rsc '{hook_event_name:"UserPromptSubmit", session_id:"ph", prompt:.}' \
    | env AGENT_GUARD_HOOK_HOST=claude "$GUARD_BIN" hook-user-prompt) >/dev/null 2>&1
  ph_prompt=$?
  (cd "$W" && printf '%s' "$1" | jq -Rsc '{hook_event_name:"PostToolUse", session_id:"ph", tool_name:"Read", tool_input:{file_path:"x"}, tool_response:.}' \
    | env AGENT_GUARD_HOOK_HOST=claude "$GUARD_BIN" hook-post-tool) >"$CASE/out" 2>"$CASE/err"
  ph_post=kept
  [ -s "$CASE/out" ] && ph_post=masked
  ph_exec=kept
  [ "$(printf '%s' "$1" | "$GUARD_BIN" exec -- cat 2>/dev/null)" = "$1" ] || ph_exec=masked
}
P=AGENT_GUARD_REDACTED
for ph_line in "api_key = \"$P\"" "password: $P" "export SECRET_KEY=$P" "const key = \"$P\";"; do
  heuristic "$ph_line"
  check "the placeholder is left alone: $ph_line" \
    '[ "$ph_prompt" -eq 0 ] && [ "$ph_post" = kept ] && [ "$ph_exec" = kept ]'
done
PH_TOKEN=$(od -An -N12 -tx1 /dev/urandom | tr -d ' \n')
ph_n=0
for ph_value in "${P}_$PH_TOKEN" "${PH_TOKEN}_$P" "$P$PH_TOKEN" "$PH_TOKEN$P" "$PH_TOKEN"; do
  ph_n=$((ph_n + 1))
  heuristic "api_key = \"$ph_value\""
  check "a value that only contains the placeholder is still caught ($ph_n of 5; 5 is the bare token)" \
    '[ "$ph_prompt" -eq 2 ] && [ "$ph_post" = masked ] && [ "$ph_exec" = masked ]'
done

printf '1..%s\n' "$((pass + fail))"
[ "$fail" -eq 0 ]
