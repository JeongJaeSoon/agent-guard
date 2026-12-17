#!/bin/sh
# native-hook-pin.sh PLUGIN_ROOT: with a built native hook core in
# PLUGIN_ROOT/libexec, a release whose bin/agent-guard or bin/lib differs from
# the one the core embeds (a release that did not update
# native/hook-core/reviewed-cli.sha256) is answered by the CLI alone: the core
# defers at its root check, and the result is the one AGENT_GUARD_NATIVE_HOOKS
# off gives. A UNAME_ variable, which changes what uname answers the CLI,
# defers too (or, naming another machine, keeps the launcher from starting
# the core), as do a relative PWD and a setting the core does not know; the
# shell integration's marker does not. Under ab a Bash call reaches the core,
# whose defer line names its features. macOS arm64 only.
set -u
src=${1:?plugin root with libexec/agent-guard-hook required}
[ -x "$src/libexec/agent-guard-hook" ] || { echo "no native core in $src/libexec" >&2; exit 2; }
work=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-pin.XXXXXX") || exit 2
trap 'rm -rf "$work"' EXIT
# A path without links, so that the core's later checks would let a clean Read
# through: only the root check stands between it and an answer.
work=$(CDPATH= cd -- "$work" && pwd -P) || exit 2
cp -R "$src" "$work/unchanged"
cp -R "$src" "$work/bin-changed"
printf '\n# a later release\n' >>"$work/bin-changed/bin/agent-guard"
# A comment before the line that names the release: the CLI still loads it.
cp -R "$src" "$work/lib-changed"
{ printf '# a later release\n'; cat "$src/bin/lib/data-lockfiles.sh"; } >"$work/lib-changed/bin/lib/data-lockfiles.sh" || exit 2
fail=0
# The build refuses (exit 3, no core) while bin/agent-guard or any bin/lib
# file differs from the reviewed pin; with the pin matching it goes on to build.
repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P) || exit 2
# build_status CASE: the build script's status in a copy of its inputs.
build_status() {
  mkdir -p "$work/build-$1/scripts" "$work/build-$1/native/hook-core" "$work/build-$1/plugins/agent-guard"
  cp "$repo/scripts/build-hook-core.sh" "$work/build-$1/scripts/"
  cp "$repo/native/hook-core/reviewed-cli.sha256" "$work/build-$1/native/hook-core/"
  cp -R "$repo/plugins/agent-guard/bin" "$work/build-$1/plugins/agent-guard/bin"
  case $1 in
    lib-changed) printf '# a later release\n' >>"$work/build-$1/plugins/agent-guard/bin/lib/data-shell-names.sh" ;;
    lib-added) printf 'AG_LIB_VERSION=0\n' >"$work/build-$1/plugins/agent-guard/bin/lib/data-new.sh" ;;
  esac
  # A cargo that records the call: only a build past the pin reaches it.
  mkdir -p "$work/build-$1/stub"
  printf '#!/bin/sh\n: >"%s"\nexit 42\n' "$work/build-$1/cargo-called" >"$work/build-$1/stub/cargo"
  chmod 755 "$work/build-$1/stub/cargo"
  PATH="$work/build-$1/stub:$PATH" sh "$work/build-$1/scripts/build-hook-core.sh" aarch64-apple-darwin "$work/build-$1/out" >/dev/null 2>&1
  echo $?
}
for build_case in lib-changed lib-added; do
  status=$(build_status "$build_case")
  if [ "$status" = 3 ] && [ ! -e "$work/build-$build_case/cargo-called" ] && [ ! -e "$work/build-$build_case/out/agent-guard-hook" ]; then
    echo "ok - build-$build_case: the build refuses a bin/lib the pin does not name"
  else
    echo "not ok - build-$build_case: the build refuses a bin/lib the pin does not name (status $status)" >&2
    fail=1
  fi
done
status=$(build_status unchanged)
if [ "$status" = 42 ] && [ -e "$work/build-unchanged/cargo-called" ]; then
  echo "ok - build-unchanged: the pin of the reviewed files lets the build go on (status $status)"
else
  echo "not ok - build-unchanged: the pin of the reviewed files lets the build go on" >&2
  fail=1
