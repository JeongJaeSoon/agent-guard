#!/usr/bin/env sh
# Hand-written mutation check for the core detection rules (#590 item 5).
#
# Each entry of tests/mutations.json is one literal edit that loosens a rule in
# plugins/agent-guard/bin/agent-guard, or in the file an optional "file" names
# (a policy file under plugins/agent-guard/config or a code module under
# plugins/agent-guard/bin/lib): "old" must occur exactly once in that
# file and is replaced by "new". The edit goes to a temporary copy of the tree,
# never to the checkout, and at least one of the entry's "tests" must then
# fail. Before any edit, the same tests must pass on an unmutated copy, so a
# test that fails for an unrelated reason cannot make a mutation look caught.
#
# Usage: sh tests/mutation-check.sh [--lint] [ID...]
#   --lint  only validate the list and the workflow that runs it, run no test.
#   --group NAME  check the mutations of one workflow group (core-N, handback,
#           bash-N, deny-chars-N); --lint proves the workflow's groups cover
#           each id once. With AGENT_GUARD_MUTATION_IDS set (blank-separated
#           ids), only those of the group, and none is a pass.
#   --idle-groups  print the workflow groups that hold none of the ids read
#           from standard input, one per line.
#   ID      check only these mutations.
# AGENT_GUARD_MUTATION_JOBS (default 2) sets how many tree copies run side by
# side. A test stops at its first "not ok" line once it has caught a mutation.
# Only such a line catches one: a test that ends any other way is an error.
#
# Exit 0: every mutation was caught. 1: a mutation survived. 2: the check could
# not run (an invalid list, an edit that does not apply, a failing baseline, a
# test that ended with no failing row).
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
LIST=${AGENT_GUARD_MUTATION_LIST:-$ROOT/tests/mutations.json}
WORKFLOW=${AGENT_GUARD_MUTATION_WORKFLOW:-$ROOT/.github/workflows/mutation-check.yml}
BIN_REL=plugins/agent-guard/bin/agent-guard
JOBS=${AGENT_GUARD_MUTATION_JOBS:-2}
# The mutants loosen awk and shell rules, not the scanner. Tests that honor
# this variable use the bundled stub, as the CI runner (no gitleaks on PATH)
# does; a real gitleaks under load can let a must-fail row through (#617).
: "${AGENT_GUARD_TEST_REAL_GITLEAKS=}"
export AGENT_GUARD_TEST_REAL_GITLEAKS

die() {
  printf 'mutation-check: %s\n' "$*" >&2
  exit 2
}

case $JOBS in ''|*[!0-9]*|0) die "AGENT_GUARD_MUTATION_JOBS must be a positive integer, got: $JOBS" ;; esac
lint=0
group=
if [ "${1-}" = --lint ]; then
  lint=1
  shift
elif [ "${1-}" = --group ]; then
  [ "$#" -eq 2 ] || die "--group takes exactly one group name"
  group=$2
  shift 2
elif [ "${1-}" = --idle-groups ]; then
  [ "$#" -eq 1 ] || die "--idle-groups takes no argument"
  lint=2
  shift
fi

# The groups the workflow matrix runs, one per line.
workflow_groups() {
  sed -n 's/^ *group: \[\(.*\)\] *$/\1/p' "$WORKFLOW" | tr -d ' ' | tr ',' '\n'
}

# shard_count FAMILY: how many FAMILY-N shards the workflow runs.
shard_count() {
  workflow_groups | grep -c "^$1-[0-9][0-9]*$"
}

