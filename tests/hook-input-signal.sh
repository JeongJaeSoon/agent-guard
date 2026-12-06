#!/bin/sh
# A forked process that dies by a signal before it runs anything gives its
# caller no output and a status above 128. Where a hook reads its event, asks
# git whether a directory is a repository, reads the content a tool proposes
# to write, or runs the PII check, that is not "nothing to check": the event
# is read once more, or the hook follows the infrastructure-failure policy.
# A preloaded fork wrapper (tests/fixtures/fork-crash.c) kills one chosen
# forked child of a hook call with SIGSEGV; the child is found by what it runs
# in a traced call with no crash. Each case runs for Claude and for Codex.
#
# The wrapper needs LD_PRELOAD (Linux); macOS keeps it from /bin/dash.
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
GUARD=${AGENT_GUARD_TEST_BINARY:-$ROOT/plugins/agent-guard/bin/agent-guard}
CASE=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-hook-signal.XXXXXX") || exit 1
CASE=$(CDPATH= cd -- "$CASE" && pwd -P)
trap 'rm -rf "$CASE"' 0 HUP INT TERM
pass=0 fail=0
ok() { pass=$((pass + 1)); printf 'ok - %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf 'not ok - %s\n' "$*"; }

if [ "$(uname -s)" != Linux ] || ! command -v cc >/dev/null 2>&1 \
    || ! cc -shared -fPIC -O2 -o "$CASE/fork-crash.so" "$ROOT/tests/fixtures/fork-crash.c" -ldl 2>/dev/null; then
  if [ "${CI:-}" = true ] && [ "$(uname -s)" = Linux ]; then
    bad 'a C compiler is required for the fork crash checks on Linux CI'
    printf '%s passed, %s failed\n' "$pass" "$fail"
    exit 1
  fi
  printf '# no LD_PRELOAD fork wrapper here; skipped fork crash checks\n'
  exit 0
fi

export HOME="$CASE/home" AGENT_GUARD_LOG_MODE=off AGENT_GUARD_RELEASE_CHECK=off
export AGENT_GUARD_GITLEAKS_BIN="$ROOT/tests/fixtures/mock-gitleaks"
# A looser setting reaches agent-facing commands only from the personal
# settings file. Each call's settings are written there before the call, so
# the crash wrapper counts the forks of the hook alone.
export AG_TEST_HOME_ROOT="$CASE"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
unset AGENT_GUARD_TRACKED_FILE_EXCEPTION AGENT_GUARD_DENY_READ_MODE AGENT_GUARD_INFRA_FAILURE_MODE \
  AGENT_GUARD_PII_HOOK_MODE AGENT_GUARD_PII_PROVIDER AGENT_GUARD_OUTPUT_REDACT AGENT_GUARD_PROMPT_GUARD_MODE \
  GREP_OPTIONS AI_AGENT
marker="AGENT_GUARD_TEST_""SECRET"
ssn="123-45-""6789"
REPO=$CASE/repo NR=$CASE/elsewhere
mkdir -p "$HOME" "$REPO/tests" "$NR"
printf 'name: placeholder\n' >"$REPO/tests/a.yaml"
(cd "$REPO" && git init -q . && git add tests \
  && git -c user.name=fixture -c user.email=fixture@example.invalid -c commit.gpgsign=false \
    -c core.hooksPath=/dev/null commit -q -m fixture \
  && printf 'token %s\n' "$marker" >w.txt) >/dev/null 2>&1 \
  || { bad 'could not build the fixture repository'; exit 1; }

# Inputs, as the hosts send them. The Stop event names the repository while
# the hook runs elsewhere.
jq -nc --arg d "$REPO" --arg m "$marker" '{session_id:"s1",hook_event_name:"PostToolUseFailure",tool_name:"Bash",
  tool_input:{command:"deploy"},tool_use_id:"toolu_1",error:("Exit code 1\ntoken " + $m),is_interrupt:false,cwd:$d}' >"$CASE/post-fail"