fi
mkdir -p "$work/home" "$work/state" "$work/tmp" "$work/repo"
chmod 700 "$work/state" "$work/tmp"
printf 'plain\n' >"$work/repo/notes.txt"
payload=$(printf '{"session_id":"pin","hook_event_name":"PreToolUse","tool_name":"Read","tool_input":{"file_path":"%s/repo/notes.txt"},"cwd":"%s/repo"}' "$work" "$work")
# run PLUGIN SETTING [NAME=VALUE]: status, standard output and standard error
# of one clean Read.
run() {
  rm -f "$work/trace"
  printf '%s' "$payload" | (cd "$work/repo" && env -i PATH="$PATH" HOME="$work/home" XDG_STATE_HOME="$work/state" TMPDIR="$work/tmp" \
    AGENT_GUARD_NATIVE_HOOKS="$2" AGENT_GUARD_NATIVE_TRACE="$work/trace" ${3:+"$3"} \
    sh "$work/$1/hooks/launch.sh" claude hook-pre-tool "$work/$1") >"$work/out.$2" 2>"$work/err.$2"
  echo $? >"$work/status.$2"
}
# check PLUGIN REASON [NAME=VALUE]
check() {
  run "$1" off ${3:+"$3"}
  run "$1" on ${3:+"$3"}
  case_fail=0
  # A clean Read the CLI could check: an infrastructure failure on both sides
  # would compare equal without showing anything.
  [ "$(cat "$work/status.off")" = 0 ] || { echo "$1: the clean Read did not pass with native hooks off" >&2; case_fail=1; }
  [ "$(cat "$work/trace" 2>/dev/null)" = "defer $2" ] || { echo "$1: trace: $(cat "$work/trace" 2>/dev/null)" >&2; case_fail=1; }
  for part in status out err; do
    cmp -s "$work/$part.off" "$work/$part.on" || { echo "$1: $part differs between off and on" >&2; case_fail=1; }
  done
  if [ "$case_fail" -eq 0 ]; then
    echo "ok - $1 ${3:-}: the core defers ($2) and the CLI alone answers (status $(cat "$work/status.on"))"
  else
    echo "not ok - $1 ${3:-}: the core defers ($2) and the CLI alone answers" >&2
    fail=1
  fi
}
check bin-changed root-bin
check lib-changed root-lib
check unchanged env-uname UNAME_RELEASE=99.0.0
# One that makes uname name another machine stops the launcher before the
# core starts.
run unchanged off UNAME_MACHINE=x86_64
run unchanged on UNAME_MACHINE=x86_64
if [ "$(cat "$work/status.off")" = 0 ] && [ ! -e "$work/trace" ] \
    && cmp -s "$work/status.off" "$work/status.on" && cmp -s "$work/out.off" "$work/out.on" && cmp -s "$work/err.off" "$work/err.on"; then
  echo "ok - unchanged UNAME_MACHINE=x86_64: the launcher does not start the core and the CLI alone answers"
else
  echo "not ok - unchanged UNAME_MACHINE=x86_64: the launcher does not start the core and the CLI alone answers (trace: $(cat "$work/trace" 2>/dev/null))" >&2
  fail=1
fi
check unchanged env-pwd PWD=.
# A setting the core does not know defers; the marker the shell integration
# exports into every hook, which only SessionStart reads, does not.
check unchanged env-setting AGENT_GUARD_UNKNOWN_SETTING=1
run unchanged off AGENT_GUARD_SHELL_INIT_VERSION=3.0.0
run unchanged on AGENT_GUARD_SHELL_INIT_VERSION=3.0.0
if [ "$(cat "$work/status.off")" = 0 ] && [ "$(cat "$work/trace" 2>/dev/null)" = allow ] \
    && cmp -s "$work/status.off" "$work/status.on" && cmp -s "$work/out.off" "$work/out.on" && cmp -s "$work/err.off" "$work/err.on"; then
  echo "ok - unchanged AGENT_GUARD_SHELL_INIT_VERSION: the core answers as the CLI alone does"
else
  echo "not ok - unchanged AGENT_GUARD_SHELL_INIT_VERSION: the core answers as the CLI alone does (trace: $(cat "$work/trace" 2>/dev/null))" >&2
  fail=1
fi
# Under ab the launcher offers a Bash call to the core, which defers it with
# its reason and the features the ab timing record keeps; the CLI alone
# answers.
payload=$(printf '{"session_id":"pin","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"git -c x=y status && ls '"'"'a b'"'"'"},"cwd":"%s/repo"}' "$work")
run unchanged off
run unchanged ab
if [ "$(cat "$work/status.off")" = 0 ] && [ "$(cat "$work/trace" 2>/dev/null)" = "defer bash-quote-git feat-k" ] \
    && cmp -s "$work/status.off" "$work/status.ab" && cmp -s "$work/out.off" "$work/out.ab" && cmp -s "$work/err.off" "$work/err.ab"; then
  echo "ok - unchanged ab Bash: the core defers with the command's features and the CLI alone answers"
