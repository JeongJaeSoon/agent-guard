#!/bin/sh
# Ground truth for the deny-path match over the reading with quotes and
# escapes removed. On a line of inert commands (the 94S-1712 list: they run
# none of their words as code) a match there must fall inside one shell word;
# any other line keeps the match across words, since a program such as sed
# with its e flag, or eval, may join its arguments into code.
# Each row is judged by the hook; allow and read rows are then run by bash in
# a sandbox whose protected file holds a canary. An allowed row must not print
# the canary; a read row must be blocked and print it when run, which proves
# the harness can see a leak. A held row must stay blocked and is not run.
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
BIN="$ROOT/plugins/agent-guard/bin/agent-guard"
export AGENT_GUARD_GITLEAKS_BIN="$ROOT/tests/fixtures/mock-gitleaks"
export AGENT_GUARD_LOG_MODE=off AGENT_GUARD_RELEASE_CHECK=off
CASE=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-dequoted-words.XXXXXX")
trap 'rm -rf "$CASE"' 0
W="$CASE/w"
mkdir -p "$W"
canary=agcanary$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')
printf 'VALUE=%s\n' "$canary" >"$W/terraform.rc"
# A file the glob "]"?* of an allowed row expands to.
printf 'note\n' >"$W/]note"
HOME=$CASE/h
export HOME
mkdir -p "$HOME"
export AG_TEST_CLI="$BIN" AG_TEST_HOME_ROOT="$CASE"
BIN="$ROOT/tests/helpers/agent-guard-personal"
pass=0 fail=0 n=0
ok() { pass=$((pass + 1)); printf 'ok - %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'not ok - %s\n' "$1"; }

gate() {
  n=$((n + 1))
  jq -nc --arg c "$1" --arg d "$W" --arg s "dequoted-words-$$-$n" \
    '{tool_name:"Bash",tool_input:{command:$c},cwd:$d,session_id:$s}' \
    | AGENT_GUARD_HOOK_HOST=claude "$BIN" hook-pre-tool >/dev/null 2>"$CASE/err"
}

blocked() {
  [ "$1" -eq 2 ] && grep -Fq 'reason=bash_protected_path_text_match' "$CASE/err"
}

NL='
'
# Rows with a newline: NL1 is a line of inert commands whose single-quoted
# backslash is text (the quote closes), NL2 a read whose escaped blank stays in
# its word, and MONITOR the multi-line until-loop of a Monitor-style wait.
NL1="echo 'a\\' \"[t\" \"]\"'?*'${NL}echo x"
NL2="cat te[\\ r]ra\"form.rc\"${NL}echo x"
MONITOR="until gh pr view 123 --json state --jq '.state' | grep -q MERGED; do${NL}  echo \"[t\" \"]\"'?*'${NL}  sleep 30${NL}done"

while IFS='	' read -r kind cmd; do
  [ -n "$kind" ] || continue
  case $cmd in NL1) cmd=$NL1 ;; NL2) cmd=$NL2 ;; MONITOR) cmd=$MONITOR ;; esac
  gate "$cmd"
  status=$?
  case "$kind" in
    allow)
      if [ "$status" -eq 0 ]; then ok "allowed: $cmd"; else bad "allowed (got $status): $cmd"; sed 's/^/  /' "$CASE/err"; fi
      (cd "$W" && bash -c "$cmd") </dev/null >"$CASE/out" 2>&1
      if grep -Fq "$canary" "$CASE/out"; then bad "allowed command printed protected content: $cmd"; else ok "no protected content: $cmd"; fi
      ;;
    read)
      if blocked "$status"; then ok "blocked read: $cmd"; else bad "blocked read (got $status): $cmd"; fi
      (cd "$W" && bash -c "$cmd") </dev/null >"$CASE/out" 2>&1
      if grep -Fq "$canary" "$CASE/out"; then ok "control reads protected content: $cmd"; else bad "control did not read protected content: $cmd"; fi
      ;;
    held)
      if blocked "$status"; then ok "held: $cmd"; else bad "held (got $status): $cmd"; fi
      ;;
  esac
done <<'CASES'
read	cat terraform'.'rc
read	cat terra\form.rc
read	cat "te"*
read	cat te*
read	cat < terraform.rc
read	cat <terraform.rc
read	cat "./terraform.rc"
read	cat te[\ r]raform.rc
read	cat te[" "r]raform.rc
read	cat te[' 'r]raform.rc
read	cat te[" "r]ra"form.rc"
read	cat te[' 'r]ra'form.rc'
read	NL2
read	cat te"r"[\ r]aform.rc
read	sh -c 'cat terra\form.rc'
read	bash -c "cat te*"
read	(cat terraform'.rc')
read	echo "$(cat terra'form.rc')"
read	true;cat terra"form".rc
read	true|cat "terraform.rc"
read	cat terra$'\x66'orm.rc
read	echo a\ b; cat terraform'.'rc
read	echo a\ b; cat te"r"[r]aform.rc
allow	echo "[t" "]"'?*'
allow	echo "[t"	"]"'?*'
allow	echo "[t" "]"?*
allow	echo a\ b "[t" "]"'?*'
allow	echo "[t"|tr -d "]"'?*'
allow	NL1
held	cat "te[ r]"ra'form.rc'
held	cat 'te[ r]'ra"form.rc"
held	sed -e 's/^/cat terra\[/' -e 's/$/f]orm.rc/e' notes.txt
held	until gh pr view 123 --json state --jq .state | grep -q MERGED; do echo "[t" "]"'?*'; sleep 30; done
held	MONITOR
CASES

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
