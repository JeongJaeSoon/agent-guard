#!/usr/bin/env sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
pass=0
check() {
  event=$1 branch=$2 scope=$3 changed=${4-} tests=${5:-true}
  actual=$(printf '%s' "$changed" | sh "$ROOT/.github/scripts/ci-scope.sh" "$event" "$branch" ${ordinary+"$ordinary"})
  case "$scope" in
    full) expected=$(printf '%s\n' 'oses=["ubuntu-latest","macos-latest"]' 'check_prefix=Test') ;;
    subset) expected=$(printf '%s\n' 'oses=["ubuntu-latest"]' 'check_prefix=PR subset test') ;;
    main) expected=$(printf '%s\n' 'oses=["ubuntu-latest"]' 'check_prefix=Main subset test') ;;
  esac
  # The include list is checked below; here it only has to be valid JSON
  # with no OS of its own, and the macOS legs a complete list on full runs.
  include=$(printf '%s\n' "$actual" | sed -n 's/^include=//p')
  printf '%s\n' "$include" | jq -e 'type == "array" and length == 6 and all(.[]; has("os") | not)' > /dev/null \
    || { printf 'not ok - include is the Linux suites for %s\n' "$event"; exit 1; }
  macos=$(printf '%s\n' "$actual" | sed -n 's/^macos=//p')
  macos_legs=$(printf '%s\n' "$macos" | jq '[.[] | select(.os == "macos-latest" and (.suite | type) == "string" and (.shards | type) == "string" and .timeout_minutes == 25)] | length') \
    || { printf 'not ok - macos is JSON for %s\n' "$event"; exit 1; }
  [ "$macos_legs" = "$(printf '%s\n' "$macos" | jq length)" ] || { printf 'not ok - every macOS leg is complete for %s\n' "$event"; exit 1; }
  case "$scope:$macos_legs" in full:9|subset:0|main:0) ;; *) printf 'not ok - macOS legs for %s/%s: %s\n' "$event" "$branch" "$macos_legs"; exit 1 ;; esac
  actual=$(printf '%s\n' "$actual" | grep -v '^include=\|^macos=')
  expected=$(printf '%s\ntests=%s' "$expected" "$tests")
  if [ "$actual" != "$expected" ]; then
    printf 'not ok - CI scope for %s/%s [%s]\n' "$event" "$branch" "$changed"
    exit 1
  fi
  pass=$((pass + 1))
}

check pull_request feature/ci subset
check pull_request main subset
check pull_request '' subset
check pull_request release subset
check pull_request prerelease/v1 subset
check pull_request feature/release/v1 subset
check pull_request Release/v1 subset
check pull_request 'release-x/v1' subset
# Release verification dispatches the full run at the release PR's SHA, so
# the release PR's own run skips the suites.
check pull_request release/ subset '' false
check pull_request release/v1.2.3 subset '' false
check pull_request release/nested/version subset '' false
check push main full
check push release/v1.2.3 full
check push refs/tags/v1.2.3 full
check workflow_dispatch feature/ci full
check workflow_dispatch main full
check release v1.2.3 full
# Documentation-only pull requests skip the suites; any other path, an
# unreadable list or a quoted path runs them. Main never skips; a release PR
# always does, whatever it changes.
check pull_request feature/docs subset 'docs/installation.md' false
check pull_request feature/docs subset 'README.md
README.ko.md
docs/verification.ja.md
CONTRIBUTING.md' false
check pull_request feature/docs subset 'docs/installation.md
plugins/agent-guard/bin/agent-guard' true
check pull_request feature/docs subset 'CHANGELOG.md' true
check pull_request feature/docs subset 'docs.sh' true
check pull_request feature/docs subset '"docs/a\tb.md"' true
check pull_request feature/docs subset '' true
check pull_request release/v1.2.3 subset 'docs/installation.md' false
check pull_request release/v1.2.3 subset 'plugins/agent-guard/bin/agent-guard' false
check push main full 'docs/installation.md' true
# A main push of an ordinary PR merge runs every suite on Linux only; the
# macOS legs run on release merges and manual runs (release verification).
# Only an explicit ordinary=true narrows it.
ordinary=true
check push main main
check push main main 'docs/installation.md' true
check pull_request feature/ci subset
check pull_request release/v1.2.3 subset '' false
check workflow_dispatch main full
for ordinary in false '' TRUE yes; do
  check push main full
done
unset ordinary

# Pin the wiring as well as the producer: no event-specific name fallback.
grep -Fq 'name: ${{ needs.secret-guard.outputs.check_prefix }} (${{ matrix.os }})' "$ROOT/.github/workflows/ci.yml"
grep -Fq 'needs: [secret-guard, test-shard, test-shard-macos, release-evidence, long-input]' "$ROOT/.github/workflows/ci.yml"
grep -Fq 'check_prefix: ${{ steps.scope.outputs.check_prefix }}' "$ROOT/.github/workflows/ci.yml"
# macOS legs and the suites are gated on the same scope decision; every
# Linux leg still starts, so each required name reports.
grep -Fq 'include: ${{ fromJSON(needs.secret-guard.outputs.include) }}' "$ROOT/.github/workflows/ci.yml"
grep -Fq 'macos: ${{ steps.scope.outputs.macos }}' "$ROOT/.github/workflows/ci.yml"
# The macOS legs are a job of their own, so that one cap holds the account's
# macOS runners; their check names are the ones release.yml consumes.
macos_job=$(awk '/^  test-shard-macos:$/ { on = 1; next } on && /^  [a-z-]+:$/ { exit } on' "$ROOT/.github/workflows/ci.yml")
printf '%s\n' "$macos_job" | grep -Fxq '    name: ${{ matrix.suite }} (${{ matrix.os }})' \
  && printf '%s\n' "$macos_job" | grep -Fxq '        include: ${{ fromJSON(needs.secret-guard.outputs.macos) }}' \
  && printf '%s\n' "$macos_job" | grep -Fxq '      max-parallel: 4' \
  && printf '%s\n' "$macos_job" | grep -Fq "needs.secret-guard.outputs.macos != '[]'" \
  || { printf 'not ok - the macOS legs are one capped job named by suite and OS\n'; exit 1; }
linux_job=$(awk '/^  test-shard:$/ { on = 1; next } on && /^  [a-z-]+:$/ { exit } on' "$ROOT/.github/workflows/ci.yml")
printf '%s\n' "$linux_job" | grep -Fxq '        os: [ubuntu-latest]' || { printf 'not ok - the shard job runs Linux only\n'; exit 1; }
# Every macOS check name release.yml requires is a leg of a full run.
full_macos=$(sh "$ROOT/.github/scripts/ci-scope.sh" workflow_dispatch main </dev/null | sed -n 's/^macos=//p' \
  | jq -r '.[] | "\(.suite) (\(.os))"')
awk -F '\t' '$1 == "ci.yml" && $2 ~ /[(]macos-latest[)]$/ && $2 !~ /^Test / { print $2 }' "$ROOT/.github/release-checks.tsv" \
  | while IFS= read -r name; do
    printf '%s\n' "$full_macos" | grep -Fxq -- "$name" || { printf 'not ok - release requires a macOS leg a full run lacks: %s\n' "$name"; exit 1; }
  done || exit 1
# The matrix context does not exist in a job-level condition.
if awk '/^    if:/ { on = 1 } on && /matrix[.]/ { found = 1 } /^    [a-z-]+:/ && !/^    if:/ { on = 0 } END { exit !found }' "$ROOT/.github/workflows/ci.yml"; then
  fail 'no job-level condition reads the matrix'
fi
[ "$(grep -c "needs.secret-guard.outputs.tests == 'true'" "$ROOT/.github/workflows/ci.yml")" -ge 7 ]
grep -Fq "github.event_name != 'pull_request' || startsWith(github.head_ref, 'release/')" "$ROOT/.github/workflows/native-redaction.yml"
# Release verification dispatches native platforms at the release PR's SHA, and
# that dispatch, or a manual run, is the only way it runs: no pull request, no
# push to main (about 3.3 runner hours a day, #827) and no schedule does.
triggers() { awk '/^on:$/ { on = 1; next } on && /^[a-z]/ { exit } on && /^  [a-z_]+:/ { sub(/^  /, ""); sub(/:.*$/, ""); print }' "$1" | tr '\n' ' '; }
trigger_tmp=$(mktemp -d)
[ "$(triggers "$ROOT/.github/workflows/native-platforms.yml")" = 'workflow_dispatch ' ] \
  || { printf 'not ok - native platforms runs only when dispatched: %s\n' "$(triggers "$ROOT/.github/workflows/native-platforms.yml")"; exit 1; }
# Must fail: a copy that regains a push, pull request or schedule trigger.
for extra in push pull_request schedule; do
  awk -v extra="  $extra:" '{ print } /^on:$/ { print extra }' "$ROOT/.github/workflows/native-platforms.yml" > "$trigger_tmp/native.yml"
  [ "$(triggers "$trigger_tmp/native.yml")" != 'workflow_dispatch ' ] || { printf 'not ok - control: a %s trigger is not seen\n' "$extra"; rm -rf "$trigger_tmp"; exit 1; }
done
# CI has no nightly run either: a main push covers its Linux checks and the
# macOS legs belong to release verification (about 2.6 runner hours a day).
[ "$(triggers "$ROOT/.github/workflows/ci.yml")" = 'workflow_dispatch pull_request push ' ] \
  || { printf 'not ok - CI runs on dispatch, pull requests and pushes only: %s\n' "$(triggers "$ROOT/.github/workflows/ci.yml")"; rm -rf "$trigger_tmp"; exit 1; }
awk '{ print } /^on:$/ { print "  schedule:" }' "$ROOT/.github/workflows/ci.yml" > "$trigger_tmp/ci.yml"
[ "$(triggers "$trigger_tmp/ci.yml")" != 'workflow_dispatch pull_request push ' ] \
  || { printf 'not ok - control: a CI schedule is not seen\n'; rm -rf "$trigger_tmp"; exit 1; }
