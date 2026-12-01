#!/bin/sh
# How a hook reads its event (hook_read_input) and what each hook does when a
# reader killed by a signal left nothing; how a git repository check that
# died by a signal differs from "not a repository"; and the PII check that
# died by a signal, which returns "could not check" instead of ending the
# hook with that signal's status. Only these function bodies are sourced;
# everything they call is a stub that records what it was asked.
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
SOURCE=${AGENT_GUARD_UNIT_SOURCE:-"$ROOT/plugins/agent-guard/bin/agent-guard"}
CASE=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-hook-input.XXXXXX") || exit 1
CASE=$(CDPATH= cd -- "$CASE" && pwd -P)
trap 'rm -rf "$CASE"' 0 HUP INT TERM
mkdir "$CASE/fn"
# hook_user_prompt is in the prompt module, read beside SOURCE as the CLI reads
# it, so a copy given as SOURCE is tested with its own module.
PROMPT_SOURCE=$(dirname -- "$SOURCE")/lib/prompt.sh
cat "$SOURCE" "$PROMPT_SOURCE" >"$CASE/source.sh" || {
  printf 'not ok - no prompt module beside %s\n' "$SOURCE"
  exit 1
}
sh "$ROOT/tests/helpers/extract-functions.sh" "$CASE/source.sh" "$CASE/fn" hook_read_input \
  hook_pre_tool hook_post_tool hook_post_tool_failure hook_stop hook_user_prompt \
  inside_git_repo require_git_repo pii_text_has_match block_on_pii_text pii_hook_mode \
  tool_proposed_text || exit 1
