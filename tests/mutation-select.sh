#!/bin/sh
# The pull request mutation selector (.github/scripts/mutation-select.sh) on a
# scratch repository, and the workflow step that turns its answer into the
# groups a run checks. A change must run the mutants of the functions it edits
# and must fall back to every mutant whenever the mapping is unknown.
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
SELECT=$ROOT/.github/scripts/mutation-select.sh
WORKFLOW=$ROOT/.github/workflows/mutation-check.yml
tmp=$(mktemp -d "${TMPDIR:-/tmp}/mutation-select.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' 0
trap 'exit 2' HUP INT TERM
pass=0
fail=0
ok() { pass=$((pass + 1)); printf 'ok - %s\n' "$1"; }
not_ok() { fail=$((fail + 1)); printf 'not ok - %s\n' "$1"; }

GIT_CONFIG_NOSYSTEM=1
GIT_CONFIG_GLOBAL=$tmp/gitconfig
export GIT_CONFIG_NOSYSTEM GIT_CONFIG_GLOBAL
printf '[user]\n\tname = t\n\temail = t@example.invalid\n[commit]\n\tgpgsign = false\n' >"$GIT_CONFIG_GLOBAL"

repo=$tmp/repo
mkdir -p "$repo/.github/scripts" "$repo/.github/workflows" "$repo/plugins/agent-guard/bin/lib" "$repo/tests/fixtures" "$repo/docs"
cp "$SELECT" "$repo/.github/scripts/mutation-select.sh"
printf '%s\n' 'on:' '  pull_request:' '    paths:' '      - tests/t-alpha.sh' 'jobs:' '  x:' '    runs-on: ubuntu-latest' \
  >"$repo/.github/workflows/mutation-check.yml"
# shellcheck disable=SC2016 # the fixture is shell text
printf '%s\n' '#!/bin/sh' 'VERSION=1' 'umask 077' 'TABLE="a $VERSION b"' 'COUNT=$(echo 1)' \
  'alpha() {' '  echo alpha-rule' '  echo alpha-tail' '}' '' \
  '# A comment between functions.' \
  'beta() (' '  echo beta-rule' ')' \
  "CLIENT='x=1" 'gamma() {' '  echo gamma-embedded' '}' "'" \
  'delta() {' "  awk '" 'function f(s) {' '  return s' '}' '{ print "delta-rule" }' "'" \
  '  cat <<EOF' '}' 'EOF' '  echo delta-after' '}' \
  >"$repo/plugins/agent-guard/bin/agent-guard"
printf '%s\n' 'epsilon() {' '  echo epsilon-rule' '}' >"$repo/plugins/agent-guard/bin/lib/mod.sh"
# shellcheck disable=SC2016
printf '%s\n' 'cat "$ROOT/tests/fixtures/alpha.txt"' >"$repo/tests/t-alpha.sh"
printf '%s\n' 'echo beta' >"$repo/tests/t-beta.sh"
printf '%s\n' 'echo delta' >"$repo/tests/t-delta.sh"
printf '%s\n' alpha >"$repo/tests/fixtures/alpha.txt"
printf '%s\n' other >"$repo/tests/fixtures/other.txt"
printf '%s\n' doc >"$repo/docs/x.md"
jq -n '[
  {id: "m-alpha", rule: "r", old: "echo alpha-rule", new: ":", tests: ["tests/t-alpha.sh"]},
  {id: "m-beta", rule: "r", old: "echo beta-rule", new: ":", tests: ["tests/t-beta.sh"]},
  {id: "m-gamma", rule: "r", old: "echo gamma-embedded", new: ":", tests: ["tests/t-beta.sh"]},
  {id: "m-delta", rule: "r", old: "{ print \"delta-rule\" }", new: "{}", tests: ["tests/t-delta.sh"]},
  {id: "m-epsilon", rule: "r", file: "plugins/agent-guard/bin/lib/mod.sh", old: "echo epsilon-rule", new: ":", tests: ["tests/t-alpha.sh"]}
]' >"$repo/tests/mutations.json"
git -C "$repo" init -q && git -C "$repo" add -A && git -C "$repo" commit -qm base || exit 1
base=$(git -C "$repo" rev-parse HEAD)
sh -n "$repo/plugins/agent-guard/bin/agent-guard" || { echo 'not ok - the fixture CLI parses'; exit 1; }