! grep -Fq 'schedule' "$ROOT/.github/workflows/ci.yml" \
  || { printf 'not ok - ci.yml has no schedule condition left\n'; rm -rf "$trigger_tmp"; exit 1; }
rm -rf "$trigger_tmp"

# Performance measurement runs nightly, manually and on release PRs, outside
# the native qualification run that release reads. Only the schedule-only
# notify job may write issues, and release only warns about performance.
fail() {
  printf 'not ok - %s\n' "$1"
  exit 1
}
# Execute the aggregate's real shell block: a missing, skipped or failed
# timing matrix must not be hidden by successful ordinary shards.
aggregate=$(awk '/^  test:$/ { on = 1; next } on && /^  [a-z-]+:/ { exit } on' "$ROOT/.github/workflows/ci.yml")
printf '%s\n' "$aggregate" | grep -Fq 'LONG_INPUT_RESULT: ${{ needs.long-input.result }}' \
  || fail 'the aggregate receives the timing matrix result'
aggregate_tmp=$(mktemp -d)
trap 'rm -rf "$aggregate_tmp"' 0
printf '%s\n' "$aggregate" | awk '/^        run: \|$/ { on = 1; next } on && /^          / { print substr($0, 11) }' \
  >"$aggregate_tmp/check.sh"
[ -s "$aggregate_tmp/check.sh" ] || fail 'the aggregate has an executable result check'
# A subset run selects no macOS leg; the cases below the loop give a full run.
export MACOS_LEGS='[]' MACOS_RESULT=skipped
REUSED=false EVIDENCE_RESULT=skipped SHARDS_RESULT=success LONG_INPUT_RESULT=success sh "$aggregate_tmp/check.sh" || fail 'both successful inputs pass'
for result in failure cancelled skipped ''; do
  # A full run, or a scope that could not be read, needs every macOS leg.
  for legs in '[{"os":"macos-latest"}]' ''; do
    if MACOS_LEGS=$legs MACOS_RESULT=$result REUSED=false EVIDENCE_RESULT=skipped SHARDS_RESULT=success LONG_INPUT_RESULT=success \
        sh "$aggregate_tmp/check.sh" >/dev/null 2>&1; then
      fail "a non-successful macOS leg fails the aggregate ($result, legs '$legs')"
    fi
  done
  if REUSED=false EVIDENCE_RESULT=skipped SHARDS_RESULT=success LONG_INPUT_RESULT="$result" sh "$aggregate_tmp/check.sh" >/dev/null 2>&1; then
    fail 'a non-successful timing matrix fails the aggregate'
  fi
  if REUSED=false EVIDENCE_RESULT=skipped SHARDS_RESULT="$result" LONG_INPUT_RESULT=success sh "$aggregate_tmp/check.sh" >/dev/null 2>&1; then
    fail 'a non-successful shard fails the aggregate'
  fi
  if REUSED=true EVIDENCE_RESULT=success SHARDS_RESULT=skipped LONG_INPUT_RESULT="$result" sh "$aggregate_tmp/check.sh" >/dev/null 2>&1; then
    fail 'reused release evidence cannot hide a non-successful timing matrix'
  fi
done
REUSED=true EVIDENCE_RESULT=success SHARDS_RESULT=skipped LONG_INPUT_RESULT=success sh "$aggregate_tmp/check.sh" \
  || fail 'verified release evidence can replace ordinary shards when timings pass'
MACOS_LEGS='[{"os":"macos-latest"}]' MACOS_RESULT=success REUSED=false EVIDENCE_RESULT=skipped SHARDS_RESULT=success LONG_INPUT_RESULT=success \
  sh "$aggregate_tmp/check.sh" || fail 'a full run passes with every leg'
MACOS_LEGS='[{"os":"macos-latest"}]' MACOS_RESULT=skipped REUSED=true EVIDENCE_RESULT=success SHARDS_RESULT=skipped LONG_INPUT_RESULT=success \
  sh "$aggregate_tmp/check.sh" || fail 'verified release evidence replaces the macOS legs too'
printf '%s\n' "$aggregate" | grep -Fq 'MACOS_LEGS: ${{ needs.secret-guard.outputs.macos }}' \
  && printf '%s\n' "$aggregate" | grep -Fq 'MACOS_RESULT: ${{ needs.test-shard-macos.result }}' \
  || fail 'the aggregate receives the macOS legs and their result'
unset MACOS_LEGS MACOS_RESULT
rm -rf "$aggregate_tmp"
trap - 0
pass=$((pass + 25))
# Publication and release-tree reuse share the required-check manifest.
for variant in mawk gawk busybox; do
  check=$(printf 'ci.yml\tLarge hook inputs (%s)' "$variant")
  grep -Fxq "$check" "$ROOT/.github/release-checks.tsv" || fail 'release requires all three awk timings'
done
check=$(printf 'ci.yml\tCore, host adapters and Git (partition 3) (macos-latest)')
grep -Fxq "$check" "$ROOT/.github/release-checks.tsv" || fail 'release requires the macOS partition 3 check'
for name in 'Core, host adapters and Git (partition 6) (macos-latest)' 'Command policies (partition 7) (macos-latest)' 'Command policies (partition 8) (macos-latest)'; do
  check=$(printf 'ci.yml\t%s' "$name")
  grep -Fxq "$check" "$ROOT/.github/release-checks.tsv" || fail "release requires the macOS check $name"
done
pass=$((pass + 4))
grep -Fq 'env AGENT_GUARD_TEST_REQUIRE_AWKS= AGENT_GUARD_TEST_LONG_INPUT_AWKS=default sh' "$ROOT/tests/run.sh" \
  || fail 'the default-awk subset clears inherited implementation requirements'
# Overridable so a must-fail control can point the checks at a mutated copy.
perf=${CI_SCOPE_PERFORMANCE_WORKFLOW:-$ROOT/.github/workflows/performance.yml}
perf_scope=${CI_SCOPE_PERFORMANCE_SCOPE:-$ROOT/.github/scripts/performance-scope.sh}
native="$ROOT/.github/workflows/native-platforms.yml"
[ -f "$perf" ] || fail 'performance workflow exists'
if grep -Eq '^  push:' "$perf"; then fail 'performance does not run on push'; fi
grep -Fq "    - cron: '" "$perf" || fail 'performance runs on a schedule'
grep -Fq '  workflow_dispatch:' "$perf" || fail 'performance runs on dispatch'
# Every pull request runs the workflow, so the shell instruction count exists
# on each one and can be required; the scope script picks what it measures.
awk '/^on:$/ { on = 1; next } on && /^[a-z]/ { exit } on' "$perf" | grep -Fxq '  pull_request:' \
  || fail 'performance runs on pull requests'
if awk '/^on:$/ { on = 1; next } on && /^[a-z]/ { exit } on' "$perf" | grep -Eq '^    (paths|paths-ignore|branches):'; then
  fail 'no pull request filter can keep the shell instruction count off a pull request'
fi
perf_case() { # $1 event, $2 packaged, $3 instruction_count, $4 changed paths (newline separated)
  got=$(printf '%s' "$4" | sh "$perf_scope" "$1" | tr '\n' ' ') \
    || fail "performance scope runs for $1"
  [ "$got" = "packaged=$2 instruction_count=$3 " ] || fail "performance scope for $1 [$4]: got '$got'"
  pass=$((pass + 1))
}
perf_case schedule true true ''
perf_case workflow_dispatch true true ''
perf_case pull_request true true 'plugins/agent-guard/.claude-plugin/plugin.json'
perf_case pull_request true true '.github/workflows/performance.yml'
perf_case pull_request true true '.github/scripts/performance-scope.sh'
perf_case pull_request true true 'bench/instruction-count/run.sh'
perf_case pull_request true false 'bench/native/run-packaged.sh'
perf_case pull_request true false 'native/devtools/src/main.rs'
perf_case pull_request true false 'scripts/build-native-artifact.sh'
perf_case pull_request true false 'scripts/install-native-test-tools.sh'
perf_case pull_request false true 'plugins/agent-guard/bin/agent-guard'
perf_case pull_request false true 'plugins/agent-guard/config/gitleaks.toml'
perf_case pull_request false true 'plugins/agent-guard/hooks/hooks.json'
perf_case pull_request false true 'bench/process-count/fake-gitleaks.c'
perf_case pull_request false true 'tests/fixtures/mock-gitleaks'
perf_case pull_request false true '.github/scripts/write-performance-source.sh'
perf_case pull_request false true "README.md
plugins/agent-guard/bin/agent-guard"
# A path git still quotes cannot be matched; it counts as relevant to both.
perf_case pull_request true true '"plugins/agent-guard/a\tb"'
perf_case pull_request false false 'README.md'
perf_case pull_request false false 'docs/installation.ko.md'
perf_case pull_request false false 'tests/run.sh'
perf_case pull_request false false 'tests/fixtures/mock-gitleaks-extra'
perf_case pull_request false false 'xplugins/agent-guard/bin/agent-guard'
perf_case pull_request false false 'bench/process-count/run.sh'
perf_case pull_request false false ''
[ "$(awk '/^permissions:/ { on = 1; next } /^[^ ]/ { on = 0 } on' "$perf")" = '  contents: read' ] \
  || fail 'performance workflow token is read-only'
[ "$(grep -c 'issues: write' "$perf")" -eq 1 ] || fail 'one job writes issues'
notify=$(awk '/^  notify:/ { on = 1 } on' "$perf")
printf '%s\n' "$notify" | grep -Fq 'issues: write' || fail 'notify job holds the issue permission'
printf '%s\n' "$notify" | grep -Fq "always() && github.event_name == 'schedule'" || fail 'notify runs only on schedule'
# continue-on-error would turn a failed measurement into success for needs.*.result.
if awk '/^jobs:/ { on = 1 } /^  notify:/ { on = 0 } on' "$perf" | grep -Fq 'continue-on-error'; then
  fail 'measurement failures reach notify'
