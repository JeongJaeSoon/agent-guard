#!/bin/sh
# The rule mutations (tests/mutations.json) a pull request must run.
#
#   sh .github/scripts/mutation-select.sh BASE HEAD
#
# Prints "all", or the selected ids at HEAD, one per line (no line: none). A
# mutation is selected when the change between BASE and HEAD
#   - edits the shell function, or the top-level assignment of a literal, its
#     old text lies in (either side of the diff),
#   - edits one of its listed tests, or a file a listed test names by path,
#   - adds or edits its entry in tests/mutations.json.
# Everything is selected for a change to the checker, this script, the
# workflow beyond its pull request paths, shared test code, the deny
# patterns, other code under bin/, or other top-level code of a mutated file.
# A function is a "NAME()" line whose text through a later "}" or ")" line, and the
# text before it back to the previous function, each parse as complete shell
# code; a header inside a string or here-document fails that test.
# The full list still runs on every release and nightly; this only narrows a
# pull request. Exit status other than 0: the caller must run everything.
set -eu
export LC_ALL=C
base=${1:?base commit required}
head=${2:?head commit required}
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd -P)
bin=plugins/agent-guard/bin/agent-guard
work=$(mktemp -d)
trap 'rm -rf "$work"' 0
trap 'exit 2' HUP INT TERM

everything() {
  printf 'mutation-select: every mutation: %s\n' "$1" >&2
  echo all
  exit 0
}

git -C "$root" show "$head:tests/mutations.json" >"$work/list"
jq -e 'type == "array" and all(.[]; (.id | type) == "string" and (.old | type) == "string"
  and (.tests | type) == "array")' "$work/list" >/dev/null
git -C "$root" -c core.quotePath=false diff --no-renames --name-only "$base" "$head" >"$work/changed"
: >"$work/ids"

# ids_for_test PATH: the mutations that list PATH as a test.
ids_for_test() {
  jq -r --arg t "$1" '.[] | select(.tests | index($t)) | .id' "$work/list" >>"$work/ids"
}

# complete FILE FROM TO: lines FROM..TO of FILE parse as complete shell code.
# A stray "}" after them must not parse: it would if they left a
# here-document open, which sh -n accepts.
complete() {
  [ "$2" -le "$3" ] || return 0
  sed -n "$2,$3p" "$1" >"$work/probe"
  sh -n "$work/probe" 2>/dev/null || return 1
  echo '}' >>"$work/probe"
  ! sh -n "$work/probe" 2>/dev/null
}

# regions FILE: "START END NAME" for each function of FILE, in order. Fails
# when a function does not end in a "}" or ")" line before another one starts.
regions() {
  grep -nE '^[})]' "$1" | cut -d: -f1 >"$work/closes" || :
  grep -nE '^[A-Za-z_][A-Za-z0-9_]*[[:space:]]*[(][)]' "$1" \
    | sed -E 's/^([0-9]+):([A-Za-z_][A-Za-z0-9_]*).*/\1 \2/' >"$work/headers" || :
  rg_pos=1
  while read -r rg_line rg_name; do
    [ "$rg_line" -ge "$rg_pos" ] || continue
    complete "$1" "$rg_pos" "$((rg_line - 1))" || continue
    rg_end=
    if complete "$1" "$rg_line" "$rg_line"; then
      rg_end=$rg_line
    else
      while read -r rg_close; do
        [ "$rg_close" -gt "$rg_line" ] || continue
        if complete "$1" "$rg_line" "$rg_close"; then rg_end=$rg_close; break; fi
      done <"$work/closes"
    fi
    [ -n "$rg_end" ] || return 1
    # A header inside the span after which the text before it is already
    # complete starts a new function: this one did not end in a "}" or ")"
    # line.
    while read -r rg_inner _; do
      if [ "$rg_inner" -gt "$rg_line" ] && [ "$rg_inner" -le "$rg_end" ] \
        && complete "$1" "$rg_line" "$((rg_inner - 1))"; then
        return 1
      fi
    done <"$work/headers"
    assignments "$1" "$rg_pos" "$((rg_line - 1))"
    printf '%s %s %s\n' "$rg_line" "$rg_end" "$rg_name"
    rg_pos=$((rg_end + 1))
  done <"$work/headers"
  assignments "$1" "$rg_pos" "$(($(wc -l <"$1")))"
}

