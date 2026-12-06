#!/bin/sh
# A reader of hook text gets it from a private file the shell writes itself
# (private_input), so no forked writer can die and leave it nothing to read;
# with no such file the status says the read did not run. And each place that
# reads a field of the event follows the policy for a check that could not run
# when its reader failed, instead of checking an empty value. Only these
# function bodies are sourced; everything they call is a stub.
# The sourced bodies are not visible to ShellCheck, which takes the stubs
# defined below for the first definitions.
# shellcheck disable=SC2218
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
SOURCE=${AGENT_GUARD_UNIT_SOURCE:-"$ROOT/plugins/agent-guard/bin/agent-guard"}
CASE=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-hook-extract.XXXXXX") || exit 1
CASE=$(CDPATH= cd -- "$CASE" && pwd -P)
trap 'rm -rf "$CASE"' 0 HUP INT TERM
mkdir "$CASE/fn" "$CASE/run"
chmod 700 "$CASE/run"
sh "$ROOT/tests/helpers/extract-functions.sh" "$SOURCE" "$CASE/fn" private_input rundir_temp_file \
  private_writes_begin private_writes_end json_value extract_patch_added_lines extract_patch_added_records \
  tool_proposed_text scan_proposed_write check_pii_hook_input scan_tool_input scan_mcp_input \
  check_sensitive_reads matches_deny_path pii_tier2_present prompt_has_secretish_assignment \
  gitleaks_clean_cache_key gitleaks_clean_cache_hasher gitleaks_clean_cache_hash \
  gitleaks_clean_cache_sums text_pipe producer_signal_mark hook_post_tool hook_pre_tool \
  handle_git_infrastructure_failure block_failed_output_rewrite finish_post_tool_output \
  rewrite_current_response_conservatively json_value_to hook_input_file_write hook_input_run \
  hook_input_to hook_input_file_release redact_tool_output scan_command_output || exit 1