fi
printf '%s\n' "$notify" | grep -Fxq '    needs: [build, instruction-count, performance]' || fail 'notify waits for every measurement'
for result in failure cancelled skipped; do
  printf '%s\n' "$notify" | grep -Fq "contains(needs.*.result, '$result')" || fail "notify reports a $result measurement"
done
# No concurrency group: a pending notify job would be cancelled and its report lost.
if printf '%s\n' "$notify" | grep -Fq 'concurrency:'; then fail 'notify is never cancelled as pending'; fi
printf '%s\n' "$notify" | grep -Fq 'gh issue close "$created"' || fail 'overlapping notify runs fold into one issue'
printf '%s\n' "$notify" | grep -Fq '[ "$number" -lt "$created" ]' || fail 'notify folds only into a smaller issue number'
printf '%s\n' "$notify" | grep -Fq 'sh .github/scripts/performance-issue-body.sh "$RUNNER_TEMP/evidence" "$failed"' \
  || fail 'notify builds the body with the tested script'
# The body and verdict scripts read evidence/<artifact>/ (#715).
for artifact in packaged-performance instruction-count; do
  printf '%s\n' "$notify" | grep -A1 -Fx "          name: $artifact" \
    | grep -Fxq "          path: \${{ runner.temp }}/evidence/$artifact" \
    || fail "notify downloads $artifact into its own evidence directory"
done
# Run notify's own body lines where the script is missing, as after a failed checkout.
fallback=$(mktemp -d)
printf '%s\n' "$notify" | awk '/^          body="\$RUNNER_TEMP\/issue.md"$/ { on = 1 } on { print substr($0, 11) } on && /^          fi$/ { exit }' \
  > "$fallback/body-lines.sh"
(cd "$fallback" && RUNNER_TEMP="$fallback" RUN_URL=https://example.invalid/run HEAD_SHA=synthetic-sha \
  failed='- Packaged performance evidence: failure' sh -eu body-lines.sh 2>/dev/null) \
  && grep -Fxq 'nightly run: https://example.invalid/run' "$fallback/issue.md" \
  && grep -Fxq '커밋: synthetic-sha' "$fallback/issue.md" \
  && grep -Fxq '이슈 본문을 만들지 못했습니다. run 로그와 artifact를 확인하세요.' "$fallback/issue.md" \
  && grep -Fxq -- '- Packaged performance evidence: failure' "$fallback/issue.md" \
  || { rm -rf "$fallback"; fail 'a body script failure still opens the issue with the run, commit and jobs'; }
rm -rf "$fallback"
sh "$ROOT/tests/performance-issue-body.sh" > /dev/null || fail 'nightly issue body fixtures'
# Performance evidence gates shell instructions against the latest release:
# a 5% rise beyond the script-size share, or no measurement, fails the job.
shell_gate=$(awk '/^  instruction-count:$/ { on = 1 } on && /^  [a-z-]+:$/ && !/^  instruction-count:$/ { exit } on' "$perf")
[ -n "$shell_gate" ] || fail 'performance evidence has the shell instruction count job'
printf '%s\n' "$shell_gate" | grep -Fq 'name: Shell instruction count against the latest release' \
  && printf '%s\n' "$shell_gate" | grep -Fq 'release=$(git -C head merge-base "$candidate" HEAD) || continue' \
  && printf '%s\n' "$shell_gate" | grep -Fq 'git -C head worktree add --detach ../base "$release"' \
  || fail 'the shell gate measures against the latest release tag other than the measured commit'
printf '%s\n' "$shell_gate" | grep -Fq 'sh head/bench/instruction-count/run.sh base head "$tsv" 2> "$out/errors.txt" || status=$?' \
  && printf '%s\n' "$shell_gate" | grep -Fq 'sh head/bench/instruction-count/run.sh --check "$tsv" 5 > "$out/over-limit.txt" 2>> "$out/errors.txt" || gate=$?' \
  && printf '%s\n' "$shell_gate" | grep -Fxq '          [ "$gate" -eq 0 ]' \
  || fail 'the shell gate fails above 5% with the tested script'
printf '%s\n' "$shell_gate" | grep -Fq "if: failure() && steps.count.outcome == 'skipped'" \
  && printf '%s\n' "$shell_gate" | grep -Fq 'uses: actions/cache/restore@55cc8345863c7cc4c66a329aec7e433d2d1c52a9' \
  && printf '%s\n' "$shell_gate" | grep -Fq 'sudo timeout --kill-after=5 55 apt-get' \
  && printf '%s\n' "$shell_gate" | grep -Fq 'timeout-minutes: 10' \
  || fail 'the shell gate reports a run that never measured and reuses the valgrind cache'
if printf '%s\n' "$shell_gate" | grep -Eq '^    (if|needs):|continue-on-error'; then fail 'the shell gate runs and gates on every event'; fi
awk '/^  build:$/ { on = 1; next } on && /^  [a-z-]+:$/ { exit } on' "$perf" | grep -Fxq "    if: needs.scope.outputs.packaged == 'true'" \
  || fail 'the packaged jobs run only when the scope selects them'
# Each step after the scope decision measures only when the change reaches the
# measured path; the setup-failure report and the evidence upload still run
# when the decision itself failed.
gate_steps=$(printf '%s\n' "$shell_gate" | awk '
  /^      - / { if (s != "") print s "|" g; s = $0; g = "none"; next }
  /^        if: / { g = substr($0, 13) }
  END { if (s != "") print s "|" g }')
[ "$(printf '%s\n' "$gate_steps" | sed -n 2p)" = '      - name: Decide whether the change reaches the measured path|none' ] \
  || fail 'the shell gate decides its scope right after the checkout'
printf '%s\n' "$gate_steps" | sed -n '3,$p' | while IFS= read -r step; do
  case $step in
    *"|steps.scope.outputs.instruction_count == 'true'"|*"|steps.scope.outputs.instruction_count == 'true' && "*) ;;
    *'Report a run that never reached the measurement|'"failure() && steps.count.outcome == 'skipped'") ;;
    *"upload-artifact@"*"|always() && steps.scope.outputs.instruction_count != 'false'") ;;
    *) fail "the shell gate step is not scoped: $step" ;;
  esac
done || exit 1
[ "$(printf '%s\n' "$gate_steps" | wc -l | tr -d ' ')" -ge 11 ] || fail 'the shell gate keeps its measuring steps'
# Run the job's own scope step on a real history: a docs-only change passes
# at once with a summary that says so, and a CLI change runs the measurement.
scope_step=$(printf '%s\n' "$shell_gate" | awk '
  /^      - name: Decide whether the change reaches the measured path$/ { on = 1; next }
  on && /^      - / { exit }
  on && /^        run: \|$/ { run = 1; next }
  run && /^          / { print substr($0, 11) }')
[ -n "$scope_step" ] || fail 'the shell gate scope step has a run block'
gate_tmp=$(mktemp -d)
trap 'rm -rf "$gate_tmp"' 0
(
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_CEILING_DIRECTORIES="$gate_tmp"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
printf '%s\n' "$scope_step" > "$gate_tmp/scope.sh" || exit 1
for change in docs cli; do
  run="$gate_tmp/$change"
  mkdir -p "$run/head/.github/scripts" "$run/head/plugins/agent-guard/bin" "$run/temp" || exit 1
  cp "$perf_scope" "$run/head/.github/scripts/" || exit 1
  printf '#!/bin/sh\n' > "$run/head/plugins/agent-guard/bin/agent-guard" && printf '# demo\n' > "$run/head/README.md" || exit 1
  git init -q "$run/head" && git -C "$run/head" add . \
    && git -C "$run/head" -c user.email=t@example.test -c user.name=t commit -qm base || exit 1
  case $change in
    docs) printf 'more\n' >> "$run/head/README.md" ;;
    cli) printf ':\n' >> "$run/head/plugins/agent-guard/bin/agent-guard" ;;
  esac || exit 1
  git -C "$run/head" -c user.email=t@example.test -c user.name=t commit -qam "$change" || exit 1
  : > "$run/output" && : > "$run/summary" && cp "$gate_tmp/scope.sh" "$run/" || exit 1
  (cd "$run" && EVENT_NAME=pull_request RUNNER_TEMP="$run/temp" GITHUB_OUTPUT="$run/output" \
    GITHUB_STEP_SUMMARY="$run/summary" sh -e scope.sh) < /dev/null \
    || fail "the shell gate scope step runs on a $change change"
  case $change in
    docs)
      grep -Fxq instruction_count=false "$run/output" || fail 'a docs-only change skips the measurement'
      grep -Fq '측정하지 않고 통과합니다' "$run/summary" || fail 'a skipped measurement says so in the summary' ;;
    cli)
      grep -Fxq instruction_count=true "$run/output" || fail 'a CLI change runs the measurement'
      [ ! -s "$run/summary" ] || fail 'a measured change writes no skip summary' ;;
  esac
done
# A diff that cannot run fails the step rather than skip the measurement.
run="$gate_tmp/nohistory"
mkdir -p "$run/head" "$run/temp" && git init -q "$run/head" || exit 1
cp "$gate_tmp/scope.sh" "$run/" || exit 1
if (cd "$run" && EVENT_NAME=pull_request RUNNER_TEMP="$run/temp" GITHUB_OUTPUT="$run/output" \
    GITHUB_STEP_SUMMARY="$run/summary" sh -e scope.sh) > /dev/null 2>&1 < /dev/null; then
  fail 'a scope diff that cannot run fails the shell gate'
fi
) || exit 1
rm -rf "$gate_tmp"
trap - 0
pass=$((pass + 3))
grep -Fq '    needs: [build, instruction-count, performance' "$perf" \
  && grep -Fq '          name: instruction-count' "$perf" \
  || fail 'the nightly issue waits for and reads the shell gate'
grep -Fq 'name: Packaged performance evidence' "$perf" || fail 'packaged measurement moved'
for text in 'Packaged performance evidence' 'continue-on-error: true'; do
  if grep -Fq "$text" "$native"; then fail "native qualification has no $text"; fi
