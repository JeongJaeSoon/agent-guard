#!/usr/bin/env sh
# AGENT_GUARD_WRITE_SECRET_MODE=rewrite: a Claude Code Write, Edit, MultiEdit
# or NotebookEdit call that the secret scan blocks is answered with the same
# call, each found value replaced by AGENT_GUARD_REDACTED, and no permission
# decision. Off (the default) blocks as before. Codex, an unknown or old
# Claude Code version and apply_patch block as before. A value the edit
# replaces or the file already holds, a value glued to more word characters,
# and anything the scan still finds after the rewrite block. The written text
# is scanned again here, as ground truth, and the audit record holds a count,
# never the value.
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
GUARD_BIN=${AGENT_GUARD_TEST_BIN:-"$ROOT/plugins/agent-guard/bin/agent-guard"}
MOCK_GITLEAKS="$ROOT/tests/fixtures/mock-gitleaks"
CASE=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-write-rewrite.XXXXXX") || exit 1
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
  sed 's/^/  stdout: /' "$CASE/out" 2>/dev/null
  sed 's/^/  stderr: /' "$CASE/err" 2>/dev/null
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
rw() { pre claude "$1" AI_AGENT="$AGENT" AGENT_GUARD_WRITE_SECRET_MODE=rewrite; }
# event TOOL INPUT prints a PreToolUse event.
event() {
  jq -nc --arg t "$1" --argjson i "$2" --arg d "$W" --arg s "rewrite-$n" \
    '{hook_event_name:"PreToolUse", session_id:$s, cwd:$d, tool_name:$t, tool_input:$i}'
}
updated() { jq -cS '.hookSpecificOutput.updatedInput' "$CASE/out"; }
# The input with every marker replaced, as the rewrite should send it.
expected() { printf '%s' "$1" | jq -cS --arg s "$S" '(.. | strings) |= (split($s) | join("AGENT_GUARD_REDACTED"))'; }
err_has() { grep -Fq -- "$1" "$CASE/err"; }
out_has() { grep -Fq -- "$1" "$CASE/out"; }
quiet() { [ ! -s "$CASE/out" ]; }
denied() { [ "$(jq -r '.hookSpecificOutput.permissionDecision' "$CASE/out" 2>/dev/null)" = deny ]; }
blocked() { [ "$status" -eq 2 ] && ! out_has updatedInput && err_has "$1"; }
# Ground truth: every string the hook lets through, written to a file and
# scanned by the CLI's own path scan, holds no finding and no marker. The
# same scan of the original text must find one (control).
written_clean() {
  rm -rf "$CASE/gt" && mkdir -p "$CASE/gt" || return 1
  jq -r '[.hookSpecificOutput.updatedInput | .. | strings] | join("\n")' "$CASE/out" >"$CASE/gt/written" || return 1
  [ -s "$CASE/gt/written" ] && ! grep -Fq -- "$S" "$CASE/gt/written" || return 1
  "$GUARD_BIN" scan-path "$CASE/gt" >/dev/null 2>&1
}
original_found() {
  rm -rf "$CASE/gt" && mkdir -p "$CASE/gt" || return 1
  printf '%s' "$1" | jq -r '[.. | strings] | join("\n")' >"$CASE/gt/written" || return 1
  "$GUARD_BIN" scan-path "$CASE/gt" >/dev/null 2>&1
  [ "$?" -eq 1 ]
}
no_decision() { [ "$(jq -r '.hookSpecificOutput | has("permissionDecision")' "$CASE/out")" = false ]; }
SYS='agent-guard: replaced 1 secret-like value in the write to config.js with AGENT_GUARD_REDACTED; the file does not contain the real value.'
CTX='agent-guard rewrote this call: secret-like values were replaced with AGENT_GUARD_REDACTED, so the file does not hold the real value. Do not write the real value another way; read it from the environment at run time or ask the user.'
messages() {
  [ "$(jq -r .systemMessage "$CASE/out")" = "$1" ] \
    && [ "$(jq -r .hookSpecificOutput.additionalContext "$CASE/out")" = "$2" ]
}