else
  echo "not ok - unchanged ab Bash: the core defers with the command's features and the CLI alone answers (status $(cat "$work/status.off"), trace: $(cat "$work/trace" 2>/dev/null))" >&2
  fail=1
fi
# Commands the core proves are answered by it, and one whose deny pattern
# matches only once its quotes are joined defers as the CLI blocks it; either
# way the host sees what the CLI alone gives. A glob command has the CLI build
# both deny-path regex files, and the run with off before each ab run stores
# the command's clean scan.
bash_payload() {
  jq -nc --arg c "$1" --arg d "$work/repo" '{session_id:"pin",hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c},cwd:$d}'
}
payload=$(bash_payload 'ls *.txt')
run unchanged off
for bash_case in "0 allow ls -la && wc -l notes.txt" "0 allow git status --short" \
    "2 defer bash-pattern feat-l print'e'nv"; do
  set -- $bash_case
  bash_status=$1
  if [ "$2" = allow ]; then
    bash_trace=allow
    shift 2
  else
    bash_trace="$2 $3 $4"
    shift 4
  fi
  payload=$(bash_payload "$*")
  run unchanged off
  run unchanged ab
  if [ "$(cat "$work/status.off")" = "$bash_status" ] && [ "$(cat "$work/trace" 2>/dev/null)" = "$bash_trace" ] \
      && cmp -s "$work/status.off" "$work/status.ab" && cmp -s "$work/out.off" "$work/out.ab" && cmp -s "$work/err.off" "$work/err.ab"; then
    echo "ok - unchanged ab Bash ($bash_trace): the host sees what the CLI alone gives (status $bash_status)"
  else
    echo "not ok - unchanged ab Bash ($bash_trace): the host sees what the CLI alone gives (status $(cat "$work/status.off"), trace: $(cat "$work/trace" 2>/dev/null))" >&2
    fail=1
  fi
done
# Timed ab picks an arm per call: the core answers an allowed command on arm
# n, and on arm s it does not run, so either arm leaves one audit event. The
# arm follows the start millisecond, so the call repeats until both occur
# (40 calls on one arm: 2^-39). The timing writer runs after the answer, and
# its record is the call's last write.
payload=$(bash_payload 'ls -la && wc -l notes.txt')
events() { ls "$work/state/agent-guard" | grep -c '^event-'; }
records() { cat "$work/state/agent-guard"/hook-timing-*.log 2>/dev/null | grep -c '^3	'; }
arm_n= arm_s= arm_bad= tries=0
while [ "$tries" -lt 40 ] && { [ -z "$arm_n" ] || [ -z "$arm_s" ]; }; do
  tries=$((tries + 1))
  ev0=$(events) rc0=$(records)
  printf '%s' "$payload" | (cd "$work/repo" && env -i PATH="$PATH" HOME="$work/home" XDG_STATE_HOME="$work/state" TMPDIR="$work/tmp" \
    AGENT_GUARD_NATIVE_HOOKS=ab AGENT_GUARD_HOOK_TIMING=on \
    sh "$work/unchanged/hooks/launch.sh" claude hook-pre-tool "$work/unchanged") >"$work/out.arm" 2>"$work/err.arm"
  arm_status=$?
  waited=0
  while [ "$(records)" -le "$rc0" ] && [ "$waited" -lt 50 ]; do
    sleep 0.1
    waited=$((waited + 1))
  done
  record=$(cat "$work/state/agent-guard"/hook-timing-*.log | grep '^3	' | tail -n 1)
  case $arm_status:$(wc -c <"$work/out.arm" | tr -d ' '):$(wc -c <"$work/err.arm" | tr -d ' '):$(($(events) - ev0)):$(printf '%s\n' "$record" | cut -f 5,8,9,10) in
    "0:0:0:1:native	Bash	n	allow") arm_n=1 ;;
    "0:0:0:1:shell	Bash	s	-") arm_s=1 ;;
    *) arm_bad="$arm_bad ($arm_status, $(($(events) - ev0)) events, $(printf '%s\n' "$record" | cut -f 5,8,9,10 | tr '\t' ' '))" ;;
  esac
done
if [ -n "$arm_n" ] && [ -n "$arm_s" ] && [ -z "$arm_bad" ]; then
  echo "ok - timed ab Bash: an allowed command leaves one audit event on either arm ($tries calls)"
else
  echo "not ok - timed ab Bash: an allowed command leaves one audit event on either arm (n=${arm_n:-none} s=${arm_s:-none} in $tries calls:$arm_bad)" >&2
  fail=1
fi
exit "$fail"