done
grep -Fq 'needs: [platform, installation, hook-core]' "$native" || fail 'native aggregate waits for the platform, installation and hook core jobs'
# No push run exists to reuse, so every run executes the platforms itself: the
# aggregate has no reuse path that passes without them.
if grep -Eq 'release-evidence|reuse-release-tree|REUSED' "$native"; then fail 'native platforms has no reused-tree path'; fi
# Release verification treats the aggregate check as the end of the run and
# publish then takes artifacts only from a completed run (#840's dry run).
native_jobs=$(awk '/^jobs:$/ { on = 1; next } on && /^[^ ]/ { exit } on && /^  [a-z0-9_-]+:$/ { sub(/^  /, ""); sub(/:$/, ""); print }' "$native")
native_complete=$(awk '/^  complete:$/ { on = 1; next } on && /^  [^ ]/ { exit } on' "$native")
# Run the aggregate's own shell block: it passes only when the platforms, the
# installation and the hook core all succeeded. Must fail: any other result.
native_agg_tmp=$(mktemp -d)
printf '%s\n' "$native_complete" | awk '/^        run: \|$/ { on = 1; next } on && /^          / { print substr($0, 11) }' > "$native_agg_tmp/aggregate.sh"
[ -s "$native_agg_tmp/aggregate.sh" ] || fail 'the native aggregate has a run block'
for outcome in 'success success success 0' 'failure success success 1' 'success failure success 1' 'success success failure 1' 'skipped success success 1' 'success success skipped 1'; do
  # shellcheck disable=SC2086
  set -- $outcome
  got=0
  RESULT=$1 INSTALL=$2 HOOK_CORE=$3 sh -e "$native_agg_tmp/aggregate.sh" > /dev/null 2>&1 || got=1
  [ "$got" = "$4" ] || fail "native aggregate with platform=$1 installation=$2 hook-core=$3 exits $got, want $4"
done
rm -rf "$native_agg_tmp"
native_needs=$(printf '%s\n' "$native_complete" | sed -n 's/^    needs: \[\(.*\)\]$/\1/p' | tr -d ' ' | tr ',' '\n')
[ -n "$native_jobs" ] && [ -n "$native_needs" ] || fail 'native jobs and aggregate needs are readable'
for job in $native_jobs; do
  [ "$job" = complete ] && continue
  printf '%s\n' "$native_needs" | grep -Fxq -- "$job" || fail "native aggregate waits for $job"
  printf '%s\n' "$native_complete" | grep -Fq "needs.$job.result" || fail "native aggregate reads the $job result"
  pass=$((pass + 1))
done
printf '%s\n' "$native_complete" | grep -Fxq '          test "$HOOK_CORE" = success' \
  || fail 'native aggregate fails without a hook core'
grep -Fq 'sh .github/scripts/release-performance.sh "$SOURCE_SHA"' "$ROOT/.github/workflows/release.yml" \
  || fail 'release requires the shared performance classification'
grep -Fq 'performance-verdict.sh' "$ROOT/.github/scripts/release-performance.sh" \
  && grep -Fq 'threshold_exceeded)' "$ROOT/.github/scripts/release-performance.sh" \
  && grep -Fq 'exit 1' "$ROOT/.github/scripts/release-performance.sh" \
  || fail 'only completed threshold excess warns; failed measurement blocks'
grep -Fq 'performance-cause.sh' "$perf" \
  && grep -Fq 'contains($marker)' "$perf" \
  || fail 'different nightly causes receive separate issues'
# Hook PRs get a base-versus-head instruction count that reports and never
# gates on a rise; it fails only when it could not measure.
count="$ROOT/.github/workflows/hook-instruction-count.yml"
sh "$ROOT/tests/hook-instruction-count.sh" > /dev/null || fail 'hook instruction count fixtures'
awk '/^  pull_request:$/ { on = 1; next } on && /^    paths:$/ { paths = 1; next } paths && !/^      - / { exit } paths' "$count" \
  | grep -Fxq "      - 'plugins/agent-guard/bin/agent-guard'" || fail 'hook PRs run the instruction count'
awk '/^  pull_request:$/ { on = 1; next } on && /^    paths:$/ { paths = 1; next } paths && !/^      - / { exit } paths' "$count" \
  | grep -Fxq "      - 'plugins/agent-guard/bin/lib/**'" || fail 'PRs that change bin/lib run the instruction count'
grep -Fq 'sh head/bench/instruction-count/run.sh base head "$tsv" || status=$?' "$count" \
  && grep -Fq 'sh head/bench/instruction-count/run.sh --render "$tsv"' "$count" \
  || fail 'the instruction count runs the tested script'
grep -Fq '::warning title=Hook instruction count::' "$count" || fail 'an instruction rise is a warning'
[ "$(grep -Eo 'exit[[:space:]]+[^[:space:];]+' "$count" | tr '\n' ' ')" = 'exit 1 exit 1 ' ] \
  || fail 'the instruction count fails only when it could not measure'
grep -Fq 'git -C head worktree add --detach ../base HEAD^1' "$count" || fail 'the instruction count base is the merge parent'
grep -Fq 'sudo timeout --kill-after=5 55 apt-get' "$count" && grep -Fq 'for attempt in 1 2 3; do' "$count" \
  && grep -Fq 'install -y --no-install-recommends --no-download valgrind' "$count" \
  || fail 'the valgrind download is retried with a per-attempt limit and installed without a download'
grep -Fq "if: failure() && steps.count.outcome == 'skipped'" "$count" || fail 'a run that never measured says so'
grep -Fq 'uses: actions/cache/restore@55cc8345863c7cc4c66a329aec7e433d2d1c52a9' "$count" \
  && grep -Fq 'uses: actions/cache/save@55cc8345863c7cc4c66a329aec7e433d2d1c52a9' "$count" \
  && grep -Fq "if: steps.restore.outputs.cache-hit != 'true'" "$count" \
  && grep -Fq 'install -qq --print-uris --no-install-recommends valgrind' "$count" \
  || fail 'the valgrind packages are cached under a key from the planned package list'
awk '/^  push:$/ { on = 1; next } on && /^    branches: \[main\]$/ { ok = 1 } on && /^[a-z]/ { exit } END { exit !ok }' "$count" \
  || fail 'main runs store the valgrind cache every PR can restore'
# The warm gitleaks helper (#537) runs its macOS job on a pull request only
# when the helper itself changes, never on a push to main; manual runs, which
# include release verification at the release SHA, use both platforms.
helper_script=$ROOT/.github/scripts/gitleaks-helper-scope.sh
helper_scope() { # $1 event, stdin changed paths -> the platform list
  sh "$helper_script" "$1" | sed -n 's/^matrix=//p' | jq -r '[.include[].os] | join(" ")'
}
helper_case() { # $1 event, $2 expected platforms, $3 changed paths (newline separated)
  got=$(printf '%s' "$3" | helper_scope "$1") || fail "helper scope runs for $1"
  [ "$got" = "$2" ] || fail "helper scope for $1 [$3]: got '$got', want '$2'"
  pass=$((pass + 1))
}
both='ubuntu-24.04 macos-15'
helper_case push ubuntu-24.04 ''
helper_case workflow_dispatch "$both" ''
# Must fail: a script that sends a push to macOS too is seen.
helper_mutant=$(mktemp)
awk '/^if \[ "\$\{1:\?event name required\}" = push \]; then$/ { print "if false; then"; next } { print }' "$ROOT/.github/scripts/gitleaks-helper-scope.sh" > "$helper_mutant"
if cmp -s "$helper_mutant" "$ROOT/.github/scripts/gitleaks-helper-scope.sh"; then fail 'control: the push rule was not found to remove'; fi
[ "$(helper_script=$helper_mutant; helper_scope push </dev/null)" != ubuntu-24.04 ] || fail 'control: a push that runs macOS is not seen'
rm -f "$helper_mutant"
# Release verification requires the macOS check that only a dispatch reports.
grep -Fxq "$(printf 'gitleaks-helper.yml\tWarm gitleaks helper (macos-15)')" "$ROOT/.github/release-checks.tsv" || fail 'release requires the helper macOS check'
grep -Fq 'name: Warm gitleaks helper (${{ matrix.os }})' "$ROOT/.github/workflows/gitleaks-helper.yml" || fail 'the helper job name carries its platform'
pass=$((pass + 3))
helper_case pull_request "$both" 'native/gitleaks-helper/cmd/agent-guard-scan/main.go'
helper_case pull_request "$both" 'scripts/build-gitleaks-helper.sh'
helper_case pull_request "$both" 'scripts/gitleaks-helper-notices.sh'
helper_case pull_request ubuntu-24.04 'tests/gitleaks-helper-notices.sh'
helper_case pull_request "$both" 'tests/gitleaks-helper.sh'
helper_case pull_request "$both" 'tests/gitleaks-helper-corpus.sh'
helper_case pull_request "$both" 'tests/fixtures/fake-gitleaks-helper.py'
helper_case pull_request "$both" '.github/workflows/gitleaks-helper.yml'
helper_case pull_request "$both" '.github/scripts/gitleaks-helper-scope.sh'
helper_case pull_request "$both" "plugins/agent-guard/bin/agent-guard
native/gitleaks-helper/go.sum"
helper_case pull_request ubuntu-24.04 'plugins/agent-guard/bin/agent-guard'
# A path git still quotes cannot be matched; it fails safe to both platforms.
# A name that is not valid UTF-8 comes out raw; it must match in any locale.
# (Passed as bytes: macOS cannot create such a file.)
for locale in C.UTF-8 en_US.UTF-8; do
  got=$(printf 'native/gitleaks-helper/ff\377\n' | LC_ALL=$locale helper_scope pull_request) \
    && [ "$got" = "$both" ] || fail "a helper path that is not UTF-8 selects macOS under $locale: got '$got'"
  pass=$((pass + 1))