# assignments FILE FROM TO: "START END var:NAME" for each assignment of a
# literal in lines FROM..TO, which hold code outside every function. A literal
# is a word with no quoting or expansion, a single-quoted string, or a
# double-quoted one whose only expansions are $NAME: assigning it runs
# nothing. Such a line counts only when the text before it in the range is
# complete, so a line inside a string or here-document never does.
assignments() {
  as_from=$2
  grep -nE '^[A-Za-z_][A-Za-z0-9_]*=' "$1" | cut -d: -f1 >"$work/assign-lines" || :
  # A literal ends on its first line or on a line that ends in a quote. Text
  # through a later such line that holds more than one command is never a
  # literal below, since a literal holds no newline outside its quotes.
  grep -nE "['\"]\$" "$1" | cut -d: -f1 >"$work/quote-ends" || :
  while read -r as_line; do
    [ "$as_line" -ge "$as_from" ] && [ "$as_line" -le "$3" ] || continue
    complete "$1" "$as_from" "$((as_line - 1))" || continue
    as_end=
    if complete "$1" "$as_line" "$as_line"; then
      as_end=$as_line
    else
      while read -r as_quote; do
        [ "$as_quote" -gt "$as_line" ] || continue
        [ "$as_quote" -le "$3" ] || break
        if complete "$1" "$as_line" "$as_quote"; then as_end=$as_quote; break; fi
      done <"$work/quote-ends"
    fi
    [ -n "$as_end" ] || continue
    # The text through as_end is complete either way.
    as_from=$((as_end + 1))
    sed -n "$as_line,${as_end}p" "$1" >"$work/assign"
    awk -v q="'" 'BEGIN { RS = "\001" } {
      v = $0; sub(/\n+$/, "", v)
      name = v; sub(/=.*/, "", name)
      sub(/^[A-Za-z_][A-Za-z0-9_]*=/, "", v)
      if (v ~ /^[A-Za-z0-9_.\/:%@+,=-]*$/ || v ~ ("^" q "[^" q "]*" q "$") \
          || v ~ /^"([^"`$\\]|[$][A-Za-z_][A-Za-z0-9_]*)*"$/) print name
    }' "$work/assign" >"$work/assign-name"
    [ -s "$work/assign-name" ] || continue
    printf '%s %s var:%s\n' "$as_line" "$as_end" "$(cat "$work/assign-name")"
  done <"$work/assign-lines"
}

# touched SIDE FILE REGIONS LINES: the function names the listed lines of
# FILE fall in; "TOP" for a line of code outside every function.
touched() {
  awk -v side="$1" '
    FILENAME == ARGV[1] { text[FNR] = $0; next }
    FILENAME == ARGV[2] { n++; s[n] = $1; e[n] = $2; name[n] = $3; next }
    $1 == side {
      for (l = $2; l < $2 + $3; l++) {
        hit = ""
        for (i = 1; i <= n; i++) if (l >= s[i] && l <= e[i]) { hit = name[i]; break }
        if (hit != "") print hit
        else if (text[l] !~ /^[ \t]*(#.*)?$/) print "TOP"
      }
    }
  ' "$2" "$3" "$4"
}

# A mutated file: its function changes select the mutations inside them.
code_file() {
  cf_path=$1
  for cf_side in base head; do
    eval "cf_rev=\$$cf_side"
    if git -C "$root" cat-file -e "$cf_rev:$cf_path" 2>/dev/null; then
      git -C "$root" show "$cf_rev:$cf_path" >"$work/$cf_side"
    else
      : >"$work/$cf_side"
    fi
    regions "$work/$cf_side" >"$work/$cf_side.regions" \
      || everything "cannot find the functions of $cf_path at $cf_side"
  done
  # The old and new line ranges of each hunk, as "SIDE FIRST COUNT".
  git -C "$root" diff -U0 --no-renames "$base" "$head" -- "$cf_path" | sed -nE \
    's/^@@ -([0-9]+)(,([0-9]+))? [+]([0-9]+)(,([0-9]+))? @@.*/base \1 \3|head \4 \6/p' \
    | tr '|' '\n' | awk '{ print $1, $2, ($3 == "" ? 1 : $3) }' >"$work/hunks"
  { touched base "$work/base" "$work/base.regions" "$work/hunks"
    touched head "$work/head" "$work/head.regions" "$work/hunks"; } | sort -u >"$work/names"
  ! grep -qx TOP "$work/names" || everything "top-level code of $cf_path changed"
  [ -s "$work/names" ] || return 0
  # Each mutation of the file by the lines its old text spans at HEAD; one
  # that does not occur exactly once is selected, so the check reports it.
  jq -r --rawfile text "$work/head" --arg f "$cf_path" --arg bin "$bin" '
    .[] | select((.file // $bin) == $f) | . as $m | ($text | split($m.old)) as $p
    | if ($p | length) == 2
      then ($p[0] | split("\n") | length) as $s | "\($m.id) \($s) \($s + ($m.old | split("\n") | length) - 1)"
      else "\($m.id) 0 0" end
  ' "$work/list" >"$work/spans"
  awk '
    FILENAME == ARGV[1] { changed[$1] = 1; next }
    FILENAME == ARGV[2] { n++; s[n] = $1; e[n] = $2; name[n] = $3; next }
    $2 == 0 { print $1; next }
    {
      for (i = 1; i <= n; i++)
        if (s[i] <= $3 && e[i] >= $2 && changed[name[i]]) { print $1; next }
    }
  ' "$work/names" "$work/head.regions" "$work/spans" >>"$work/ids"
}

mutated=$(jq -r --arg bin "$bin" '[.[] | .file // $bin] | unique | .[]' "$work/list")
listed=$(jq -r '[.[].tests[]] | unique | .[]' "$work/list")
mkdir "$work/tests"
for test_path in $listed; do
  git -C "$root" show "$head:$test_path" >"$work/tests/${test_path#tests/}"
done
while IFS= read -r path; do
  case $path in
    '"'*) everything "a path git quotes: $path" ;;
    # A shared helper directly under tests/; a script deeper down is data a
    # test may name, below.
    tests/*/*.py) ;;
    tests/*.py) everything "$path changed" ;;
    .github/workflows/mutation-check.yml)
      # Adding a listed test adds a line to the pull request paths; that list
      # changes which pull requests start the workflow, not what a run checks.
      for wf_side in base head; do
        eval "wf_rev=\$$wf_side"
        git -C "$root" show "$wf_rev:$path" 2>/dev/null | awk '
          /^  pull_request:$/ { on = 1; print; next }
          on && /^    paths:$/ { list = 1; print; next }
          list && /^      (- |#)/ { next }
          { list = 0 }
          on && /^  [^ ]/ { on = 0 }
          { print }' >"$work/workflow.$wf_side" || everything "cannot read $path at $wf_side"
      done
      cmp -s "$work/workflow.base" "$work/workflow.head" || everything "$path changed beyond its paths"
      ;;
    .github/scripts/mutation-select.sh|tests/mutation-check.sh \
      |tests/helpers/*|tests/fixtures/mock-gitleaks|plugins/agent-guard/config/deny-bash-patterns.txt)
      everything "$path changed" ;;
    tests/mutations.json)
      git -C "$root" show "$base:$path" >"$work/base-list" 2>/dev/null || everything "no mutation list at the base"
      jq -r --slurpfile old "$work/base-list" '
        ($old[0] | map({key: .id, value: .}) | from_entries) as $was
        | .[] | select($was[.id] != .) | .id' "$work/list" >>"$work/ids"
      ;;
  esac
  if printf '%s\n' "$mutated" | grep -Fxq -- "$path"; then
    code_file "$path"
    continue
  fi
  case $path in
    "$bin"|plugins/agent-guard/bin/lib/*.sh) code_file "$path"; continue ;;
    plugins/agent-guard/bin/*) everything "$path changed" ;;
  esac
  ! printf '%s\n' "$listed" | grep -Fxq -- "$path" || ids_for_test "$path"
  # A listed test that names the path, such as a fixture or a config file.
  for test_path in $listed; do
    ! grep -Fq -- "$path" "$work/tests/${test_path#tests/}" || ids_for_test "$test_path"
  done
done <"$work/changed"
# In list order, once each.
jq -r '.[].id' "$work/list" >"$work/all"
grep -Fx -f "$work/ids" "$work/all" || [ "$?" -eq 1 ]