for f in "$CASE"/fn/*.sh; do . "$f"; done
pass=0 fail=0
ok() { pass=$((pass + 1)); printf 'ok - %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf 'not ok - %s\n' "$*"; }
check() { label=$1; shift; if "$@"; then ok "$label"; else bad "$label"; fi; }

PROGRAM=agent-guard AG_UMASK=$(umask) AGENT_GUARD_RUNDIR=$CASE/run JV_CACHE_INPUT= JV_COMMAND=.command
info() { printf '%s\n' "$*" >>"$CASE/info"; }
need_cmd() { :; }
handle_hook_infrastructure_failure() { printf 'policy %s|%s\n' "$3" "${4:-}" >>"$CASE/info"; }
said() { grep -Fq -- "$1" "$CASE/info" 2>/dev/null; }
quiet() { [ ! -s "$CASE/info" ]; }
fresh() { : >"$CASE/info"; }
# No file of the run directory keeps a copy of the text.
emptied() { [ -z "$(find "$CASE/run" -type f -name 'agent-guard.*' -size +0 2>/dev/null)" ]; }

# --- private_input ------------------------------------------------------------
out=$(private_input 'two words' cat)
check 'the command reads the text as it is' test "$?|$out" = '0|two words'
check 'the text is read from a private file, emptied after' emptied
out=$(private_input 'x' wc -c | tr -d ' ')
check 'no newline is added' test "$out" = 1
private_input 'x' sh -c 'exit 3'
check "the command's own status stands" test "$?" = 3
{ private_input 'x' sh -c 'kill -s SEGV $$'; } 2>/dev/null
check 'a command killed by a signal gives its status' test "$?" = 139
out=$(AGENT_GUARD_RUNDIR=$CASE/missing private_input 'two words' cat)
check 'with no private file the text goes through a pipe, and the status says so (255)' \
  test "$?|$out" = '255|two words'
long=$(awk 'BEGIN { for (i = 0; i < 600; i++) printf "word%d ", i }')
got=$( (ulimit -f 1) 2>/dev/null && ulimit -f 1 2>/dev/null; private_input "$long" wc -w; echo "alive:$?")
check 'a text over the file size limit fails the write, not the shell, and gives 255' \
  sh -c 'case $1 in *600:alive:255) exit 0 ;; esac; exit 1' _ "$(printf '%s' "$got" | tr -d ' ' | tr '\n' :)"
emptied
check 'a text that could not be written leaves no copy' test "$?" = 0
# The empty redirection on a special built-in (:) would end the shell.
got=$(private_input x sh -c 'cat >/dev/null; rm -rf "$1"; exit 3' _ "$CASE/run"; echo ":alive:$?")
mkdir -m 700 "$CASE/run"
check 'a private file that cannot be emptied keeps the shell and the status' test "$got" = ':alive:3'

# --- json_value, past the field cache ----------------------------------------
out=$(json_value '.a' '{"a":"x"}')
check 'an uncached field is read from the private file' test "$?|$out" = '0|x'
got=$( (ulimit -f 0) 2>/dev/null && ulimit -f 0 2>/dev/null; private_input x cat; echo ":alive:$?")
# bash as sh may print a failed write later; the status is what callers read.
check 'a file size limit of 0 fails the private file, not the shell (255)' test "${got##*:alive:}" = 255
out=$(AGENT_GUARD_RUNDIR=$CASE/missing json_value '.a' '{"a":"x"}')
check 'an uncached field with no private file keeps its value and says it was not read (255)' \
  test "$?|$out" = '255|x'

# --- hook_input_file_write: a hook input past the field cache ----------------
JV_TOOL=.tool_name
big=$(awk 'BEGIN { printf "{\"tool_name\":\"Bash\",\"tool_response\":\""; for (i = 0; i < 70000; i++) printf "abcd"; printf "\"}" }')
input=$big HOOK_INPUT_FILE=
hook_input_file_write
check 'a hook input over the field cache limit is written to one private file' \
  sh -c '[ -n "$1" ] && [ "$(wc -c <"$1" | tr -d " ")" = "$2" ]' _ "$HOOK_INPUT_FILE" "${#big}"
out=$(AGENT_GUARD_RUNDIR=$CASE/missing; hook_input_run jq -r .tool_name)
check 'its fields are read from that file, with no private file per read' test "$?|$out" = '0|Bash'
out=$(AGENT_GUARD_RUNDIR=$CASE/missing; hook_input_to "$JV_TOOL"; printf '%s|%s' "$?" "$jv_out")
check 'a field read into jv_out comes from that file too' test "$out" = '0|Bash'
out=$(mv "$HOOK_INPUT_FILE" "$CASE/moved"; hook_input_run jq -r .tool_name 2>/dev/null; echo ":$?")
mv "$CASE/moved" "$HOOK_INPUT_FILE"
check 'a hook input file that cannot be opened again says the read did not run (255)' test "$out" = ':255'
old=$HOOK_INPUT_FILE
input='{"tool_name":"Read"}'
hook_input_file_write
check 'a smaller input empties the old file and is read through private_input' \
  sh -c '[ -z "$1" ] && [ ! -s "$2" ]' _ "$HOOK_INPUT_FILE" "$old"
out=$(input=$big AGENT_GUARD_RUNDIR=$CASE/missing; hook_input_file_write; hook_input_to "$JV_TOOL"
  printf '%s|%s|%s' "$?" "$jv_out" "$HOOK_INPUT_FILE")
check 'a large input that could not be written is read through private_input, which says so (255)' \
  test "$out" = '255|Bash|'
got=$( (ulimit -f 1) 2>/dev/null && ulimit -f 1 2>/dev/null; input=$big; hook_input_file_write
  printf '%s:' "$HOOK_INPUT_FILE"; hook_input_run jq -r .tool_name; echo ":alive:$?")
check 'a hook input over the file size limit fails the write, not the shell, and is not read from a file' \
  test "$(printf '%s' "$got" | tr -d '\n')" = ':Bash:alive:255'
check 'a hook input that could not be written leaves no copy' emptied
input= HOOK_INPUT_FILE=

# --- extract_patch_added_lines -----------------------------------------------
AWK_LOCKFILE_KIND='function lockfile_kind(p) { return "n" }'
filter_lockfile_records() { cut -f2- "$2"; return "${filter_status:-0}"; }
patch='*** Begin Patch
*** Add File: a.txt
+one
*** End Patch'
out=$(extract_patch_added_lines "$patch")
check 'a patch gives the lines it adds' test "$?|$out" = '0|one'
out=$(filter_status=2 extract_patch_added_lines "$patch")
check 'a lockfile filter that failed (2) gives 255: patch records are never incomplete' \
  test "$?" = 255
out=$(AGENT_GUARD_RUNDIR=$CASE/missing extract_patch_added_lines "$patch")
check 'with no private file the added lines were not read (255)' test "$?|$out" = '255|'
out=$(extract_patch_added_records() { return 139; }; extract_patch_added_lines "$patch")
check 'an extractor killed by a signal gives 255, never the filter' test "$?|$out" = '255|'
check 'the extraction leaves no copy' emptied

# --- scan_proposed_write -------------------------------------------------------
tool_proposed_text() { printf 'text'; return "$tpt_status"; }
tool_write_path() { echo p; }
scan_text_direct() { echo scanned >>"$CASE/info"; }
scan_file_text_direct() { echo scanned >>"$CASE/info"; }
scan_file_fragment_direct() { echo scanned >>"$CASE/info"; }
block_on_scan_status() { :; }
for c in Write:0:scan MultiEdit:0:scan apply_patch:0:scan apply_patch:2:policy Write:5:policy \
    NotebookEdit:255:policy MultiEdit:2:policy apply_patch:255:policy apply_patch:139:policy; do
  tool=${c%%:*} rest=${c#*:}
  tpt_status=${rest%%:*} want=${rest#*:}
  fresh
  scan_proposed_write '{}' "$tool"
  if [ "$want" = scan ]; then
    check "$tool content read with status $tpt_status is scanned" sh -c '! grep -q policy "$1" && grep -q scanned "$1"' _ "$CASE/info"
  else
    check "$tool content read with status $tpt_status follows the scan policy" \
      sh -c 'grep -Fq "policy agent-guard: the proposed $2 content could not be read;|scan" "$1" && ! grep -q scanned "$1"' _ "$CASE/info" "$tool"
  fi
done

# --- check_pii_hook_input ------------------------------------------------------
pii_hook_mode() { PII_HOOK_MODE=block; }
pii_skip_set() { :; }
block_on_pii_text() { echo "pii $1" >>"$CASE/info"; }
private_input() { printf 'text'; return "$pi_status"; }
json_value() { printf 'text'; return "$jv_status"; }
pi_status=0 jv_status=0
for c in Write:0:check Write:5:2 apply_patch:2:2 apply_patch:255:2 apply_patch:139:2; do
  tool=${c%%:*} rest=${c#*:}
  tpt_status=${rest%%:*} want=${rest#*:}
  fresh
  check_pii_hook_input '{}' "$tool"
  got=$?
  if [ "$want" = check ]; then
    check "PII: $tool text read with status $tpt_status is checked" sh -c '[ "$1" = 0 ] && grep -q "^pii " "$2"' _ "$got" "$CASE/info"
  else
    check "PII: $tool text read with status $tpt_status was not checked (2)" sh -c '[ "$1" = 2 ] && [ ! -s "$2" ]' _ "$got" "$CASE/info"
  fi
done
fresh; jv_status=139 check_pii_hook_input '{}' Bash
check 'PII: a Bash command that could not be read was not checked (2)' sh -c '[ "$1" = 2 ] && [ ! -s "$2" ]' _ "$?" "$CASE/info"
fresh; pi_status=139 check_pii_hook_input '{}' mcp__srv__tool
check 'PII: an MCP input that could not be read was not checked (2)' sh -c '[ "$1" = 2 ] && [ ! -s "$2" ]' _ "$?" "$CASE/info"
fresh; pi_status=0 check_pii_hook_input '{}' WebFetch
check 'PII: control: a WebFetch input read cleanly is checked' sh -c '[ "$1" = 0 ] && grep -q "^pii WebFetch input" "$2"' _ "$?" "$CASE/info"

# --- MCP and network tool input ------------------------------------------------
is_figma_mcp_tool() { return 1; }
for fn in scan_mcp_input:MCP scan_tool_input:network; do
  name=${fn%%:*} what=${fn#*:}
  fresh; pi_status=0 "$name" '{}' 'network tool input'
  check "$what tool input read cleanly is scanned" sh -c '! grep -q policy "$1" && grep -q scanned "$1"' _ "$CASE/info"
  fresh; pi_status=139 "$name" '{}' 'network tool input'
  check "$what tool input that could not be read follows the scan policy" \
    sh -c 'grep -q "could not be read;|scan" "$1" && ! grep -q scanned "$1"' _ "$CASE/info"
done

# --- deny-read candidates ---------------------------------------------------------
DENY_READ_PATHS=$CASE/deny
printf '.env\n' >"$DENY_READ_PATHS"
fresh
got=$(pi_status=139; check_sensitive_reads '{}' Read; echo "returned $?")
check 'deny-read candidates that could not be read refuse the read' \
  sh -c '[ "$1" = "" ] && grep -q "deny-read-paths scan failed" "$2"' _ "$got" "$CASE/info"
candidate_matches_deny() { return 1; }
resolve_path() { printf '%s' "$1"; }
normalize_path() { printf '%s' "$1"; }
DENY_SCAN_FAILED=0; matches_deny_path a.txt
check 'control: a path the list does not name is no match' test "$?:$DENY_SCAN_FAILED" = 1:0
normalize_path() { return 139; }
DENY_SCAN_FAILED=0; matches_deny_path .env
check 'a path that could not be normalized is a match that did not run' test "$?:$DENY_SCAN_FAILED" = 0:1
normalize_path() { printf '%s' "$1"; }
resolve_path() { return 139; }
DENY_SCAN_FAILED=0; matches_deny_path .env
check 'a path that could not be resolved is a match that did not run' test "$?:$DENY_SCAN_FAILED" = 0:1

# --- Tier-2 PII in mask mode reads from the private file -------------------------
unset -f private_input
. "$CASE/fn/private_input.sh"
pii_awk() { awk '/123-45-/ { found = 1 } END { exit (found ? 0 : 1) }'; }
pii_tier2_present 'ssn 123-45-0000'
check 'Tier-2 PII is found' test "$?" = 0
pii_tier2_present 'plain'
check 'control: no Tier-2 PII' test "$?" = 1
AGENT_GUARD_RUNDIR=$CASE/missing pii_tier2_present 'plain'
check 'with no private file the Tier-2 check is not a clean "none" (255)' test "$?" = 255

# --- The prompt assignment check: a writer that died is not "no assignment" ---------
# printf writing exactly PRINTF_DIES_ON stands for a forked writer killed by a
# signal before it wrote: no output, status 139. The framing marks its output,
# so each stage writes a different text.
printf() {
  if [ "$#" -eq 2 ] && [ "$1" = '%s' ] && [ -n "${PRINTF_DIES_ON:-}" ] \
    && [ "$2" = "$PRINTF_DIES_ON" ]; then
    return 139
  fi
  command printf "$@"
}
frame_plaintext_leaf() { sed 's/^/F:/'; }
secretish_env_values() { grep -F ASSIGNED || :; }
# bash as sh keeps an assignment made for one function call, as above.
AGENT_GUARD_RUNDIR=$CASE/run PRINTF_DIES_ON=
prompt_has_secretish_assignment 'x ASSIGNED'
check 'control: the assignment check finds a stub assignment' test "$?" = 0
prompt_has_secretish_assignment 'plain'
check 'control: a prompt with no assignment' test "$?" = 1
PRINTF_DIES_ON='x ASSIGNED'
prompt_has_secretish_assignment 'x ASSIGNED'
check 'a prompt whose writer died is a check that did not run (2), not "no assignment"' test "$?" = 2
PRINTF_DIES_ON='F:x ASSIGNED'
prompt_has_secretish_assignment 'x ASSIGNED'
check 'a framed prompt whose writer died is a check that did not run (2)' test "$?" = 2
PRINTF_DIES_ON=
unset -f printf

# --- The clean-verdict cache key: a writer killed part way gives no key ----------
state_cache_ready() { :; }
gitleaks_hook_scan_dir() { :; }
VERSION=t GITLEAKS_CLEAN_CACHE_FORMAT=1 GITLEAKS_STDIN_SCAN_FLAGS=x
# Outside the Bash command check: no text file and no failed-process record.
GREP_TEXT_FILE= PRODUCER_SIGNAL_FILE=
GITLEAKS_PROBE_CACHE_KEY='k /bin/gl' GITLEAKS_PROBE_STATE=ready GITLEAKS_READY_BIN=/bin/gl
GITLEAKS_PROBE_VERSION=8.0 GITLEAKS_CONFIG=$CASE/gl.toml AG_STATE_DIR=$CASE/state
GITLEAKS_CLEAN_CACHE_EMPTY_SUM=e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855
unset GITLEAKS_CONFIG_TOML
# Not empty: its digest must differ from the known empty one.
printf 'title = "t"\n' >"$GITLEAKS_CONFIG"
AGENT_GUARD_RUNDIR=$CASE/run
if ! gitleaks_clean_cache_hasher; then
  ok 'skipped: no system SHA-256 tool for the clean-verdict cache'
  ok 'skipped: no system SHA-256 tool for the clean-verdict cache'
  ok 'skipped: no system SHA-256 tool for the clean-verdict cache'
else
  gitleaks_clean_cache_key 'first'
  short_key=$GITLEAKS_CLEAN_CACHE_FILE
  check 'control: a content has a clean-verdict key' test -n "$short_key"
  gitleaks_clean_cache_key 'first
second'
  check 'control: a longer content has a key of its own' \
    test -n "$GITLEAKS_CLEAN_CACHE_FILE" -a "$GITLEAKS_CLEAN_CACHE_FILE" != "$short_key"
  # A writer killed after it wrote the first line, as through a pipe: what was
  # read is exactly the text of the shorter content.
  printf() {
    case "$1:$#:${PRINTF_CUT:-}" in
      '%s:2:'?*|'%s\n:2:'?*)
        case "$2" in *"$PRINTF_CUT"*) command printf '%s' "${2%%"$PRINTF_CUT"*}"; return 139 ;; esac ;;
    esac
    command printf "$@"
  }
  PRINTF_CUT=second
  gitleaks_clean_cache_key 'first
second'
  gk_status=$?
  PRINTF_CUT=
  unset -f printf
  check 'a key text whose writer died part way gives no key (not the shorter content key)' \
    test "$gk_status:$GITLEAKS_CLEAN_CACHE_FILE" = 1:
fi

# --- hook_post_tool: a tool name that could not be read -----------------------
JV_INPUT_TYPE=.type JV_TOOL=.tool_name JV_WORKDIR=.cwd JV_CACHE_OBJECT=1
POST_TOOL_BACKSTOP_DEFER=0 POST_TOOL_BACKSTOP_FAILURE=
hook_read_input() { input='{"tool_name":"Bash"}'; }
hook_dependencies_ready() { :; }
json_value_prime() { :; }
json_input_is_primed_object() { :; }
json_value_to() { jv_out=; [ "$1" != "$JV_TOOL" ]; }
is_mutation_tool() { case $1 in Bash|Write) return 0 ;; esac; return 1; }
redact_tool_output() { printf 'output checked\n' >>"$CASE/info"; REDACT_OUTPUT_EMITTED=1; }
# The closed policy.
begin_infrastructure_failure() { printf 'backstop policy\n' >>"$CASE/info"; exit 2; }
fresh
(hook_post_tool)
check 'a tool name that could not be read checks the output before a closed backstop policy ends the hook' \
  test "$?|$(tr '\n' '|' <"$CASE/info")" = '2|output checked|backstop policy|'

scan_working_tree_in() { printf 'tree scanned\n' >>"$CASE/info"; return 0; }
scan_post_tool_write_target() { return 0; }
private_input() { return 255; }
json_value_to() { jv_out=; case $1 in "$JV_INPUT_TYPE") jv_out=string ;; "$JV_TOOL") jv_out=Bash ;; esac; }
fresh
(hook_post_tool)
check 'a tool input that could not be decoded skips the backstops and follows their policy after the output check' \
  test "$?|$(tr '\n' '|' <"$CASE/info")" = '2|output checked|backstop policy|'
json_value_to() { jv_out=; case $1 in "$JV_INPUT_TYPE") jv_out=string ;; "$JV_TOOL") jv_out=Read ;; esac; }
fresh
(hook_post_tool)
check 'control: a tool with no changed-file backstop has no backstop to fail' \
  test "$?|$(tr '\n' '|' <"$CASE/info")" = '0|output checked|'
json_value_to() {
  jv_out=
  case $1 in "$JV_INPUT_TYPE") jv_out=$input_type ;; "$JV_TOOL") jv_out=Bash ;; "$JV_WORKDIR") return 255 ;; esac
}
fresh
(input_type=object; hook_post_tool)
check 'a working directory that could not be read skips the backstops (not the hook directory) and follows their policy after the output check' \
  test "$?|$(tr '\n' '|' <"$CASE/info")" = '2|output checked|backstop policy|'
private_input() { :; }
fresh
(input_type=string; hook_post_tool)
check 'control: a string tool_input has no working directory to read' \
  test "$?|$(tr '\n' '|' <"$CASE/info")" = '0|tree scanned|output checked|'
json_value_to() { jv_out=; case $1 in "$JV_INPUT_TYPE") return 255 ;; "$JV_TOOL") jv_out=Bash ;; esac; }
private_input() { printf 'decoded\n' >>"$CASE/info"; printf '%s' "$1"; }
fresh
(hook_post_tool)
check 'an input type that could not be read is decoded anyway after the tool output' \
  test "$?|$(tr '\n' '|' <"$CASE/info")" = '0|decoded|tree scanned|output checked|'
# A large input: the backstops write their own copies, so the hook input file
# is let go before them.
hook_read_input() { input=$big_post; }
big_post=$(printf '%s' "$big" | sed 's/"Bash"/"Write"/')
json_value_to() { jv_out=; return 255; }
scan_working_tree_in() { emptied && printf 'tree scanned with no copy\n' >>"$CASE/info"; return 0; }
redact_tool_output() { [ -z "$HOOK_INPUT_FILE" ] && printf 'output checked\n' >>"$CASE/info"; REDACT_OUTPUT_EMITTED=1; }
fresh
(hook_post_tool)
check 'a large input file is let go before the backstops' \
  test "$?|$(tr '\n' '|' <"$CASE/info")" = '0|tree scanned with no copy|output checked|'
# The output check writes it again only when it masks anything, and lets it go
# when it masks nothing.
. "$CASE/fn/redact_tool_output.sh"
pii_hook_mode() { PII_HOOK_MODE=off; }
known_value_redact_enabled() { return 1; }
is_figma_mcp_tool() { [ -s "$HOOK_INPUT_FILE" ] && printf 'output read from the file\n' >>"$CASE/info"; return 1; }
big_quiet=$(printf '%s' "$big" | sed 's/"tool_response"/"other"/')
rm -f "$CASE"/run/agent-guard.*
fresh
(output_redact_enabled() { :; }; input=; HOOK_INPUT_FILE=; redact_tool_output "$big_quiet" Write)
check 'a large input file is written again for the output check' \
  test "$?|$(tr '\n' '|' <"$CASE/info")" = '0|output read from the file|'
check 'the output check lets it go once the output is read' emptied
fresh
(output_redact_enabled() { return 1; }; input=$big_quiet; hook_input_file_write; redact_tool_output "$big_quiet" Write
  [ -z "$HOOK_INPUT_FILE" ] && emptied && printf 'no copy\n' >>"$CASE/info")
check 'with nothing to mask the output check writes no input file and lets one go' \
  test "$?|$(tr '\n' '|' <"$CASE/info")" = '0|no copy|'

# --- block_failed_output_rewrite: a deferred backstop failure ------------------
audit_note() { :; }
emit_secret_free_post_tool_replacement() { printf 'replaced\n' >>"$CASE/info"; }
fresh
(POST_TOOL_BACKSTOP_FAILURE=unscanned; block_failed_output_rewrite)
check 'an output that could not be rewritten still follows a deferred backstop policy' \
  sh -c 'test "$1" = "2|replaced|backstop policy|"' _ "$?|$(grep -v 'could not be serialized' "$CASE/info" | tr '\n' '|')"
redact_response_whole_leaf_fail_closed() { return 1; }
recover_post_tool_validation_failure() { printf 'recovered\n' >>"$CASE/info"; }
fresh
(POST_TOOL_BACKSTOP_FAILURE=unscanned; rewrite_current_response_conservatively)
check 'an output answered by the recovery still follows a deferred backstop policy' \
  test "$?|$(tr '\n' '|' <"$CASE/info")" = '2|recovered|backstop policy|'

# --- hook_pre_tool: an input type that could not be read ------------------------
HOOK_SCANNER_UNAVAILABLE=0 HOOK_FIELD_UNREAD=unread
hook_read_input() { input='{"tool_name":"Read","tool_input":{"file_path":"x"}}'; }
json_value_to() {
  jv_out=
  case $1 in "$JV_INPUT_TYPE") return 255 ;; "$JV_TOOL") jv_out=Read ;; esac
}
private_input() { printf 'decoded\n' >>"$CASE/info"; printf '%s' "$1"; }
check_sensitive_reads() { printf 'read checked\n' >>"$CASE/info"; }
finish_pre_tool_scanner_unavailable() { :; }
policy_pack_check() { :; }
policy_pack_emit_notice() { :; }
fresh
(hook_pre_tool)
check 'an input type that could not be read is decoded anyway and the tool is still checked' \
  test "$?|$(tr '\n' '|' <"$CASE/info")" = '0|decoded|read checked|'
hook_read_input() { input=$(printf '%s' "$big" | sed 's/"Bash"/"Read"/'); }
json_value_to() { jv_out=; return 255; }
check_sensitive_reads() { emptied && printf 'read checked with no copy\n' >>"$CASE/info"; }
# A hook that ended in a subshell above left its file to the exit trap.
rm -f "$CASE"/run/agent-guard.*
fresh
(hook_pre_tool)
check 'PreToolUse lets a large input file go before the checks that write their own copy' \
  test "$?|$(tr '\n' '|' <"$CASE/info")" = '0|read checked with no copy|'

# --- the hook, with a large input -------------------------------------------
# The real hook: an input past the field cache is written once, and written
# again once its string tool_input is decoded, so the working directory is
# read from the decoded input. A file size limit leaves no file to write: the
# changed files were not scanned, and the closed policy holds the call.
R=$CASE/repo
mkdir "$R" "$CASE/home" && git -C "$R" init -q . && printf 'plain\n' >"$R/w.txt"
jq -nc --arg d "$R" '{hook_event_name:"PostToolUse",tool_name:"Write",
    tool_input:({file_path:($d + "/w.txt"),content:"plain",cwd:$d} | tojson),
    tool_response:{content:([range(300000)] | map("a") | add)},cwd:$d}' >"$CASE/big-write.json"
real_hook() {
  (cd "$R" && unset AGENT_GUARD_INFRA_FAILURE_MODE && env "$@" HOME="$CASE/home" AGENT_GUARD_LOG_MODE=off \
    AGENT_GUARD_RELEASE_CHECK=off AGENT_GUARD_HOOK_HOST=claude \
    AGENT_GUARD_GITLEAKS_BIN="$ROOT/tests/fixtures/mock-gitleaks" \
    AG_TEST_HOME_ROOT="$CASE" sh "$ROOT/tests/helpers/agent-guard-personal" --run \
    sh "$SOURCE" hook-post-tool <"$CASE/big-write.json" >"$CASE/o" 2>"$CASE/e")
}
real_hook
check 'a large Write whose string tool_input decodes reads its working directory from the decoded input' \
  sh -c '[ "$1" = 0 ] && ! grep -q "could not be" "$2"' _ "$?" "$CASE/e"
(ulimit -f 1) 2>/dev/null && (ulimit -f 100; real_hook AGENT_GUARD_INFRA_FAILURE_MODE=closed)
check 'a large input that cannot be written to a private file follows the closed policy' \
  sh -c '[ "$1" = 2 ] && grep -q "changed files were not scanned" "$2" && ! grep -q aaaa "$3"' _ "$?" "$CASE/e" "$CASE/o"

# --- scan_command_output: the writer of the scan input ----------------------
# A scan input the file size limit stops ends its writing subshell, not the
# hook, and the scan that could not run gives 2.
HOOK_SCANNER_UNAVAILABLE=0
scan_input_claim() { rundir_temp_file >/dev/null && scan_input_path=$rt_file; }
scan_input_status() { printf 'scanned\n' >>"$CASE/info"; }
sco_text=$(awk 'BEGIN { for (i = 0; i < 600; i++) printf "word%d ", i }')
fresh
got=$( (ulimit -f 1) 2>/dev/null && ulimit -f 1 2>/dev/null; trap - XFSZ
  { scan_command_output 'shell command' '' printf '%s\n' "$sco_text"; } 2>/dev/null; echo ":alive:$?")
check 'a scan input over the file size limit ends its writer, not the hook, and gives 2' \
  test "${got##*:alive:}" = 2
check 'a scan input that could not be written is not scanned' quiet

printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