S=AGENT_GUARD_TEST_SECRET
# Only what the scan found is replaced: the word after Bearer, which output
# masking would hide, stays.
WRITE_IN=$(jq -nc --arg f "$W/config.js" --arg s "$S" '{file_path:$f, content:("const key = \"" + $s + "\";\nconst other = \"" + $s + "\";\n// sent as Bearer credentials-from-env\n")}')
WRITE=$(event Write "$WRITE_IN")

# --- Off equals today -----------------------------------------------------------
pre claude "$WRITE" AI_AGENT="$AGENT"
check 'off: the Write blocks with the deny JSON and no changed input' \
  'blocked "proposed Write contains secret-like values" && denied'
pre claude "$WRITE" AI_AGENT="$AGENT" AGENT_GUARD_WRITE_SECRET_MODE=block
check 'block: the same' 'blocked "proposed Write contains secret-like values" && denied'
# An environment value may only tighten: rewrite there is ignored.
rm -f "$HOME/.config/agent-guard/settings"
(
  cd "$W" || exit 99
  printf '%s' "$WRITE" | env AGENT_GUARD_HOOK_HOST=claude AI_AGENT="$AGENT" \
    AGENT_GUARD_WARNING_DIR="$CASE/warn-env" AGENT_GUARD_WRITE_SECRET_MODE=rewrite \
    "$GUARD_BIN" hook-pre-tool
) >"$CASE/out" 2>"$CASE/err"
status=$?
check 'rewrite from the environment alone is ignored and the Write blocks' \
  'blocked "proposed Write contains secret-like values" && denied'

# --- Rewritten calls -------------------------------------------------------------
check 'control: the original Write text is found by the ground-truth scan' 'original_found "$WRITE_IN"'
rw "$WRITE"
check 'Write: the content is rewritten in the whole input, with both messages and no permission decision' \
  '[ "$status" -eq 0 ] && [ "$(updated)" = "$(expected "$WRITE_IN")" ] && no_decision && messages "$SYS" "$CTX"'
check 'Write: the text that would be written holds no secret' 'written_clean'
check 'Write: the response is one JSON object' '[ "$(jq -s length "$CASE/out")" = 1 ]'
check 'audit: the call is recorded as a rewrite of 1 value' \
  'jq -se "any(.[]; .phase == \"finished\" and .outcome == \"rewrite\" and .count == 1 and .exit_code == 0)" "$STATE"/event-* >/dev/null'
check 'audit: no value reaches the state directory' '! grep -rFq -- "$S" "$STATE"'
"$GUARD_BIN" logs export >"$CASE/out" 2>"$CASE/err"
check 'audit: the export keeps the count' \
  'jq -se "any(.[]; .outcome == \"rewrite\" and .count == 1)" "$CASE/out" >/dev/null && ! grep -Fq -- "$S" "$CASE/out"'

EDIT_IN=$(jq -nc --arg f "$W/config.js" --arg s "$S" '{file_path:$f, old_string:"const key = 1;", new_string:("const key = \"" + $s + "\";"), replace_all:false}')
rw "$(event Edit "$EDIT_IN")"
check 'Edit: new_string is rewritten and old_string and replace_all are kept' \
  '[ "$status" -eq 0 ] && [ "$(updated)" = "$(expected "$EDIT_IN")" ] && no_decision && messages "$SYS" "$CTX"'
check 'Edit: the text that would be written holds no secret' 'written_clean'

MULTI_IN=$(jq -nc --arg f "$W/config.js" --arg s "$S" '{file_path:$f, edits:[
  {old_string:"a = 1", new_string:"a = 2"},
  {old_string:"key = 1", new_string:("key = \"" + $s + "\""), replace_all:true}]}')
rw "$(event MultiEdit "$MULTI_IN")"
check 'MultiEdit: only the new_string with the value changes; every other field is kept' \
  '[ "$status" -eq 0 ] && [ "$(updated)" = "$(expected "$MULTI_IN")" ] && no_decision && messages "$SYS" "$CTX"'
check 'MultiEdit: the text that would be written holds no secret' 'written_clean'