# replace FILE OLD NEW: OLD, a whole line, becomes NEW (lines joined by \n).
replace() {
  awk -v old="$2" -v new="$3" '!done && $0 == old { gsub(/\\n/, "\n", new); print new; done = 1; next } { print }' \
    "$repo/$1" >"$tmp/edit" && mv "$tmp/edit" "$repo/$1"
}

# check NAME EXPECTED COMMAND...: COMMAND edits the base tree; the selector
# must print EXPECTED (ids blank-separated, "all", or "" for none).
check() {
  ck_name=$1 ck_want=$2
  shift 2
  git -C "$repo" checkout -q --detach "$base" && git -C "$repo" clean -qfd || exit 1
  "$@" || { not_ok "$ck_name: the edit applies"; return; }
  git -C "$repo" add -A && git -C "$repo" commit -qm change || exit 1
  ck_got=$(sh "$repo/.github/scripts/mutation-select.sh" "$base" HEAD 2>"$tmp/err" | tr '\n' ' ' | sed 's/ $//')
  if [ "$ck_got" = "$ck_want" ]; then ok "$ck_name"; else not_ok "$ck_name: got [$ck_got], want [$ck_want]"; sed 's/^/  /' "$tmp/err"; fi
}

check 'an edited function runs its mutants only' m-alpha \
  replace plugins/agent-guard/bin/agent-guard '  echo alpha-tail' '  echo alpha-tail2'
check 'a line removed from a function runs its mutants' m-alpha \
  replace plugins/agent-guard/bin/agent-guard '  echo alpha-tail' ''
check 'a subshell function is a function' m-beta \
  replace plugins/agent-guard/bin/agent-guard '  echo beta-rule' '  echo beta-rule\n  :'
check 'an awk "}" and a here-document "}" do not end a function' m-delta \
  replace plugins/agent-guard/bin/agent-guard '  echo delta-after' '  echo delta-later'
check 'a renamed function runs its mutants' m-alpha \
  replace plugins/agent-guard/bin/agent-guard 'alpha() {' 'alpha2() {'
check 'a function of a code module runs its mutants' m-epsilon \
  replace plugins/agent-guard/bin/lib/mod.sh '  echo epsilon-rule' '  echo epsilon-rule\n  :'
check 'an edit that repeats another mutant old text runs that mutant too' 'm-alpha m-beta' \
  replace plugins/agent-guard/bin/agent-guard '  echo beta-rule' '  echo beta-rule\n  echo alpha-rule'
check 'a comment outside every function runs none' '' \
  replace plugins/agent-guard/bin/agent-guard '# A comment between functions.' '# Another comment.'
check 'top-level code runs every mutant' all \
  replace plugins/agent-guard/bin/agent-guard 'umask 077' 'umask 022'
check 'a top-level assignment that runs a command is top-level code' all \
  replace plugins/agent-guard/bin/agent-guard 'COUNT=$(echo 1)' 'COUNT=$(echo 2)'
check 'a literal assignment runs the mutants inside it only' '' \
  replace plugins/agent-guard/bin/agent-guard 'VERSION=1' 'VERSION=2'
check 'a double-quoted literal with a plain expansion is a literal' '' \
  replace plugins/agent-guard/bin/agent-guard 'TABLE="a $VERSION b"' 'TABLE="a $VERSION c"'
check 'a function inside a top-level string belongs to the string' m-gamma \
  replace plugins/agent-guard/bin/agent-guard '  echo gamma-embedded' '  echo gamma-embedded\n  :'
check 'an assignment-shaped line inside a top-level string is not an assignment' m-gamma \
  replace plugins/agent-guard/bin/agent-guard 'gamma() {' 'Y=1\ngamma() {'
check 'a new top-level command between functions runs every mutant' all \
  replace plugins/agent-guard/bin/agent-guard '# A comment between functions.' 'trap "" PIPE'