jq -nc --arg d "$REPO" --arg m "$marker" '{hook_event_name:"PostToolUse",tool_name:"Bash",tool_input:{command:"cat x"},
  tool_response:{stdout:("value " + $m),stderr:"",interrupted:false,isImage:false,noOutputExpected:false},cwd:$d}' >"$CASE/post-bash"
jq -nc --arg d "$REPO" --arg m "$marker" '{hook_event_name:"UserPromptSubmit",prompt:("token " + $m),cwd:$d}' >"$CASE/prompt"
jq -nc --arg d "$REPO" --arg m "$marker" '{hook_event_name:"PreToolUse",tool_name:"Write",
  tool_input:{file_path:($d + "/notes.txt"),content:("token " + $m)},cwd:$d}' >"$CASE/pre-write"
jq -nc --arg d "$REPO" '{hook_event_name:"Stop",stop_hook_active:false,cwd:$d}' >"$CASE/stop"
jq -nc --arg d "$REPO" --arg m "$marker" '{hook_event_name:"PreToolUse",tool_name:"MultiEdit",
  tool_input:{file_path:($d + "/notes.txt"),edits:[{old_string:"a",new_string:"x"},{old_string:"b",new_string:("token " + $m)}]},cwd:$d}' >"$CASE/pre-multiedit"
jq -nc --arg d "$REPO" --arg m "$marker" '{hook_event_name:"PreToolUse",tool_name:"apply_patch",
  tool_input:{command:("*** Begin Patch\n*** Add File: notes.txt\n+token " + $m + "\n*** End Patch\n")},cwd:$d}' >"$CASE/pre-applypatch"
jq -nc --arg d "$REPO" --arg s "$ssn" '{hook_event_name:"UserPromptSubmit",prompt:("my ssn " + $s),cwd:$d}' >"$CASE/prompt-pii"
jq -nc --arg d "$REPO" --arg s "$ssn" '{hook_event_name:"PreToolUse",tool_name:"Write",
  tool_input:{file_path:($d + "/notes.txt"),content:("ssn " + $s)},cwd:$d}' >"$CASE/pre-pii-write"
jq -nc --arg d "$REPO" --arg s "$ssn" '{hook_event_name:"PreToolUse",tool_name:"mcp__srv__tool",tool_input:{q:("ssn " + $s)},cwd:$d}' >"$CASE/pre-pii-mcp"

# $1 host, $2 hook command, $3 input file, $4 crash target (0 = none, "trace"
# records what each forked child runs), $5 hook working directory, then
# environment assignments. Sets status; out and err hold what it printed.
run_hook() {
  rh_host=$1 rh_sub=$2 rh_in=$3 rh_target=$4 rh_cwd=$5
  shift 5
  rm -rf "$CASE/forks" "$CASE/trace" "$CASE/state"
  rh_trace=
  [ "$rh_target" != trace ] || { rh_trace=$CASE/trace rh_target=0; }
  env "$@" "$ROOT/tests/helpers/agent-guard-personal" --run true
  (cd "$rh_cwd" && env "$@" XDG_STATE_HOME="$CASE/state/s" XDG_CACHE_HOME="$CASE/state/c" \
    AGENT_GUARD_WARNING_DIR="$CASE/state/w" AGENT_GUARD_HOOK_HOST="$rh_host" FC_COUNTER="$CASE/forks" \
    FC_TARGET="$rh_target" FC_TRACE="$rh_trace" LD_PRELOAD="$CASE/fork-crash.so" \
    "$GUARD" "$rh_sub" <"$rh_in" >"$CASE/out" 2>"$CASE/err")
  status=$?
}
forks() { wc -c <"$CASE/forks" 2>/dev/null | tr -d ' ' || echo 0; }
# The fork index whose child is pid $1.
fork_of() { awk -v p="child=$1" '$1 == "#FC" && $4 == p { print $2; exit }' "$CASE/trace"; }
# "pid ppid" of the first program whose command line, with its arguments
# joined by spaces, starts with $1.
exec_of() {
  awk -v w="$1" '$1 == "#EX" {
      c = $0; sub(/^#EX pid=[0-9]+ ppid=[0-9]+ /, "", c)
      if (index(c, w) == 1) { sub(/^pid=/, "", $2); sub(/^ppid=/, "", $3); print $2, $3; exit }
    }' "$CASE/trace"
}
said() { grep -Fq -- "$1" "$CASE/err"; }