for f in "$CASE"/fn/*.sh; do . "$f"; done
pass=0 fail=0
ok() { pass=$((pass + 1)); printf 'ok - %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf 'not ok - %s\n' "$*"; }
check() { label=$1; shift; if "$@"; then ok "$label"; else bad "$label"; fi; }

PROGRAM=agent-guard SCAN_STATUS_UNAVAILABLE=3 PII_CHECK_FAILED='pii check failed;' AG_CLI_REF_HOOK=agent-guard
info() { printf '%s\n' "$*" >>"$CASE/info"; }
audit_reason() { :; }
audit_note() { :; }
cli_ref_init() { :; }

# Each read gives the next line of reads: a status, a space, then the text.
read_stdin() {
  rs_n=$(($(cat "$CASE/nreads" 2>/dev/null || echo 0) + 1))
  echo "$rs_n" >"$CASE/nreads"
  rs_line=$(sed -n "${rs_n}p" "$CASE/reads")
  printf '%s' "${rs_line#* }"
  return "${rs_line%% *}"
}
# $1 event, then one line per read.
read_case() {
  rc_event=$1; shift
  printf '%s\n' "$@" >"$CASE/reads"
  rm -f "$CASE/nreads"
  HOOK_READ_LOST= input=stale HOOK_INPUT=stale HOOK_EVENT=
  hook_read_input "$rc_event"
  rc=$?
  reads=$(cat "$CASE/nreads")
}
event='{"hook_event_name":"x"}'

read_case PostToolUse "0 $event"
check 'a clean read sets the input once' \
  test "$rc|$input|$HOOK_INPUT|$HOOK_EVENT|$HOOK_READ_SIGNAL|$reads" = "0|$event|$event|PostToolUse||1"
read_case Stop "0 "
check 'an empty clean read is an empty input, not a failure, and is not read again' \
  test "$rc|$input|$HOOK_READ_SIGNAL|$reads" = "0|||1"
read_case UserPromptSubmit "139 " "0 $event"
check 'a reader killed before it gave anything is read once more' \
  test "$rc|$input|$HOOK_INPUT|$HOOK_READ_SIGNAL|$reads" = "0|$event|$event|1|2"
read_case PreToolUse "139 " "0 "
check 'nothing on the second read returns 1 and names the lost input' \
  sh -c '[ "$1" = "1||2" ] && [ -n "$2" ]' _ "$rc|$HOOK_INPUT|$reads" "$HOOK_READ_LOST"
read_case PreToolUse "141 " "139 "
check 'a second reader killed with nothing returns 1' test "$rc|$reads" = "1|2"
read_case PostToolUseFailure '139 {"hook_event_name"'
check 'a part a killed reader gave is kept, marked, and not read again' \
  test "$rc|$input|$HOOK_READ_SIGNAL|$reads" = '0|{"hook_event_name"|1|1'

# Each hook, when hook_read_input returns 1: the policy it follows.
handle_hook_infrastructure_failure() { printf 'policy %s|%s|%s|%s\n' "$1" "$2" "$3" "${4-}" >>"$CASE/calls"; }
post_tool_failure_unverified() { printf 'unverified %s|%s\n' "$1" "$2" >>"$CASE/calls"; }
prompt_guard_mode() { printf '%s' "${AGENT_GUARD_PROMPT_GUARD_MODE:-block}"; }
pii_skip_set() { :; }
redact_on=1
output_redact_enabled() { [ "$redact_on" = 1 ]; }
hook_read_input() { HOOK_EVENT=$1 HOOK_INPUT= input= HOOK_READ_LOST='input lost;'; return 1; }
# $1 hook function; prints the recorded calls and the hook's status.
lost_read() {
  rm -f "$CASE/calls"
  "$1"
  lr_status=$?
  printf '%s status=%s' "$(cat "$CASE/calls" 2>/dev/null)" "$lr_status"
}
check 'PreToolUse follows its policy for a lost input' \
  test "$(lost_read hook_pre_tool)" = 'policy PreToolUse||input lost;| status=0'
check 'PostToolUse follows the scan policy for a lost input' \
  test "$(lost_read hook_post_tool)" = 'policy PostToolUse||input lost;|scan status=0'
check 'PostToolUseFailure reports a lost input as unverified' \
  test "$(lost_read hook_post_tool_failure)" = 'unverified |input lost; status=0'
redact_on=0
check 'PostToolUseFailure with masking off says nothing of a lost input' \
  test "$(lost_read hook_post_tool_failure)" = ' status=0'
redact_on=1
check 'Stop follows its policy for a lost input instead of scanning its own directory' \
  test "$(lost_read hook_stop)" = 'policy Stop||input lost;| status=0'
check 'UserPromptSubmit follows the scan policy for a lost input' \
  test "$(AGENT_GUARD_PII_HOOK_MODE=off; lost_read hook_user_prompt)" = 'policy UserPromptSubmit||input lost;|scan status=0'
check 'UserPromptSubmit with the prompt guard and the PII gate off says nothing of a lost input' \
  test "$(AGENT_GUARD_PII_HOOK_MODE=off AGENT_GUARD_PROMPT_GUARD_MODE=off; lost_read hook_user_prompt)" = ' status=0'

# A failed tool event a killed reader cut short is unverified, not passed.
hook_read_input() { HOOK_EVENT=$1 input=$part HOOK_INPUT=$part HOOK_READ_SIGNAL=$cut; return 0; }
part='{"error":"x'
cut=1
check 'a failed tool event cut short by a killed reader is reported as unverified' \
  sh -c 'case "$1" in "unverified $2|"*died*" status=0") exit 0 ;; *) exit 1 ;; esac' _ \
  "$(lost_read hook_post_tool_failure)" "$part"
cut=
rm -f "$CASE/info"
check 'control: a malformed failed tool event with no killed reader passes through' \
  sh -c '[ "$1" = " status=0" ] && grep -Fq "not a JSON object" "$2"' _ \
  "$(lost_read hook_post_tool_failure)" "$CASE/info"

# git rev-parse: 0 is a repository, 128 is not one, a signal is unknown.
git() { return "$git_status"; }
producer_signal_mark() { printf '%s\n' "$1" >>"$CASE/marks"; return "$1"; }
repo_case() {
  git_status=$1 AG_INSIDE_GIT_PWD=
  rm -f "$CASE/marks" "$CASE/info"
  inside_git_repo
  igr=$?
  AG_INSIDE_GIT_PWD=
  require_git_repo
  rgr=$?
}
repo_case 0
check 'a repository answers 0' test "$igr|$rgr" = '0|0'
repo_case 128
check 'git status 128 is not a repository' test "$igr|$rgr" = '1|3'
check 'not a repository says so' grep -Fq 'is not a git repository' "$CASE/info"
repo_case 139
check 'a git killed by a signal is unknown, not "not a repository"' test "$igr|$rgr" = '2|3'
check 'a git killed by a signal is recorded for the Bash check' grep -Fxq 139 "$CASE/marks"
check 'a git killed by a signal is not reported as not a repository' \
  sh -c '! grep -Fq "is not a git repository" "$1" && grep -Fq "died by a signal" "$1"' _ "$CASE/info"

# The PII check: a match is 0, none is 1, a signal is 2; an error of the
# filter's own still ends the hook with its status.
pii_adapter_filter() { cat >/dev/null; printf '%s' "$pii_out"; return "$pii_status"; }
pii_case() { pii_out=$1 pii_status=$2; ( pii_text_has_match 'mail a@b'; echo "returned $?" ); echo "exit $?"; }
check 'a masked text is a match' test "$(pii_case 'mail [EMAIL]' 0)" = "returned 0
exit 0"
check 'an unchanged text is no match' test "$(pii_case 'mail a@b' 0)" = "returned 1
exit 0"
check 'a PII check killed by a signal returns 2 instead of ending the hook' \
  test "$(pii_case '' 139)" = "returned 2
exit 0"
check 'a PII filter error of its own still ends the hook with its status' \
  test "$(pii_case '' 2)" = "exit 2"
block_case() { pii_status=$1; ( AGENT_GUARD_PII_HOOK_MODE=block; block_on_pii_text label 'mail a@b'; echo "returned $?" ); echo "exit $?"; }
pii_out='mail [EMAIL]'
check 'block mode blocks a match' test "$(block_case 0)" = "exit 2"
pii_out='mail a@b'
check 'block mode passes no match' test "$(block_case 0)" = "returned 0
exit 0"
check 'block mode returns 2 for a PII check killed by a signal' test "$(block_case 139)" = "returned 2
exit 0"

# The apply_patch body: a reader that failed gives 255 to the caller, which
# tells it from the lockfile filter's own 2, instead of an empty patch to scan.
extract_patch_added_lines() { printf '%s' "$1"; }
tool_patch_text() { printf '%s' "$patch_text"; return "$patch_status"; }
patch_text='+line' patch_status=0
content=$(tool_proposed_text '{}' apply_patch)
check 'a patch read cleanly is extracted' test "$?|$content" = '0|+line'
patch_text= patch_status=139
content=$(tool_proposed_text '{}' apply_patch)
check 'a patch reader killed by a signal returns 255' test "$?|$content" = '255|'

printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
