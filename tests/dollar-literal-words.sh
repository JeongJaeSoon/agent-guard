#!/bin/sh
# A `$` that no shell expands is text: unquoted before a blank, `;`, `|`,
# `&`, `)` or the end of the line, and inside double quotes before the
# closing quote or a blank. git_command_records reads such a word as literal
# (0), as a quoted regex anchor such as ` pass$` is when a later check re-reads
# it as code. Every other `$` stays an expansion. The ground truth runs each
# line in every shell at hand and compares what it prints with the record.
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
GUARD=${AGENT_GUARD_TEST_BINARY:-$ROOT/plugins/agent-guard/bin/agent-guard}
CASE=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-dollar-words.XXXXXX") || exit 1
trap 'rm -rf "$CASE"' 0 HUP INT TERM
sh "$ROOT/tests/helpers/extract-functions.sh" "$GUARD" "$CASE" \
  git_command_records producer_signal_mark || exit 1
for f in git_command_records producer_signal_mark; do
  # shellcheck disable=SC1090
  . "$CASE/$f.sh"
done
PRODUCER_SIGNAL_FILE=

shells=
for s in sh bash dash zsh; do
  command -v "$s" >/dev/null 2>&1 && shells="$shells $s"
done
failed=0
checked=0
NL='
'
# The record of the word after `%s`, the format of each line below.
record_of() {
  git_command_records "$1" | awk 'p { print; exit } $0 == "0%s" { p = 1 }'
}
# $1 is literal or expansion, $2 the line, $3 the text the line prints when
# its `$` is literal.
row() {
  checked=$((checked + 1))
  rec=$(record_of "$2")
  differs=
  same=
  for s in $shells; do
    # zsh -f reads no startup file that could change PATH or options.
    case $s in zsh) out=$(HOME=/h zsh -f -c "$2" 2>/dev/null) ;; *) out=$(HOME=/h "$s" -c "$2" 2>/dev/null) ;; esac
    if [ "$out" = "$3" ]; then same="$same $s"; else differs="$differs $s"; fi
  done
  case $1 in
    literal)
      if [ -z "$differs" ] && [ "$rec" = "0$3" ]; then
        printf 'ok - dollar word %s: literal in%s, recorded %s\n' "$checked" "$shells" "$rec"
        return
      fi
      ;;
    expansion)
      # A control: a shell expands it, so the record may not call it literal.
      if [ -n "$differs" ] && [ "${rec#0}" = "$rec" ] && [ -n "$rec" ]; then
        printf 'ok - dollar word %s: expanded by%s, recorded %s\n' "$checked" "$differs" "$rec"
        return
      fi
      ;;
  esac
  printf 'not ok - dollar word %s: %s [%s]: record [%s], same as text in [%s], different in [%s]\n' \
    "$checked" "$1" "$2" "$rec" "$same" "$differs"
  failed=$((failed + 1))
}

row literal 'printf %s pass$' 'pass$'
row literal 'printf %s a$ ; :' 'a$'
row literal 'printf %s a$; :' 'a$'
row literal 'printf %s a$| cat' 'a$'
row literal 'printf %s a$&& :' 'a$'
row literal '(printf %s a$)' 'a$'
row literal 'printf %s a$	; :' 'a$'
row literal 'printf %s "a$"' 'a$'
row literal 'printf %s "a$ b"' 'a$ b'
row literal 'printf %s "a$	b"' 'a$	b'
row expansion 'printf %s a$HOME' 'a$HOME'
row expansion 'printf %s a$$' 'a$$'
row expansion 'printf %s a${HOME}' 'a${HOME}'
row expansion "printf %s a\$'x'" "a\$x"
row expansion 'printf %s "a$HOME"' 'a$HOME'
row expansion "printf %s a\$\\${NL}HOME" 'a$HOME'
printf '%s dollar word checks, %s failed\n' "$checked" "$failed"
[ "$failed" -eq 0 ]
