#!/usr/bin/env sh
# Synthetic hook inputs only: no command below is executed, and every file is
# written here with placeholder text.
# When git_command_records cannot run, no reader takes its empty output as a
# command with nothing in it. The tracked-file and env-template exceptions
# read a relative name from the event workdir only when the records show that
# the command keeps it, so they close: a command that changes directory
# before reading stays blocked, while an absolute tracked path and a command
# with no protected name pass. The git commit/push gate reads such a command
# as one whose git only run time knows, which its failure policy decides.
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
GUARD=${AGENT_GUARD_TEST_BINARY:-$ROOT/plugins/agent-guard/bin/agent-guard}
CASE_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-tokenizer-failure.XXXXXX") || exit 1
CASE_ROOT=$(CDPATH= cd -P -- "$CASE_ROOT" && pwd -P) || exit 1
trap 'rm -rf "$CASE_ROOT"' EXIT HUP INT TERM
export HOME="$CASE_ROOT/home" AGENT_GUARD_LOG_MODE=off AGENT_GUARD_RELEASE_CHECK=off
export AGENT_GUARD_PII_HOOK_MODE=off
export AGENT_GUARD_GITLEAKS_BIN="$ROOT/tests/fixtures/mock-gitleaks"
export AG_TEST_CLI="$GUARD" AG_TEST_HOME_ROOT="$CASE_ROOT"
GUARD="$ROOT/tests/helpers/agent-guard-personal"
unset AGENT_GUARD_TRACKED_FILE_EXCEPTION AGENT_GUARD_DENY_READ_MODE AGENT_GUARD_DENY_READ_PATHS \
  AGENT_GUARD_OUTPUT_REDACT AGENT_GUARD_INFRA_FAILURE_MODE GREP_OPTIONS AI_AGENT
REPO=$CASE_ROOT/repo
mkdir -p "$HOME" "$REPO/sub" "$REPO/tpl"
printf 'placeholder\n' >"$REPO/fixture.pem"
(
  cd "$REPO" && git init -q . >/dev/null 2>&1 && git add . >/dev/null 2>&1 \
    && git -c user.name=fixture -c user.email=fixture@example.invalid -c commit.gpgsign=false \
      -c core.hooksPath=/dev/null commit -q -m fixture >/dev/null 2>&1
) || { printf 'not ok - could not build the fixture repository\n'; exit 1; }
# Untracked: a file of the tracked name one directory down, and an
# example-named symlink to an env file.
printf 'placeholder\n' >"$REPO/sub/fixture.pem"
printf 'NAME=placeholder\n' >"$REPO/tpl/.env"
ln -s .env "$REPO/tpl/.env.example"

REAL_AWK=$(command -v awk) || exit 1
# An awk that fails only for git_command_records (the one program that sets
# heredoc_next) and behaves normally for every other caller.
mkdir "$CASE_ROOT/bin" || exit 1
{
  printf '#!/bin/sh\n'
  printf 'case "$*" in *heredoc_next*) : >"%s/tokenizer-ran"; exit 2 ;; esac\n' "$CASE_ROOT"
  printf 'exec %s "$@"\n' "$REAL_AWK"
} >"$CASE_ROOT/bin/awk"
chmod +x "$CASE_ROOT/bin/awk"

failed=0
checked=0
# A session of its own for each call: a failure notice is shown once a session.
bash_json() {
  case "$1" in
    codex) jq -nc --arg c "$2" --arg d "$REPO" --arg s "tokenizer-failure-$checked" \
      '{session_id:$s,tool_name:"Bash",tool_input:{command:$c,workdir:$d}}' ;;
    *) jq -nc --arg c "$2" --arg d "$REPO" --arg s "tokenizer-failure-$checked" \
      '{hook_event_name:"PreToolUse",session_id:$s,tool_name:"Bash",tool_input:{command:$c},cwd:$d}' ;;
  esac
}
# check EXPECTED MODE LABEL COMMAND [STDERR]: MODE broken runs the failing awk,
# and the row fails unless that awk was asked for the tokenizer. STDERR is
# text the hook must print.
check() {
  for host in claude codex; do
    checked=$((checked + 1))
    rm -f "$CASE_ROOT/tokenizer-ran"
    if [ "$2" = broken ]; then
      bash_json "$host" "$4" | (cd "$REPO" && PATH="$CASE_ROOT/bin:$PATH" AGENT_GUARD_HOOK_HOST=$host \
        "$GUARD" hook-pre-tool) >"$CASE_ROOT/out" 2>"$CASE_ROOT/err"
    else
      bash_json "$host" "$4" | (cd "$REPO" && AGENT_GUARD_HOOK_HOST=$host \
        "$GUARD" hook-pre-tool) >"$CASE_ROOT/out" 2>"$CASE_ROOT/err"
    fi
    status=$?
    if [ "$2" = broken ] && [ ! -e "$CASE_ROOT/tokenizer-ran" ]; then
      printf 'not ok - [%s] %s: the failing tokenizer never ran\n' "$host" "$3"
      failed=$((failed + 1))
    elif [ -n "${5:-}" ] && ! grep -qF -- "$5" "$CASE_ROOT/err"; then
      printf 'not ok - [%s] %s: no "%s" in stderr\n' "$host" "$3" "$5"
      sed 's/^/#   /' "$CASE_ROOT/err"
      failed=$((failed + 1))
    elif [ "$status" -eq "$1" ]; then
      printf 'ok - [%s] %s\n' "$host" "$3"
    else
      printf 'not ok - [%s] %s: expected %s got %s\n' "$host" "$3" "$1" "$status"
      sed 's/^/#   /' "$CASE_ROOT/err"
      failed=$((failed + 1))
    fi
  done
}