done
helper_case pull_request "$both" '"native/gitleaks-helper/a\tb.txt"'
helper_case pull_request ubuntu-24.04 'tests/fixtures/mock-gitleaks'
helper_case pull_request ubuntu-24.04 'plugins/agent-guard/config/gitleaks.toml'
helper_case pull_request ubuntu-24.04 'tests/gitleaks-helper-routing.sh'
helper_case pull_request ubuntu-24.04 'bench/gitleaks-helper/compare-off.sh'
helper_case pull_request ubuntu-24.04 'docs/native/gitleaks-helper/notes.md'
helper_case pull_request ubuntu-24.04 ''
helper_wf="$ROOT/.github/workflows/gitleaks-helper.yml"
# Run the workflow's own diff command on a real history: a helper file moved
# out of the helper tree, a non-ASCII helper path and a path git quotes (a
# tab) still select macOS.
helper_diff=$(sed -n 's/^ *\(git -c core.quotePath=false diff [^>]*\) > "\$RUNNER_TEMP\/changed"$/\1/p' "$helper_wf")
[ -n "$helper_diff" ] || fail 'the helper workflow lists changed paths with one git diff command'
helper_moves='rename unicode tab'
moves=$(mktemp -d)
trap 'rm -rf "$moves"' 0
# The throwaway repositories must not read the user's or system git config.
(
# The subshell runs under '|| exit 1', which turns errexit off inside it, so
# every git step fails it explicitly; it never climbs into an outer repo.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_CEILING_DIRECTORIES="$moves"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
for change in $helper_moves; do
  rm -rf "$moves/repo"
  git init -q "$moves/repo" || exit 1
  mkdir -p "$moves/repo/native/gitleaks-helper" || exit 1
  printf 'package x\n' >"$moves/repo/native/gitleaks-helper/a.go" || exit 1
  git -C "$moves/repo" add . && git -C "$moves/repo" -c user.email=t@example.test -c user.name=t commit -qm base || exit 1
  case $change in
    rename) git -C "$moves/repo" mv native/gitleaks-helper/a.go moved.go ;;
    unicode) printf 'package x\n' >"$moves/repo/native/gitleaks-helper/é.go" && git -C "$moves/repo" add . ;;
    tab) printf 'x\n' >"$moves/repo/native/gitleaks-helper/a	b.txt" && git -C "$moves/repo" add . ;;
  esac || exit 1
  git -C "$moves/repo" -c user.email=t@example.test -c user.name=t commit -qm change || exit 1
  got=$(cd "$moves/repo" && eval "$helper_diff" | helper_scope pull_request) || fail "helper scope after a $change"
  [ "$got" = "$both" ] || fail "a helper $change selects macOS: got '$got'"