NB_IN=$(jq -nc --arg f "$W/n.ipynb" --arg s "$S" '{notebook_path:$f, cell_id:"c1", cell_type:"code", edit_mode:"replace", new_source:("token = \"" + $s + "\"")}')
rw "$(event NotebookEdit "$NB_IN")"
check 'NotebookEdit: new_source is rewritten and the cell fields are kept' \
  '[ "$status" -eq 0 ] && [ "$(updated)" = "$(expected "$NB_IN")" ] && no_decision \
   && messages "$(printf "%s" "$SYS" | sed "s/config.js/n.ipynb/")" "$CTX"'
check 'NotebookEdit: the text that would be written holds no secret' 'written_clean'

rw "$(event Write "$(jq -nc --arg f "$W/config.js" '{file_path:$f, content:"const key = process.env.KEY;\n"}')")"
check 'a clean Write in rewrite mode gets no response' '[ "$status" -eq 0 ] && quiet'

# --- Data-loss guards -------------------------------------------------------------
KEPT_IN=$(jq -nc --arg f "$W/config.js" --arg s "$S" '{file_path:$f, old_string:("key = \"" + $s + "\""), new_string:("key = \"" + $s + "\" # rotated")}')
rw "$(event Edit "$KEPT_IN")"
check 'Edit: a value that old_string holds blocks instead of being replaced' \
  'blocked "not rewritten: a found value is in the text the edit replaces" && denied'
MKEPT_IN=$(jq -nc --arg f "$W/config.js" --arg s "$S" '{file_path:$f, edits:[
  {old_string:"a = 1", new_string:("a = \"" + $s + "\"")},
  {old_string:("b = \"" + $s + "\""), new_string:"b = 2"}]}')
rw "$(event MultiEdit "$MKEPT_IN")"
check 'MultiEdit: a value that any edit replaces blocks' \
  'blocked "not rewritten: a found value is in the text the edit replaces"'
printf 'const old = "%s";\n' "$S" >"$W/held.js"
HELD_IN=$(jq -nc --arg f "$W/held.js" --arg s "$S" '{file_path:$f, content:("const key = \"" + $s + "\";\n")}')
rw "$(event Write "$HELD_IN")"
check 'Write: a value the file on disk already holds blocks' \
  'blocked "not rewritten: the file already holds a found value"'
check 'the file on disk keeps its value' 'grep -Fq -- "$S" "$W/held.js"'
mkdir -p "$W/dir.js"
DIR_IN=$(jq -nc --arg f "$W/dir.js" --arg s "$S" '{file_path:$f, content:("k = \"" + $s + "\"")}')
rw "$(event Write "$DIR_IN")"
check 'a path that is not a regular file blocks' \
  'blocked "not rewritten: the file on disk could not be checked for the values"'
REL_IN=$(jq -nc --arg s "$S" '{file_path:"config.js", content:("k = \"" + $s + "\"")}')
rw "$(event Write "$REL_IN")"
check 'a relative path blocks' 'blocked "not rewritten: the file path is not absolute"'

# --- Partial detections -------------------------------------------------------------
GLUED_IN=$(jq -nc --arg f "$W/config.js" --arg s "$S" '{file_path:$f, content:("k = \"" + $s + "abc\"")}')
rw "$(event Write "$GLUED_IN")"
check 'a found value glued to more word characters blocks' \
  'blocked "not rewritten: a found value is part of a longer word"'
GLUEDB_IN=$(jq -nc --arg f "$W/config.js" --arg s "$S" '{file_path:$f, content:("k = \"x-" + $s + "\"")}')
rw "$(event Write "$GLUEDB_IN")"
check 'a found value with a word character before it blocks' \
  'blocked "not rewritten: a found value is part of a longer word"'
# The stub reports the marker for a private key block too: replacing the
# marker leaves the key, which the scan of the rewritten text still finds.
LEFT_IN=$(jq -nc --arg f "$W/config.js" --arg s "$S" '{file_path:$f, content:("k = \"" + $s + "\"\n-----BEGIN RSA PRIVATE KEY-----\n")}')
rw "$(event Write "$LEFT_IN")"
check 'a finding that the rewrite did not remove blocks' \
  'blocked "not rewritten: secret-like values remain after the rewrite"'