for host in claude codex; do
  # The reader of the event dies before it reads anything: the event is read
  # again, and the call decides as it does with no crash.
  for c in post-fail:hook-post-tool-failure:REPO post-bash:hook-post-tool:REPO prompt:hook-user-prompt:REPO \
      pre-write:hook-pre-tool:REPO stop:hook-stop:NR; do
    name=${c%%:*} rest=${c#*:} sub=${rest%%:*} where=${rest#*:}
    [ "$where" = REPO ] && dir=$REPO || dir=$NR
    run_hook "$host" "$sub" "$CASE/$name" trace "$dir"
    base=$status
    cp "$CASE/out" "$CASE/base-out"
    set -- $(exec_of 'cat ')
    reader=$(fork_of "${1:-x}") sub_shell=$(fork_of "${2:-x}")
    if [ -z "$reader" ] || [ -z "$sub_shell" ]; then
      bad "$host $name: found no forked reader of the hook input"
      continue
    fi
    case "$name:$base" in
      post-fail:0|post-bash:0|*:2) ;;
      *) bad "$host $name: unexpected status with no crash ($base)"; continue ;;
    esac
    changed=
    for n in "$sub_shell" "$reader"; do
      run_hook "$host" "$sub" "$CASE/$name" "$n" "$dir"
      [ "$status" = "$base" ] && cmp -s "$CASE/out" "$CASE/base-out" || changed="$changed $n:$status"
    done
    if [ -z "$changed" ]; then
      ok "$host $name: a reader of the event killed before it read decides as a call with no crash"
    else
      bad "$host $name: a killed reader changed the decision (fork:status)$changed"
    fi
  done

  # Nothing to read again: each hook follows its policy. With no crash an
  # empty event is still an empty event.
  for c in pre:hook-pre-tool:0 post:hook-post-tool:2 post-fail:hook-post-tool-failure:0 \
      prompt:hook-user-prompt:2 stop:hook-stop:0; do
    name=${c%%:*} rest=${c#*:} sub=${rest%%:*} want=${rest#*:}
    run_hook "$host" "$sub" /dev/null trace "$NR"
    if [ "$status" != 0 ] || said 'could not be read again'; then
      bad "$host $name: control: an empty event with no crash (status $status)"
      continue
    fi
    set -- $(exec_of 'cat ')
    reader=$(fork_of "${1:-x}")
    [ -n "$reader" ] || { bad "$host $name: found no forked reader of an empty event"; continue; }
    run_hook "$host" "$sub" /dev/null "$reader" "$NR"
    if [ "$status" = "$want" ] && said 'could not be read again'; then
      ok "$host $name: an event lost to a killed reader follows the policy (status $want)"
    else
      bad "$host $name: an event lost to a killed reader (status $status, want $want)"
      sed 's/^/  stderr: /' "$CASE/err"
    fi
    if [ "$name" = stop ]; then
      run_hook "$host" "$sub" /dev/null "$reader" "$NR" AGENT_GUARD_INFRA_FAILURE_MODE=closed
      if [ "$status" = 2 ]; then ok "$host stop: closed policy blocks a lost event"; else bad "$host stop: closed policy, lost event (status $status)"; fi
    fi
  done

  # git asked whether the session directory is a repository dies: the changed
  # files were not scanned, which is not "not a repository".
  run_hook "$host" hook-stop "$CASE/stop" trace "$NR"
  set -- $(exec_of 'git rev-parse --is-inside-work-tree')
  check_fork=$(fork_of "${1:-x}")
  if [ "$status" != 2 ] || [ -z "$check_fork" ]; then
    bad "$host stop: control: blocks with no crash and asks git (status $status, fork $check_fork)"
  else
    run_hook "$host" hook-stop "$CASE/stop" "$check_fork" "$NR"
    if [ "$status" = 0 ] && said 'could not be scanned'; then
      ok "$host stop: a killed repository check is reported as not scanned (open by default for Stop)"
    else
      bad "$host stop: a killed repository check (status $status)"
    fi
    run_hook "$host" hook-stop "$CASE/stop" "$check_fork" "$NR" AGENT_GUARD_INFRA_FAILURE_MODE=closed
    if [ "$status" = 2 ]; then ok "$host stop: closed policy blocks a killed repository check"; else bad "$host stop: closed policy, killed repository check (status $status)"; fi
  fi

  # The process that reads the content a tool proposes dies. jq may be a
  # static program the wrapper cannot trace, so every fork is tried.
  for tool in MultiEdit:pre-multiedit apply_patch:pre-applypatch; do
    label=${tool%%:*} name=${tool#*:}
    run_hook "$host" hook-pre-tool "$CASE/$name" 0 "$REPO" AGENT_GUARD_PII_HOOK_MODE=off
    total=$(forks)
    if [ "$status" != 2 ]; then
      bad "$host $label: control: blocks with no crash (status $status)"
      continue
    fi
    reader= odd= n=1
    while [ "$n" -le "$total" ]; do
      run_hook "$host" hook-pre-tool "$CASE/$name" "$n" "$REPO" AGENT_GUARD_PII_HOOK_MODE=off
      if said "proposed $label content could not be read"; then
        [ "$status" = 2 ] || odd="$odd $n:$status"
        reader=$n
      fi
      n=$((n + 1))
    done
    if [ -n "$reader" ] && [ -z "$odd" ]; then
      ok "$host $label: a killed reader of the proposed content follows the scan policy"
    else
      bad "$host $label: a killed reader of the proposed content (fork:status)$odd; reader fork ${reader:-none}"
    fi
  done

  # The PII check: whichever forked process dies, the hook never ends with a
  # signal status, which the host would not read as a block.
  for c in prompt-pii:hook-user-prompt pre-pii-write:hook-pre-tool pre-pii-mcp:hook-pre-tool; do
    name=${c%%:*} sub=${c#*:}
    run_hook "$host" "$sub" "$CASE/$name" 0 "$REPO" AGENT_GUARD_PII_HOOK_MODE=block
    total=$(forks)
    if [ "$status" != 2 ] || ! said 'PII'; then
      bad "$host $name: control: blocks PII with no crash (status $status)"
      continue
    fi
    odd= pii_fork= n=1
    while [ "$n" -le "$total" ]; do
      run_hook "$host" "$sub" "$CASE/$name" "$n" "$REPO" AGENT_GUARD_PII_HOOK_MODE=block
      case "$status" in 0|2) ;; *) odd="$odd $n:$status" ;; esac
      if said 'was not checked for PII'; then
        [ "$status" = 2 ] || odd="$odd $n:$status"
        [ -n "$pii_fork" ] || pii_fork=$n
      fi
      n=$((n + 1))
    done
    if [ -z "$odd" ] && [ -n "$pii_fork" ]; then
      ok "$host $name: a killed process of the PII check follows the scan policy, and no crash ends the hook with a signal status ($total forks)"
    else
      bad "$host $name: a crash ended the hook otherwise (fork:status)$odd; PII check fork ${pii_fork:-none}"
      continue
    fi
    run_hook "$host" "$sub" "$CASE/$name" "$pii_fork" "$REPO" AGENT_GUARD_PII_HOOK_MODE=block AGENT_GUARD_INFRA_FAILURE_MODE=open
    if [ "$status" = 0 ] && [ "$(jq -s length "$CASE/out" 2>/dev/null)" = 1 ] && grep -Fq 'was not checked for PII' "$CASE/out"; then
      ok "$host $name: open policy gives one response that says the PII check did not run"
    else
      bad "$host $name: open policy, killed PII check (status $status)"
      sed 's/^/  stdout: /' "$CASE/out"
    fi
  done
done
printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