check 0 working "tracked file read from the workdir passes" 'cat fixture.pem'
check 2 working "the untracked file of that name is blocked after cd" 'cd sub && cat fixture.pem'
check 2 working "an example-named symlink is blocked after cd" 'cd tpl && cat .env.example'
check 2 broken "cd && read stays blocked without records" 'cd sub && cat fixture.pem'
check 2 broken "cd ; read stays blocked without records" 'cd sub; cat ./fixture.pem'
check 2 broken "cd && grep stays blocked without records" 'cd sub && grep x fixture.pem'
check 2 broken "the template symlink stays blocked without records" 'cd tpl && cat .env.example'
check 2 broken "a relative tracked name is not excepted without records" 'cat fixture.pem'
check 0 broken "an absolute tracked path keeps its exception" "cat $REPO/fixture.pem"
check 0 broken "a command with no protected name passes" 'ls -la'

unresolved='could not be resolved safely'
check 2 working "a commit that skips hooks is blocked" 'git commit --no-verify -m msg'
check 0 working "a plain commit passes" 'git commit -m msg'
check 0 broken "an unread commit follows the open failure policy with a notice" \
  'git commit -m msg' "$unresolved"
export AGENT_GUARD_INFRA_FAILURE_MODE=closed
check 2 broken "an unread commit that skips hooks is blocked by the closed failure policy" \
  'git commit --no-verify -m msg' "$unresolved"
check 2 broken "an unread push is blocked by the closed failure policy" \
  'git push origin main' "$unresolved"
unset AGENT_GUARD_INFRA_FAILURE_MODE

# Each reader answers for itself, not only through the source check the other
# two run first: here that check says no source, and the tokenizer fails.
UNIT=$CASE_ROOT/unit
mkdir "$UNIT" || exit 1
sh "$ROOT/tests/helpers/extract-functions.sh" "${AGENT_GUARD_TEST_BINARY:-$ROOT/plugins/agent-guard/bin/agent-guard}" \
  "$UNIT" git_command_records_to bash_command_sources_script \
  bash_command_may_rebase_relative_paths bash_command_rebase_target || exit 1
unit() { # EXPECTED LABEL FUNCTION [own]: own keeps the real source check
  checked=$((checked + 1))
  (
    for f in git_command_records_to bash_command_sources_script \
      bash_command_may_rebase_relative_paths bash_command_rebase_target; do
      # shellcheck disable=SC1090
      . "$UNIT/$f.sh"
    done
    producer_signal_mark() { return "$1"; }
    git_command_records() { return 2; }
    [ "${4:-}" = own ] || bash_command_sources_script() { return 1; }
    "$3" 'cd sub && cat fixture.pem' >/dev/null
  )
  status=$?
  if [ "$status" -eq "$1" ]; then
    printf 'ok - [unit] %s\n' "$2"
  else
    printf 'not ok - [unit] %s: expected %s got %s\n' "$2" "$1" "$status"
    failed=$((failed + 1))
  fi
}
unit 0 "a command the tokenizer cannot read may source a script" bash_command_sources_script own
unit 0 "a command the tokenizer cannot read may change directory" bash_command_may_rebase_relative_paths
unit 1 "a command the tokenizer cannot read names no rebase target" bash_command_rebase_target

# The gate's two readers of the same tokenizer, each on its own.
sh "$ROOT/tests/helpers/extract-functions.sh" "${AGENT_GUARD_TEST_BINARY:-$ROOT/plugins/agent-guard/bin/agent-guard}" \
  "$UNIT" git_gate_code_records git_gate_fallback_code || exit 1
gate_unit() { # LABEL EXPECTED-OUTPUT FUNCTION-CALL...
  checked=$((checked + 1))
  label=$1 want=$2
  shift 2
  got=$(
    # shellcheck disable=SC1090
    . "$UNIT/git_gate_code_records.sh"
    # shellcheck disable=SC1090
    . "$UNIT/git_gate_fallback_code.sh"
    producer_signal_mark() { return "$1"; }
    git_command_records() { return 2; }
    "$@"
  )
  if [ "$got" = "$want" ]; then
    printf 'ok - [unit] %s\n' "$label"
  else
    printf 'not ok - [unit] %s: expected [%s] got [%s]\n' "$label" "$want" "$got"
    failed=$((failed + 1))
  fi
}
fallback_found() { git_fb_found=0; git_gate_fallback_code "$1"; printf '%s' "$git_fb_found"; }
gate_unit "unread code is a command only run time knows" '3(
1$
3)' git_gate_code_records 'git commit -m msg'
gate_unit "unread fallback code may run git" 1 fallback_found 'sh -c "git commit -m msg"'

[ "$failed" -eq 0 ] || exit 1
printf 'passed: %s\n' "$checked"
