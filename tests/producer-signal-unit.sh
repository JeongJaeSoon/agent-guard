#!/bin/sh
# The record a failed process of the Bash command check leaves for its hook
# call (producer_signal_*), the file that feeds text to a command with no
# forked writer (text_pipe), and the clean-verdict and deny-path caches,
# which store nothing from a check run with such a record. Only these function
# bodies are sourced; the infrastructure-failure handler is a stub that
# records what it was asked.
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
SOURCE=${AGENT_GUARD_UNIT_SOURCE:-"$ROOT/plugins/agent-guard/bin/agent-guard"}
CASE=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-producer-signal.XXXXXX") || exit 1
CASE=$(CDPATH= cd -- "$CASE" && pwd -P)
trap 'rm -rf "$CASE"' 0 HUP INT TERM
mkdir "$CASE/fn"
sh "$ROOT/tests/helpers/extract-functions.sh" "$SOURCE" "$CASE/fn" producer_signal_reset \
  producer_signal_mark producer_signal_seen text_pipe private_writes_begin private_writes_end \
  rundir_temp_file gitleaks_clean_cache_store deny_path_cache_store deny_path_cache_complete \
  extract_added_lines handle_hook_infrastructure_failure || exit 1
for f in "$CASE"/fn/*.sh; do . "$f"; done
pass=0 fail=0
ok() { pass=$((pass + 1)); printf 'ok - %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf 'not ok - %s\n' "$*"; }
check() { label=$1; shift; if "$@"; then ok "$label"; else bad "$label"; fi; }

PROGRAM=agent-guard HOOK_INPUT= AG_UMASK=022 AG_STATE_DIR=
PRODUCER_SIGNAL_FILE= PRODUCER_SIGNAL_STUCK= PRODUCER_SIGNAL_ATTEMPT= GREP_TEXT_FILE=
handle_hook_infrastructure_failure() { printf '%s\n' "$3" >>"$CASE/infra"; return 0; }
infra_said() { grep -Fq "$1" "$CASE/infra" 2>/dev/null; }
# A new private run directory, as each hook call has.
new_call() {
  rm -rf "$CASE/run" "$CASE/infra"
  mkdir -m 700 "$CASE/run"
  AGENT_GUARD_RUNDIR=$CASE/run GREP_TEXT_FILE=
}
marked() { producer_signal_seen; }
unmarked() { ! producer_signal_seen; }

new_call
producer_signal_reset
check 'a new call records a check in progress in its private run directory' \
  test "$?:$PRODUCER_SIGNAL_FILE:$(cat "$CASE/run/producer-ok")" = "0:$CASE/run/producer-ok:1"
check 'a new call starts unmarked' unmarked
check 'text_pipe gets a private file of this run directory' test -f "$GREP_TEXT_FILE"
producer_signal_mark 1
check 'a status of 128 or less passes through' test "$?" = 1
check 'a status of 128 or less leaves the check unmarked' unmarked
producer_signal_mark 139
check 'a status above 128 passes through' test "$?" = 139
check 'a status above 128 marks the check' marked
producer_signal_reset again
check 'the run again starts unmarked' unmarked
producer_signal_mark 141
check 'the run again is marked by its own failed process' marked

new_call
ln -s "$CASE/elsewhere" "$CASE/run/producer-ok"
producer_signal_reset
check 'a link already at the record path reads as marked, with no policy notice yet' \
  sh -c '[ "$1" = 0 ] && [ ! -e "$2" ]' _ "$?" "$CASE/infra"
check 'a link already at the record path marks the first run' marked
producer_signal_reset again
check 'the run again refuses a linked record and follows the policy, writing nothing through the link' \
  sh -c '[ "$1" = 1 ] && grep -Fq "no private file to record" "$2" && [ ! -e "$3" ]' _ "$?" "$CASE/infra" "$CASE/elsewhere"

new_call
printf 1 >"$CASE/run/producer-ok"
producer_signal_reset
check 'a record this call did not write reads as marked' marked
producer_signal_reset again
check 'the run again owns the record and starts unmarked' unmarked

new_call
AGENT_GUARD_RUNDIR=$CASE/missing
producer_signal_reset
check 'no run directory follows the infrastructure policy at once' test "$?" = 1
check 'no run directory names the missing record' infra_said 'no private file to record'
check 'no run directory leaves nothing that reads as a record' test -z "$PRODUCER_SIGNAL_FILE$PRODUCER_SIGNAL_STUCK"

new_call
# Under the limit the stub reports on standard output, which is a pipe;
# bash 3.2 puts the text of its failed write in front of the next output.
got=$( (ulimit -f 0) 2>/dev/null && ulimit -f 0 2>/dev/null
  handle_hook_infrastructure_failure() { echo policy; }
  producer_signal_reset; echo "alive:$?")
check 'a file size limit of 0 fails the record, not the shell, and follows the policy' \
  sh -c 'case $1 in *policy:alive:1) exit 0 ;; esac; exit 1' _ "$(printf '%s' "$got" | tr '\n' :)"

new_call
producer_signal_reset
rm -f "$CASE/run/producer-ok"
mkdir "$CASE/run/producer-ok"
producer_signal_mark 139
check 'a mark that cannot be written passes the status through' test "$?" = 139
check 'a mark that cannot be written follows the infrastructure policy' infra_said 'could not record it'
check 'a record that is not a regular file reads as marked' marked

new_call
producer_signal_reset
text_pipe 'alpha beta' grep -qx 'alpha beta'
check 'text_pipe gives the command the text as one line' test "$?" = 0
{ text_pipe 'x' sh -c 'kill -s SEGV $$'; } 2>/dev/null
check 'text_pipe passes through a command that died by a signal' test "$?" = 139
check 'text_pipe marks a command that died by a signal' marked
producer_signal_reset again
GREP_TEXT_FILE=$CASE/missing/text
text_pipe 'x' grep -q x
check 'a text text_pipe could not write gives 2, not the pipe' test "$?" = 2
check 'a text text_pipe could not write marks the check' marked
producer_signal_reset again
: >"$CASE/write-only"
chmod 200 "$CASE/write-only"
GREP_TEXT_FILE=$CASE/write-only
if [ -r "$CASE/write-only" ]; then
  ok 'skipped: a write-only file stays readable here (root)'
  ok 'skipped: a write-only file stays readable here (root)'
else
  text_pipe 'x' grep -q y 2>/dev/null
  check 'a text text_pipe cannot open again gives 2, not no match' test "$?" = 2
  check 'a text text_pipe cannot open again marks the check' marked
fi
producer_signal_reset again
# A readable file: one that could not be read again would give 2 anyway.
GREP_TEXT_FILE=$CASE/limit-text
long=$(awk 'BEGIN { for (i = 0; i < 600; i++) printf "word%d ", i }')
got=$( (ulimit -f 1) 2>/dev/null && ulimit -f 1 2>/dev/null; text_pipe "$long" wc -l; echo "alive:$?")
check 'a text over the file size limit fails the write, not the shell, and gives 2' \
  test "$(printf '%s' "$got" | tr -d ' ' | tr '\n' :)" = 'alive:2'
check 'a text over the file size limit marks the check' marked

# Added-line extraction through the private file: a failed extractor is a
# scan that could not run (2), which the scan protocol never reads as a
# finding (1).
filter_lockfile_records() { cat "$2"; }
new_call
producer_signal_reset
extract_added_records() { echo added; }
check 'control: extracted lines reach the scan' test "$(extract_added_lines):$?" = added:0
extract_added_records() { return 1; }
extract_added_lines >/dev/null
check 'an extractor that fails gives 2, not the finding status' test "$?" = 2
check 'an extractor that fails without a signal leaves the check unmarked' unmarked
extract_added_records() { sh -c 'kill -s SEGV $$'; }
{ extract_added_lines >/dev/null; } 2>/dev/null
check 'an extractor that dies by a signal gives 2' test "$?" = 2
check 'an extractor that dies by a signal marks the check' marked

# The clean-verdict cache: a marked check returns before any store step.
gitleaks_hook_scan_dir() { : >"$CASE/store-reached"; return 1; }
GITLEAKS_CLEAN_CACHE_FILE=$CASE/clean-entry
new_call
producer_signal_reset
rm -f "$CASE/store-reached"
gitleaks_clean_cache_store
check 'control: an unmarked check reaches the clean-verdict store' test -e "$CASE/store-reached"
producer_signal_mark 139
rm -f "$CASE/store-reached"
gitleaks_clean_cache_store
check 'a marked check stores no clean verdict' test ! -e "$CASE/store-reached"

# The deny-path regex cache: a marked check publishes no regex file.
deny_path_command_regex_set() { dcr_regex="re-$1"; }
printf '%s\n' '# comment' one two >"$CASE/deny-read-paths"
DENY_READ_PATHS=$CASE/deny-read-paths
new_call
producer_signal_reset
dpc_file=$CASE/dpc-unmarked
deny_path_cache_store literal
check 'control: an unmarked check publishes the deny-path regexes' \
  test "$(cat "$dpc_file" 2>/dev/null)" = "re-one
re-two"
producer_signal_mark 139
dpc_file=$CASE/dpc-marked
deny_path_cache_store literal
check 'a marked check publishes no deny-path regex file and leaves no partial one' \
  sh -c '[ ! -e "$1" ] && ! ls "$1".* >/dev/null 2>&1' _ "$dpc_file"

# The policy handler itself: a marked first run holds its notice (and a
# closed-policy block) for the run again, which reports.
. "$CASE/fn/handle_hook_infrastructure_failure.sh"
begin_infrastructure_failure() { printf '%s\n' "$2" >>"$CASE/begun"; INFRA_FAILURE_NOTICE=; }
HOOK_SCANNER_UNAVAILABLE=0 PRE_TOOL_UNRESOLVED_READ= INFRA_FAILURE_NOTICE_EMITTED=0
new_call
rm -f "$CASE/begun"
producer_signal_reset
handle_hook_infrastructure_failure PreToolUse '' 'clean first run'
check 'control: an unmarked first run follows the policy' grep -Fqx 'clean first run' "$CASE/begun"
producer_signal_mark 139
handle_hook_infrastructure_failure PreToolUse '' 'marked first run'
check 'a marked first run holds its policy notice for the run again' sh -c '! grep -Fq "marked first run" "$1"' _ "$CASE/begun"
producer_signal_reset again
producer_signal_mark 139
handle_hook_infrastructure_failure PreToolUse '' 'marked run again'
check 'a marked run again follows the policy' grep -Fqx 'marked run again' "$CASE/begun"
new_call
rm -f "$CASE/begun"
producer_signal_reset
producer_signal_mark 139
rm -f "$CASE/run/producer-ok"
ln -s "$CASE/elsewhere" "$CASE/run/producer-ok"
producer_signal_reset again
check 'a run again that cannot start follows the policy' grep -Fq 'no private file to record' "$CASE/begun"

printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