check 'a function that does not end in a closing line runs every mutant' all \
  replace plugins/agent-guard/bin/agent-guard 'alpha() {' 'eta() {\n  echo eta\n  }\nalpha() {'
check 'a listed test runs the mutants that list it' 'm-beta m-gamma' \
  replace tests/t-beta.sh 'echo beta' 'echo beta2'
check 'a fixture a listed test names runs that test'\''s mutants' 'm-alpha m-epsilon' \
  replace tests/fixtures/alpha.txt alpha alpha2
check 'a fixture no listed test names runs none' '' \
  replace tests/fixtures/other.txt other other2
check 'documentation runs none' '' replace docs/x.md doc doc2
check 'a new pull request path in the workflow runs none' '' \
  replace .github/workflows/mutation-check.yml '      - tests/t-alpha.sh' '      - tests/t-alpha.sh\n      # A comment.\n      - tests/t-new.sh'
check 'any other workflow edit runs every mutant' all \
  replace .github/workflows/mutation-check.yml '    runs-on: ubuntu-latest' '    runs-on: ubuntu-24.04'
check 'a workflow edit right after the paths runs every mutant' all \
  replace .github/workflows/mutation-check.yml 'jobs:' 'env: {}\njobs:'
edit_list() { jq "$1" "$repo/tests/mutations.json" >"$tmp/list" && mv "$tmp/list" "$repo/tests/mutations.json"; }
check 'an edited list entry runs that mutant' m-beta edit_list '(.[] | select(.id == "m-beta") | .new) = "true"'
check 'a new list entry runs that mutant' m-new \
  edit_list '. + [{id: "m-new", rule: "r", old: "echo alpha-tail", new: ":", tests: ["tests/t-delta.sh"]}]'
add() { mkdir -p "$repo/$(dirname "$1")" && printf 'x\n' >"$repo/$1"; }
for shared in tests/helpers/h.sh tests/x.py tests/fixtures/mock-gitleaks tests/mutation-check.sh \
  .github/workflows/mutation-check.yml plugins/agent-guard/config/deny-bash-patterns.txt \
  plugins/agent-guard/bin/other; do
  check "$shared runs every mutant" all add "$shared"
done
check 'a path git quotes runs every mutant' all add "$(printf 'tests/a\tb.txt')"
if sh "$repo/.github/scripts/mutation-select.sh" no-such-base HEAD >/dev/null 2>&1; then
  not_ok 'an unreadable diff fails the selector'
else
  ok 'an unreadable diff fails the selector'
fi

# The workflow step, run as GitHub runs it, against stand-ins for the
# selector, the checker and gh.
step=$tmp/step
mkdir -p "$step/.github/scripts" "$step/tests" "$step/bin"
awk '/^      - name: Select the mutations this run checks$/ { on = 1; next }
  on && /^      - name:|^  [a-z]/ { exit }
  on && /^        run: [|]$/ { body = 1; next }
  on && body { print substr($0, 11) }' "$WORKFLOW" >"$step/step.sh"