done
) || exit 1
pass=$((pass + $(set -- $helper_moves; echo $#)))
rm -rf "$moves"
trap - 0
grep -Fq 'matrix: ${{ fromJSON(needs.scope.outputs.matrix) }}' "$helper_wf" \
  && grep -Fq 'git -c core.quotePath=false diff --no-renames --name-only HEAD^1 HEAD > "$RUNNER_TEMP/changed"' "$helper_wf" \
  && grep -Fq 'sh .github/scripts/gitleaks-helper-scope.sh "$EVENT_NAME" < "$RUNNER_TEMP/changed" >> "$GITHUB_OUTPUT"' "$helper_wf" \
  && grep -Fq "      - '.github/scripts/gitleaks-helper-scope.sh'" "$helper_wf" \
  || fail 'the helper workflow takes its platforms from the tested scope script'
# The off-state comparison puts an unusable helper beside the unset state in
# one tree, and adds the base only when the diff touches the helper call sites.
off_job=$(awk '/^  off-state:/ { on = 1 } on' "$helper_wf")
printf '%s\n' "$off_job" | grep -Fq 'runs-on: ubuntu-24.04' \
  || fail 'the helper-off comparison runs on Linux'
printf '%s\n' "$off_job" | grep -Fxq '    name: Unusable helper equals unset in the same tree' \
  && printf '%s\n' "$off_job" | grep -Fxq '    timeout-minutes: 20' \
  || fail 'the helper-off job is named for what it compares, with the original time limit'
printf '%s\n' "$off_job" | grep -Fxq '          fetch-depth: 2' \
  && printf '%s\n' "$off_job" | grep -Fxq '        run: sh .github/scripts/helper-call-sites.sh HEAD^1 HEAD >> "$GITHUB_OUTPUT"' \
  || fail 'the helper-off job asks the call-site script about the merge parent'
printf '%s\n' "$off_job" | grep -Fq 'git worktree add --detach base-checkout HEAD^1' \
  && printf '%s\n' "$off_job" | grep -Fq 'compare-off.sh "$RUNNER_TEMP/official/gitleaks" "$GITHUB_WORKSPACE/base-checkout" "$SITES_SCOPE"' \
  && ! printf '%s\n' "$off_job" | grep -Fq 'pull_request.base.sha' \
  || fail 'the helper-off comparison base is the merge parent'
printf '%s\n' "$off_job" | grep -Fxq '              sh bench/gitleaks-helper/compare-off.sh "$RUNNER_TEMP/official/gitleaks"' \
  && printf '%s\n' "$off_job" | grep -Fq 'exit 1' \
  || fail 'the helper-off comparison runs without a base when untouched and fails without an answer'
for path in plugins/agent-guard/bin/agent-guard bench/gitleaks-helper/compare-off.sh .github/scripts/helper-call-sites.sh; do
  grep -Fxq "      - '$path'" "$helper_wf" || fail "helper PR filter includes $path"
done
if grep -Fq "      - 'bench/gitleaks-helper/**'" "$helper_wf"; then
  fail 'the helper workflow skips benchmarks it does not run'
fi
# The call-site script on real diffs of the CLI: the variants a same-tree
# comparison misses (work added where both states run, a plain branch folded
# into the wrapper, a wrapper call dropped) are found, a change unrelated to
# the helper is not, and a diff that cannot run is an error, not "none".
sites_script="$ROOT/.github/scripts/helper-call-sites.sh"
sites_cli=plugins/agent-guard/bin/agent-guard
sites_lib=plugins/agent-guard/bin/lib/gitleaks.sh
sites_mask=plugins/agent-guard/bin/lib/masking.sh
sites_tmp=$(mktemp -d)
trap 'rm -rf "$sites_tmp"' 0
(
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_CEILING_DIRECTORIES="$sites_tmp"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
repo="$sites_tmp/repo"
git init -q "$repo" && mkdir -p "$repo/plugins/agent-guard/bin/lib" && cp "$ROOT/$sites_cli" "$repo/$sites_cli" \
  && cp "$ROOT/$sites_lib" "$repo/$sites_lib" && cp "$ROOT/$sites_mask" "$repo/$sites_mask" \
  && git -C "$repo" add . && git -C "$repo" -c user.email=t@example.test -c user.name=t commit -qm base || exit 1
base_rev=$(git -C "$repo" rev-parse HEAD) || exit 1
sites_case() { # $1 description, $2 expected output, $3 awk program applied to $5 (default: the CLI), $4 .gitattributes
  rm -f "$repo/.gitattributes"
  git -C "$repo" checkout -q "$base_rev" -- . || exit 1
  sites_file=${5:-$sites_cli}
  awk "$3" "$ROOT/$sites_file" >"$repo/$sites_file.new" && mv "$repo/$sites_file.new" "$repo/$sites_file" || exit 1
  [ -z "${4:-}" ] || { printf '%s\n' "$4" >"$repo/.gitattributes" && git -C "$repo" add .gitattributes || exit 1; }
  git -C "$repo" diff --quiet "$base_rev" -- . && fail "the $1 variant changes the CLI"
  git -C "$repo" -c user.email=t@example.test -c user.name=t commit -qam "$1" || exit 1
  got=$(cd "$repo" && sh "$sites_script" "$base_rev" HEAD 2>/dev/null) || fail "call-site script on the $1 variant"
  [ "$got" = "$2" ] || fail "the $1 variant gives '$got', not '$2'"
}
sites_case 'work before the helper case' scope=full '{ print } /^gitleaks_helper_selected\(\) \{/ { print "  jq -n null >/dev/null" }' '' "$sites_lib"
sites_case 'plain branch through the wrapper' scope=cost '/^          "\$gl" stdin "\$GITLEAKS_HOOK_INPUT_FLAG" --report-format json/ && !done { sub(/"\$gl"/, "gitleaks_exec \"$gl\""); done = 1 } { print }' '' "$sites_mask"
sites_case 'wrapper call dropped' scope=cost '/gitleaks_exec "\$ag_gs_dir" "\$GITLEAKS_BIN" "\$@"/ && !done { sub(/gitleaks_exec /, ""); done = 1 } { print }' '' "$sites_lib"
sites_case 'work in a function that calls the wrapper' scope=cost '{ print } /^gitleaks_scan\(\) \{/ { print "  jq -n null >/dev/null" }' '' "$sites_lib"
sites_case 'output change in a function that calls the wrapper' scope=cost '{ sub(/secret-like value detected in/, "secret-like value found in") } { print }' '' "$sites_lib"
sites_case 'file sourced from an unrelated function' scope=full '{ print } /^block_on_scan_status\(\) \{/ { print "  . ./extra.sh" }'
sites_case 'helper function definition line' scope=full '{ sub(/^gitleaks_helper_selected\(\) \{/, "gitleaks_helper_selected() { :;") } { print }' '' "$sites_lib"
sites_case 'work on the definition line of a caller function' scope=cost '/^detect_output_secret_records\(\) \(/ { sub(/\(\) \(/, "() ( jq -n null >/dev/null;") } { print }' '' "$sites_mask"
sites_case 'helper function defined with a space before the parentheses' scope=full '/^block_on_scan_status\(\) \{/ { print "gitleaks_helper_extra () {\n  :\n}\n" } { print }'
sites_case 'indented helper function inside a caller' scope=full '{ print } /^gitleaks_scan\(\) \{/ { print "  gitleaks_helper_extra() { :; }" }' '' "$sites_lib"
sites_case 'work before the helper case, file marked -diff' scope=full '{ print } /^gitleaks_helper_selected\(\) \{/ { print "  jq -n null >/dev/null" }' 'plugins/agent-guard/bin/lib/gitleaks.sh -diff' "$sites_lib"
sites_case 'work in a caller, file given another diff driver' scope=cost '{ print } /^gitleaks_scan\(\) \{/ { print "  jq -n null >/dev/null" }' 'plugins/agent-guard/bin/lib/gitleaks.sh diff=cpp' "$sites_lib"
sites_case 'conditional sourcing in an unrelated function' scope=full '{ print } /^block_on_scan_status\(\) \{/ { print "  if [ -r ./extra.sh ]; then . ./extra.sh; fi" }'
sites_case 'change unrelated to the helper' scope=none '{ print } /^block_on_scan_status\(\) \{/ { print "  jq -n null >/dev/null" }'
git -C "$repo" checkout -q "$base_rev" -- . || exit 1
got=$(cd "$repo" && sh "$sites_script" "$base_rev" HEAD) && [ "$got" = scope=none ] || fail 'no change leaves the call sites untouched'
# No function names the helper in either revision: the callers list is empty.
mini="$sites_tmp/mini"
git init -q "$mini" && mkdir -p "$mini/plugins/agent-guard/bin" && printf 'f() {\n  echo a\n}\n' >"$mini/$sites_cli" \
  && git -C "$mini" add . && git -C "$mini" -c user.email=t@example.test -c user.name=t commit -qm base || exit 1
mini_base=$(git -C "$mini" rev-parse HEAD) || exit 1
printf 'f() {\n  . ./extra.sh\n  echo a\n}\n' >"$mini/$sites_cli" \
  && git -C "$mini" -c user.email=t@example.test -c user.name=t commit -qam sourcing || exit 1
got=$(cd "$mini" && sh "$sites_script" "$mini_base" HEAD 2>/dev/null) && [ "$got" = scope=full ] || fail 'sourcing is found when no function names the helper'
if (cd "$repo" && sh "$sites_script" no-such-revision HEAD >/dev/null 2>&1); then fail 'a diff that cannot run is an error'; fi
) || exit 1
pass=$((pass + 17))
rm -rf "$sites_tmp"
trap - 0
# Evidence wiring: a main push of a tested tree reuses the PR run's results; a
# failed lookup runs everything.
ci_yml="$ROOT/.github/workflows/ci.yml"
evidence=$(awk '/^  release-evidence:$/ { on = 1; next } on && /^  [a-z-]+:$/ { exit } on' "$ci_yml")
printf '%s\n' "$evidence" | grep -Fq 'sh .github/scripts/reuse-release-tree.sh >> "$GITHUB_OUTPUT"' || fail 'release merges keep release evidence'
printf '%s\n' "$evidence" | grep -Fq 'sh .github/scripts/reuse-tested-tree.sh ci.yml >> "$GITHUB_OUTPUT"' || fail 'CI reads its own tested-tree evidence'
printf '%s\n' "$evidence" | grep -Fq "reuse: \${{ steps.release.outputs.reuse == 'true' || steps.tested.outputs.reuse == 'true' }}" || fail 'either evidence reuses'
printf '%s\n' "$evidence" | grep -Fq 'ordinary: ${{ steps.tested.outputs.ordinary }}' || fail 'evidence reports an ordinary merge'
guard=$(awk '/^  secret-guard:$/ { on = 1; next } on && /^  [a-z-]+:$/ { exit } on' "$ci_yml")
printf '%s\n' "$guard" | grep -Fq 'ORDINARY: ${{ needs.release-evidence.outputs.ordinary }}' || fail 'scope reads the ordinary merge'
printf '%s\n' "$guard" | grep -Fq 'sh .github/scripts/ci-scope.sh "$EVENT_NAME" "$HEAD_REF" "$ORDINARY"' || fail 'scope receives the ordinary merge'
# Only a PR run whose suites ran records the tree its main push may reuse.
printf '%s\n' "$guard" | grep -Fq "if: github.event_name == 'pull_request' && steps.scope.outputs.tests == 'true'" || fail 'only a PR run whose suites ran records its tree'
printf '%s\n' "$guard" | grep -Fq 'name: tested-tree' || fail 'the PR run uploads the tested tree'
# The record follows the scan and never fails the required job.
printf '%s\n' "$guard" | awk '/name: Scan for secrets/ { scan = NR } /name: Record the tested tree/ { rec = NR } END { exit !(scan && rec > scan) }' \
  || fail 'the secret scan runs before the tree record'
for wf in ci legacy-tools; do
  [ "$(grep -c 'continue-on-error: true' "$ROOT/.github/workflows/$wf.yml")" -eq 2 ] || fail "$wf: a failed tree record never fails the job"
  grep -Fq 'overwrite: true' "$ROOT/.github/workflows/$wf.yml" || fail "$wf: a re-run replaces the tree record"
done
grep -Fq 'name: tested-tree' "$ROOT/.github/workflows/legacy-tools.yml" || fail "legacy-tools PR runs record the tested tree"
# The native redactor has no main push run, so it records and reuses nothing.
native_redaction="$ROOT/.github/workflows/native-redaction.yml"
if awk '/^on:$/ { on = 1; next } on && /^[a-z]/ { exit } on' "$native_redaction" | grep -Eq '^  (push|schedule):'; then
  fail 'the native redactor runs on pull requests and manual runs only'
fi
if grep -Eq 'tested-tree|reuse-tested-tree|continue-on-error' "$native_redaction"; then
  fail 'the native redactor neither records nor reuses a tested tree'
fi
# A failed evidence job reuses nothing.
grep -Fq "if: \${{ !cancelled() && needs.secret-guard.result == 'success' && needs.release-evidence.outputs.reuse != 'true' }}" "$ci_yml" || fail 'shards run when evidence fails'
grep -Fq "if: \${{ !cancelled() && needs.release-evidence.outputs.reuse != 'true' }}" "$ci_yml" || fail 'Lint runs when evidence fails'
printf '%s\n' "$evidence" | grep -Fxq "    if: github.event_name == 'push'" || fail 'only main pushes look up evidence'
printf '%s\n' "$evidence" | grep -Fq "fetch-depth: \${{ github.event_name == 'push' && '0' || '1' }}" || fail 'a main push keeps full history'
# release-evidence is skipped on PRs, and a skip passes down every needs
# chain: a job with needs and no status function never reports its check.
unguarded=$(awk '
  /^  [a-z][a-z0-9-]*:[[:space:]]*$/ { if (job != "" && needs && !guarded) print job; job = $1; needs = 0; guarded = 0; next }
  /^    needs:/ { needs = 1 }
  /^    if:/ && (/!cancelled\(\)/ || /always\(\)/) { guarded = 1 }
  END { if (job != "" && needs && !guarded) print job }' "$ci_yml" | grep -v '^push:$\|^schedule:$' || :)
[ -z "$unguarded" ] || fail "jobs skipped on PRs with release-evidence: $unguarded"
# Agent Guard must report even when the evidence job fails.
printf '%s\n' "$guard" | grep -Fxq '    if: ${{ !cancelled() }}' || fail 'Agent Guard does not depend on evidence success'
grep -Fq 'sh .github/scripts/reuse-tested-tree.sh legacy-tools.yml >> "$GITHUB_OUTPUT"' "$ROOT/.github/workflows/legacy-tools.yml" \
  || fail 'legacy-tools reads its own tested-tree evidence'
# Partition 4 runs as parts 1-3: part 1 in the contracts job, the others in the
# scanner partition matrix, so no part is left out of the workflow.
run_parts=$(sed -n 's/^if in_part \([0-9]*\); then$/\1/p' "$ROOT/tests/run.sh" | sort -u | tr '\n' ' ')
[ "$run_parts" = '1 2 3 ' ] || fail "run.sh parts: $run_parts"
grep -Fxq "          AGENT_GUARD_TEST_PART: '1'" "$ROOT/.github/workflows/native-redaction.yml" || fail 'the contracts job runs part 1'
grep -Fxq '        part: [2, 3]' "$ROOT/.github/workflows/native-redaction.yml" || fail 'the scanner partition matrix runs parts 2 and 3'
[ "$(grep -c "needs.evidence.outputs.reuse != 'true'" "$ROOT/.github/workflows/legacy-tools.yml")" -eq 3 ] || fail 'every legacy job is reused'
# The release PR and the native core test after a bump run the same script.
grep -Fxq '        run: sh scripts/bump-release-version.sh "$RELEASE_VERSION"' "$ROOT/.github/workflows/release.yml" \
  || fail 'release bumps the version with scripts/bump-release-version.sh'
grep -Fxq '          sh scripts/bump-release-version.sh 99.0.0' "$ROOT/.github/workflows/native-redaction.yml" \
  || fail 'the native core is tested after a release bump'
pass=$((pass + 5))
mutation_listed=$(mktemp)
jq -r '[.[].tests[]] | unique | .[]' "$ROOT/tests/mutations.json" > "$mutation_listed"
# The rule mutation check runs on a pull request that changes the rules, the
# list, the checker, the selector, test code (the scanner stub included), or
# data a listed test may name; the selector picks the mutants. Release
# verification dispatches every group at the release SHA.
mutation_workflow="$ROOT/.github/workflows/mutation-check.yml"
mutation_paths=$(awk '/^  pull_request:$/ { on = 1; next } on && /^  [a-z_]+:/ { exit } on && /^      - / { sub(/^      - /, ""); gsub(/\047/, ""); print }' "$mutation_workflow" \
  | grep -Fxv -f "$mutation_listed" | LC_ALL=C sort)
expected_mutation_paths=$(printf '%s\n' plugins/agent-guard/bin/agent-guard 'plugins/agent-guard/bin/lib/**' plugins/agent-guard/config/deny-bash-patterns.txt tests/mutations.json tests/mutation-check.sh \
  .github/scripts/mutation-select.sh .github/workflows/mutation-check.yml 'tests/*.sh' 'tests/*.py' 'tests/helpers/**' tests/fixtures/mock-gitleaks \
  'tests/fixtures/**' 'plugins/agent-guard/config/**' | LC_ALL=C sort)
[ "$mutation_paths" = "$expected_mutation_paths" ] \
  || fail "mutation check pull request paths are exactly the code paths: $mutation_paths"
groups=$(sed -n 's/^        group: \[\(.*\)\]$/\1/p' "$mutation_workflow" | tr -d ' ' | tr ',' '\n')
[ "$(printf '%s\n' "$groups" | grep -c .)" -ge 2 ] || fail 'mutation groups are read from the workflow'
# Exactly the matrix groups: a missing one is never required, a stale one
# never reports and times the release out.
expected_mutation_checks=$(printf '%s\n' "$groups" | sed 's/.*/Rule mutations fail a test (&)/' | LC_ALL=C sort)
listed_mutation_checks=$(awk -F '\t' '$1 == "mutation-check.yml" { print $2 }' "$ROOT/.github/release-checks.tsv" | LC_ALL=C sort)
[ "$listed_mutation_checks" = "$expected_mutation_checks" ] \
  || fail "release requires exactly the mutation groups: $listed_mutation_checks"
grep -Fq "name: Rule mutations fail a test (\${{ matrix.group }})" "$mutation_workflow" || fail 'mutation check names follow the group'
awk '/^on:$/ { on = 1; next } on && /^[a-z]/ { exit } on' "$mutation_workflow" | grep -Fxq '  workflow_dispatch:' \
  || fail 'release verification can dispatch the mutation check'
pass=$((pass + 4))
rm -f "$mutation_listed"
# The suites that check gitleaks.toml against the real scanner run as a step
# of the Linux Codex navigation job, whose check is required. A pull request
# that changes the scanner config, one of those suites, a fixture of theirs or
# the driver must run that job with its suites, and the step must fail the job.
rules_driver="$ROOT/tests/real-gitleaks-rules.sh"
rule_suites=$(sed -n "s/^run_suite '.*' \([a-z0-9-]*[.]sh\)\$/\1/p" "$rules_driver" | LC_ALL=C sort)
expected_rule_suites=$(printf '%s\n' figma-file-key.sh force-with-lease-sha.sh \
  personal-exceptions-gitleaks.sh prefixed-uuid-key.sh prompt-issue-reference.sh prompt-prose-reference.sh prompt-route-reference.sh \
  redaction-doc-prose.sh reference-id-allowlist.sh search-key-path-operand.sh write-content-object-id.sh \
  write-suggest-placeholder.sh)
[ "$rule_suites" = "$expected_rule_suites" ] || fail "the rule suite driver runs exactly the real-gitleaks suites: $(printf '%s ' $rule_suites)"
for rule_path in plugins/agent-guard/config/gitleaks.toml tests/real-gitleaks-rules.sh \
    tests/fixtures/prompt-issue-reference.txt tests/fixtures/prompt-prose-reference.txt \
    tests/fixtures/prompt-route-reference.txt $(printf 'tests/%s ' $rule_suites); do
  [ -f "$ROOT/$rule_path" ] || fail "a rule suite input exists: $rule_path"
  rule_scope=$(printf '%s' "$rule_path" | sh "$ROOT/.github/scripts/ci-scope.sh" pull_request feature/rules)
  printf '%s\n' "$rule_scope" | grep -Fxq 'tests=true' || fail "a change to $rule_path runs the suites"
  printf '%s\n' "$rule_scope" | sed -n 's/^include=//p' \
    | jq -e '[.[] | select(.bundle == "navigation-codex" and .suite == "Shell navigation (Codex)" and (has("os") | not))] | length == 1' >/dev/null \
    || fail "a change to $rule_path runs the Linux Codex navigation job"
done
shards_job=$(awk '/^  test-shard:$/ { on = 1; next } on && /^  [a-z-]+:$/ { exit } on' "$ci_yml")
if printf '%s\n' "$shards_job" | grep -Fq 'continue-on-error'; then fail 'no step of a test job may fail without failing the job'; fi
rules_step=$(printf '%s\n' "$shards_job" | awk '/^      - name: Real gitleaks rule suites \(Linux\)$/ { on = 1; next } on && /^      - name:/ { exit } on')
printf '%s\n' "$rules_step" | grep -Fxq "        if: runner.os == 'Linux' && matrix.bundle == 'navigation-codex' && needs.secret-guard.outputs.tests == 'true'" \
  || fail 'the rule suites run in the Linux Codex navigation job whenever the suites run'
printf '%s\n' "$rules_step" | grep -Fxq '        run: sh tests/real-gitleaks-rules.sh' || fail 'the step runs the rule suite driver and nothing else'
printf '%s\n' "$shards_job" | grep -Fxq "        if: runner.os == 'Linux' && (matrix.bundle == 'scanner' || matrix.bundle == 'navigation-codex') && needs.secret-guard.outputs.tests == 'true'" \
  || fail 'the Codex navigation job installs the same pinned gitleaks as the scanner job'
# Without that step tests/run.sh still starts the suites, through the
# probe-cache suite: three of them check prompt blocking and output masking on
# the mock when there is no real gitleaks, which is every macOS job. Only the
# workflow with the step may turn that off, on Linux, and every run of it has
# the job with the step.
grep -Fxq 'if [ -n "${AGENT_GUARD_TEST_RULE_SUITES_STEP:-}" ]; then' "$ROOT/tests/gitleaks-probe-cache.sh" \
  || fail 'the probe-cache suite leaves the rule suites out only when a workflow step runs them'
grep -Fxq '    sh "$ROOT/tests/real-gitleaks-rules.sh"' "$ROOT/tests/gitleaks-probe-cache.sh" \
  || fail 'without a workflow step the probe-cache suite starts the rule suites'
[ "$(grep -rl AGENT_GUARD_TEST_RULE_SUITES_STEP "$ROOT/.github")" = "$ci_yml" ] || fail 'only ci.yml moves the rule suites to a step'
printf '%s\n' "$shards_job" | grep -Fxq "          AGENT_GUARD_TEST_RULE_SUITES_STEP: \${{ runner.os == 'Linux' && '1' || '' }}" \
  || fail 'ci.yml moves the rule suites to a step on Linux only'
for rule_run in 'pull_request release/v1.2.3' 'push main' 'push main true' 'workflow_dispatch main'; do
  # shellcheck disable=SC2086
  sh "$ROOT/.github/scripts/ci-scope.sh" $rule_run </dev/null | sed -n 's/^include=//p' \
    | jq -e 'any(.[]; .bundle == "navigation-codex" and (has("os") | not))' >/dev/null \
    || fail "every run has the Linux Codex navigation job: $rule_run"
done
# The driver's own contract, on a copy with stand-in suites. A failing suite
# fails it everywhere. On Linux CI a skipped suite and a missing gitleaks fail
# it too; elsewhere the suites still start without one.
rules_tmp=$(mktemp -d)
trap 'rm -rf "$rules_tmp"' 0
mkdir -p "$rules_tmp/tree/tests" "$rules_tmp/bin" "$rules_tmp/linux"
cp "$rules_driver" "$rules_tmp/tree/tests/"
for rule_suite in $rule_suites; do printf 'echo "ok - stand-in"\n' >"$rules_tmp/tree/tests/$rule_suite"; done
# One stand-in changes directory, as a suite with a fixture repository does.
# shellcheck disable=SC2016
printf '%s\n' 'cd / || exit 1' \
  '[ -z "${AGENT_GUARD_TEST_REAL_GITLEAKS:-}" ] || [ -x "$AGENT_GUARD_TEST_REAL_GITLEAKS" ] || { echo "not ok - scanner path"; exit 1; }' \
  'echo "ok - stand-in"' >"$rules_tmp/tree/tests/figma-file-key.sh"
printf '#!/bin/sh\necho 8.30.1\n' >"$rules_tmp/bin/gitleaks"
printf '#!/bin/sh\necho Linux\n' >"$rules_tmp/linux/uname"
cp "$rules_tmp/bin/gitleaks" "$rules_tmp/bin/gitleaks-other"
chmod +x "$rules_tmp/bin/gitleaks" "$rules_tmp/bin/gitleaks-other" "$rules_tmp/linux/uname"
rules_run() { # arguments: environment assignments for the driver
  env "$@" sh "$rules_tmp/tree/tests/real-gitleaks-rules.sh" >"$rules_tmp/out" 2>&1
}
rules_run CI= AGENT_GUARD_TEST_REAL_GITLEAKS="$rules_tmp/bin/gitleaks" || fail 'the rule suite driver passes when every suite passes'
[ "$(grep -c '^ok - ' "$rules_tmp/out")" -eq 12 ] || fail 'the rule suite driver reports each suite'
printf 'echo "not ok - stand-in"\nexit 1\n' >"$rules_tmp/tree/tests/prefixed-uuid-key.sh"
if rules_run CI= AGENT_GUARD_TEST_REAL_GITLEAKS="$rules_tmp/bin/gitleaks"; then fail 'a failing rule suite fails the driver'; fi
grep -q '^not ok - .*(prefixed-uuid-key[.]sh, exit 1' "$rules_tmp/out" || fail 'the driver names the failing rule suite'
grep -Fxq '  not ok - stand-in' "$rules_tmp/out" || fail "the driver shows a failing rule suite's output"
printf 'echo "skip - real gitleaks is not installed"\n' >"$rules_tmp/tree/tests/prefixed-uuid-key.sh"
rules_run CI= AGENT_GUARD_TEST_REAL_GITLEAKS= || fail 'outside Linux CI a suite may skip without a real gitleaks'
[ "$(grep -c '^ok - ' "$rules_tmp/out")" -eq 11 ] || fail 'without a real gitleaks the other suites still run'
grep -q '^skip - .*(prefixed-uuid-key[.]sh)$' "$rules_tmp/out" || fail 'the driver reports the skipped rule suite'
if rules_run CI=true PATH="$rules_tmp/linux:$PATH" AGENT_GUARD_TEST_REAL_GITLEAKS="$rules_tmp/bin/gitleaks"; then
  fail 'on Linux CI a skipped rule suite fails the driver'
fi
printf 'echo "ok - stand-in"\n' >"$rules_tmp/tree/tests/prefixed-uuid-key.sh"
rules_run CI=true PATH="$rules_tmp/linux:$PATH" AGENT_GUARD_TEST_REAL_GITLEAKS="$rules_tmp/bin/gitleaks" \
  || fail 'on Linux CI the driver passes when every suite ran'
if rules_run CI=true PATH="$rules_tmp/linux:$PATH" AGENT_GUARD_TEST_REAL_GITLEAKS=; then fail 'Linux CI without gitleaks fails the driver'; fi
(cd "$rules_tmp/bin" && rules_run CI= AGENT_GUARD_TEST_REAL_GITLEAKS=./gitleaks) \
  || fail 'a relative scanner path still names the same file after a suite changes directory'
if rules_run CI= AGENT_GUARD_TEST_REAL_GITLEAKS="$rules_tmp/bin/gitleaks-other"; then
  fail 'a scanner the suites would not run by name is refused'
fi
mkdir -p "$rules_tmp/dir/gitleaks"
if rules_run CI= AGENT_GUARD_TEST_REAL_GITLEAKS="$rules_tmp/dir/gitleaks"; then fail 'a scanner that is not a file is refused'; fi
chmod -x "$rules_tmp/bin/gitleaks"
if rules_run CI= AGENT_GUARD_TEST_REAL_GITLEAKS="$rules_tmp/bin/gitleaks"; then fail 'a scanner that is not executable is refused'; fi
# A signal still removes the driver's workspace, also under dash.
# shellcheck disable=SC2016
printf '%s\n' ': >"$RULES_STARTED"' 'sleep 2' >"$rules_tmp/tree/tests/reference-id-allowlist.sh"
chmod +x "$rules_tmp/bin/gitleaks"
mkdir "$rules_tmp/tmp"
env CI= RULES_STARTED="$rules_tmp/started" TMPDIR="$rules_tmp/tmp" \
  AGENT_GUARD_TEST_REAL_GITLEAKS="$rules_tmp/bin/gitleaks" \
  sh "$rules_tmp/tree/tests/real-gitleaks-rules.sh" >"$rules_tmp/out" 2>&1 &
rules_pid=$!
rules_tries=0
until [ -e "$rules_tmp/started" ] || [ "$rules_tries" -ge 100 ]; do
  sleep 0.1
  rules_tries=$((rules_tries + 1))
done
[ -n "$(ls -A "$rules_tmp/tmp")" ] || fail 'the rule suite driver keeps its workspace under TMPDIR'
kill -TERM "$rules_pid"
rules_status=0
wait "$rules_pid" || rules_status=$?
[ "$rules_status" -eq 143 ] || fail "a terminated rule suite driver stops with status 143: $rules_status"
[ -z "$(ls -A "$rules_tmp/tmp")" ] || fail 'a terminated rule suite driver removes its workspace'
rm -rf "$rules_tmp"
trap - 0
pass=$((pass + 26))
# The off-state comparison itself, on stub CLIs under a stand-in strace that
# records the programs and forks each stub reports: against the base, fewer
# programs or forks pass and are listed, more fail, and a run that gains one
# fails even when another run loses as many; the same-tree comparison stays
# exact, so a decrease there fails too. Four fixtures (a PreToolUse, a
# PostToolUse, SessionStart and Stop) keep the stub runs short.
off_tmp=$(mktemp -d)
trap 'rm -rf "$off_tmp"' 0
mkdir -p "$off_tmp/bin"
cat >"$off_tmp/bin/strace" <<'EOF'
#!/bin/sh
while [ "$#" -gt 0 ]; do
  case $1 in
    -o) trace=$2; shift 2 ;;
    -e) shift 2 ;;
    -*) shift ;;
    *) break ;;
  esac
