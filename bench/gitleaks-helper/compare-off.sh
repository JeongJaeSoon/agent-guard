#!/bin/sh
# The hook must answer and start processes the same way whatever the state of
# the opt-in warm gitleaks helper (#537, #581). Runs each fixture under strace
# and compares exit code, stdout, stderr, the number of programs executed (a
# watchdog's sleep excluded: it may be killed before it execs) and the number
# of processes forked. Linux only (strace 5.2 or later).
#
# Always: this tree with AGENT_GUARD_GITLEAKS_HELPER unset against this tree
# with it pointing at a missing client. A hook takes that setting only from
# the personal settings file, so both runs have one, the second with the
# helper line. A change to the hook that has nothing to do with the helper
# changes both runs alike and passes.
#
# With a base checkout: also this tree against the base, both with the helper
# unset and no personal settings file. The default path must cost no more
# than it did: a change that adds work there fails, and one that removes work
# passes and lists each run that executed fewer programs or forked fewer
# processes. The caller passes a base only when the pull request touches the
# helper call sites (.github/scripts/helper-call-sites.sh), and its scope: full
# compares exit code, output, programs and forks; cost compares programs and
# forks only, for a change in a function that merely calls the helper wrapper,
# where an intended output change must still pass.
#
#   sh bench/gitleaks-helper/compare-off.sh /abs/gitleaks [/abs/base-checkout [full|cost]]
#
# COMPARE_OFF_FIXTURES, a space-separated list of fixture numbers, limits the
# comparisons to those fixtures (tests/ci-scope.sh runs stub CLIs this way); a
# list that selects none fails.
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd -P)
REAL=${1:?gitleaks required}
BASE=
if [ -n "${2:-}" ]; then
  BASE=$(CDPATH= cd -- "$2" && pwd -P) || exit 1
fi
case "${3:-full}" in
  full) base_parts='status out err execs forks' base_title='base and this tree, helper unset' ;;
  cost) base_parts='execs forks' base_title='base and this tree, helper unset, programs and forks only' ;;
  *) printf 'unknown scope: %s\n' "$3" >&2; exit 1 ;;
esac
for tool in strace jq git; do
  command -v "$tool" >/dev/null 2>&1 || { printf 'required tool missing: %s\n' "$tool" >&2; exit 1; }
done
CASE=$(mktemp -d /tmp/aghoff.XXXXXX) || exit 1
trap 'rm -rf "$CASE"' 0
trap 'exit 1' HUP INT TERM
mkdir -p "$CASE/bin" "$CASE/fx" "$CASE/work" || exit 1
cp "$REAL" "$CASE/bin/gitleaks" || exit 1
# Each run's fresh HOME leaves the private gitleaks directory empty, so the
# hook finds the copy on PATH.
export PATH="$CASE/bin:$PATH" AGENT_GUARD_RELEASE_CHECK=off
unset AGENT_GUARD_GITLEAKS_HELPER AGENT_GUARD_GITLEAKS_BIN AGENT_GUARD_GITLEAKS_BIN_DIR AGENT_GUARD_GITLEAKS_CONFIG AGENT_GUARD_BIN_DIR
pat="gh""p_$(printf 'a1B2c3D4e5F6g7H8i9J0a1B2c3D4e5F6g7H8')"
i=0
fx() { i=$((i + 1)); printf '%s\t%s\n' "$1" "$2" >"$CASE/fx/$i"; }
fx hook-pre-tool "$(jq -nc '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:"ls -la src"}}')"
fx hook-pre-tool "$(jq -nc --arg c "echo $pat" '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c}}')"
fx hook-pre-tool "$(jq -nc '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:"cat .env"}}')"
fx hook-pre-tool "$(jq -nc --arg c "token=$pat" '{hook_event_name:"PreToolUse",tool_name:"Write",tool_input:{file_path:"a.txt",content:$c}}')"
fx hook-pre-tool "$(jq -nc '{hook_event_name:"PreToolUse",tool_name:"Edit",tool_input:{file_path:"a.py",old_string:"x",new_string:"y = 1\n"}}')"
fx hook-pre-tool "$(jq -nc '{hook_event_name:"PreToolUse",tool_name:"Read",tool_input:{file_path:"README.md"}}')"
fx hook-pre-tool "$(jq -nc '{hook_event_name:"SomethingNew",x:1}')"
fx hook-post-tool "$(jq -nc --arg o "out $pat" '{hook_event_name:"PostToolUse",tool_name:"Bash",tool_input:{command:"env"},tool_response:{stdout:$o,stderr:"",interrupted:false}}')"
fx hook-post-tool "$(jq -nc '{hook_event_name:"PostToolUse",tool_name:"Bash",tool_input:{command:"ls"},tool_response:{stdout:"a\nb\n",stderr:"",interrupted:false}}')"
fx hook-post-tool "$(jq -nc '{hook_event_name:"PostToolUse",tool_name:"Read",tool_input:{file_path:"a"},tool_response:{type:"text",file:{filePath:"a",content:"hello\n"}}}')"
fx hook-user-prompt "$(jq -nc --arg p "use $pat" '{hook_event_name:"UserPromptSubmit",prompt:$p}')"
fx hook-user-prompt "$(jq -nc '{hook_event_name:"UserPromptSubmit",prompt:"summarize the README"}')"
fx hook-session-start "$(jq -nc '{hook_event_name:"SessionStart",source:"startup"}')"
fx hook-stop "$(jq -nc '{hook_event_name:"Stop"}')"
# The Git pre-commit and GitHub Action entry points: a staged change, and a
# directory scan (first word: the command, the rest: its arguments).
fx scan-staged '{}'
fx 'scan-path -- .' '{}'
git init -q "$CASE/work" && printf 'tracked\n' >"$CASE/work/t.txt" && git -C "$CASE/work" add t.txt \
  && git -C "$CASE/work" -c user.email=b@example.test -c user.name=b commit -qm base && printf 'changed\n' >>"$CASE/work/t.txt" \
  && printf 'token=%s\n' "$pat" >"$CASE/work/staged.txt" && git -C "$CASE/work" add staged.txt || exit 1