[ -s "$step/step.sh" ] && ok 'the select step has a run block' || not_ok 'the select step has a run block'
# shellcheck disable=SC2016
printf '%s\n' '[ -z "${STUB_SELECT_FAIL:-}" ] || exit 2' 'printf "%s" "$STUB_SELECTED"' >"$step/.github/scripts/mutation-select.sh"
# shellcheck disable=SC2016
printf '%s\n' '[ -z "${STUB_IDLE_FAIL:-}" ] || exit 2' 'cat >/dev/null' 'printf "core-2\nbash-1\n"' >"$step/tests/mutation-check.sh"
# shellcheck disable=SC2016
printf '%s\n' '#!/bin/sh' '[ -z "${STUB_GH_FAIL:-}" ] || exit 1' 'echo "$STUB_GH_PASSED"' >"$step/bin/gh"
chmod +x "$step/bin/gh"
# step EVENT HEAD_REF WANT_MODE [WANT_EXCLUDE]: with the STUB_* variables
# already in the environment.
step_case() {
  : >"$step/out"
  (cd "$step" && EVENT_NAME=$1 HEAD_REF=$2 GH_TOKEN=x GITHUB_REPOSITORY=o/r GITHUB_SHA=abc \
    RUNNER_TEMP="$step" GITHUB_OUTPUT="$step/out" PATH="$step/bin:$PATH" \
    bash --noprofile --norc -eo pipefail step.sh >/dev/null 2>&1) || { not_ok "step $1 $2 runs"; return; }
  sc_mode=$(sed -n 's/^mode=//p' "$step/out")
  sc_exclude=$(sed -n 's/^exclude=//p' "$step/out")
  if [ "$sc_mode" = "$3" ] && [ "$sc_exclude" = "${4:-[]}" ]; then
    ok "step $1 $2 ${STUB_NOTE:-}: mode $3"
  else
    not_ok "step $1 $2 ${STUB_NOTE:-}: got mode=$sc_mode exclude=$sc_exclude"
  fi
}
# Every case starts from these; a case sets only what it changes. (An
# assignment written before a function call outlives the call in some shells.)
stubs() { STUB_SELECTED= STUB_SELECT_FAIL= STUB_IDLE_FAIL= STUB_GH_FAIL= STUB_GH_PASSED=0 STUB_NOTE=; }
export STUB_SELECTED STUB_SELECT_FAIL STUB_IDLE_FAIL STUB_GH_FAIL STUB_GH_PASSED
nl='
'
stubs; STUB_SELECTED="all$nl"; step_case pull_request feature all
stubs; STUB_SELECTED="m-a${nl}m-b$nl"; step_case pull_request feature some '[{"group":"core-2"},{"group":"bash-1"}]'
grep -Fxq 'ids=m-a m-b ' "$step/out" && ok 'the step passes the selected ids' || not_ok 'the step passes the selected ids'
stubs; STUB_SELECTED="m-a$nl" STUB_IDLE_FAIL=1 STUB_NOTE='(idle groups fail)'; step_case pull_request feature some '[]'
stubs; step_case pull_request feature none
stubs; STUB_SELECT_FAIL=1 STUB_NOTE='(selector fails)'; step_case pull_request feature all
stubs; STUB_SELECTED="all$nl"; step_case pull_request release/v1.2.3 none
stubs; step_case workflow_dispatch main all
stubs; step_case schedule main all
stubs; STUB_GH_PASSED=1 STUB_NOTE='(passed)'; step_case schedule main none
stubs; STUB_GH_FAIL=1 STUB_NOTE='(lookup fails)'; step_case schedule main all

# Job wiring: a failed selection runs every group in full.
for line in \
  "    if: \${{ !cancelled() && (needs.select.result != 'success' || needs.select.outputs.mode != 'none') }}" \
  "        exclude: \${{ fromJSON(needs.select.result == 'success' && needs.select.outputs.exclude || '[]') }}" \
  "          MODE: \${{ needs.select.result == 'success' && needs.select.outputs.mode || 'all' }}"; do
  if grep -Fxq -- "$line" "$WORKFLOW"; then ok "workflow: ${line#*: }"; else not_ok "workflow: ${line#*: }"; fi
done

# The checker narrows a group to the selected ids, and names idle groups.
out=$(AGENT_GUARD_MUTATION_IDS='no-such-id' sh "$ROOT/tests/mutation-check.sh" --group core-1 2>&1)
case $? in 0) [ "$out" = 'mutation-check: no selected mutation in group core-1' ] ;; *) false ;; esac \
  && ok 'a group with no selected id passes without a test run' || not_ok "a group with no selected id passes: $out"
idle=$(jq -r '.[].id' "$ROOT/tests/mutations.json" | sh "$ROOT/tests/mutation-check.sh" --idle-groups) \
  && [ -z "$idle" ] && ok 'every group holds some id' || not_ok "every group holds some id: $idle"
groups=$(sed -n 's/^ *group: \[\(.*\)\] *$/\1/p' "$WORKFLOW" | tr -d ' ' | tr ',' '\n')
idle=$(printf '' | sh "$ROOT/tests/mutation-check.sh" --idle-groups) \
  && [ "$idle" = "$groups" ] && ok 'no id leaves every group idle' || not_ok 'no id leaves every group idle'

printf '1..%s\n' "$((pass + fail))"
[ "$fail" -eq 0 ]