done
: >"$trace" || exit 1
STUB_TRACE=$trace exec "$@"
EOF
cat >"$off_tmp/stub" <<'EOF'
#!/bin/sh
# counts: "<command> <programs> <forks>" lines, first match wins, * matches any.
cat >/dev/null
dir=$(dirname -- "$0")
set -- $(awk -v c="$1" '$1 == c || $1 == "*" { print $2, $3; exit }' "$dir/counts")
execs=$1 forks=$2
if [ -n "${AGENT_GUARD_GITLEAKS_HELPER-}" ] && [ -f "$dir/helper-delta" ]; then
  execs=$((execs + $(cat "$dir/helper-delta")))
fi
n=0
while [ "$n" -lt "$execs" ]; do
  printf '1 execve("/usr/bin/true", ["true"], 0x1 /* 1 var */) = 0\n' >>"$STUB_TRACE"
  n=$((n + 1))
done
n=0
while [ "$n" -lt "$forks" ]; do
  printf '1 clone(child_stack=NULL, flags=CLONE_CHILD_CLEARTID|SIGCHLD) = 2\n' >>"$STUB_TRACE"
  n=$((n + 1))
done
printf 'ok\n'
EOF
chmod +x "$off_tmp/bin/strace" "$off_tmp/stub"
# $1 expected status, $2 base counts (empty: no base), $3 this tree's counts,
# $4 scope, $5 the helper's extra programs in this tree; output in out.
off_case() {
  for side in base head; do
    rm -rf "$off_tmp/$side"
    mkdir -p "$off_tmp/$side/plugins/agent-guard/bin" "$off_tmp/$side/bench/gitleaks-helper" || exit 1
    cp "$off_tmp/stub" "$off_tmp/$side/plugins/agent-guard/bin/agent-guard" || exit 1
  done
  cp "$ROOT/bench/gitleaks-helper/compare-off.sh" "$off_tmp/head/bench/gitleaks-helper/" || exit 1
  printf '%s\n' "$3" >"$off_tmp/head/plugins/agent-guard/bin/counts"
  [ -z "$5" ] || printf '%s\n' "$5" >"$off_tmp/head/plugins/agent-guard/bin/helper-delta"
  if [ -n "$2" ]; then
    printf '%s\n' "$2" >"$off_tmp/base/plugins/agent-guard/bin/counts"
    set -- "$1" "$off_tmp/base" "$4"
  else
    set -- "$1"
  fi
  off_want=$1
  shift
  off_status=0
  PATH="$off_tmp/bin:$PATH" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_CONFIG_NOSYSTEM=1 COMPARE_OFF_FIXTURES="${off_fixtures-1 8 13 14}" sh "$off_tmp/head/bench/gitleaks-helper/compare-off.sh" "$off_tmp/bin/strace" "$@" \
    >"$off_tmp/out" 2>&1 || off_status=$?
  [ "$off_status" = "$off_want" ] || { sed 's/^/  /' "$off_tmp/out" >&2; return 1; }
}
off_has() { grep -Fq -- "$1" "$off_tmp/out"; }
off_none() { ! grep -Eq "$1" "$off_tmp/out"; }
off_base_line() { grep -F 'base and this tree' "$off_tmp/out" | grep -v '^DECREASE\|^DIFFER'; }
off_case 0 '* 5 3' '* 5 3' full '' \
  && off_has 'base and this tree, helper unset: decreases: 0' && off_none '^(DECREASE|DIFFER)' \
  || fail 'the off-state comparison passes a base with equal programs and forks'