# group_ids GROUP: the ids of one group. Every id falls in exactly one group:
# handback-* in handback; bash-*, deny-chars-* and everything else (core) each
# spread over their own shards by position.
group_ids() {
  case $1 in
    bash-*|deny-chars-*|core-*) gi_n=$(shard_count "${1%-*}") ;;
    *) gi_n=0 ;;
  esac
  jq -r --arg g "$1" --argjson n "$gi_n" '
    map(.id) as $all
    | [$all[] | select((startswith("handback-") or startswith("bash-") or startswith("deny-chars-")) | not)] as $core
    | ([$g | capture("^(?<f>bash|deny-chars|core)-(?<k>[0-9]+)$")?] | first) as $s
    | if $g == "handback" then $all[] | select(startswith("handback-"))
      elif $s != null then
        (if $s.f == "core" then $core else [$all[] | select(startswith($s.f + "-"))] end)
        | to_entries[] | select(.key % $n == ($s.k | tonumber) - 1) | .value
      else empty
      end
  ' "$LIST"
}

jq -e '
  type == "array" and length > 0
  and all(.[];
    type == "object"
    and (.id | type == "string" and test("^[a-z0-9-]+$"))
    and (.rule | type == "string" and length > 0)
    and (.old | type == "string" and length > 0)
    and (.new | type == "string")
    and .old != .new
    and (.file == null or (.file | type == "string" and test("^plugins/agent-guard/(config/[A-Za-z0-9_-]+[.]txt|bin/lib/[A-Za-z0-9_-]+[.]sh)$")))
    and (.tests | type == "array" and length > 0
         and all(.[]; type == "string" and test("^tests/[A-Za-z0-9_.-]+[.]sh$"))))
  and ((map(.id) | unique | length) == length)
' "$LIST" >/dev/null || die "invalid mutation list: $LIST"