# --- Hosts and versions keep the block ------------------------------------------------
pre codex "$WRITE" AGENT_GUARD_WRITE_SECRET_MODE=rewrite
check 'Codex: the Write blocks on stderr with no JSON' 'blocked "proposed Write contains secret-like values" && quiet'
PATCH=$(jq -nc --arg s "$S" --arg d "$W" '{hook_event_name:"PreToolUse", cwd:$d, tool_name:"apply_patch",
  tool_input:{command:("*** Begin Patch\n*** Add File: a.txt\n+k = \"" + $s + "\"\n*** End Patch\n")}}')
pre codex "$PATCH" AGENT_GUARD_WRITE_SECRET_MODE=rewrite
check 'Codex apply_patch: blocks as before' 'blocked "proposed apply_patch contains secret-like values" && quiet'
pre claude "$WRITE" AGENT_GUARD_WRITE_SECRET_MODE=rewrite
check 'Claude without a version signal: blocks on stderr' 'blocked "proposed Write contains secret-like values" && quiet'
pre claude "$WRITE" AI_AGENT=claude-code_2-1-200_harness AGENT_GUARD_WRITE_SECRET_MODE=rewrite
check 'Claude older than 2.1.214: blocks' 'blocked "proposed Write contains secret-like values"'

# --- Other checks keep running on the original input -----------------------------------
PII_IN=$(jq -nc --arg f "$W/config.js" --arg s "$S" '{file_path:$f, content:("k = \"" + $s + "\"\nmail = \"someone@example.com\"\n")}')
rw "$(event Write "$PII_IN")"
check 'control: with the PII check off the same Write is rewritten' '[ "$status" -eq 0 ] && out_has updatedInput'
pre claude "$(event Write "$PII_IN")" AI_AGENT="$AGENT" AGENT_GUARD_WRITE_SECRET_MODE=rewrite AGENT_GUARD_PII_HOOK_MODE=block
check 'PII block mode still blocks the original input' 'blocked "blocked PII in proposed Write content"'
mkdir -p "$PERSONAL"
chmod 700 "$HOME/.config" "$HOME/.config/agent-guard" "$PERSONAL"
printf '%s\n' '{"id":"w","version":1,"rules":[{"id":"note","events":["PreToolUse"],"when":{"tool_name":"^Write$"},"effect":"warn","message":"writes are reviewed"}]}' >"$PERSONAL/p.json"
chmod 600 "$PERSONAL/p.json"
rw "$WRITE"
check 'a pack warning rides along in the one response' \
  '[ "$status" -eq 0 ] && [ "$(jq -s length "$CASE/out")" = 1 ] && [ "$(updated)" = "$(expected "$WRITE_IN")" ] \
   && jq -e ".systemMessage | startswith(\$sys) and contains(\"writes are reviewed\")" --arg sys "$SYS" "$CASE/out" >/dev/null \
   && jq -e ".hookSpecificOutput.additionalContext | startswith(\$ctx) and contains(\"writes are reviewed\")" --arg ctx "$CTX" "$CASE/out" >/dev/null'
printf '%s\n' '{"id":"w","version":1,"rules":[{"id":"confirm","events":["PreToolUse"],"when":{"tool_name":"^Write$"},"effect":"ask","message":"confirm writes"}]}' >"$PERSONAL/p.json"
rw "$WRITE"
check 'a pack ask leaves no room for the rewrite: the Write blocks' \
  'blocked "not rewritten: a policy pack asks about this call"'
printf '%s\n' '{"id":"w","version":1,"rules":[{"id":"no","events":["PreToolUse"],"when":{"tool_name":"^Write$"},"effect":"deny","message":"no writes"}]}' >"$PERSONAL/p.json"
rw "$WRITE"
check 'a pack deny still wins' '[ "$status" -eq 2 ] && ! out_has updatedInput && err_has "no writes"'
rm -f "$PERSONAL/p.json"