off_case 0 '* 5 3' 'hook-post-tool 4 2
* 5 3' full '' \
  && off_has 'DECREASE execs fixture 8 host claude log on (base / this tree): 5 / 4' \
  && off_has 'DECREASE forks fixture 8 host codex log off (base / this tree): 3 / 2' \
  && off_has 'base and this tree, helper unset: decreases: 8' && off_none '^DIFFER' \
  && off_base_line | grep -Fq 'differences: 0' \
  || fail 'the off-state comparison passes and lists fewer programs and forks than the base'
off_case 0 '* 5 3' 'hook-post-tool 4 3
* 5 3' cost '' \
  && off_has 'base and this tree, helper unset, programs and forks only: decreases: 4' \
  || fail 'the cost-only off-state comparison passes and lists fewer programs than the base'
off_case 1 '* 5 3' '* 6 3' full '' \
  && off_has 'DIFFER execs fixture 1 host claude log on (base / this tree): 5 / 6' && off_none '^DECREASE' \
  || fail 'the off-state comparison fails more programs than the base'
off_case 1 '* 5 3' 'hook-stop 5 4
* 5 3' cost '' \
  && off_has 'DIFFER forks fixture 14 host claude log on (base / this tree): 3 / 4' \
  || fail 'the cost-only off-state comparison fails more forks than the base'
off_case 1 '* 5 3' 'hook-stop 6 3
hook-session-start 4 3
* 5 3' full '' \
  && off_has 'DIFFER execs fixture 14 host claude log on' && off_has 'DECREASE execs fixture 13 host claude log on' \
  && off_base_line | grep -Fq 'programs executed: base 80, this tree 80' \
  || fail 'the off-state comparison fails a run with more programs even when another run has fewer'
off_case 1 '* 5 3' '* 4 4' full '' \
  && off_has 'DIFFER forks fixture 1 host claude log on (base / this tree): 3 / 4' \
  || fail 'the off-state comparison fails more forks even with fewer programs'
off_case 0 '' '* 5 3' '' '' && off_none 'decreases|^(DECREASE|DIFFER)' \
  || fail 'the same-tree off-state comparison passes equal states and lists no decreases'
off_fixtures=99 off_case 1 '' '* 5 3' '' '' && off_has 'same tree: no fixture selected' \
  || fail 'the off-state comparison fails when its fixture list selects none'
unset off_fixtures
off_case 1 '' '* 5 3' '' -1 \
  && off_has 'DIFFER execs fixture 1 host claude log on (unset / unusable): 5 / 4' && off_none '^DECREASE' \
  || fail 'the same-tree off-state comparison stays exact: fewer programs with an unusable helper fail'
rm -rf "$off_tmp"
trap - 0
pass=$((pass + 10))
printf 'CI scope fixtures passed: %s; matrix, aggregate and performance schedule wiring verified\n' "$pass"