run() { # $1 cli, $2 fixture, $3 host, $4 log mode, $5 helper (empty: no settings file, -: unset), $6 out prefix
  cmd=$(cut -f1 "$2")
  helper=${5#-}
  set -f
  rm -rf "$CASE/home" "$CASE/xs"
  mkdir -p "$CASE/home" "$CASE/xs"
  # The environment keeps the helper too: a CLI before the personal settings
  # file reads it there, and an equal value is not one the file overrides.
  if [ -n "$5" ]; then
    (umask 077 && mkdir -p "$CASE/home/.config/agent-guard" \
      && printf '%s\n' '# compare-off' ${helper:+"AGENT_GUARD_GITLEAKS_HELPER=$helper"} >"$CASE/home/.config/agent-guard/settings") || exit 1
  fi
  # The one-time SessionStart hint to install the helper differs with the
  # helper's state by design, and is shown once per install: compare the
  # sessions after it, as every one but the first runs.
  if [ "$4" = on ]; then
    (umask 077 && mkdir "$CASE/xs/agent-guard" && printf 'shown\n' >"$CASE/xs/agent-guard/gitleaks-helper-hint") || exit 1
  fi
  cut -f2- "$2" | (cd "$CASE/work" && env HOME="$CASE/home" XDG_STATE_HOME="$CASE/xs" \
    AGENT_GUARD_HOOK_HOST="$3" AGENT_GUARD_LOG_MODE="$4" ${helper:+AGENT_GUARD_GITLEAKS_HELPER="$helper"} \
    strace -f -qq -e trace=execve,clone,clone3,fork,vfork -e status=successful -o "$6.trace" \
      "$1/plugins/agent-guard/bin/agent-guard" $cmd >"$6.out" 2>"$6.err")
  status=$?
  set +f
  echo "$status" >"$6.status"
  # Messages may name the CLI's own absolute path (setup hints); the base and
  # this tree live in different directories, so compare that path as one
  # placeholder. Files without the path stay byte for byte as written.
  for part in out err; do
    grep -qF -- "$1" "$6.$part" || continue
    CLI_ROOT=$1 LC_ALL=C awk 'BEGIN { root = ENVIRON["CLI_ROOT"] } {
      out = ""
      while ((at = index($0, root)) > 0) { out = out substr($0, 1, at - 1) "<cli-root>"; $0 = substr($0, at + length(root)) }
      print out $0
    }' "$6.$part" >"$6.$part.n" && mv "$6.$part.n" "$6.$part"
  done
  # A watchdog's sleep may be killed before it execs; count every other program.
  grep 'execve("' "$6.trace" | grep -vc 'execve("[^"]*/sleep"' >"$6.execs"
  [ "$(cat "$6.execs")" -gt 0 ] || { printf 'no programs traced: %s\n' "$6" >&2; exit 1; }
  # Threads (CLONE_THREAD, e.g. gitleaks's Go runtime) are not processes.
  grep -E '(clone3?|v?fork)\(' "$6.trace" | grep -vc CLONE_THREAD >"$6.forks"
}
programs() { grep 'execve("' "$1" | grep -v 'execve("[^"]*/sleep"' | sed 's/^[0-9]* *execve("\([^"]*\)".*/\1/' | sort | uniq -c | sed "s|$2|<cli-root>|"; }
# The first hook run in the fresh work tree also refreshes its Git index; run
# each CLI once first so every measured run starts from the same tree state.
run "$ROOT" "$CASE/fx/1" claude on "" "$CASE/warm"
[ -z "$BASE" ] || run "$BASE" "$CASE/fx/1" claude on "" "$CASE/warm"
# $1 titles the comparison; the next six name the two sides, each as a
# label, a CLI checkout and a helper variable; $8 lists what to compare;
# $9 at-most lets the second side execute fewer programs and fork fewer
# processes, each such run listed as a decrease, not a difference.
# Returns 1 on any difference.
compare() {
  title=$1 a_name=$2 a_cli=$3 a_helper=$4 b_name=$5 b_cli=$6 b_helper=$7 parts=$8 mode=${9:-exact}
  total=0 differ=0 fewer=0 a_execs=0 b_execs=0 a_forks=0 b_forks=0
  for f in "$CASE"/fx/*; do
    case " ${COMPARE_OFF_FIXTURES:-${f##*/}} " in
      *" ${f##*/} "*) ;;
      *) continue ;;
    esac
    for host in claude codex; do
      for log in on off; do
        run "$a_cli" "$f" "$host" "$log" "$a_helper" "$CASE/a"
        run "$b_cli" "$f" "$host" "$log" "$b_helper" "$CASE/b"
        total=$((total + 1))
        a_execs=$((a_execs + $(cat "$CASE/a.execs")))
        b_execs=$((b_execs + $(cat "$CASE/b.execs")))
        a_forks=$((a_forks + $(cat "$CASE/a.forks")))
        b_forks=$((b_forks + $(cat "$CASE/b.forks")))
        for part in $parts; do
          case $mode:$part in
            at-most:execs | at-most:forks)
              a_n=$(cat "$CASE/a.$part") b_n=$(cat "$CASE/b.$part")
              if [ "$b_n" -lt "$a_n" ]; then
                fewer=$((fewer + 1))
                printf 'DECREASE %s fixture %s host %s log %s (%s / %s): %s / %s\n' "$part" "${f##*/}" "$host" "$log" "$a_name" "$b_name" "$a_n" "$b_n"
                continue
              fi
              ;;
          esac
          if ! cmp -s "$CASE/a.$part" "$CASE/b.$part"; then
            differ=$((differ + 1))
            printf 'DIFFER %s fixture %s host %s log %s (%s / %s): %s / %s\n' "$part" "${f##*/}" "$host" "$log" "$a_name" "$b_name" \
              "$(head -c 200 "$CASE/a.$part")" "$(head -c 200 "$CASE/b.$part")"
            [ "$part" != execs ] || { programs "$CASE/a.trace" "$a_cli" >"$CASE/a.programs"; programs "$CASE/b.trace" "$b_cli" >"$CASE/b.programs"; diff "$CASE/a.programs" "$CASE/b.programs" | sed 's/^/  /'; }
            break
          fi
        done
      done
    done
  done
  printf '%s: comparisons: %s; differences: %s; programs executed: %s %s, %s %s; processes forked: %s %s, %s %s\n' \
    "$title" "$total" "$differ" "$a_name" "$a_execs" "$b_name" "$b_execs" "$a_name" "$a_forks" "$b_name" "$b_forks"
  [ "$mode" != at-most ] || printf '%s: decreases: %s\n' "$title" "$fewer"
  [ "$total" -gt 0 ] || { printf '%s: no fixture selected\n' "$title" >&2; return 1; }
  [ "$differ" = 0 ]
}
rc=0
compare 'same tree' unset "$ROOT" - unusable "$ROOT" "$CASE/missing-client" 'status out err execs forks' || rc=1
if [ -n "$BASE" ]; then
  compare "$base_title" base "$BASE" '' 'this tree' "$ROOT" '' "$base_parts" at-most || rc=1
fi
exit "$rc"
