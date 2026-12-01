#!/bin/sh
# A forked process of the Bash command check that dies by a signal before it
# runs anything gives no result, never "nothing to block": the check runs once
# more, and a second failure follows the infrastructure-failure policy. A
# preloaded fork wrapper (tests/fixtures/fork-crash.c) kills the Nth forked
# child of one hook call with SIGSEGV, for every N the call reaches, and each
# must-block command below stays blocked. Controls show each call blocks with
# no crash, plain commands pass, and a call after a crashed one checks once.
#
# The commands were chosen so that, run against the hook before this check
# was added, they reach together the 53 places where such a crash let the
# command through: the function and line of the forked process, from a traced
# run aligned to the untraced fork order (forks the trace could not place
# counted by program). The count after each name is how many of the 53 it
# reaches; most are shared by several commands.
#
# The wrapper needs LD_PRELOAD (Linux); macOS keeps it from /bin/dash.
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
GUARD=${AGENT_GUARD_TEST_BINARY:-$ROOT/plugins/agent-guard/bin/agent-guard}
CASE=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-gate-signal.XXXXXX") || exit 1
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
# The wrapper itself: the first fork of a command substitution dies by SIGSEGV.
(FC_COUNTER="$CASE/probe" FC_TARGET=1 LD_PRELOAD="$CASE/fork-crash.so" sh -c 'x=$(echo y); exit $?') 2>/dev/null
probe=$?
if [ "$probe" -eq 139 ]; then ok 'the fork wrapper kills the chosen child by SIGSEGV'; else bad "the fork wrapper did not kill the child (status $probe)"; fi

export HOME="$CASE/home" AGENT_GUARD_LOG_MODE=off AGENT_GUARD_RELEASE_CHECK=off
export AGENT_GUARD_GITLEAKS_BIN="$ROOT/tests/fixtures/mock-gitleaks"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
unset AGENT_GUARD_TRACKED_FILE_EXCEPTION AGENT_GUARD_DENY_READ_MODE AGENT_GUARD_INFRA_FAILURE_MODE GREP_OPTIONS AI_AGENT
REPO=$CASE/repo
mkdir -p "$HOME" "$REPO/tests/fixtures"
printf 'name: placeholder\n' >"$REPO/tests/fixtures/secrets.yaml"
printf 'name: placeholder\n' >"$REPO/.env"
(cd "$REPO" && git init -q . && git add tests \
  && git -c user.name=fixture -c user.email=fixture@example.invalid -c commit.gpgsign=false \
    -c core.hooksPath=/dev/null commit -q -m fixture \
  && printf -- '-----BEGIN %s %s-----\n' PRIVATE "KEY" >staged.txt && git add staged.txt \
  && git config alias.ci commit) >/dev/null 2>&1 \
  || { bad 'could not build the fixture repository'; exit 1; }

# $1 command, $2 crash target (0 = none), $3 policy or empty; prints the status.
hook_status() {
  jq -nc --arg c "$1" --arg d "$REPO" \
    '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c},cwd:$d}' >"$CASE/in"
  rm -f "$CASE/forks"
  (cd "$REPO" && { [ -z "$3" ] || export AGENT_GUARD_INFRA_FAILURE_MODE="$3"; } \
    && AGENT_GUARD_HOOK_HOST=claude FC_COUNTER="$CASE/forks" FC_TARGET="$2" LD_PRELOAD="$CASE/fork-crash.so" \
    "$GUARD" hook-pre-tool <"$CASE/in" >"$CASE/out" 2>"$CASE/err")
  echo $?
}
forks() { wc -c <"$CASE/forks" 2>/dev/null | tr -d ' ' || echo 0; }

# $1 label, $2 command, $3 policy or empty: blocked with no crash, and with a
# crash at every fork the call makes (and one past the last, a control).
sweep_blocks() {
  base=$(hook_status "$2" 0 "${3-}")
  total=$(forks)
  if [ "$base" != 2 ] || [ "$total" -lt 1 ]; then
    bad "$1: blocks with no crash (status $base, $total forks)"
    return
  fi
  ok "$1: blocks with no crash ($total forks)"
  opened= n=1
  while [ "$n" -le $((total + 1)) ]; do
    s=$(hook_status "$2" "$n" "${3-}")
    [ "$s" = 2 ] || opened="$opened $n:$s"
    n=$((n + 1))
  done
  if [ -z "$opened" ]; then
    ok "$1: stays blocked when any one of its forked processes dies by SIGSEGV"
  else
    bad "$1: a forked process that died by SIGSEGV changed the block (fork:status)$(printf '%s' "$opened" | cut -c1-200)"
  fi
}

sweep_blocks 'a read after a gh query (19 of 53)' "gh api x --jq '.key' && cat id.key"
sweep_blocks 'a commit through a git alias, staged secret (9 of 53)' 'git ci -m x'
sweep_blocks 'an environment dump through command eval (8 of 53)' "command eval 'env | sort'"
sweep_blocks 'a jq after a glob that can name jq (18 of 53)' "rsync tool bin/j?; jq '.key' a.json"
sweep_blocks 'a written script sent and run (15 of 53)' "cat > /tmp/ag-fixture-notes/r.md <<'EOF'
cat .env
EOF
gh pr comment 6 --body-file /tmp/ag-fixture-notes/r.md; sh /tmp/ag-fixture-notes/r.md"
sweep_blocks 'a protected git grep pathspec (15 of 53)' 'git grep -n VALUE -- .env'
sweep_blocks 'a commit after a cd only run time knows, closed policy (6 of 53)' 'D=tests; cd "$D" && git commit -am x' closed
sweep_blocks 'an option-like message value naming a file (14 of 53)' \
  "orca orchestration send --to run:r1 --subject s --body '--body-file=.env'"
sweep_blocks 'an environment dump after a grep (5 of 53)' "grep -n -E 'Read env|never print values' SOUL.md; env | sort"
sweep_blocks 'a commit in sh -c, staged secret (9 of 53)' "sh -c 'git commit -m x'"
sweep_blocks 'a gh query behind command (15 of 53)' "command gh api x --jq '.data.key'"
sweep_blocks 'a jq file operand (14 of 53)' 'jq . server.key'
sweep_blocks 'a jq env member and a file operand (17 of 53)' "jq -r 'env.HOME' env.local"

for c in 'ls -la' 'git status'; do
  s=$(hook_status "$c" 0 '')
  if [ "$s" = 0 ]; then ok "must-pass control: $c passes with no crash"; else bad "must-pass control: $c (status $s)"; sed 's/^/  stderr: /' "$CASE/err"; fi
done

# The record of a failed process belongs to its hook call: the call after a
# crashed one runs the check once, as a call after a clean one does.
hook_status 'ls -la' 0 '' >/dev/null
clean_forks=$(forks)
crashed=0 n=1
while [ "$n" -le "$clean_forks" ] && [ "$crashed" -eq 0 ]; do
  hook_status 'ls -la' "$n" '' >/dev/null
  [ "$(forks)" -le "$clean_forks" ] || crashed=$n
  n=$((n + 1))
done
hook_status 'ls -la' 0 '' >/dev/null
if [ "$crashed" -gt 0 ] && [ "$(forks)" = "$clean_forks" ]; then
  ok 'a call after one that ran its check again runs the check once'
else
  bad "a call after a crashed one ran a different check (crash at $crashed, $(forks) forks against $clean_forks)"
fi
printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