# --- suggest: block, and show the rewritten fields for the model to resend -----------
sg() { pre "$1" "$2" AI_AGENT="$AGENT" AGENT_GUARD_WRITE_SECRET_MODE=suggest; }
# The JSON string after "$1: " on a line of the block reason.
suggested() { sed -n "s/^$1: //p" "$CASE/err" | head -n 1; }
no_marker() { ! grep -Fq -- "$S" "$CASE/out" && ! grep -Fq -- "$S" "$CASE/err"; }
sg claude "$WRITE"
check 'suggest: the Write blocks with the deny JSON, the rewritten content and no changed input' \
  'blocked "proposed Write contains secret-like values and was not run" && denied \
   && [ "$(suggested content)" = "$(printf "%s" "$(expected "$WRITE_IN")" | jq -c .content)" ] && no_marker'
check 'suggest: the deny reason carries the suggestion' \
  'jq -e ".hookSpecificOutput.permissionDecisionReason | contains(\"content: \")" "$CASE/out" >/dev/null'
RESENT=$(printf '%s' "$WRITE_IN" | jq -c --argjson c "$(suggested content)" '.content = $c')
pre claude "$(event Write "$RESENT")" AI_AGENT="$AGENT" AGENT_GUARD_WRITE_SECRET_MODE=suggest
check 'suggest: the call sent again with the suggested content passes with no answer' '[ "$status" -eq 0 ] && quiet'
rm -rf "$CASE/gt" && mkdir -p "$CASE/gt" && printf '%s' "$RESENT" | jq -r .content >"$CASE/gt/written"
check 'suggest: that content holds no secret (ground-truth scan)' \
  '! grep -Fq -- "$S" "$CASE/gt/written" && "$GUARD_BIN" scan-path "$CASE/gt" >/dev/null 2>&1'
sg claude "$(event MultiEdit "$MULTI_IN")"
check 'suggest: MultiEdit shows every new_string by its index' \
  'blocked "was not run" && [ "$(suggested "edits\\[0\\].new_string")" = "\"a = 2\"" ] \
   && [ "$(suggested "edits\\[1\\].new_string")" = "\"key = \\\"AGENT_GUARD_REDACTED\\\"\"" ] && no_marker'
sg codex "$WRITE"
check 'suggest: Codex gets the same suggestion on stderr' \
  'blocked "was not run" && quiet && [ -n "$(suggested content)" ] && no_marker'
rm -f "$HOME/.config/agent-guard/settings"
(
  cd "$W" || exit 99
  printf '%s' "$WRITE" | env AGENT_GUARD_HOOK_HOST=claude AI_AGENT="$AGENT" \
    AGENT_GUARD_WARNING_DIR="$CASE/warn-env-sg" AGENT_GUARD_WRITE_SECRET_MODE=suggest \
    "$GUARD_BIN" hook-pre-tool
) >"$CASE/out" 2>"$CASE/err"
status=$?
check 'suggest from the environment is taken: it protects no less than block' 'blocked "was not run"'
sg claude "$(event Edit "$KEPT_IN")"
check 'suggest: a value that old_string holds blocks with no suggestion' \
  'blocked "not rewritten: a found value is in the text the edit replaces" && no_marker'
BIG_IN=$(jq -nc --arg f "$W/big.js" --arg s "$S" '{file_path:$f, content:(("// " + ("x" * 7000) + "\n") + "k = \"" + $s + "\"\n")}')
sg claude "$(event Write "$BIG_IN")"
check 'suggest: a rewritten text past the reason limit blocks with no suggestion' \
  'blocked "no suggestion: the rewritten text is too large to show" && [ -z "$(suggested content)" ]'
pre claude "$(event Write "$PII_IN")" AI_AGENT="$AGENT" AGENT_GUARD_WRITE_SECRET_MODE=suggest AGENT_GUARD_PII_HOOK_MODE=block
check 'suggest: the PII check runs first and its block carries no suggestion' \
  'blocked "blocked PII in proposed Write content" && ! err_has "was not run"'

# --- The placeholder itself ----------------------------------------------------
# A file the rewrite wrote is read back and quoted in prompts: the assignment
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
