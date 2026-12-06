#!/bin/sh
# A scan whose input or scanner process dies by a signal gives no verdict.
# Hook text and produced input reach the scanner from a private file, so a
# writer that dies cannot leave the scanner an empty stream; a scanner killed
# by a signal is run once more on the same bytes, and a second signal follows
# the infrastructure-failure policy. A signal never stores a clean verdict.
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
GUARD=${AGENT_GUARD_TEST_BINARY:-$ROOT/plugins/agent-guard/bin/agent-guard}
CASE=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-scan-signal.XXXXXX") || exit 1
CASE=$(CDPATH= cd -- "$CASE" && pwd -P)
trap 'rm -rf "$CASE"' 0 HUP INT TERM
mkdir -p "$CASE/bin" "$CASE/catbin" "$CASE/home" "$CASE/w"
export HOME="$CASE/home" XDG_STATE_HOME="$CASE/state" AGENT_GUARD_LOG_MODE=on
export AGENT_GUARD_RELEASE_CHECK=off AGENT_GUARD_PII_HOOK_MODE=off
export AGENT_GUARD_WARNING_DIR="$CASE/warnings"
cp "$ROOT/plugins/agent-guard/config/gitleaks.toml" "$CASE/gitleaks.toml"
export AGENT_GUARD_GITLEAKS_CONFIG="$CASE/gitleaks.toml"
export AGENT_GUARD_GITLEAKS_BIN="$CASE/bin/gitleaks"
export FAKE_GITLEAKS_CALLS="$CASE/calls"
unset AI_AGENT AGENT_GUARD_SCAN_CACHE AGENT_GUARD_INFRA_FAILURE_MODE GITLEAKS_CONFIG_TOML \
  FAKE_GITLEAKS_STDIN_EXIT FAKE_GITLEAKS_STDIN_NOISE FAKE_GITLEAKS_STDIN_SEGV_ONCE \
  FAKE_GITLEAKS_STDIN_SAVE AGENT_GUARD_GITLEAKS_HELPER