for mutated_rel in $(jq -r '[.[].file // empty] | unique | .[]' "$LIST"); do
  # The workflow names the code modules by one glob.
  case $mutated_rel in
    plugins/agent-guard/bin/lib/*) path_line="      - 'plugins/agent-guard/bin/lib/**'" ;;
    *) path_line="      - $mutated_rel" ;;
  esac
  grep -qxF "$path_line" "$WORKFLOW" || die "$mutated_rel is missing from the paths of $WORKFLOW"
done
for test_path in $(jq -r '[.[].tests[]] | unique | .[]' "$LIST"); do
  [ -f "$ROOT/$test_path" ] || die "listed test does not exist: $test_path"
  # The workflow runs only when a listed test changes, so it must list each.
  grep -qxF "      - $test_path" "$WORKFLOW" || die "$test_path is missing from the paths of $WORKFLOW"
done

if [ "$lint" -eq 2 ]; then
  wanted=$(cat) || die "cannot read the ids"
  for g in $(workflow_groups); do
    ids=$(group_ids "$g") || die "cannot compute group $g"
    printf '%s\n' "$ids" | grep -Fxq -e "$wanted" || printf '%s\n' "$g"
  done
  exit 0
fi

if [ "$lint" -eq 1 ]; then
  for id in "$@"; do die "--lint takes no mutation id: $id"; done
  groups=$(workflow_groups)
  [ -n "$groups" ] || die "no matrix group list found in $WORKFLOW"
  for g in $groups; do
    case $g in
      handback) ;;
      core-[1-9]|core-[1-9][0-9]|bash-[1-9]|bash-[1-9][0-9]|deny-chars-[1-9]|deny-chars-[1-9][0-9])
        shards=$(shard_count "${g%-*}")
        [ "${g##*-}" -le "$shards" ] || die "shard $g is beyond the $shards ${g%-*} shards" ;;
      *) die "unknown matrix group in $WORKFLOW: $g" ;;
    esac
  done
  covered=$(for g in $groups; do group_ids "$g" || exit 1; done | sort) || die "cannot compute the groups"
  [ "$covered" = "$(jq -r '.[].id' "$LIST" | sort)" ] || die "the workflow groups do not cover every mutation exactly once"
  # A pull request runs only the mutations of the functions it changes, so an
  # edit elsewhere that breaks another mutation's anchor must fail here.
  for mutated_rel in $(jq -r --arg bin "$BIN_REL" '[.[] | .file // $bin] | unique | .[]' "$LIST"); do
    stale=$(jq -r --rawfile text "$ROOT/$mutated_rel" --arg f "$mutated_rel" --arg bin "$BIN_REL" '
      .[] | select((.file // $bin) == $f) | . as $m | select(($text | split($m.old) | length) != 2) | .id' "$LIST") \
      || die "cannot count the old texts in $mutated_rel"
    [ -z "$stale" ] || die "old text does not occur exactly once in $mutated_rel: $(printf '%s ' $stale)"
  done
  printf 'mutation-check: list and workflow paths are valid (%s mutations)\n' "$(jq length "$LIST")"
  exit 0
fi

ORIG=$ROOT/$BIN_REL
# jq carries each mutated file as a string; it must come back byte for byte.
for mutated_rel in $(jq -r --arg bin "$BIN_REL" '[.[] | .file // $bin] | unique | .[]' "$LIST"); do
  [ -f "$ROOT/$mutated_rel" ] && [ ! -L "$ROOT/$mutated_rel" ] || die "mutated file is not a regular file: $mutated_rel"
  jq -j -Rs . "$ROOT/$mutated_rel" | cmp -s - "$ROOT/$mutated_rel" || die "jq does not reproduce $mutated_rel byte for byte"
done

if [ -n "$group" ]; then
  set -- $(group_ids "$group")
  [ "$#" -gt 0 ] || die "no mutation in group $group"
  if [ -n "${AGENT_GUARD_MUTATION_IDS+set}" ]; then
    # shellcheck disable=SC2086 # blank-separated on purpose
    wanted=$(printf '%s\n' $AGENT_GUARD_MUTATION_IDS)
    for id in "$@"; do
      shift
      if printf '%s\n' "$wanted" | grep -Fxq -e "$id"; then set -- "$@" "$id"; fi
    done
    if [ "$#" -eq 0 ]; then
      printf 'mutation-check: no selected mutation in group %s\n' "$group"
      exit 0
    fi
  fi
fi

if [ "$#" -gt 0 ]; then
  indexes=
  for id in "$@"; do
    i=$(jq --arg id "$id" 'map(.id) | index($id) // empty' "$LIST")
    [ -n "$i" ] || die "unknown mutation id: $id"
    indexes="$indexes $i"
  done
else
  indexes=$(jq -r 'keys[]' "$LIST")
fi

WORK=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-mutation.XXXXXX") || die "cannot create a work directory"
trap 'rm -rf "$WORK"' EXIT
trap 'exit 2' HUP INT TERM

# The tree as the checkout has it, edits and new files included.
mkdir "$WORK/src" || die "cannot create $WORK/src"
(cd "$ROOT" && git ls-files -z --cached --others --exclude-standard | tar -cf - --null -T -) \
  | (cd "$WORK/src" && tar -xf -) || die "cannot copy the tree"
cmp -s "$ORIG" "$WORK/src/$BIN_REL" || die "the copied bin differs from the checkout"

# pipe_writer_status [COMMAND...]: the exit status of a writer, run through
# COMMAND, whose reader has left: 9 when SIGPIPE is ignored, since the write
# then only fails.
pipe_writer_status() {
  { { "$@" sh -c 'while :; do echo x || exit 9; done' 2>/dev/null; echo "$?" >&3; } | :; } 3>&1
}

# A test stops at its first "not ok" row: its reader leaves, and the next
# write of the test to the pipe ends it with SIGPIPE. A CI runner starts its steps
# with SIGPIPE ignored, which no shell can undo for the commands it runs; GNU
# env can. Where nothing can, a test runs on with its writes failing: slower,
# and the same verdict.
PIPE_DEFAULT=
if [ "$(pipe_writer_status)" = 9 ]; then
  if env --default-signal=PIPE true 2>/dev/null && [ "$(pipe_writer_status env --default-signal=PIPE)" != 9 ]; then
    PIPE_DEFAULT='env --default-signal=PIPE'
  else
    printf 'mutation-check: SIGPIPE is ignored here and env cannot reset it, so a test does not stop at its first failing row; the verdicts are the same\n' >&2
  fi
fi

# run_test TREE TEST LOG: 0 when TEST passes in TREE, 1 when a row of it
# fails, 2 when it ends any other way: a status other than 0 with no failing
# row (a signal, a timeout, a setup that failed) says nothing about the rule.
# The test stops at its first "not ok" row; its temporary files live under
# TREE.
# shellcheck disable=SC2329 # the workers below call these through run_workers
run_test() {
  rm -rf "$1.tmp" && mkdir "$1.tmp" || return 2
  rm -f "$3" "$3.status"
  # shellcheck disable=SC2086 # PIPE_DEFAULT is a command and its option, or empty
  # The reader is a shell loop: an awk may wait for a full block of input
  # (mawk does) and leave long after the failing row.
  { TMPDIR="$1.tmp" $PIPE_DEFAULT sh "$1/$2" 2>&1; echo "$?" >"$3.status"; } \
    | (
      while IFS= read -r rt_line || [ -n "$rt_line" ]; do
        printf '%s\n' "$rt_line" || exit 2
        case $rt_line in 'not ok'*) exit 1 ;; esac
      done >"$3"
    )
  rt_caught=$?
  rm -rf "$1.tmp"
  if grep -q '^not ok' "$3" 2>/dev/null; then return 1; fi
  [ "$rt_caught" -eq 0 ] || return 2
  [ "$(cat "$3.status" 2>/dev/null)" = 0 ] || return 2
  return 0
}

# Spread the given lines over JOBS lists, one per worker.
spread() {
  rm -f "$WORK"/list.*
  sp_n=0
  for sp_item in $1; do
    printf '%s\n' "$sp_item" >>"$WORK/list.$((sp_n % JOBS))"
    sp_n=$((sp_n + 1))
  done
}

# shellcheck disable=SC2329
baseline_worker() {
  bw_tree=$WORK/tree.$1
  if ! { rm -rf "$bw_tree" && cp -R "$WORK/src" "$bw_tree"; }; then echo "error copy" >"$WORK/result.$1"; return; fi
  : >"$WORK/result.$1"
  while IFS= read -r bw_test; do
    bw_log=$WORK/log.base.$(printf '%s' "$bw_test" | tr '/' '_')
    run_test "$bw_tree" "$bw_test" "$bw_log"
    case $? in
      0) printf 'pass %s\n' "$bw_test" >>"$WORK/result.$1" ;;
      1) printf 'fail %s %s\n' "$bw_test" "$bw_log" >>"$WORK/result.$1" ;;
      *) printf 'error %s %s\n' "$bw_test" "$bw_log" >>"$WORK/result.$1" ;;
    esac
  done <"$WORK/list.$1"
}

# shellcheck disable=SC2329
mutation_worker() {
  mw_tree=$WORK/tree.$1
  if ! { rm -rf "$mw_tree" && cp -R "$WORK/src" "$mw_tree"; }; then echo "error copy" >"$WORK/result.$1"; return; fi
  : >"$WORK/result.$1"
  while IFS= read -r mw_i; do
    mw_id=$(jq -r --argjson i "$mw_i" '.[$i].id' "$LIST")
    mw_rel=$(jq -r --argjson i "$mw_i" --arg bin "$BIN_REL" '.[$i].file // $bin' "$LIST")
    if ! jq -j -Rs --slurpfile m "$LIST" --argjson i "$mw_i" '
        $m[0][$i] as $x | split($x.old) as $p
        | if ($p | length) == 2 then $p | join($x.new)
          else error("the old text occurs \(($p | length) - 1) times, not once") end
      ' "$ROOT/$mw_rel" >"$mw_tree/$mw_rel" 2>"$WORK/apply.$1"; then
      printf 'error %s %s\n' "$mw_id" "$(tr '\n' ' ' <"$WORK/apply.$1")" >>"$WORK/result.$1"
      cp "$ROOT/$mw_rel" "$mw_tree/$mw_rel"
      continue
    fi
    mw_verdict="survived $mw_id"
    for mw_test in $(jq -r --argjson i "$mw_i" '.[$i].tests[]' "$LIST"); do
      # A log per worker: the same id may be given twice.
      mw_log=$WORK/log.$1.$mw_id
      run_test "$mw_tree" "$mw_test" "$mw_log"
      case $? in
        0) ;;
        1)
          mw_verdict="caught $mw_id $mw_test: $(grep -m 1 '^not ok' "$mw_log")"
          break
          ;;
        *)
          mw_verdict="error $mw_id $mw_test ended with no failing row (exit status $(cat "$mw_log.status" 2>/dev/null || echo unknown)), which is no catch"
          break
          ;;
      esac
    done
    printf '%s\n' "$mw_verdict" >>"$WORK/result.$1"
    cp "$ROOT/$mw_rel" "$mw_tree/$mw_rel"
  done <"$WORK/list.$1"
}

run_workers() {
  rw_pids=
  rw_w=0
  while [ "$rw_w" -lt "$JOBS" ]; do
    if [ -f "$WORK/list.$rw_w" ]; then
      "$1" "$rw_w" &
      rw_pids="$rw_pids $!"
    fi
    rw_w=$((rw_w + 1))
  done
  for rw_pid in $rw_pids; do wait "$rw_pid"; done
  cat "$WORK"/result.* 2>/dev/null
  rm -f "$WORK"/result.*
}

tests=$(for i in $indexes; do jq -r --argjson i "$i" '.[$i].tests[]' "$LIST"; done | sort -u)
printf 'mutation-check: baseline of %s test files on an unmutated copy\n' "$(printf '%s\n' "$tests" | wc -l | tr -d ' ')"
spread "$tests"
baseline=$(run_workers baseline_worker)
printf '%s\n' "$baseline" | grep '^pass ' | sed 's/^/  /'
if printf '%s\n' "$baseline" | grep -q '^\(fail\|error\) '; then
  printf '%s\n' "$baseline" | grep -E '^(fail|error) ' | while read -r verdict test_path test_log; do
    printf 'mutation-check: baseline %s: %s\n' "$verdict" "$test_path" >&2
    [ -f "$test_log" ] && grep '^not ok' "$test_log" | head -n 5 | sed 's/^/  /' >&2
  done
  die "the unmutated tree fails a listed test; no mutation was judged"
fi

# indexes is a blank-separated list of numbers; split it on purpose.
# shellcheck disable=SC2086
printf 'mutation-check: %s mutations\n' "$(printf '%s\n' $indexes | wc -l | tr -d ' ')"
spread "$indexes"
results=$(run_workers mutation_worker)
printf '%s\n' "$results" | grep '^caught ' | sed 's/^/  /'
status=0
if printf '%s\n' "$results" | grep -q '^error '; then
  printf '%s\n' "$results" | grep '^error ' | sed 's/^/mutation-check: /' >&2
  status=2
fi
survivors=$(printf '%s\n' "$results" | sed -n 's/^survived //p')
for id in $survivors; do
  rule=$(jq -r --arg id "$id" '.[] | select(.id == $id) | .rule' "$LIST")
  printf 'mutation-check: SURVIVED %s (%s)\n' "$id" "$rule" >&2
  [ "$status" -eq 2 ] || status=1
done
# shellcheck disable=SC2086
expected=$(printf '%s\n' $indexes | wc -l | tr -d ' ')
judged=$(printf '%s\n' "$results" | grep -cE '^(caught|survived|error) ')
[ "$judged" -eq "$expected" ] || die "judged $judged of $expected mutations"
[ "$status" -ne 0 ] || printf 'mutation-check: all %s mutations were caught\n' "$expected"
exit "$status"