# A looser setting reaches agent-facing commands only from the personal
# settings file; the shim writes each call's settings under this HOME.
export AG_TEST_CLI="$GUARD" AG_TEST_HOME_ROOT="$CASE"
GUARD="$ROOT/tests/helpers/agent-guard-personal"
STORE="$XDG_STATE_HOME/agent-guard/gitleaks-clean"
pass=0 fail=0
ok() { pass=$((pass + 1)); printf 'ok - %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf 'not ok - %s\n' "$*"; }
check() { label=$1; shift; if "$@"; then ok "$label"; else bad "$label"; sed 's/^/  stderr: /' "$CASE/err"; fi; }
scans() { grep -cx stdin "$FAKE_GITLEAKS_CALLS" 2>/dev/null || :; }
entries() { ls "$STORE" 2>/dev/null | grep -cE '^[0-9a-f]{64}$' || :; }
reset() {
  rm -rf "$XDG_STATE_HOME" "$AGENT_GUARD_WARNING_DIR" "$CASE/once" "$CASE/cat-once" "$CASE/saved" \
    "$CASE/unlinked" "$CASE/locked"
  : >"$FAKE_GITLEAKS_CALLS"
}
marker="AGENT_GUARD_TEST_""SECRET"
seq_n=0
# $1 hook, $2 tool input JSON; prints the hook status.
hook_status() {
  seq_n=$((seq_n + 1))
  jq -nc --arg t "$1" --argjson i "$2" --arg d "$CASE/w" --arg s "scan-signal-$seq_n" \
    '{tool_name:$t,tool_input:$i,cwd:$d,session_id:$s}' >"$CASE/in"
  (cd "$CASE/w" && AGENT_GUARD_HOOK_HOST=claude AG_TEST_SHELL="${GUARD_SHELL:-}" "$GUARD" "$3" \
    <"$CASE/in" >"$CASE/out" 2>"$CASE/err")
  echo $?
}
bash_status() { hook_status Bash "$(jq -nc --arg c "$1" '{command:$c}')" hook-pre-tool; }
# Prints "scans it started:hook status".
scan_and_status() {
  before=$(scans)
  s=$(bash_status "$1")
  echo "$(($(scans) - before)):$s"
}
err_has() { grep -Fq "$1" "$CASE/err"; }

if ! command -v cc >/dev/null 2>&1 \
    || ! cc -O2 -o "$CASE/bin/gitleaks" "$ROOT/bench/process-count/fake-gitleaks.c" 2>/dev/null; then
  # The signal comes from a native stand-in, and the cache trusts only one.
  if [ "${CI:-}" = true ] && [ "$(uname -s)" = Linux ]; then
    bad 'a C compiler is required for the scan signal checks on Linux CI'
  else
    printf '# no C compiler; skipped scan signal checks\n'
  fi
  printf '%s passed, %s failed\n' "$pass" "$fail"
  [ "$fail" -eq 0 ]
  exit
fi

# --- the scanner dies by a signal ------------------------------------------
reset
check 'a scanner killed by SIGSEGV once is scanned again and a clean command passes' \
  test "$(FAKE_GITLEAKS_STDIN_SEGV_ONCE="$CASE/once" FAKE_GITLEAKS_STDIN_SAVE="$CASE/saved" \
    scan_and_status 'git grep -n parkTurnRequests')" = 2:0
check 'the second scan reads the same bytes as the first' \
  test "$(cat "$CASE/saved")" = "$(printf '%s\n%s' 'git grep -n parkTurnRequests' 'git grep -n parkTurnRequests')"
reset
check 'a secret found on the second scan blocks' \
  test "$(FAKE_GITLEAKS_STDIN_SEGV_ONCE="$CASE/once" scan_and_status "echo $marker")" = 2:2
check 'the block after a scanner signal is a finding' err_has 'secret-like value detected'
for mode in '' closed; do
  reset
  check "a scanner killed by SIGSEGV twice blocks under the ${mode:-default} policy, after two scans" \
    test "$(AGENT_GUARD_INFRA_FAILURE_MODE=$mode FAKE_GITLEAKS_STDIN_EXIT=segv \
      scan_and_status 'echo twice')" = 2:2
  check "the ${mode:-default} policy names a scanner failure" \
    err_has 'scanner infrastructure failed before it could verify the command'
done
reset
check 'a scanner killed by SIGSEGV twice continues under the open policy, after two scans' \
  test "$(AGENT_GUARD_INFRA_FAILURE_MODE=open FAKE_GITLEAKS_STDIN_EXIT=segv \
    scan_and_status 'echo open')" = 2:0
check 'the open policy says it continues' err_has 'continuing'
check 'forced scanner results stay inside their own case' \
  test -z "${FAKE_GITLEAKS_STDIN_EXIT-}${FAKE_GITLEAKS_STDIN_SEGV_ONCE-}${AGENT_GUARD_INFRA_FAILURE_MODE-}"

# --- no clean verdict is stored for a signal --------------------------------
if [ -x /usr/bin/shasum ] || [ -x /usr/bin/sha256sum ]; then
  reset
  (AGENT_GUARD_INFRA_FAILURE_MODE=open FAKE_GITLEAKS_STDIN_EXIT=segv bash_status 'echo no-store' >/dev/null)
  check 'two scanner signals store no clean verdict' test "$(entries)" = 0
  check 'the same command is scanned again afterwards' \
    test "$(scan_and_status 'echo no-store')" = 1:0
  reset
  (FAKE_GITLEAKS_STDIN_SEGV_ONCE="$CASE/once" bash_status 'echo retried' >/dev/null)
  n=$(entries)
  check 'a clean second scan stores its verdict like any complete scan' \
    test "$(scan_and_status 'echo retried')" = "0:0"
  check 'that verdict is the only entry' test "$n" = 1
fi

# --- the writer of the scanned bytes dies by a signal -----------------------
# A cat that dies by SIGSEGV once, when asked for a private scan file holding
# the marker: the writer of the scanner's input, as filter_lockfile_hashes
# runs it for proposed and written file content.
printf '%s\n' '#!/bin/sh' \
  'case "${2:-}" in' \
  '  */agent-guard-run.*/agent-guard.*)' \
  '    if [ -n "${CAT_UNLINK_OUT:-}" ]; then' \
  '      for f in "${2%/*}"/agent-guard.*; do [ "$f" = "$2" ] || rm -f "$f"; done; : >"$CAT_UNLINK_OUT"' \
  '    fi' \
  '    if { [ -n "${CAT_SEGV_ALWAYS:-}" ] || [ ! -e "$CAT_SEGV_ONCE" ]; } && grep -q "$CAT_SEGV_MARKER" "$2" 2>/dev/null; then' \
  '      : >"$CAT_SEGV_ONCE"; kill -SEGV $$' \
  '    fi ;;' \
  'esac' \
  "exec $(command -v cat) \"\$@\"" >"$CASE/catbin/cat"
chmod +x "$CASE/catbin/cat"
export CAT_SEGV_ONCE="$CASE/cat-once" CAT_SEGV_MARKER="$marker"

reset
write_input=$(jq -nc --arg p "$CASE/w/notes.txt" --arg c "token $marker" '{file_path:$p,content:$c}')
check 'proposed Write content whose writer died by SIGSEGV is written again and blocks' \
  test "$(PATH="$CASE/catbin:$PATH" hook_status Write "$write_input" hook-pre-tool)" = 2
check 'the writer signal happened' test -e "$CASE/cat-once"
check 'the Write block is a finding' err_has 'secret-like'

reset
check 'proposed Write content whose writer dies by SIGSEGV every time is not scanned clean' \
  test "$(CAT_SEGV_ALWAYS=1 PATH="$CASE/catbin:$PATH" hook_status Write "$write_input" hook-pre-tool)" = 2
check 'the writer that never finished is a scanner failure' \
  err_has 'scanner infrastructure failed before it could verify the command'

reset
printf 'token %s\n' "$marker" >"$CASE/w/written.txt"
written_input=$(jq -nc --arg p "$CASE/w/written.txt" --arg c "token $marker" '{file_path:$p,content:$c}')
(PATH="$CASE/catbin:$PATH" hook_status Write "$written_input" hook-post-tool >/dev/null)
check 'the writer signal happened for a written file' test -e "$CASE/cat-once"
check 'a written file whose scan writer died by SIGSEGV is scanned again and reported' \
  err_has 'the file this tool call wrote contains secret-like values'

reset
clean_input=$(jq -nc --arg p "$CASE/w/clean.txt" --arg c 'plain text' '{file_path:$p,content:$c}')
check 'must-pass control: clean proposed Write content passes' \
  test "$(PATH="$CASE/catbin:$PATH" hook_status Write "$clean_input" hook-pre-tool)" = 0
check 'must-pass control: a clean command passes with one scan' \
  test "$(scan_and_status 'ls -la')" = 1:0
check 'must-fail control: a secret command with no signal blocks after one scan' \
  test "$(scan_and_status "echo $marker")" = 1:2
reset
check 'must-fail control: proposed Write content with a secret and no signal blocks' \
  test "$(hook_status Write "$write_input" hook-pre-tool)" = 2
check 'no writer signal happened in the must-fail control' test ! -e "$CASE/cat-once"

# --- the private file cannot be opened, or emptied once scanned ------------
# A cat that removes the file it writes to: the scan cannot open it. That is a
# scanner error under the policy in every shell, never a finding.
for sh_run in '' bash; do
  [ -z "$sh_run" ] || { command -v bash >/dev/null 2>&1 && [ "$(head -c 2 "$AG_TEST_CLI")" = '#!' ]; } || continue
  name=${sh_run:-default shell}
  reset
  check "a scan file that cannot be opened is a scanner error ($name)" \
    test "$(GUARD_SHELL=$sh_run CAT_UNLINK_OUT="$CASE/unlinked" PATH="$CASE/catbin:$PATH" hook_status Write "$clean_input" hook-pre-tool)" = 2
  check "the scan file was removed ($name)" test -e "$CASE/unlinked"
  check "the hook says that scan did not run ($name)" \
    err_has 'scanner infrastructure failed before it could verify the command'
  check "the open policy continues past that scan ($name)" \
    test "$(AGENT_GUARD_INFRA_FAILURE_MODE=open GUARD_SHELL=$sh_run CAT_UNLINK_OUT="$CASE/unlinked" PATH="$CASE/catbin:$PATH" \
      hook_status Write "$clean_input" hook-pre-tool)" = 0
done

# A scanner that removes its input file and makes the run directory read-only:
# emptying the file afterwards fails, and the verdict still comes back.
printf '%s\n' '#!/bin/sh' \
  'if [ "${1:-}" = stdin ] && [ ! -e "$LOCK_TMP/../locked" ]; then' \
  '  for d in "$LOCK_TMP"/agent-guard-run.*; do' \
  '    rm -f "$d"/agent-guard.*; chmod 500 "$d"; : >"$LOCK_TMP/../locked"' \
  '  done' \
  'fi' \
  "exec \"$CASE/bin/gitleaks\" \"\$@\"" >"$CASE/lock-gitleaks"
chmod +x "$CASE/lock-gitleaks"
locked_status() {
  mkdir -p "$CASE/tmp"
  (TMPDIR="$CASE/tmp" LOCK_TMP="$CASE/tmp" AGENT_GUARD_GITLEAKS_BIN="$CASE/lock-gitleaks" bash_status "$1")
  chmod -R u+rwx "$CASE/tmp"
  rm -rf "$CASE/tmp"
}
reset
check 'a clean scan whose file cannot be emptied afterwards still passes' \
  test "$(locked_status 'ls -la')" = 0
check 'the run directory was made read-only' test -e "$CASE/locked"
reset
check 'a finding whose file cannot be emptied afterwards still blocks' \
  test "$(locked_status "echo $marker")" = 2
check 'that block is the finding' err_has 'secret-like'

# --- hook text in other hooks and limits on the private file ----------------
reset
jq -nc --arg p 'please summarize the notes' --arg d "$CASE/w" --arg s scan-signal-prompt \
  '{prompt:$p,cwd:$d,session_id:$s}' >"$CASE/prompt-in"
before=$(scans)
(cd "$CASE/w" && FAKE_GITLEAKS_STDIN_SEGV_ONCE="$CASE/once" AGENT_GUARD_HOOK_HOST=claude \
  "$GUARD" hook-user-prompt <"$CASE/prompt-in" >"$CASE/out" 2>"$CASE/err")
prompt_status=$?
check 'a user prompt whose scanner died by SIGSEGV once is scanned again and passes' \
  test "$(($(scans) - before)):$prompt_status" = 2:0

# A file size limit below the text stops the write of the private file: that
# ends only the writing subshell, and the scan that could not run follows the
# policy instead of ending the hook. The state caches are written first.
reset
bash_status 'ls' >/dev/null
long="echo $(awk 'BEGIN { for (i = 0; i < 3000; i++) printf "word%d ", i }')"
jq -nc --arg c "$long" --arg d "$CASE/w" --arg s scan-signal-long \
  '{tool_name:"Bash",tool_input:{command:$c},cwd:$d,session_id:$s}' >"$CASE/long-in"
(cd "$CASE/w" && ulimit -f 16 && AGENT_GUARD_HOOK_HOST=claude "$GUARD" hook-pre-tool \
  <"$CASE/long-in" >"$CASE/out" 2>"$CASE/err")
long_status=$?
check 'a command longer than the file size limit is a scan that did not run, under the policy' \
  test "$long_status" = 2
check 'the hook says the command was not checked and refuses it' \
  err_has 'deny-bash-patterns scan failed; refusing to allow command'

# No private file (mktemp -d fails, so there is no run directory): the
# repository's staged text is not scanned through a pipe instead.
mkdir -p "$CASE/stub" "$CASE/repo"
printf '#!/bin/sh\n[ "$1" != -d ] || exit 1\nexec "%s" "$@"\n' "$(command -v mktemp)" >"$CASE/stub/mktemp"
chmod +x "$CASE/stub/mktemp"
git -C "$CASE/repo" -c init.templateDir= init -q
printf 'plain text\n' >"$CASE/repo/notes.txt"
git -C "$CASE/repo" add notes.txt
(cd "$CASE/repo" && PATH="$CASE/stub:$PATH" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null \
  "$GUARD" scan-staged >"$CASE/out" 2>"$CASE/err")
staged_status=$?
check 'staged text with no private file to scan it from is a scanner error' test "$staged_status" = 2
check 'the scan says it had no private file' err_has 'no private file to scan staged added lines from'
(cd "$CASE/repo" && GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null "$GUARD" scan-staged >/dev/null 2>"$CASE/err")
check 'must-pass control: the same staged text scans clean with a run directory' test "$?" = 0

check 'no forced result or PATH leaked out of a case' \
  test -z "${FAKE_GITLEAKS_STDIN_EXIT-}${FAKE_GITLEAKS_STDIN_SEGV_ONCE-}${AGENT_GUARD_INFRA_FAILURE_MODE-}${CAT_SEGV_ALWAYS-}" -a "$(command -v cat)" != "$CASE/catbin/cat"
printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
