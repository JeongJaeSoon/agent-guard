#!/usr/bin/env sh
set -u

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
PLUGIN_ROOT="$ROOT/plugins/agent-guard"
TMP_ROOT=${TMPDIR:-/tmp}/agent-guard-tests.$$
# Unique, non-predictable temp files for hook stdout/stderr capture. Using a
# mktemp-created directory (instead of fixed /tmp/... paths) avoids the
# insecure-temp-file / TOCTOU class (CWE-377): a local actor cannot pre-create
# or symlink a known path to race or corrupt the contents, and parallel runs of
# this suite no longer collide.
TESTTMP=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-test.XXXXXX")
OUT="$TESTTMP/out"
ERR="$TESTTMP/err"
MOCK_BIN="$TMP_ROOT/bin"
ORIGINAL_PATH=$PATH
REAL_GITLEAKS=$(command -v gitleaks 2>/dev/null || true)
REAL_GIT=$(command -v git)
REAL_CAT=$(command -v cat)
REAL_CURL=$(command -v curl 2>/dev/null || true)
REAL_JQ=$(command -v jq)
REAL_SH=$(command -v sh)
REAL_DIRNAME=$(command -v dirname)
REAL_PWD=$(command -v pwd)
PATH="$MOCK_BIN:$PATH"
export PATH
# Keep the large deterministic suite out of the developer's support logs.
# Dedicated audit tests explicitly turn logging on in private temp storage.
export AGENT_GUARD_LOG_MODE=off
# Likewise the launcher's opt-in timing log; tests/hook-launcher.sh turns it
# on under temporary state directories.
unset AGENT_GUARD_HOOK_TIMING
# doctor/plugin status look up the latest GitHub release; keep the suite
# offline and let the release-staleness block opt in with a mock curl.
export AGENT_GUARD_RELEASE_CHECK=off

# Isolate git from the developer's global config so inherited values like
# core.hooksPath or init.templateDir cannot leak into freshly-initialised
# repos and silently invalidate the install.sh safety tests.
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_SYSTEM=/dev/null

# Claude Code exports AI_AGENT to every subprocess, and its version decides
# whether a blocking hook adds a JSON reason. Run the suite as an unknown host
# version so results do not depend on where it runs; the block-reason tests
# set it explicitly.
unset AI_AGENT

pass=0
fail=0

say() {
  printf '%s\n' "$*"
}

ok() {
  pass=$((pass + 1))
  say "ok - $*"
}

not_ok() {
  fail=$((fail + 1))
  say "not ok - $*"
}

run_expect() {
  expected=$1
  name=$2
  shift 2
  run_suite=
  case "${1:-}" in
    "$ROOT"/tests/*.sh) run_suite=${1##*/} ;;
  esac
  run_previous=
  for run_argument do
    case "${run_previous##*/}:$run_argument" in
      sh:"$ROOT"/tests/*.sh) run_suite=${run_argument##*/}; break ;;
    esac
    run_previous=$run_argument
  done
  if [ -n "${AGENT_GUARD_TEST_TIMINGS:-}" ] && [ -n "$run_suite" ]; then
    run_started=$(date +%s)
  fi
  "$@" >"$OUT" 2>"$ERR"
  status=$?
  if [ -n "${AGENT_GUARD_TEST_TIMINGS:-}" ] && [ -n "$run_suite" ]; then
    run_elapsed=$(( $(date +%s) - run_started ))
    printf '%s\t%s\t%s\n' "$run_elapsed" "$status" "$run_suite" >>"$AGENT_GUARD_TEST_TIMINGS" || exit 1
    if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
      printf '| %s | %s | %s | %s |\n' "${AGENT_GUARD_TEST_SHARD:-all}" "$run_suite" "$run_elapsed" "$status" >>"$GITHUB_STEP_SUMMARY" || exit 1
    fi
  fi
  if [ "$status" -eq "$expected" ]; then
    ok "$name"
  else
    not_ok "$name (expected $expected, got $status)"
    sed 's/^/  stdout: /' "$OUT"
    sed 's/^/  stderr: /' "$ERR"
  fi
}

json_to() {
  printf '%s' "$1" | "$AG_CLI" "$2" >"$OUT" 2>"$ERR"
}

expect_json_status() {
  expected=$1
  name=$2
  json=$3
  cmd=$4
  json_to "$json" "$cmd"
  status=$?
  if [ "$status" -eq "$expected" ]; then
    ok "$name"
  else
    not_ok "$name (expected $expected, got $status)"
    sed 's/^/  stdout: /' "$OUT"
    sed 's/^/  stderr: /' "$ERR"
  fi
}

prompt_guard_case() { # $1 host, $2 prompt mode ('' = default), $3 pii mode ('' = off), $4 json
  printf '%s' "$4" \
    | AGENT_GUARD_HOOK_HOST="$1" AGENT_GUARD_PROMPT_GUARD_MODE="$2" \
      AGENT_GUARD_PII_HOOK_MODE="$3" \
      "$AG_CLI" hook-user-prompt
}

cleanup() {
  rm -rf "$TMP_ROOT" "$TESTTMP"
}
trap cleanup EXIT INT TERM

mkdir -p "$MOCK_BIN"
# Agent-facing commands take a looser setting only from the personal settings
# file under HOME, so the suite runs in a temporary HOME and calls the CLI
# through a shim that writes each call's settings there.
export AG_TEST_HOME_ROOT="$TMP_ROOT:$TESTTMP"
export HOME="$TMP_ROOT/home"
mkdir -p "$HOME"
AG_CLI="$ROOT/tests/helpers/agent-guard-personal"
# The runtime intentionally prefers its private install over PATH. The
# temporary HOME keeps the suite hermetic: its private gitleaks directory is
# empty, so a developer's real one cannot shadow the PATH fixture used by tests
# that do not set an explicit scanner. Setting the directory instead would put
# it in the settings file of every call the shim makes.
DEFAULT_PRIVATE_GITLEAKS_DIR="$HOME/.agent-guard/bin"
mkdir -p "$DEFAULT_PRIVATE_GITLEAKS_DIR"
cp "$ROOT/tests/fixtures/mock-gitleaks" "$MOCK_BIN/gitleaks"
chmod +x "$MOCK_BIN/gitleaks"

# CI runs the suite as parallel jobs, one per AGENT_GUARD_TEST_SHARD value;
# unset runs every shard in order. A shard skips the other shards' blocks, so it
# must build its own fixtures rather than reuse one an earlier shard created.
case ${AGENT_GUARD_TEST_SHARD:-} in
  ''|1|2|3|4|5|6|7|8|9) ;;
  *)
    say "AGENT_GUARD_TEST_SHARD must be unset or 1-9, got: $AGENT_GUARD_TEST_SHARD" >&2
    exit 2
    ;;
esac
# Partition 4 can also run as AGENT_GUARD_TEST_PART 1-3 (the native redactor CI
# jobs); unset runs every part. A part is a set of self-contained groups.
case ${AGENT_GUARD_TEST_PART:-} in
  '') ;;
  1|2|3)
    if [ "${AGENT_GUARD_TEST_SHARD:-}" != 4 ]; then
      say "AGENT_GUARD_TEST_PART requires AGENT_GUARD_TEST_SHARD=4" >&2
      exit 2
    fi
    ;;
  *)
    say "AGENT_GUARD_TEST_PART must be unset, 1, 2, or 3, got: $AGENT_GUARD_TEST_PART" >&2
    exit 2
    ;;
esac
case ${AGENT_GUARD_TEST_NAVIGATION_HOST:-} in
  '') ;;
  claude|codex)
    if [ "${AGENT_GUARD_TEST_SHARD:-}" != 5 ]; then
      say "AGENT_GUARD_TEST_NAVIGATION_HOST requires AGENT_GUARD_TEST_SHARD=5" >&2
      exit 2
    fi
    ;;
  *)
    say "AGENT_GUARD_TEST_NAVIGATION_HOST must be unset, claude, or codex, got: $AGENT_GUARD_TEST_NAVIGATION_HOST" >&2
    exit 2
    ;;
esac

in_shard() {
  [ -z "${AGENT_GUARD_TEST_SHARD:-}" ] || [ "$AGENT_GUARD_TEST_SHARD" = "$1" ]
}

in_part() {
  [ -z "${AGENT_GUARD_TEST_PART:-}" ] || [ "$AGENT_GUARD_TEST_PART" = "$1" ]
}

in_navigation_host() {
  [ -z "${AGENT_GUARD_TEST_NAVIGATION_HOST:-}" ] \
    || [ "$AGENT_GUARD_TEST_NAVIGATION_HOST" = "$1" ]
}

if in_shard 1; then
run_expect 0 "CI scope keeps reduced checks separate from release evidence" sh "$ROOT/tests/ci-scope.sh"
run_expect 0 "workflow_dispatch runs never share a cancellable concurrency group" sh "$ROOT/tests/workflow-concurrency.sh"
run_expect 0 "CI records completed suite timings and warns on job time budget" sh "$ROOT/tests/ci-timing.sh"
run_expect 0 "every suite runs in exactly one partition and the suites moved to balance the macOS jobs stay where they were measured" sh "$ROOT/tests/partition-membership.sh"
run_expect 0 "core function contracts" sh "$ROOT/tests/unit-core.sh"
run_expect 0 "no awk or jq program reaches Linux's limit on one argument" sh "$ROOT/tests/argv-program-size.sh"
run_expect 0 "rule mutation list and its workflow paths are valid" sh "$ROOT/tests/mutation-check.sh" --lint
run_expect 0 "mutation workflow groups cover every mutation exactly once" sh "$ROOT/tests/mutation-groups.sh"
run_expect 0 "only a failing row catches a mutant, and a caught test stops at that row" sh "$ROOT/tests/mutation-verdicts.sh"
run_expect 0 "a pull request runs the mutants of the functions it changes, and every mutant when that is unknown" sh "$ROOT/tests/mutation-select.sh"
run_expect 0 "framing producer contracts" sh "$ROOT/tests/unit-framing.sh"
run_expect 0 "deny-path character producer contracts" sh "$ROOT/tests/unit-deny-path.sh"
run_expect 0 "probe eligibility contracts" sh "$ROOT/tests/unit-probe.sh"
run_expect 0 "watchdog timer cleanup contracts" sh "$ROOT/tests/unit-watchdog.sh"
run_expect 0 "status-label classification contracts" sh "$ROOT/tests/unit-status-label.sh"
run_expect 0 "output token records: JWT records, then bearer records" sh "$ROOT/tests/unit-token-records.sh"
run_expect 0 "leftmost assignment is a candidate on every installed awk" sh "$ROOT/tests/assignment-leftmost.sh"
suite_shards=$(sed -n 's/^if in_shard \([0-9]*\); then$/\1/p' "$ROOT/tests/run.sh" | sort -u | tr '\n' ' ')
# A full run lists the Linux suites and the macOS legs separately; each list
# covers every shard (5 once per navigation host) and both hosts.
ci_scope=$(sh "$ROOT/.github/scripts/ci-scope.sh" push main < /dev/null)
ci_shards=
ci_navigation_hosts=
for ci_list in include macos; do
  ci_include=$(printf '%s\n' "$ci_scope" | sed -n "s/^$ci_list=//p")
  ci_shards="$ci_shards$ci_list: $(printf '%s\n' "$ci_include" | jq -r '.[].shards' | tr ' ' '\n' | sort | tr '\n' ' ')"
  ci_navigation_hosts="$ci_navigation_hosts$ci_list: $(printf '%s\n' "$ci_include" | jq -r '.[].navigation_host // empty' | sort | tr '\n' ' ')"
done
if [ -n "$suite_shards" ] && [ "$suite_shards" = '1 2 3 4 5 6 7 8 9 ' ] \
  && [ "$ci_shards" = 'include: 1 2 3 4 5 5 6 7 8 9 macos: 1 2 3 4 5 5 6 7 8 ' ] \
  && [ "$ci_navigation_hosts" = 'include: claude codex macos: claude codex ' ]; then
  ok "every test shard and navigation host runs in the CI matrix"
else
  not_ok "every test shard and navigation host runs in the CI matrix (suite: $suite_shards; ci.yml: $ci_shards; navigation hosts: $ci_navigation_hosts)"
fi

setup_shell_skill="$PLUGIN_ROOT/skills/setup-shell/SKILL.md"
codex_setup_shell_skill="$PLUGIN_ROOT/codex-skills/setup-shell/SKILL.md"
setup_shell_metadata="$PLUGIN_ROOT/codex-skills/setup-shell/agents/openai.yaml"
if grep -Fq '../../bin/agent-guard' "$setup_shell_skill" \
  && grep -Fq '../../skills/setup-shell/SKILL.md' "$codex_setup_shell_skill" \
  && grep -Fq 'Obtain host approval' "$setup_shell_skill" \
  && grep -Fq 'is separate from plugin' "$setup_shell_skill" \
  && grep -Fq 'Do not retry the same blocked write' "$setup_shell_skill" \
  && grep -Fq 'terminal, wait for confirmation' "$setup_shell_skill" \
  && grep -Fq 'restart the shell' "$setup_shell_skill" \
  && grep -Fq 'agent sessions launched from that shell' "$setup_shell_skill" \
  && ! grep -Eq 'Claude Code|Codex' "$setup_shell_skill" \
  && ! grep -Eq 'Claude Code|Codex' "$setup_shell_metadata"; then
  ok "setup-shell skill stays host-neutral with approval and fallback guidance"
else
  not_ok "setup-shell skill stays host-neutral with approval and fallback guidance"
fi

for file in \
  "$PLUGIN_ROOT/bin/agent-guard" \
  "$ROOT/tests/helpers/agent-guard-personal" \
  "$ROOT/tests/personal-settings.sh" \
  "$ROOT/tests/mask-allow-source.sh" \
  "$ROOT/tests/helpers/mask-allow-source-reference.sh" \
  "$ROOT/tests/personal-exceptions.sh" \
  "$ROOT/tests/personal-exceptions-gitleaks.sh" \
  "$ROOT/install.sh" \
  "$ROOT/bootstrap.sh" \
  "$ROOT/scripts/build-release-tarball.sh" \
  "$ROOT/scripts/publish-homebrew-tap.sh" \
  "$ROOT/tests/homebrew-tap.sh" \
  "$ROOT/githooks/pre-commit" \
  "$PLUGIN_ROOT/scripts/gitleaks-checksum.sh" \
  "$ROOT/tests/hook-outcome-contract.sh" \
  "$ROOT/tests/hook-launcher.sh" \
  "$ROOT/plugins/agent-guard/hooks/launch.sh" \
  "$ROOT/tests/deny-read-mask.sh" \
  "$ROOT/tests/deny-read-mask-rules.sh" \
  "$ROOT/tests/deny-read-mask-allow.sh" \
  "$ROOT/tests/gitleaks-resolution.sh" \
  "$ROOT/tests/test-only-sources.sh" \
  "$ROOT/tests/gitleaks-bin-dir-deprecation.sh" \
  "$ROOT/tests/scan-failure-default.sh" \
  "$ROOT/tests/gitleaks-probe-cache.sh" \
  "$ROOT/tests/gitleaks-clean-cache.sh" \
  "$ROOT/tests/scan-input-signal.sh" \
  "$ROOT/tests/producer-signal-unit.sh" \
  "$ROOT/tests/gate-producer-signal.sh" \
  "$ROOT/tests/hook-input-unit.sh" \
  "$ROOT/tests/hook-input-signal.sh" \
  "$ROOT/tests/hook-extract-unit.sh" \
  "$ROOT/tests/hook-extract-signal.sh" \
  "$ROOT/tests/log-off-state-cache.sh" \
  "$ROOT/tests/deny-path-regex-cache.sh" \
  "$ROOT/tests/hook-spawn-reduction.sh" \
  "$ROOT/tests/gitleaks-helper.sh" \
  "$ROOT/tests/gitleaks-helper-routing.sh" \
  "$ROOT/tests/gitleaksignore-scope.sh" \
  "$ROOT/tests/gitleaks-allow-scope.sh" \
  "$ROOT/scripts/build-gitleaks-helper.sh" \
  "$ROOT/tests/post-tool-failure.sh" \
  "$ROOT/tests/lib-files.sh" \
  "$PLUGIN_ROOT"/bin/lib/*.sh \
  "$ROOT/tests/run.sh"; do
  run_expect 0 "shell syntax: $file" sh -n "$file"
done

if grep -Fq 'AGENT_GUARD_PII_HOOK_MODE' "$ROOT/deployment/claude-managed-settings.example.json"; then
  not_ok "managed Claude settings do not force the opt-in PII hook mode"
else
  ok "managed Claude settings do not force the opt-in PII hook mode"
fi

if [ "$(jq -r '.extraKnownMarketplaces["agent-guard"].autoUpdate' "$ROOT/deployment/claude-managed-settings.example.json")" = "false" ]; then
  ok "managed Claude settings require an intentional marketplace update"
else
  not_ok "managed Claude settings require an intentional marketplace update"
fi
if [ "$(jq -r '.extraKnownMarketplaces["agent-guard"].source.sha // "missing"' "$ROOT/deployment/claude-managed-settings.example.json")" = "missing" ]; then
  ok "managed Claude settings do not claim unsupported marketplace SHA pinning"
else
  not_ok "managed Claude settings do not claim unsupported marketplace SHA pinning"
fi

run_expect 0 "private metadata-only audit logging contract" sh "$ROOT/tests/audit-log.sh"
run_expect 0 "failed tool output is reported, not masked, on PostToolUseFailure" \
  sh "$ROOT/tests/post-tool-failure.sh"
run_expect 0 "bin/lib is read only from the CLI's own directory, and an unusable lib file stops every command by the infrastructure policy" \
  sh "$ROOT/tests/lib-files.sh"
run_expect 0 "portable audit retention contract" sh "$ROOT/tests/unit-audit-retention.sh"
run_expect 0 "NUL redaction preserves clean leaves" sh "$ROOT/tests/unit-nul-redaction.sh"
run_expect 0 "quote gate skips only texts the quote pass leaves unchanged" sh "$ROOT/tests/unit-quoted-words.sh"
run_expect 0 "printenv argument boundaries preserve empty and public values" sh "$ROOT/tests/printenv-argument-contract.sh"
run_expect 0 "known dotenv values are masked only in deny-read mask mode" sh "$ROOT/tests/known-env-value.sh"
# A session that loaded the shell integration exports its marker to every
# subprocess, and the marker silences the SessionStart setup notice. Run the
# suite with one set, as an agent worker does, so it cannot depend on it (#619).
run_expect 0 "CLI guidance names a command that runs for plugin-only installs" \
  env AGENT_GUARD_SHELL_INIT_VERSION=0.0.1 sh "$ROOT/tests/cli-guidance.sh"
run_expect 0 "doctor install arguments are deprecated: still passed to setup, with a warning" \
  sh "$ROOT/tests/doctor-install-args.sh"
run_expect 0 "doctor reports the settings it reads, values only when safe" \
  sh "$ROOT/tests/doctor-settings.sh"

run_expect 0 "standalone update preserves executable and link destinations" \
  sh "$ROOT/tests/bootstrap-update.sh"
run_expect 0 "update and reinstall keep a recorded command-wrapping opt-out" \
  sh "$ROOT/tests/update-command-wrapping.sh"
run_expect 0 "release archive carries README-linked Markdown guides" \
  sh "$ROOT/tests/release-docs.sh"
run_expect 0 "release opens a Homebrew tap PR without touching tap main" \
  sh "$ROOT/tests/homebrew-tap.sh"
# The direct installer must leave command wrapping active on a fresh install,
# while AGENT_GUARD_COMMAND_WRAPPING=off is a persistent install-time opt-out.
# Stub only the release downloads; archive verification, extraction, linking,
# setup-shell, and rc generation all run through the real implementation.
bootstrap_fixture="$TESTTMP/bootstrap-fixture"
mkdir -p "$bootstrap_fixture/bin"
"$ROOT/scripts/build-release-tarball.sh" 2.0.0 "$bootstrap_fixture/agent-guard-2.0.0.tar.gz"
(
  cd "$bootstrap_fixture" || exit 1
  shasum -a 256 agent-guard-2.0.0.tar.gz >agent-guard-2.0.0.tar.gz.sha256
)
cat >"$bootstrap_fixture/bin/curl" <<'STUB'
#!/bin/sh
out=
while [ "$#" -gt 0 ]; do
  case "$1" in
    -o) shift; out=${1:-} ;;
  esac
  shift
done
case "$out" in
  *.tar.gz) cp "$BOOTSTRAP_FIXTURE/agent-guard-2.0.0.tar.gz" "$out" ;;
  *.tar.gz.sha256) cp "$BOOTSTRAP_FIXTURE/agent-guard-2.0.0.tar.gz.sha256" "$out" ;;
  *) exit 2 ;;
esac
STUB
chmod +x "$bootstrap_fixture/bin/curl"

for bootstrap_mode in on off; do
  bootstrap_home="$TESTTMP/bootstrap-$bootstrap_mode"
  mkdir -p "$bootstrap_home"
  BOOTSTRAP_FIXTURE="$bootstrap_fixture" \
  AGENT_GUARD_VERSION=2.0.0 \
  AGENT_GUARD_HOME="$bootstrap_home/agent-guard" \
  AGENT_GUARD_BIN_DIR="$bootstrap_home/bin" \
  AGENT_GUARD_COMMAND_WRAPPING="$bootstrap_mode" \
  HOME="$bootstrap_home" SHELL=/bin/zsh \
  PATH="$bootstrap_fixture/bin:/usr/bin:/bin" \
    sh "$ROOT/bootstrap.sh" >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 0 ] && [ -x "$bootstrap_home/bin/agent-guard" ]; then
    ok "bootstrap installs Agent Guard with command wrapping $bootstrap_mode"
  else
    not_ok "bootstrap installs Agent Guard with command wrapping $bootstrap_mode (status $status)"
  fi
  if [ "$bootstrap_mode" = on ]; then
    if grep -Fq '"$_agresolved" shell-init 2>' "$bootstrap_home/.agent-guard/shell-init.sh" 2>/dev/null \
       && ! grep -q -- '--no-command-wrapping' "$bootstrap_home/.zshrc" "$bootstrap_home/.agent-guard/shell-init.sh" 2>/dev/null; then
      ok "bootstrap enables command wrapping by default"
    else
      not_ok "bootstrap enables command wrapping by default"
    fi
  elif grep -q 'shell-init --no-command-wrapping' "$bootstrap_home/.agent-guard/shell-init-no-wrapping.sh" 2>/dev/null; then
    ok "bootstrap persists AGENT_GUARD_COMMAND_WRAPPING=off"
  else
    not_ok "bootstrap persists AGENT_GUARD_COMMAND_WRAPPING=off"
  fi
done

for file in \
  "$PLUGIN_ROOT/hooks.json" \
  "$PLUGIN_ROOT/hooks/hooks.json" \
  "$PLUGIN_ROOT/.claude-plugin/plugin.json" \
  "$ROOT/.claude-plugin/marketplace.json" \
  "$PLUGIN_ROOT/.codex-plugin/plugin.json" \
  "$ROOT/.agents/plugins/marketplace.json" \
  "$ROOT/examples/claude/settings.project.json" \
  "$ROOT/examples/codex/hooks.json" \
  "$ROOT/deployment/claude-managed-settings.example.json"; do
  run_expect 0 "json syntax: $file" jq -e . "$file"
done

if grep -Fq 'legacy_v1_before=$(git ls-remote origin refs/tags/v1' "$ROOT/.github/workflows/release.yml" \
   && grep -Fq 'legacy_v1_after=$(git ls-remote origin refs/tags/v1' "$ROOT/.github/workflows/release.yml" \
   && grep -Fq 'if [ "$legacy_v1_after" != "$legacy_v1_before" ]' "$ROOT/.github/workflows/release.yml"; then
  ok "release automation preserves the v1 moving tag when publishing v2+"
else
  not_ok "release automation preserves the v1 moving tag when publishing v2+"
fi

run_expect 0 "release flow verifies exact trees, check failures and performance causes" sh "$ROOT/tests/release-flow.sh"
run_expect 0 "a release tag adds only the checked hook core beside main, and later releases still find its release commit" sh "$ROOT/tests/release-core-tag.sh"
run_expect 0 "a release candidate changes version lines alone and publishes only an rc tag and a prerelease" sh "$ROOT/tests/release-candidate.sh"
run_expect 0 "packaged measurement exposes distinct Docker build failures" sh "$ROOT/tests/performance-errors.sh"

if grep -Fq 'types: [closed]' "$ROOT/.github/workflows/release.yml" \
   && grep -Fq "contains(github.event.pull_request.labels.*.name, 'release')" "$ROOT/.github/workflows/release.yml" \
   && grep -Fq 'sh .github/scripts/release-target.sh' "$ROOT/.github/workflows/release.yml" \
   && ! grep -Fq 'gh pr merge' "$ROOT/.github/workflows/release.yml" \
   && ! grep -Fq 'git commit --allow-empty' "$ROOT/.github/workflows/release.yml"; then
  ok "release publication follows human PR merge without an empty push or second dispatch"
else
  not_ok "release publication follows human PR merge without an empty push or second dispatch"
fi

if grep -Fq '[ "$DISPATCH_REF" = refs/heads/main ]' "$ROOT/.github/workflows/release.yml" \
   && grep -Fq '[ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ]' "$ROOT/.github/workflows/release.yml" \
   && grep -Fq '[ "$DRY_RUN" = true ]' "$ROOT/.github/workflows/release.yml" \
   && grep -Fq 'version input must be canonical X.Y.Z without leading zeros' "$ROOT/.github/workflows/release.yml" \
   && grep -Fq 'must be greater than latest strict semver tag' "$ROOT/.github/workflows/release.yml"; then
  ok "release limits non-main dispatch to dry run and validates canonical versions"
else
  not_ok "release limits non-main dispatch to dry run and validates canonical versions"
fi

if grep -Fq 'cut -f1 .github/release-checks.tsv' "$ROOT/.github/workflows/release.yml" \
   && grep -Fq 'gh workflow run "$workflow" --ref "$RELEASE_BRANCH"' "$ROOT/.github/workflows/release.yml" \
   && grep -Fq 'sh .github/scripts/release-checks.sh "$SOURCE_SHA"' "$ROOT/.github/workflows/release.yml" \
   && grep -Fq 'sh .github/scripts/release-performance.sh "$SOURCE_SHA"' "$ROOT/.github/workflows/release.yml" \
   && [ "$(grep -c 'actions: write' "$ROOT/.github/workflows/release.yml")" -eq 1 ]; then
  ok "release dispatches checks from one manifest and waits before publication"
else
  not_ok "release dispatches checks from one manifest and waits before publication"
fi

if grep -Fq 'replace_stale_branch:' "$ROOT/.github/workflows/release.yml" \
   && grep -Fq '[ -n "$url" ] || [ "$REPLACE_STALE_BRANCH" != true ]' "$ROOT/.github/workflows/release.yml" \
   && grep -Fq 'git push --force-with-lease="refs/heads/$br:$remote_sha"' "$ROOT/.github/workflows/release.yml" \
   && grep -Fq 'Same-version retry requires explicit version' "$ROOT/.github/workflows/release.yml"; then
  ok "release branch replacement is explicit, leased and refuses open PRs"
else
  not_ok "release branch replacement is explicit, leased and refuses open PRs"
fi

release_validation_line=$(grep -n 'name: Validate release candidate before opening PR' "$ROOT/.github/workflows/release.yml" | cut -d: -f1)
release_pr_line=$(grep -n 'name: Open release PR' "$ROOT/.github/workflows/release.yml" | cut -d: -f1)
if [ -n "$release_validation_line" ] && [ -n "$release_pr_line" ] \
   && [ "$release_validation_line" -lt "$release_pr_line" ] \
   && grep -Fq 'scripts/validate-plugin-layout.sh --all' "$ROOT/.github/workflows/release.yml" \
   && grep -Fq 'scripts/validate-submission-readiness.sh' "$ROOT/.github/workflows/release.yml" \
   && grep -Fq 'plugins/agent-guard/bin/agent-guard smoke-test' "$ROOT/.github/workflows/release.yml"; then
  ok "release candidate is verified before the bot opens its PR"
else
  not_ok "release candidate is verified before the bot opens its PR"
fi

if grep -Fq 'cli_version=$(sed -n' "$ROOT/.github/workflows/release.yml" \
   && grep -Fq 'claude_version=$(jq -r' "$ROOT/.github/workflows/release.yml" \
   && grep -Fq 'codex_version=$(jq -r' "$ROOT/.github/workflows/release.yml" \
   && grep -Fq 'catalog_version=$(jq -r' "$ROOT/.github/workflows/release.yml" \
   && grep -Fq 'scripts/validate-plugin-layout.sh --marketplace' "$ROOT/.github/workflows/release.yml"; then
  ok "release publish rechecks CLI, manifest, and catalog version alignment"
else
  not_ok "release publish rechecks CLI, manifest, and catalog version alignment"
fi

if jq -e '.hooks == "./hooks.json" and .skills == "./codex-skills/"' "$PLUGIN_ROOT/.codex-plugin/plugin.json" >/dev/null; then
  ok "Codex plugin manifest explicitly declares hook and skill paths"
else
  not_ok "Codex plugin manifest explicitly declares hook and skill paths"
fi

if "$ROOT/scripts/validate-plugin-layout.sh" --codex >"$OUT" 2>"$ERR" \
   && "$ROOT/scripts/validate-plugin-layout.sh" --claude >"$OUT" 2>"$ERR"; then
  ok "host-specific setup-skill metadata passes both plugin layouts"
else
  not_ok "host-specific setup-skill metadata passes both plugin layouts"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi

layout_fixture_root="$TESTTMP/layout-frontmatter"
mkdir -p "$layout_fixture_root/scripts" "$layout_fixture_root/plugins"
cp "$ROOT/scripts/validate-plugin-layout.sh" "$layout_fixture_root/scripts/"
cp -R "$PLUGIN_ROOT" "$layout_fixture_root/plugins/agent-guard"
layout_fixture_skill="$layout_fixture_root/plugins/agent-guard/codex-skills/setup-agent-guard/SKILL.md"
sed '3a\
unexpected: value' "$layout_fixture_skill" >"$layout_fixture_skill.tmp"
mv "$layout_fixture_skill.tmp" "$layout_fixture_skill"
if "$layout_fixture_root/scripts/validate-plugin-layout.sh" --codex >"$OUT" 2>"$ERR"; then
  not_ok "Codex plugin layout rejects arbitrary setup-skill frontmatter"
else
  ok "Codex plugin layout rejects arbitrary setup-skill frontmatter"
fi

cp -R "$PLUGIN_ROOT" "$layout_fixture_root/plugins/agent-guard-false"
mv "$layout_fixture_root/plugins/agent-guard-false" "$layout_fixture_root/plugins/agent-guard-replacement"
mv "$layout_fixture_root/plugins/agent-guard" "$layout_fixture_root/plugins/agent-guard-original"
mv "$layout_fixture_root/plugins/agent-guard-replacement" "$layout_fixture_root/plugins/agent-guard"
layout_fixture_skill="$layout_fixture_root/plugins/agent-guard/codex-skills/setup-agent-guard/SKILL.md"
sed '3a\
disable-model-invocation: true' "$layout_fixture_skill" >"$layout_fixture_skill.tmp"
mv "$layout_fixture_skill.tmp" "$layout_fixture_skill"
if "$layout_fixture_root/scripts/validate-plugin-layout.sh" --codex >"$OUT" 2>"$ERR"; then
  not_ok "Codex plugin layout rejects Claude-only invocation metadata"
else
  ok "Codex plugin layout rejects Claude-only invocation metadata"
fi

# The release runs --marketplace before it tags: a catalog that fetches the
# plugin from another tag than the CLI's release, or from the tree, fails it.
market_root="$TESTTMP/layout-marketplace"
mkdir -p "$market_root/scripts" "$market_root/plugins" "$market_root/.claude-plugin" "$market_root/.agents/plugins" "$market_root/deployment"
cp "$ROOT/scripts/validate-plugin-layout.sh" "$market_root/scripts/"
cp -R "$PLUGIN_ROOT" "$market_root/plugins/agent-guard"
cp "$ROOT/deployment/claude-managed-settings.example.json" "$market_root/deployment/"
market_restore() {
  cp "$ROOT/.claude-plugin/marketplace.json" "$market_root/.claude-plugin/"
  cp "$ROOT/.agents/plugins/marketplace.json" "$market_root/.agents/plugins/"
}
market_restore
market_ok=yes
"$market_root/scripts/validate-plugin-layout.sh" --marketplace >"$OUT" 2>"$ERR" || market_ok="no (unchanged catalogs)"
for catalog in .claude-plugin/marketplace.json .agents/plugins/marketplace.json; do
  for change in '.source.ref = "v0.0.1"' '.source = "./plugins/agent-guard"' '.source.url = "https://github.com/example/agent-guard.git"'; do
    market_restore
    jq "(.plugins[] | select(.name == \"agent-guard\")) |= ($change)" "$ROOT/$catalog" >"$market_root/$catalog"
    if "$market_root/scripts/validate-plugin-layout.sh" --marketplace >"$OUT" 2>"$ERR"; then
      market_ok="no ($catalog: $change)"
    fi
  done
done
if [ "$market_ok" = yes ]; then
  ok "marketplace validation requires both catalogs to fetch the plugin from the CLI's release tag"
else
  not_ok "marketplace validation requires both catalogs to fetch the plugin from the CLI's release tag: $market_ok"
fi

# Guided setup must verify the installed plugin itself and select the active
# host's live hook boundary. A standalone PATH binary or a passing binary smoke
# test is not proof that plugin hooks are trusted or dispatched by either host.
setup_skill="$PLUGIN_ROOT/skills/setup-agent-guard/SKILL.md"
codex_setup_skill="$PLUGIN_ROOT/codex-skills/setup-agent-guard/SKILL.md"
setup_skill_openai_metadata="$PLUGIN_ROOT/codex-skills/setup-agent-guard/agents/openai.yaml"
if grep -Fxq 'disable-model-invocation: true' "$setup_skill" \
   && ! grep -Fq 'disable-model-invocation:' "$codex_setup_skill" \
   && grep -Fq '../../skills/setup-agent-guard/SKILL.md' "$codex_setup_skill" \
   && jq -e 'has("skills") | not' "$PLUGIN_ROOT/.claude-plugin/plugin.json" >/dev/null \
   && grep -Fxq '  allow_implicit_invocation: false' "$setup_skill_openai_metadata" \
   && grep -Fq 'default_prompt: "Use $setup-agent-guard' "$setup_skill_openai_metadata" \
   && grep -Fq '../../bin/agent-guard' "$setup_skill" \
   && grep -Fq 'Compare its `version` with the plugin binary' "$setup_skill" \
   && grep -Fq 'Identify the active host' "$setup_skill" \
   && grep -Fq 'Settings > Hooks' "$setup_skill" \
   && grep -Fq '`Untrusted` and `Modified` as inactive' "$setup_skill" \
   && grep -Fq 'Claude Code does not use that trust workflow' "$setup_skill" \
   && grep -Fq 'normal `Bash` tool' "$setup_skill" \
   && grep -Fq 'Do not apply one host' "$setup_skill" \
   && grep -Fq 'AGENT_GUARD_LIVE_PRE_TOOL_PROBE' "$setup_skill" \
   && grep -Fq 'AGENT_GUARD_LIVE_POST_TOOL_PROBE' "$setup_skill" \
   && ! grep -Fq 'cat .env' "$setup_skill" \
   && grep -Fq '`functions.exec`' "$setup_skill" \
   && grep -Fq 'blocked by the host sandbox' "$setup_skill" \
   && grep -Fq 'Do not retry the same blocked write' "$setup_skill" \
   && grep -Fq 'run in a separate terminal' "$setup_skill" \
   && grep -Fq 'gitleaks version isolation requires' "$setup_skill" \
   && grep -Fq '`util-linux`' "$setup_skill" \
   && grep -Fq 'do not reinstall gitleaks' "$setup_skill" \
   && grep -Fq 'rerun the read-only' "$setup_skill" \
   && grep -Fq 'They do not prove that the host is dispatching plugin hooks' "$setup_skill"; then
  ok "Claude explicit-only and Codex explicit-policy setup entries share canonical host guidance"
else
  not_ok "Claude explicit-only and Codex explicit-policy setup entries share canonical host guidance"
fi

# The standalone examples no longer need per-field parity assertions here: they
# are rendered from the same matcher tables as the plugin manifests, and the
# render-hook-manifests.sh --check assertion below fails on any drift in all
# four files at once.

expected_codex_pre='Bash|apply_patch|Agent|Task|mcp__.*'
expected_codex_post='Bash|apply_patch|Agent|Task|mcp__.*'
expected_claude_pre='Write|Edit|MultiEdit|NotebookEdit|Read|NotebookRead|Grep|Glob|Bash|WebFetch|WebSearch|apply_patch|Agent|Task|mcp__.*'
expected_claude_post='^(Write|Edit|MultiEdit|NotebookEdit|Bash|PowerShell|apply_patch|Read|NotebookRead|Grep|Glob|WebFetch|WebSearch|Agent|Task|Skill|Monitor|LSP|ListMcpResourcesTool|ReadMcpResourceTool|REPL|Eval|Poll|mcp__.*)$'

assert_manifest_matchers() {
  matcher_file=$1
  matcher_label=$2
  expected_pre=$3
  expected_post=$4
  actual_pre=$(jq -r '.hooks.PreToolUse[0].matcher' "$matcher_file")
  actual_post=$(jq -r '.hooks.PostToolUse[0].matcher' "$matcher_file")
  if [ "$actual_pre" = "$expected_pre" ]; then
    ok "$matcher_label PreToolUse matcher equals the renderer contract"
  else
    not_ok "$matcher_label PreToolUse matcher drifted (got: $actual_pre)"
  fi
  if [ "$actual_post" = "$expected_post" ]; then
    ok "$matcher_label PostToolUse matcher equals the renderer contract"
  else
    not_ok "$matcher_label PostToolUse matcher drifted (got: $actual_post)"
  fi
}

assert_manifest_matchers "$PLUGIN_ROOT/hooks.json" "Codex plugin" \
  "$expected_codex_pre" "$expected_codex_post"
assert_manifest_matchers "$ROOT/examples/codex/hooks.json" "Codex example" \
  "$expected_codex_pre" "$expected_codex_post"
assert_manifest_matchers "$PLUGIN_ROOT/hooks/hooks.json" "Claude plugin" \
  "$expected_claude_pre" "$expected_claude_post"
assert_manifest_matchers "$ROOT/examples/claude/settings.project.json" "Claude example" \
  "$expected_claude_pre" "$expected_claude_post"

claude_post_matcher=$(jq -r '.hooks.PostToolUse[0].matcher' "$PLUGIN_ROOT/hooks/hooks.json")
for structural_tool in \
  PowerShell Skill Monitor LSP ListMcpResourcesTool \
  ReadMcpResourceTool REPL Eval Poll mcp__server__tool; do
  if jq -n -e --arg matcher "$claude_post_matcher" --arg tool "$structural_tool" \
      '$tool | test($matcher)' >/dev/null; then
    ok "Claude PostToolUse matcher structurally covers $structural_tool"
  else
    not_ok "Claude PostToolUse matcher structural approximation misses $structural_tool"
  fi
done
for structural_unknown in \
  FutureTool SkillManager MonitorStatus MyLSPClient TodoWrite \
  NotASkill xReadMcpResourceTool Bashful REPLica Evaluate Polling; do
  if jq -n -e --arg matcher "$claude_post_matcher" --arg tool "$structural_unknown" \
      '$tool | test($matcher) | not' >/dev/null; then
    ok "Claude PostToolUse matcher structural approximation passes through unrelated $structural_unknown"
  else
    not_ok "Claude PostToolUse matcher structural approximation overmatches unrelated $structural_unknown"
  fi
done

if command -v node >/dev/null 2>&1; then
  if node -e '
      const pattern = new RegExp(process.argv[1]);
      const positives = process.argv[2].split(",");
      const negatives = process.argv[3].split(",");
      if (!positives.every((name) => pattern.test(name))) process.exit(1);
      if (!negatives.every((name) => !pattern.test(name))) process.exit(1);
    ' "$claude_post_matcher" \
      'PowerShell,Skill,Monitor,LSP,ListMcpResourcesTool,ReadMcpResourceTool,REPL,Eval,Poll,mcp__server__tool' \
      'FutureTool,SkillManager,MonitorStatus,MyLSPClient,TodoWrite,NotASkill,xReadMcpResourceTool,Bashful,REPLica,Evaluate,Polling'; then
    ok "Claude PostToolUse matcher passes the actual JavaScript RegExp contract"
  else
    not_ok "Claude PostToolUse matcher failed the JavaScript RegExp contract"
  fi
else
  ok "Claude PostToolUse JavaScript RegExp check skipped without Node; structural checks remain active"
fi

# Delegating work is a parent-context boundary. Both current `Agent` calls and
# Claude's legacy `Task` alias must enter the pre/post pipeline on both hosts;
# otherwise a secret can leave in the delegation prompt or return unredacted in
# the subagent result even though the subagent's own tool calls are protected.
for manifest_file in \
  "$PLUGIN_ROOT/hooks.json" \
  "$PLUGIN_ROOT/hooks/hooks.json"; do
  for event in PreToolUse PostToolUse; do
    matcher=$(jq -r ".hooks.${event}[0].matcher" "$manifest_file")
    case "|$matcher|" in
      *'|Agent|'*|*'|Agent|Task|'*)
        case "|$matcher|" in
          *'|Task|'*|*'|Task|mcp__.*|'*)
            ok "$event matcher covers Agent and legacy Task in $manifest_file" ;;
          *) not_ok "$event matcher covers legacy Task in $manifest_file (got: $matcher)" ;;
        esac
        ;;
      *) not_ok "$event matcher covers Agent in $manifest_file (got: $matcher)" ;;
    esac
  done
done

# Full hook-object parity: type, timeout, and the trailing hook-* subcommand
# must agree across both shipped plugin manifests. Command STRINGS legitimately
# differ by host (CLAUDE_PLUGIN_ROOT vs PLUGIN_ROOT), so only the stable
# trailing subcommand token is compared, not the whole command. This catches a
# copy-paste swap (e.g. Stop wired to hook-post-tool, or a 10/20 timeout
# mismatch) that the matcher-only check above misses, and it holds the renderer
# itself to the contract rather than only checking the files against each other.
hook_subcommand() {
  jq -r ".hooks.${2}[0].hooks[0].command" "$1" \
    | grep -oE 'hook-(pre-tool|post-tool-failure|post-tool|stop|user-prompt)' | tail -n1
}

for event in PreToolUse PostToolUse Stop UserPromptSubmit; do
  case "$event" in
    PreToolUse)  expected_sub=hook-pre-tool;  expected_timeout=60 ;;
    PostToolUse) expected_sub=hook-post-tool; expected_timeout=20 ;;
    Stop)        expected_sub=hook-stop;      expected_timeout=20 ;;
    UserPromptSubmit) expected_sub=hook-user-prompt; expected_timeout=10 ;;
  esac

  claude_type=$(jq -r ".hooks.${event}[0].hooks[0].type" "$PLUGIN_ROOT/hooks/hooks.json")
  claude_timeout=$(jq -r ".hooks.${event}[0].hooks[0].timeout" "$PLUGIN_ROOT/hooks/hooks.json")
  claude_sub=$(hook_subcommand "$PLUGIN_ROOT/hooks/hooks.json" "$event")

  if [ "$claude_type" = "command" ]; then
    ok "$event hook type is command in hooks/hooks.json"
  else
    not_ok "$event hook type is command in hooks/hooks.json (got: $claude_type)"
  fi
  if [ "$claude_timeout" = "$expected_timeout" ]; then
    ok "$event timeout is $expected_timeout in hooks/hooks.json"
  else
    not_ok "$event timeout is $expected_timeout in hooks/hooks.json (got: $claude_timeout)"
  fi
  if [ "$claude_sub" = "$expected_sub" ]; then
    ok "$event command invokes $expected_sub in hooks/hooks.json"
  else
    not_ok "$event command invokes $expected_sub in hooks/hooks.json (got: $claude_sub)"
  fi

  file="$PLUGIN_ROOT/hooks.json"
  actual_type=$(jq -r ".hooks.${event}[0].hooks[0].type" "$file")
  actual_timeout=$(jq -r ".hooks.${event}[0].hooks[0].timeout" "$file")
  actual_sub=$(hook_subcommand "$file" "$event")
  if [ "$actual_type" = "$claude_type" ]; then
    ok "$event hook type in $file matches hooks/hooks.json"
  else
    not_ok "$event hook type in $file matches hooks/hooks.json (got: $actual_type)"
  fi
  if [ "$actual_timeout" = "$claude_timeout" ]; then
    ok "$event timeout in $file matches hooks/hooks.json"
  else
    not_ok "$event timeout in $file matches hooks/hooks.json (got: $actual_timeout)"
  fi
  if [ "$actual_sub" = "$claude_sub" ]; then
    ok "$event command subcommand in $file matches hooks/hooks.json"
  else
    not_ok "$event command subcommand in $file matches hooks/hooks.json (got: $actual_sub)"
  fi
done

# Claude runs the tool when a PreToolUse hook times out or crashes unless the
# hook sets onFailure "block". Only PreToolUse needs it, and Codex has no such
# key, so every other hook object must leave it unset.
for file in "$PLUGIN_ROOT/hooks/hooks.json" "$ROOT/examples/claude/settings.project.json" \
  "$PLUGIN_ROOT/hooks.json" "$ROOT/examples/codex/hooks.json"; do
  case "$file" in
    "$PLUGIN_ROOT/hooks/hooks.json"|*/examples/claude/*) expected_pre=block ;;
    *) expected_pre=null ;;
  esac
  actual_pre=$(jq -r '.hooks.PreToolUse[0].hooks[0].onFailure' "$file")
  if [ "$actual_pre" = "$expected_pre" ]; then
    ok "PreToolUse onFailure is $expected_pre in $file"
  else
    not_ok "PreToolUse onFailure is $expected_pre in $file (got: $actual_pre)"
  fi
  others=$(jq -r '[.hooks | to_entries[] | select(.key != "PreToolUse")
                   | .value[].hooks[] | select(has("onFailure"))] | length' "$file")
  if [ "$others" = 0 ]; then
    ok "no non-PreToolUse hook sets onFailure in $file"
  else
    not_ok "no non-PreToolUse hook sets onFailure in $file (got: $others)"
  fi
done

# SessionStart reports dependency readiness on both hosts and version drift for
# the Claude shell integration.
ss_hook_matcher=$(jq -r '.hooks.SessionStart[0].matcher' "$PLUGIN_ROOT/hooks/hooks.json")
ss_hook_command=$(jq -r '.hooks.SessionStart[0].hooks[0].command' "$PLUGIN_ROOT/hooks/hooks.json")
ss_hook_timeout=$(jq -r '.hooks.SessionStart[0].hooks[0].timeout' "$PLUGIN_ROOT/hooks/hooks.json")
if [ "$ss_hook_matcher" = "startup|resume|clear|compact" ]; then
  ok "SessionStart matcher covers startup/resume/clear/compact in hooks/hooks.json"
else
  not_ok "SessionStart matcher covers startup/resume/clear/compact in hooks/hooks.json (got: $ss_hook_matcher)"
fi
codex_ss_matcher=$(jq -r '.hooks.SessionStart[0].matcher' "$PLUGIN_ROOT/hooks.json")
[ "$codex_ss_matcher" = "$ss_hook_matcher" ] \
  && ok "Codex SessionStart matcher matches the supported lifecycle set" \
  || not_ok "Codex SessionStart matcher matches the supported lifecycle set (got: $codex_ss_matcher)"

# SessionStart coverage in the standalone examples is enforced by the renderer
# --check assertion below: the degraded-setup warning is host-neutral, and both
# examples are rendered from the same table as the plugin manifests, so an
# example cannot lose the event without the check failing.
# Root selection itself lives in hooks/launch.sh (tests/hook-launcher.sh); the
# command must hand the launcher the ORIGINAL host-selected root.
case "$ss_hook_command" in
  *'r=${CLAUDE_PLUGIN_ROOT:-};'*'for q in "$r" '*'exec sh "$q/hooks/launch.sh" claude hook-session-start "$r"'*)
    ok "SessionStart command delegates to the launcher with the host-selected plugin root" ;;
  *)
    not_ok "SessionStart command delegates to the launcher with the host-selected plugin root (got: $ss_hook_command)" ;;
esac
if [ "$ss_hook_timeout" = 5 ]; then
  ok "SessionStart timeout is 5 in hooks/hooks.json"
else
  not_ok "SessionStart timeout is 5 in hooks/hooks.json (got: $ss_hook_timeout)"
fi

claude_pre_tool_command=$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$PLUGIN_ROOT/hooks/hooks.json")
# The selected-root preference and the complete-cache recovery moved into
# hooks/launch.sh (pinned by tests/hook-launcher.sh and the HOOK_CACHE cases
# below). The command must try the host root, then current, then semver
# siblings, and always pass the ORIGINAL root so the launcher can refuse an
# existing incomplete root.
if printf '%s' "$claude_pre_tool_command" | grep -Fq 'r=${CLAUDE_PLUGIN_ROOT:-};' \
   && printf '%s' "$claude_pre_tool_command" | grep -Fq 'for q in "$r" "${r%/*}/current" "${r%/*}"/[0-9]*.[0-9]*.[0-9]*;' \
   && printf '%s' "$claude_pre_tool_command" | grep -Fq 'exec sh "$q/hooks/launch.sh" claude hook-pre-tool "$r";'; then
  ok "Claude hook command delegates the selected root and its recovery candidates to the launcher"
else
  not_ok "Claude hook command delegates the selected root and its recovery candidates to the launcher"
fi
case "$claude_pre_tool_command" in
  *'CODEX_PLUGIN_ROOT'*|*'${PLUGIN_ROOT'*|*'${CLAUDE_PLUGIN_ROOT}'*)
    not_ok "Claude hook command does not depend on Codex or generic plugin root env vars or host text substitution"
    ;;
  *)
    ok "Claude hook command does not depend on Codex or generic plugin root env vars or host text substitution"
    ;;
esac

codex_pre_tool_command=$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$PLUGIN_ROOT/hooks.json")
if printf '%s' "$codex_pre_tool_command" | grep -Fq 'r=${PLUGIN_ROOT:-};' \
   && printf '%s' "$codex_pre_tool_command" | grep -Fq 'for q in "$r" "${r%/*}/current" "${r%/*}"/[0-9]*.[0-9]*.[0-9]*;' \
   && printf '%s' "$codex_pre_tool_command" | grep -Fq 'exec sh "$q/hooks/launch.sh" codex hook-pre-tool "$r";'; then
  ok "Codex hook command delegates the selected root and its recovery candidates to the launcher"
else
  not_ok "Codex hook command delegates the selected root and its recovery candidates to the launcher"
fi
case "$codex_pre_tool_command" in
  *'CLAUDE_PLUGIN_ROOT'*|*'CODEX_PLUGIN_ROOT'*)
    not_ok "Codex hook command does not depend on host-specific plugin root env vars"
    ;;
  *)
    ok "Codex hook command does not depend on host-specific plugin root env vars"
    ;;
esac

# Every plugin hook command is ONE short launcher line rendered per host and
# event. Only the plugin-root env var, the launcher's host argument and the
# subcommand may differ: normalize those and require one byte-identical shape
# for every event on both hosts, so a fix applied to one copy cannot miss
# another and the line Codex users review stays the same. The launcher pins
# AGENT_GUARD_HOOK_HOST from the host argument (tests/hook-launcher.sh).
hook_line_shape=
for manifest_host in claude codex; do
  case "$manifest_host" in
    claude) manifest_file="$PLUGIN_ROOT/hooks/hooks.json"; manifest_root=CLAUDE_PLUGIN_ROOT ;;
    *) manifest_file="$PLUGIN_ROOT/hooks.json"; manifest_root=PLUGIN_ROOT ;;
  esac
  for event in $(jq -r '.hooks | keys[]' "$manifest_file"); do
    manifest_cmd=$(jq -r ".hooks.${event}[0].hooks[0].command" "$manifest_file")
    manifest_sub=$(printf '%s' "$manifest_cmd" | sed -n 's/.* \(hook-[a-z-]*\) "\$r".*/\1/p')
    manifest_bytes=$(printf '%s' "$manifest_cmd" | wc -c | tr -d ' ')
    if [ "$manifest_bytes" -le 600 ]; then
      ok "$manifest_host $event hook command stays within 600 bytes ($manifest_bytes)"
    else
      not_ok "$manifest_host $event hook command stays within 600 bytes ($manifest_bytes)"
    fi
    case "$manifest_cmd" in
      *" $manifest_host $manifest_sub \"\$r\""*)
        ok "$manifest_host $event hook command passes host $manifest_host to the launcher" ;;
      *) not_ok "$manifest_host $event hook command passes host $manifest_host to the launcher" ;;
    esac
    manifest_norm=$(printf '%s' "$manifest_cmd" | sed \
      -e "s/$manifest_root/__ROOT__/g" \
      -e "s/ $manifest_host hook-/ __HOST__ hook-/g" \
      -e "s/ $manifest_sub \"/ __SUB__ \"/g" \
      -e "s/:$manifest_sub in /:__SUB__ in /")
    if [ -z "$hook_line_shape" ]; then
      hook_line_shape=$manifest_norm
    fi
    if [ "$manifest_norm" = "$hook_line_shape" ]; then
      ok "$manifest_host $event hook command matches the single launcher line after normalization"
    else
      not_ok "$manifest_host $event hook command matches the single launcher line after normalization"
      printf '%s\n' "$hook_line_shape" >"$TESTTMP/hook_line_shape"
      printf '%s\n' "$manifest_norm" >"$TESTTMP/hook_line_norm"
      diff "$TESTTMP/hook_line_shape" "$TESTTMP/hook_line_norm" | sed 's/^/  diff: /'
    fi
  done
done

# All four manifests (two plugin, two example) are rendered artifacts:
# scripts/render-hook-manifests.sh owns the single resolver template and the per-host tables. A hand edit that skips
# the renderer would reintroduce the copy-drift class the normalization checks
# above can only partially catch.
if sh "$ROOT/scripts/render-hook-manifests.sh" --check >/dev/null 2>&1; then
  ok "hook manifests match scripts/render-hook-manifests.sh output"
else
  not_ok "hook manifests match scripts/render-hook-manifests.sh output"
fi

# Codex users are told to trust a hook only when its command is expected; the
# installation guides show that command, so it must be the shipped one.
jq -r '.hooks.Stop[0].hooks[0].command' "$PLUGIN_ROOT/hooks.json" >"$TESTTMP/codex_stop_command"
for guide in installation.md installation.ko.md installation.ja.md; do
  if [ -s "$TESTTMP/codex_stop_command" ] \
     && grep -Fxqf "$TESTTMP/codex_stop_command" "$ROOT/docs/$guide"; then
    ok "docs/$guide shows the shipped Codex Stop hook command"
  else
    not_ok "docs/$guide shows the shipped Codex Stop hook command"
  fi
done

# Must-fail control for the check above: a passing --check is only evidence if
# --check can fail. A renderer that silently stopped covering one of the four
# files would otherwise report success. Perturbation happens in a throwaway
# copy, never the working tree.
render_check_tree="$TESTTMP/render-check"
for target in \
  plugins/agent-guard/hooks.json \
  plugins/agent-guard/hooks/hooks.json \
  examples/codex/hooks.json \
  examples/claude/settings.project.json; do
  rm -rf "$render_check_tree"
  mkdir -p "$render_check_tree/scripts"
  cp "$ROOT/scripts/render-hook-manifests.sh" "$render_check_tree/scripts/"
  for copy in \
    plugins/agent-guard/hooks.json \
    plugins/agent-guard/hooks/hooks.json \
    examples/codex/hooks.json \
    examples/claude/settings.project.json; do
    mkdir -p "$render_check_tree/$(dirname "$copy")"
    cp "$ROOT/$copy" "$render_check_tree/$copy"
  done
  jq '.hooks.Stop[0].hooks[0].timeout = 99' "$ROOT/$target" \
    >"$render_check_tree/$target.tmp" \
    && mv "$render_check_tree/$target.tmp" "$render_check_tree/$target"
  if sh "$render_check_tree/scripts/render-hook-manifests.sh" --check >/dev/null 2>&1; then
    not_ok "render-hook-manifests.sh --check rejects a drifted $target"
  else
    ok "render-hook-manifests.sh --check rejects a drifted $target"
  fi
done
rm -rf "$render_check_tree"

# gitleaks dir skips the allowlisted lockfiles; the CLI rescans LOCKFILE_TABLE.
lockfile_table=$(sed -n "/^LOCKFILE_TABLE='/,/'\$/p" "$PLUGIN_ROOT/bin/lib/data-lockfiles.sh" \
  | sed -e "s/^LOCKFILE_TABLE='//" -e 's/ .*//' | sort)
lockfile_allowlist=$(awk -F'[()]' '/\(\^\|\/\)\(/ {print $4}' "$PLUGIN_ROOT/config/gitleaks.toml" \
  | tr '|' '\n' | sed 's/\\//g' | sort)
if [ -n "$lockfile_table" ] && [ "$lockfile_allowlist" = "$lockfile_table" ]; then
  ok "gitleaks.toml allowlist covers the same lockfiles as LOCKFILE_TABLE"
else
  not_ok "gitleaks.toml allowlist covers the same lockfiles as LOCKFILE_TABLE (got: $(printf '%s' "$lockfile_allowlist" | tr '\n' ' '))"
fi

read_env_payload='{"tool_name":"Read","tool_input":{"file_path":".env"}}'
# Each invocation that must WARN gets its own TMPDIR: the launcher's warn-once
# marker would otherwise live in the persistent default
# /tmp/agent-guard-warnings-$(id -u), where a marker left by a previous run (or
# an earlier case in this run, under PID reuse) silently suppresses the warning
# these greps assert on. With the root unset the command never reaches a
# launcher, so its inline fallback (no marker) answers.
printf '%s' "$read_env_payload" \
  | (cd "$PLUGIN_ROOT" && TMPDIR="$TESTTMP/rootvar-claude-unset" env -u CLAUDE_PLUGIN_ROOT -u CODEX_PLUGIN_ROOT sh -c "$claude_pre_tool_command") \
  >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ] && grep -q 'blocking because AGENT_GUARD_INFRA_FAILURE_MODE=unset' "$ERR"; then
  ok "Claude PreToolUse hook command blocks by default without CLAUDE_PLUGIN_ROOT"
else
  not_ok "Claude PreToolUse hook command blocks by default without CLAUDE_PLUGIN_ROOT (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi
if grep -q 'CLAUDE_PLUGIN_ROOT env not set' "$ERR"; then
  ok "Claude hook command explains missing CLAUDE_PLUGIN_ROOT"
else
  not_ok "Claude hook command explains missing CLAUDE_PLUGIN_ROOT"
  sed 's/^/  stderr: /' "$ERR"
fi

printf '%s' "$read_env_payload" \
  | (cd "$PLUGIN_ROOT" && TMPDIR="$TESTTMP/rootvar-claude-closed" AGENT_GUARD_INFRA_FAILURE_MODE=closed env -u CLAUDE_PLUGIN_ROOT -u CODEX_PLUGIN_ROOT sh -c "$claude_pre_tool_command") \
  >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "Claude hook command supports opt-in closed infrastructure policy"
else
  not_ok "Claude hook command supports opt-in closed infrastructure policy (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

printf '%s' "$read_env_payload" \
  | (cd "$TMP_ROOT" && CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT" sh -c "$claude_pre_tool_command") \
  >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "Claude hook command honors CLAUDE_PLUGIN_ROOT"
else
  not_ok "Claude hook command honors CLAUDE_PLUGIN_ROOT (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

printf '%s' "$read_env_payload" \
  | (cd "$TMP_ROOT" && TMPDIR="$TESTTMP/rootvar-claude-codexvar" CODEX_PLUGIN_ROOT="$PLUGIN_ROOT" sh -c "$claude_pre_tool_command") \
  >"$OUT" 2>"$ERR"
status=$?
if grep -q 'CLAUDE_PLUGIN_ROOT env not set' "$ERR"; then
  ok "Claude hook command ignores CODEX_PLUGIN_ROOT"
else
  not_ok "Claude hook command ignores CODEX_PLUGIN_ROOT"
  sed 's/^/  stderr: /' "$ERR"
fi

printf '%s' "$read_env_payload" \
  | (cd "$PLUGIN_ROOT" && TMPDIR="$TESTTMP/rootvar-codex-unset" env -u PLUGIN_ROOT -u CODEX_PLUGIN_ROOT -u CLAUDE_PLUGIN_ROOT sh -c "$codex_pre_tool_command") \
  >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ] && grep -q 'blocking because AGENT_GUARD_INFRA_FAILURE_MODE=unset' "$ERR"; then
  ok "Codex PreToolUse hook command blocks by default without PLUGIN_ROOT"
else
  not_ok "Codex PreToolUse hook command blocks by default without PLUGIN_ROOT (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi
if grep -q 'PLUGIN_ROOT env not set' "$ERR"; then
  ok "Codex hook command explains missing PLUGIN_ROOT"
else
  not_ok "Codex hook command explains missing PLUGIN_ROOT"
  sed 's/^/  stderr: /' "$ERR"
fi

printf '%s' "$read_env_payload" \
  | (cd "$PLUGIN_ROOT" && TMPDIR="$TESTTMP/rootvar-codex-closed" AGENT_GUARD_INFRA_FAILURE_MODE=closed env -u PLUGIN_ROOT -u CODEX_PLUGIN_ROOT -u CLAUDE_PLUGIN_ROOT sh -c "$codex_pre_tool_command") \
  >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "Codex hook command supports opt-in closed infrastructure policy"
else
  not_ok "Codex hook command supports opt-in closed infrastructure policy (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

printf '%s' "$read_env_payload" \
  | (cd "$TMP_ROOT" && PLUGIN_ROOT="$PLUGIN_ROOT" sh -c "$codex_pre_tool_command") \
  >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "Codex hook command honors PLUGIN_ROOT"
else
  not_ok "Codex hook command honors PLUGIN_ROOT (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

printf '%s' "$read_env_payload" \
  | (cd "$TMP_ROOT" && TMPDIR="$TESTTMP/rootvar-codex-codexvar" CODEX_PLUGIN_ROOT="$PLUGIN_ROOT" sh -c "$codex_pre_tool_command") \
  >"$OUT" 2>"$ERR"
status=$?
if grep -q 'PLUGIN_ROOT env not set' "$ERR"; then
  ok "Codex hook command ignores CODEX_PLUGIN_ROOT"
else
  not_ok "Codex hook command ignores CODEX_PLUGIN_ROOT"
  sed 's/^/  stderr: /' "$ERR"
fi

printf '%s' "$read_env_payload" \
  | (cd "$TMP_ROOT" && TMPDIR="$TESTTMP/rootvar-codex-claudevar" CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT" sh -c "$codex_pre_tool_command") \
  >"$OUT" 2>"$ERR"
status=$?
if grep -q 'PLUGIN_ROOT env not set' "$ERR"; then
  ok "Codex hook command ignores CLAUDE_PLUGIN_ROOT"
else
  not_ok "Codex hook command ignores CLAUDE_PLUGIN_ROOT"
  sed 's/^/  stderr: /' "$ERR"
fi

# A stale hook can retain a removed version directory in PLUGIN_ROOT. Recovery
# may select the highest complete semantic version, but an existing complete
# host-selected root remains authoritative. Every version directory ships the
# hook launcher, as a real plugin cache does.
HOOK_CACHE="$TESTTMP/hook-cache"
for hook_ver in 3.0.9 3.0.10 99.0.0beta; do
  mkdir -p "$HOOK_CACHE/$hook_ver/bin" "$HOOK_CACHE/$hook_ver/hooks"
  cp "$PLUGIN_ROOT/hooks/launch.sh" "$HOOK_CACHE/$hook_ver/hooks/launch.sh"
  cat >"$HOOK_CACHE/$hook_ver/bin/agent-guard" <<EOF
#!/usr/bin/env sh
VERSION=$hook_ver
printf '%s\n' 'selected-$hook_ver'
EOF
  chmod +x "$HOOK_CACHE/$hook_ver/bin/agent-guard"
  case "$hook_ver" in
    3.0.9|3.0.10)
      mkdir -p "$HOOK_CACHE/$hook_ver/config"
      : >"$HOOK_CACHE/$hook_ver/config/gitleaks.toml"
      : >"$HOOK_CACHE/$hook_ver/config/deny-read-paths.txt"
      : >"$HOOK_CACHE/$hook_ver/config/deny-bash-patterns.txt"
      ;;
  esac
done

printf '%s' '{"tool_name":"Bash","tool_input":{"command":"echo clean"}}' \
  | PLUGIN_ROOT="$HOOK_CACHE/3.0.9" sh -c "$codex_pre_tool_command" >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 0 ] && grep -qx 'selected-3.0.9' "$OUT" \
   && [ ! -e "$HOOK_CACHE/current" ]; then
  ok "Codex hook resolver keeps the complete host-selected plugin authoritative"
else
  not_ok "Codex hook resolver keeps the complete host-selected plugin authoritative"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi

printf '%s' '{"tool_name":"Bash","tool_input":{"command":"echo clean"}}' \
  | PLUGIN_ROOT="$HOOK_CACHE/3.0.0" sh -c "$codex_pre_tool_command" >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 0 ] && grep -qx 'selected-3.0.10' "$OUT" \
   && [ ! -e "$HOOK_CACHE/current" ]; then
  ok "Codex hook resolver recovers from a removed root with the latest complete version"
else
  not_ok "Codex hook resolver recovers from a removed root with the latest complete version"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi

mkdir -p "$HOOK_CACHE/4.0.0/bin" "$HOOK_CACHE/4.0.0/hooks"
cp "$PLUGIN_ROOT/hooks/launch.sh" "$HOOK_CACHE/4.0.0/hooks/launch.sh"
cat >"$HOOK_CACHE/4.0.0/bin/agent-guard" <<'EOF'
#!/usr/bin/env sh
VERSION=4.0.0
printf '%s\n' selected-incomplete
EOF
chmod +x "$HOOK_CACHE/4.0.0/bin/agent-guard"
printf '%s' '{"session_id":"incomplete-root","tool_name":"Bash","tool_input":{"command":"cat .env"}}' \
  | PLUGIN_ROOT="$HOOK_CACHE/4.0.0" \
    AGENT_GUARD_WARNING_DIR="$TESTTMP/incomplete-root-warning" \
    sh -c "$codex_pre_tool_command" >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ] && [ ! -s "$OUT" ] \
   && grep -q 'selected root was incomplete' "$ERR"; then
  ok "Codex hook resolver refuses an incomplete selected root without sibling substitution"
else
  not_ok "Codex hook resolver refuses an incomplete selected root without sibling substitution"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi

# The same recovery and refusal through both hosts' commands: a dangling
# current falls to the highest complete sibling, and an existing root that
# lacks even the launcher (interrupted update) borrows a sibling's launcher,
# which still refuses to substitute a sibling binary for it.
mkdir -p "$HOOK_CACHE/4.0.1/bin"
cat >"$HOOK_CACHE/4.0.1/bin/agent-guard" <<'EOF'
#!/usr/bin/env sh
VERSION=4.0.1
printf '%s\n' selected-incomplete-without-launcher
EOF
chmod +x "$HOOK_CACHE/4.0.1/bin/agent-guard"
ln -s 2.0.0 "$HOOK_CACHE/current"
for manifest_host in codex claude; do
  case "$manifest_host" in
    codex) manifest_file="$PLUGIN_ROOT/hooks.json"; manifest_root=PLUGIN_ROOT ;;
    *) manifest_file="$PLUGIN_ROOT/hooks/hooks.json"; manifest_root=CLAUDE_PLUGIN_ROOT ;;
  esac
  manifest_command=$(jq -r '.hooks.Stop[0].hooks[0].command' "$manifest_file")
  printf '%s' '{"session_id":"dangling-current"}' \
    | env "$manifest_root=$HOOK_CACHE/3.0.0" "$AG_CLI" --run sh -c "$manifest_command" >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 0 ] && grep -qx 'selected-3.0.10' "$OUT"; then
    ok "$manifest_host manifest recovers a deleted root past a dangling current to the highest complete sibling"
  else
    not_ok "$manifest_host manifest recovers a deleted root past a dangling current to the highest complete sibling"
    sed 's/^/  stdout: /' "$OUT"
    sed 's/^/  stderr: /' "$ERR"
  fi
  printf '%s' '{"session_id":"no-launcher-root"}' \
    | env "$manifest_root=$HOOK_CACHE/4.0.1" \
        AGENT_GUARD_WARNING_DIR="$TESTTMP/no-launcher-root-$manifest_host" \
        "$AG_CLI" --run sh -c "$manifest_command" >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 0 ] && [ ! -s "$OUT" ] \
     && grep -q 'selected root was incomplete' "$ERR"; then
    ok "$manifest_host manifest borrows a sibling launcher for a root without one and still refuses substitution"
  else
    not_ok "$manifest_host manifest borrows a sibling launcher for a root without one and still refuses substitution (status $status)"
    sed 's/^/  stdout: /' "$OUT"
    sed 's/^/  stderr: /' "$ERR"
  fi
done
rm -f "$HOOK_CACHE/current"

cat >"$HOOK_CACHE/3.0.10/bin/agent-guard" <<'EOF'
#!/usr/bin/env sh
VERSION=3.0.10
cat
EOF
chmod +x "$HOOK_CACHE/3.0.10/bin/agent-guard"
manifest_payload='{"session_id":"manifest-input","tool_name":"Bash","tool_input":{"command":"echo clean"}}'
for manifest_host in codex claude; do
  case "$manifest_host" in
    codex) manifest_file="$PLUGIN_ROOT/hooks.json"; manifest_root=PLUGIN_ROOT ;;
    *) manifest_file="$PLUGIN_ROOT/hooks/hooks.json"; manifest_root=CLAUDE_PLUGIN_ROOT ;;
  esac
  manifest_command=$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$manifest_file")
  printf '%s' "$manifest_payload" \
    | env "$manifest_root=$HOOK_CACHE/3.0.0" "$AG_CLI" --run sh -c "$manifest_command" >"$OUT" 2>"$ERR"
  if [ "$(cat "$OUT")" = "$manifest_payload" ]; then
    ok "$manifest_host manifest resolver preserves hook input when a binary exists"
  else
    not_ok "$manifest_host manifest resolver preserves hook input when a binary exists"
    sed 's/^/  stdout: /' "$OUT"
    sed 's/^/  stderr: /' "$ERR"
  fi
done

MANIFEST_NO_JQ_PATH="$TESTTMP/manifest-no-jq-path"
mkdir -p "$MANIFEST_NO_JQ_PATH"
for manifest_utility in sh awk sort tail cut cksum mkdir; do
  manifest_utility_path=$(command -v "$manifest_utility")
  ln -s "$manifest_utility_path" "$MANIFEST_NO_JQ_PATH/$manifest_utility"
done

# When a launcher exists but no binary resolves, every event shares one
# best-effort host/session marker under the open policy. The warning names the selected policy,
# including closed mode. launcher-only/9.9.9 holds only hooks/launch.sh, so the
# deleted 0.0.0 root reaches a launcher that finds no complete binary.
mkdir -p "$TESTTMP/launcher-only/9.9.9/hooks"
cp "$PLUGIN_ROOT/hooks/launch.sh" "$TESTTMP/launcher-only/9.9.9/hooks/launch.sh"
for manifest_host in codex claude; do
  case "$manifest_host" in
    codex) manifest_file="$PLUGIN_ROOT/hooks.json"; manifest_root=PLUGIN_ROOT ;;
    *) manifest_file="$PLUGIN_ROOT/hooks/hooks.json"; manifest_root=CLAUDE_PLUGIN_ROOT ;;
  esac
  manifest_warning_dir="$TESTTMP/manifest-warning-$manifest_host"
  : >"$ERR"
  for manifest_event in PreToolUse PostToolUse Stop SessionStart; do
    manifest_command=$(jq -r --arg event "$manifest_event" '.hooks[$event][0].hooks[0].command' "$manifest_file")
    printf '%s' '{"session_id":"manifest-session"}' \
      | env "$manifest_root=$TESTTMP/launcher-only/0.0.0" \
          AGENT_GUARD_WARNING_DIR="$manifest_warning_dir" \
          AGENT_GUARD_INFRA_FAILURE_MODE=open \
          "$AG_CLI" --run sh -c "$manifest_command; :" >/dev/null 2>>"$ERR"
  done
  warning_count=$(grep -c 'no installed binary was found' "$ERR" 2>/dev/null || true)
  if [ "$warning_count" -eq 1 ] && grep -q 'AGENT_GUARD_INFRA_FAILURE_MODE=open' "$ERR"; then
    ok "$manifest_host manifest warning is deduplicated by session across Linux-like changing parents"
  else
    not_ok "$manifest_host manifest warning is session-deduplicated across changing parents (count $warning_count)"
    sed 's/^/  stderr: /' "$ERR"
  fi

  : >"$ERR"
  for override_event in PreToolUse PostToolUse; do
    manifest_command=$(jq -r --arg event "$override_event" '.hooks[$event][0].hooks[0].command' "$manifest_file")
    printf '{"session_id":"payload-%s"}' "$override_event" \
      | env "$manifest_root=$TESTTMP/launcher-only/0.0.0" \
          AGENT_GUARD_SESSION_ID=manifest-override \
          AGENT_GUARD_INFRA_FAILURE_MODE=open \
          AGENT_GUARD_WARNING_DIR="$TESTTMP/manifest-override-$manifest_host" \
          "$AG_CLI" --run sh -c "$manifest_command; :" >/dev/null 2>>"$ERR"
  done
  override_warning_count=$(grep -c 'no installed binary was found' "$ERR" 2>/dev/null || true)
  if [ "$override_warning_count" -eq 1 ]; then
    ok "$manifest_host manifest warning honors AGENT_GUARD_SESSION_ID override"
  else
    not_ok "$manifest_host manifest warning honors AGENT_GUARD_SESSION_ID override (count $override_warning_count)"
    sed 's/^/  stderr: /' "$ERR"
  fi

  : >"$ERR"
  for no_jq_event in PreToolUse PostToolUse Stop SessionStart; do
    manifest_command=$(jq -r --arg event "$no_jq_event" '.hooks[$event][0].hooks[0].command' "$manifest_file")
    printf '%s' '{"session_id":"manifest-no-jq"}' \
      | env PATH="$MANIFEST_NO_JQ_PATH" \
          "$manifest_root=$TESTTMP/launcher-only/0.0.0" \
          AGENT_GUARD_WARNING_DIR="$TESTTMP/manifest-no-jq-$manifest_host" \
          AGENT_GUARD_INFRA_FAILURE_MODE=open \
          "$AG_CLI" --run /bin/sh -c "$manifest_command; :" >/dev/null 2>>"$ERR"
  done
  no_jq_warning_count=$(grep -c 'no installed binary was found' "$ERR" 2>/dev/null || true)
  if [ "$no_jq_warning_count" -eq 1 ]; then
    ok "$manifest_host manifest warning uses compact session_id without jq"
  else
    not_ok "$manifest_host manifest warning uses compact session_id without jq (count $no_jq_warning_count)"
    sed 's/^/  stderr: /' "$ERR"
  fi

  manifest_command=$(jq -r '.hooks.PostToolUse[0].hooks[0].command' "$manifest_file")
  printf '%s' '{}' \
    | env "$manifest_root=$TESTTMP/launcher-only/0.0.0" \
        AGENT_GUARD_WARNING_DIR="$TESTTMP/manifest-closed-$manifest_host" \
        AGENT_GUARD_INFRA_FAILURE_MODE=closed \
        "$AG_CLI" --run sh -c "$manifest_command" >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 2 ] && grep -q 'blocking because AGENT_GUARD_INFRA_FAILURE_MODE=closed' "$ERR"; then
    ok "$manifest_host manifest missing-binary warning reports closed mode"
  else
    not_ok "$manifest_host manifest missing-binary warning reports closed mode (status $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi

  # The once-per-session marker is for the open warning only: every closed
  # block must say why, or the host shows a denial with empty stderr.
  manifest_command=$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$manifest_file")
  for attempt in first second; do
    printf '%s' '{"session_id":"manifest-closed-repeat"}' \
      | env "$manifest_root=$TESTTMP/launcher-only/0.0.0" \
          AGENT_GUARD_WARNING_DIR="$TESTTMP/manifest-closed-repeat-$manifest_host" \
          AGENT_GUARD_INFRA_FAILURE_MODE=closed \
          "$AG_CLI" --run sh -c "$manifest_command" >"$OUT" 2>"$ERR"
    status=$?
    if [ "$status" -eq 2 ] && grep -q 'blocking because AGENT_GUARD_INFRA_FAILURE_MODE=closed' "$ERR"; then
      ok "$manifest_host manifest explains the $attempt closed missing-binary block in a session"
    else
      not_ok "$manifest_host manifest explains the $attempt closed missing-binary block in a session (status $status)"
      sed 's/^/  stderr: /' "$ERR"
    fi
  done

  # A marker that cannot be written (full disk, read-only dir) is not proof
  # this session already warned.
  if [ "$(id -u)" -ne 0 ]; then
    manifest_ro_dir="$TESTTMP/manifest-readonly-$manifest_host"
    mkdir -p "$manifest_ro_dir"
    chmod 0500 "$manifest_ro_dir"
    printf '%s' '{"session_id":"manifest-readonly"}' \
      | env "$manifest_root=$TESTTMP/launcher-only/0.0.0" \
          AGENT_GUARD_WARNING_DIR="$manifest_ro_dir" \
          AGENT_GUARD_INFRA_FAILURE_MODE=open \
          "$AG_CLI" --run sh -c "$manifest_command" >"$OUT" 2>"$ERR"
    status=$?
    chmod 0700 "$manifest_ro_dir"
    if [ "$status" -eq 0 ] && grep -q 'continuing because AGENT_GUARD_INFRA_FAILURE_MODE=open' "$ERR"; then
      ok "$manifest_host manifest warns when the warning marker cannot be written"
    else
      not_ok "$manifest_host manifest warns when the warning marker cannot be written (status $status)"
      sed 's/^/  stderr: /' "$ERR"
    fi
  fi
done

# With no launcher anywhere (whole cache gone), the command's own inline
# fallback answers. It keeps no marker and reads no settings file: open, from
# the environment or the file, still blocks a PreToolUse call, and closed
# blocks with the reason every time.
for manifest_host in codex claude; do
  case "$manifest_host" in
    codex) manifest_file="$PLUGIN_ROOT/hooks.json"; manifest_root=PLUGIN_ROOT ;;
    *) manifest_file="$PLUGIN_ROOT/hooks/hooks.json"; manifest_root=CLAUDE_PLUGIN_ROOT ;;
  esac
  manifest_command=$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$manifest_file")
  for fallback_mode in open closed; do
    : >"$ERR"
    fallback_statuses=
    for attempt in first second; do
      printf '%s' '{"session_id":"fallback-repeat"}' \
        | env "$manifest_root=$TESTTMP/missing-plugin/0.0.0" \
            AGENT_GUARD_WARNING_DIR="$TESTTMP/fallback-$manifest_host-$fallback_mode" \
            AGENT_GUARD_INFRA_FAILURE_MODE="$fallback_mode" \
            "$AG_CLI" --run sh -c "$manifest_command" >"$OUT" 2>>"$ERR"
      fallback_statuses="$fallback_statuses$?"
    done
    case "$fallback_mode" in
      open) expected_statuses=22; fallback_action='blocking because AGENT_GUARD_INFRA_FAILURE_MODE=unset' ;;
      *) expected_statuses=22; fallback_action='blocking because AGENT_GUARD_INFRA_FAILURE_MODE=closed' ;;
    esac
    if [ "$fallback_statuses" = "$expected_statuses" ] \
       && [ "$(grep -c "agent-guard: $manifest_root env not set or no hook launcher was found; $fallback_action" "$ERR")" -eq 2 ] \
       && [ ! -e "$TESTTMP/fallback-$manifest_host-$fallback_mode" ]; then
      ok "$manifest_host manifest without any launcher blocks and explains every call under $fallback_mode"
    else
      not_ok "$manifest_host manifest without any launcher blocks and explains every call under $fallback_mode (statuses $fallback_statuses)"
      sed 's/^/  stderr: /' "$ERR"
    fi
  done
done


# Pinned gitleaks default version is duplicated across three surfaces (the
# CLI's setup --install default, the checksum helper's lookup default, and
# the GitHub Action input default). They must stay in lock-step; otherwise
# a user who copies the checksum from one channel into another silently
# installs a different binary than the bundled rules expect.
bin_ver=$(awk -F= '/^GITLEAKS_DEFAULT_VERSION=/ {print $2; exit}' "$PLUGIN_ROOT/bin/agent-guard")
script_ver=$(awk -F= '/^DEFAULT_VERSION=/ {print $2; exit}' "$PLUGIN_ROOT/scripts/gitleaks-checksum.sh")
action_ver=$(awk '
  /^[[:space:]]*gitleaks-version:/ { in_block=1; next }
  in_block && /^[[:space:]]*default:/ {
    sub(/.*default:[[:space:]]*/, "")
    sub(/[[:space:]]+#.*/, "")
    gsub(/"/, "")
    gsub(/^[[:space:]]+|[[:space:]]+$/, "")
    print
    exit
  }
' "$ROOT/action.yml")
ci_ver=$(awk '/^  GITLEAKS_VERSION:/ { gsub(/"/, "", $2); print $2; exit }' "$ROOT/.github/workflows/ci.yml")
release_ver=$(awk '/^  GITLEAKS_VERSION:/ { gsub(/"/, "", $2); print $2; exit }' "$ROOT/.github/workflows/release.yml")
if [ -n "$bin_ver" ] && [ "$bin_ver" = "$script_ver" ] && [ "$bin_ver" = "$action_ver" ] \
  && [ "$bin_ver" = "$ci_ver" ] && [ "$bin_ver" = "$release_ver" ]; then
  ok "gitleaks default version in sync across bin/agent-guard, gitleaks-checksum.sh, action.yml, and the CI and release workflows ($bin_ver)"
else
  not_ok "gitleaks default version drift: bin=$bin_ver script=$script_ver action=$action_ver ci=$ci_ver release=$release_ver"
fi
# The opt-in warm helper (#537) links the gitleaks library; it must link the
# same release the CLI installs, or every warm answer is refused.
helper_build_ver=$(awk -F= '/^GITLEAKS_VERSION=/ {print $2; exit}' "$ROOT/scripts/build-gitleaks-helper.sh")
helper_mod_ver=$(awk '$1 == "github.com/zricethezav/gitleaks/v8" { sub(/^v/, "", $2); print $2; exit }' "$ROOT/native/gitleaks-helper/go.mod")
helper_release_ver=$(awk '$1 == "github.com/zricethezav/gitleaks/v8" { sub(/^v/, "", $2); print $2; exit }' "$ROOT/native/gitleaks-helper/release-modules.txt")
helper_ci_ver=$(awk '/^  GITLEAKS_VERSION:/ { gsub(/"/, "", $2); print $2; exit }' "$ROOT/.github/workflows/gitleaks-helper.yml")
if [ -n "$bin_ver" ] && [ "$helper_build_ver" = "$bin_ver" ] && [ "$helper_mod_ver" = "$bin_ver" ] \
  && [ "$helper_release_ver" = "$bin_ver" ] && [ "$helper_ci_ver" = "$bin_ver" ]; then
  ok "warm gitleaks helper links the pinned gitleaks release ($bin_ver)"
else
  not_ok "warm gitleaks helper version drift: bin=$bin_ver build=$helper_build_ver go.mod=$helper_mod_ver release-modules=$helper_release_ver workflow=$helper_ci_ver"
fi

# Release version is consumed independently by both plugin hosts and the Claude
# marketplace. Keep every published surface aligned with the executable, and
# require the latest changelog entry to describe that same release.
plugin_ver=$(awk -F= '/^VERSION=/ {print $2; exit}' "$PLUGIN_ROOT/bin/agent-guard")
claude_ver=$(jq -r '.version' "$PLUGIN_ROOT/.claude-plugin/plugin.json")
codex_ver=$(jq -r '.version' "$PLUGIN_ROOT/.codex-plugin/plugin.json")
market_ver=$(jq -r '.plugins[] | select(.name == "agent-guard") | .version' "$ROOT/.claude-plugin/marketplace.json")
managed_claude_ref=$(jq -r '.extraKnownMarketplaces["agent-guard"].source.ref' "$ROOT/deployment/claude-managed-settings.example.json")
changelog_ver=$(sed -n 's/^## v\([^ ]*\) .*/\1/p' "$ROOT/CHANGELOG.md" | head -n1)
if [ -n "$plugin_ver" ] && [ "$plugin_ver" = "$claude_ver" ] \
   && [ "$plugin_ver" = "$codex_ver" ] && [ "$plugin_ver" = "$market_ver" ] \
   && [ "v$plugin_ver" = "$managed_claude_ref" ] \
   && [ "$plugin_ver" = "$changelog_ver" ]; then
  ok "release version in sync across binary, plugin manifests, marketplace, managed settings, and changelog ($plugin_ver)"
else
  not_ok "release version drift: bin=$plugin_ver claude=$claude_ver codex=$codex_ver marketplace=$market_ver managed=$managed_claude_ref changelog=$changelog_ver"
fi

# --- submission artifact lifecycle -----------------------------------------
# Routine PR validation keeps a placeholder rather than a moving source SHA.
# A concrete entry is rendered only from the exact checked-out commit after
# merge. Build a self-contained mirror so matching, stale, malformed, and dirty
# inputs can be exercised without modifying the repository's template.
SUBMIRROR="$TMP_ROOT/submission-mirror"
SUBENTRY="$SUBMIRROR/scripts/marketplace-entry.template.json"
SUBVALIDATOR="$SUBMIRROR/scripts/validate-submission-readiness.sh"
SUBRENDERER="$SUBMIRROR/scripts/render-submission-entry.sh"
SUBREMOTE="$TMP_ROOT/submission-remote.git"
mkdir -p "$SUBMIRROR"
if git -C "$ROOT" archive HEAD | tar -x -C "$SUBMIRROR" 2>/dev/null; then
  # Run the working-tree plugin payload, public policy mirrors, scripts, and
  # template under test, not HEAD's committed copies. The current worktree may
  # not have been committed yet; using only `git archive HEAD` here previously
  # hid root/plugin policy drift until CI tested the resulting commit.
  rm -rf "$SUBMIRROR/plugins/agent-guard"
  mkdir -p "$SUBMIRROR/plugins/agent-guard"
  cp -R "$PLUGIN_ROOT/." "$SUBMIRROR/plugins/agent-guard/"
  for policy_file in README.md LICENSE PRIVACY.md SECURITY.md SUPPORT.md THIRD_PARTY_NOTICES.md; do
    cp "$ROOT/$policy_file" "$SUBMIRROR/$policy_file"
  done
  cp "$ROOT/scripts/validate-submission-readiness.sh" "$SUBVALIDATOR"
  cp "$ROOT/scripts/render-submission-entry.sh" "$SUBRENDERER"
  cp "$ROOT/scripts/marketplace-entry.template.json" "$SUBENTRY"
  (
    cd "$SUBMIRROR" || exit 2
    git init -q
    git config user.email test@example.com
    git config user.name test
    git add -A
    git commit -q -m mirror-base
    git branch -M main
    git init -q --bare "$SUBREMOTE"
    git remote add origin "$SUBREMOTE"
    git push -q -u origin main
  )
  match_sha=$(git -C "$SUBMIRROR" rev-parse HEAD)
  rendered_entry="$TMP_ROOT/rendered-marketplace-entry.json"

  run_expect 0 "routine submission validator accepts the stable post-merge SHA placeholder" \
    env -u AGENT_GUARD_SUBMISSION_SHA "$SUBVALIDATOR"

  run_expect 0 "submission renderer emits an entry for the exact checked-out commit" \
    env AGENT_GUARD_SUBMISSION_SHA="$match_sha" \
      AGENT_GUARD_SUBMISSION_OUTPUT="$rendered_entry" "$SUBRENDERER"
  if [ "$(jq -r '.source.sha' "$rendered_entry")" = "$match_sha" ] \
     && [ "$(jq -r '.source.sha' "$SUBENTRY")" = '<40-character-commit-sha-after-merge>' ]; then
    ok "submission renderer pins only the generated artifact and leaves the template stable"
  else
    not_ok "submission renderer pins only the generated artifact and leaves the template stable"
  fi

  run_expect 1 "submission renderer rejects a malformed source SHA" \
    env AGENT_GUARD_SUBMISSION_SHA=not-a-commit "$SUBRENDERER"

  git -C "$SUBMIRROR" update-ref -d refs/remotes/origin/main
  run_expect 1 "submission renderer rejects a checkout without origin/main" \
    env AGENT_GUARD_SUBMISSION_SHA="$match_sha" "$SUBRENDERER"
  if grep -q 'cannot resolve origin/main' "$ERR"; then
    ok "missing remote main fails with actionable fetch guidance"
  else
    not_ok "missing remote main fails with actionable fetch guidance"
    sed 's/^/  stderr: /' "$ERR"
  fi
  git -C "$SUBMIRROR" fetch -q origin main:refs/remotes/origin/main

  # Advance a feature branch without changing the plugin. Its HEAD is valid and
  # present, but it has not been merged into main and must not become a catalog
  # source pin.
  git -C "$SUBMIRROR" switch -q -c feature
  printf 'next commit\n' >"$SUBMIRROR/submission-test-marker"
  (cd "$SUBMIRROR" && git add -A && git commit -q -m drift)
  feature_sha=$(git -C "$SUBMIRROR" rev-parse HEAD)
  run_expect 1 "submission renderer rejects an unmerged feature-branch HEAD" \
    env AGENT_GUARD_SUBMISSION_SHA="$feature_sha" "$SUBRENDERER"
  if grep -q 'must equal fetched remote main' "$ERR"; then
    ok "unmerged submission SHA fails with an actionable remote-main message"
  else
    not_ok "unmerged submission SHA fails with an actionable remote-main message"
    sed 's/^/  stderr: /' "$ERR"
  fi

  run_expect 1 "submission renderer rejects a reachable SHA that is not checked-out HEAD" \
    env AGENT_GUARD_SUBMISSION_SHA="$match_sha" "$SUBRENDERER"
  if grep -q 'must match checked-out HEAD' "$ERR"; then
    ok "stale submission SHA fails with an actionable post-merge message"
  else
    not_ok "stale submission SHA fails with an actionable post-merge message"
    sed 's/^/  stderr: /' "$ERR"
  fi

  git -C "$SUBMIRROR" switch -q main
  printf '\n' >>"$SUBENTRY"
  run_expect 1 "submission renderer rejects uncommitted template changes" \
    env AGENT_GUARD_SUBMISSION_SHA="$match_sha" "$SUBRENDERER"
  if grep -q 'working tree has uncommitted changes' "$ERR"; then
    ok "dirty submission template fails before rendering a catalog entry"
  else
    not_ok "dirty submission template fails before rendering a catalog entry"
    sed 's/^/  stderr: /' "$ERR"
  fi
  git -C "$SUBMIRROR" checkout -q -- scripts/marketplace-entry.template.json

  run_expect 1 "submission renderer refuses to overwrite its tracked template" \
    env AGENT_GUARD_SUBMISSION_SHA="$match_sha" \
      AGENT_GUARD_SUBMISSION_OUTPUT="$SUBENTRY" "$SUBRENDERER"
  if grep -q 'must not overwrite' "$ERR" \
     && [ "$(jq -r '.source.sha' "$SUBENTRY")" = '<40-character-commit-sha-after-merge>' ]; then
    ok "tracked template remains unchanged when selected as the output"
  else
    not_ok "tracked template remains unchanged when selected as the output"
    sed 's/^/  stderr: /' "$ERR"
  fi

  printf 'dirty payload\n' >"$SUBMIRROR/plugins/agent-guard/DRIFT_MARKER"
  run_expect 1 "submission renderer rejects uncommitted plugin payload changes" \
    env AGENT_GUARD_SUBMISSION_SHA="$match_sha" "$SUBRENDERER"
  if grep -q 'working tree has uncommitted changes' "$ERR"; then
    ok "dirty submission payload fails before rendering a catalog entry"
  else
    not_ok "dirty submission payload fails before rendering a catalog entry"
    sed 's/^/  stderr: /' "$ERR"
  fi
else
  say "git archive unavailable; skipped submission artifact lifecycle tests"
fi

expect_json_status 2 "Claude Write secret is blocked" \
  '{"tool_name":"Write","tool_input":{"file_path":"app.txt","content":"AGENT_GUARD_TEST_SECRET"}}' \
  hook-pre-tool

expect_json_status 0 "safe example token is allowed" \
  '{"tool_name":"Write","tool_input":{"file_path":"app.txt","content":"example_token"}}' \
  hook-pre-tool

expect_json_status 2 "Codex apply_patch added secret is blocked" \
  '{"tool_name":"apply_patch","tool_input":{"patch":"*** Begin Patch\n*** Add File: x\n+AGENT_GUARD_TEST_SECRET\n*** End Patch"}}' \
  hook-pre-tool

run_expect 0 "every file-writing tool shape reaches the secret gate, the PII gate and the post-tool target scan" \
  sh "$ROOT/tests/tool-input-extract.sh"

expect_json_status 0 "Codex apply_patch deleted secret is allowed" \
  '{"tool_name":"apply_patch","tool_input":{"patch":"*** Begin Patch\n*** Update File: x\n-AGENT_GUARD_TEST_SECRET\n+example_token\n*** End Patch"}}' \
  hook-pre-tool

expect_json_status 2 "sensitive read path is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":".env.local"}}' \
  hook-pre-tool

expect_json_status 2 "risky Bash command is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat .env"}}' \
  hook-pre-tool

expect_json_status 2 "Bash sed bypass is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"sed -n p .env"}}' \
  hook-pre-tool

expect_json_status 2 "Bash head bypass is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"head -c 200 .env"}}' \
  hook-pre-tool

expect_json_status 2 "Bash redirect bypass is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat < .env"}}' \
  hook-pre-tool

expect_json_status 2 "Bash command-substitution bypass is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"git config user.email \"$(cat .env)\""}}' \
  hook-pre-tool

expect_json_status 2 "Bash dd-on-private-key bypass is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"dd if=id_rsa of=/tmp/x"}}' \
  hook-pre-tool

expect_json_status 2 "Bash absolute-path .env access is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"awk 1 /tmp/.env"}}' \
  hook-pre-tool

expect_json_status 2 "Bash quoted path fragment bypass is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat .e\"nv"}}' \
  hook-pre-tool

expect_json_status 2 "Bash escaped path fragment bypass is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat .e\\nv"}}' \
  hook-pre-tool

expect_json_status 2 "Bash ANSI-C quoted path bypass is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat $'\''.e\\x6ev'\''"}}' \
  hook-pre-tool

# Bash decodes $'...' before the word reaches the command, including when the
# escape is spliced with unquoted text or followed by a glob.
expect_json_status 2 "Bash ANSI-C hex escape spliced with unquoted text is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat $'\''.e\\x6e'\''v"}}' \
  hook-pre-tool

expect_json_status 2 "Bash ANSI-C octal escape is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat $'\''.e\\156v'\''"}}' \
  hook-pre-tool

expect_json_status 2 "Bash unquoted prefix before an ANSI-C escape is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat .e$'\''\\x6e'\''v"}}' \
  hook-pre-tool

expect_json_status 2 "Bash ANSI-C escape followed by a spanning star is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat ~/$'\''.\\x6e'\''*"}}' \
  hook-pre-tool

expect_json_status 0 "Bash ANSI-C escapes that name no protected path remain allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"printf $'\''a\\tb\\n'\'' && grep $'\''\\t'\'' notes.txt"}}' \
  hook-pre-tool

# Bash drops an unquoted line continuation before it reads quotes, so `$`, a
# continuation, and a quote still open a $'...' string.
expect_json_status 2 "Bash line continuation inside an ANSI-C quote opener is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat $\\\n'\''.e\\156'\''v"}}' \
  hook-pre-tool

# Only a real $'...' string decodes escapes; the same text elsewhere is literal.
expect_json_status 0 "Bash escaped dollar before a quoted hex escape remains allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"cat \\$'\''.e\\x6e'\''v"}}' \
  hook-pre-tool

expect_json_status 0 "Bash single-quoted hex escape text spliced with unquoted text remains allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"cat '\''.e\\x6e'\''v"}}' \
  hook-pre-tool

expect_json_status 2 "Bash glob bracket path bypass is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat .e[n]v"}}' \
  hook-pre-tool

expect_json_status 2 "Bash glob wildcard path bypass is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat .e?v"}}' \
  hook-pre-tool

# A digit-only bracket cannot match a letter, so `e[0-9]*.` is no spelling of
# `env.*` even though the word is read as a glob. Any bracket that can hold a
# letter still counts.
expect_json_status 0 "Bash sed capture group over e[0-9]* remains allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"orca snapshot | sed -n '\''s/.*ref=\\(e[0-9]*\\).*/@\\1/p'\''"}}' \
  hook-pre-tool

expect_json_status 2 "Bash glob e[n]* with a letter bracket is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat e[n]*.local"}}' \
  hook-pre-tool

expect_json_status 2 "Bash glob e[0-9n]* with a mixed bracket is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat e[0-9n]*.local"}}' \
  hook-pre-tool

expect_json_status 2 "Bash glob e[^0-9]* with a negated bracket is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat e[^0-9]*.local"}}' \
  hook-pre-tool

# Judged true blocks in the 2026-11-06 false-positive review. A count of
# matching lines still reads the file and answers a guess at a value; a path
# handed to another program is read by that program; a search after an
# unlisted command stays in the scan because that command may replace grep.
expect_json_status 2 "Bash grep -c over a dotenv file stays blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"grep -c '\''^API_KEY=.'\'' proj/.env.local"}}' \
  hook-pre-tool

expect_json_status 2 "Bash path of a key file handed to another program stays blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"tool upload --element e37 --files /home/u/.config/app/app-key.pem"}}' \
  hook-pre-tool

expect_json_status 2 "Bash search text after an unlisted pipeline command stays blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"tool snapshot --page p1 | grep -n '\''Private key (.pem)\"'\''"}}' \
  hook-pre-tool

# One `*` can expand over several characters of a deny entry, so a star after
# any pinned prefix still names the protected file.
expect_json_status 2 "Bash trailing star over a protected dotfile is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat .e*"}}' \
  hook-pre-tool

expect_json_status 2 "Bash trailing star after a longer home-dotfile prefix is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat ~/.net*"}}' \
  hook-pre-tool

expect_json_status 2 "Bash trailing star after a one-letter home-dotfile prefix is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat ~/.n*"}}' \
  hook-pre-tool

expect_json_status 2 "Bash mid-word star spanning several characters is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat ~/.n*c"}}' \
  hook-pre-tool

expect_json_status 2 "Bash word with several spanning stars is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat ~/.n*t*"}}' \
  hook-pre-tool

expect_json_status 2 "Bash star after a single-position glob prefix is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat ~/.?e*"}}' \
  hook-pre-tool

expect_json_status 2 "Bash star over a protected directory's files is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat ~/.aws/*"}}' \
  hook-pre-tool

expect_json_status 2 "Bash star over a protected directory component is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat ~/.config/*/hosts.yml"}}' \
  hook-pre-tool

expect_json_status 2 "Bash star inside the first of several protected components is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat ~/.c*/gh/hosts.yml"}}' \
  hook-pre-tool

# A dot-led word can also pin the entry's last letter after the star.
expect_json_status 2 "Bash leading star before a protected dotfile's last letter is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat .*v"}}' \
  hook-pre-tool

expect_json_status 2 "Bash leading star before a protected dotfile's last letters is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat ~/.*rc"}}' \
  hook-pre-tool

expect_json_status 0 "Bash benign glob remains allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"ls *.md"}}' \
  hook-pre-tool

# The spanning-star prefix must pin the entry's first name character, so a star
# in an ordinary regex or a bare wildcard does not read as a protected path.
expect_json_status 0 "Bash bare wildcard remains allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"ls *"}}' \
  hook-pre-tool

expect_json_status 0 "Bash any-character regex remains allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"sed '\''s/.*//'\'' notes.txt"}}' \
  hook-pre-tool

expect_json_status 0 "Bash whitespace-class regex remains allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"sed -E '\''s/\\s*$//'\'' notes.txt"}}' \
  hook-pre-tool

expect_json_status 0 "Bash star after an unrelated dot-directory prefix remains allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"ls .github/*"}}' \
  hook-pre-tool

# A shell star never matches `/`, so it cannot reach a file inside the
# protected directory it names.
expect_json_status 0 "Bash star after a protected directory prefix remains allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"ls -d ~/.config*"}}' \
  hook-pre-tool

expect_json_status 0 "Bash star after a protected directory name remains allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"ls -d ~/.aws*"}}' \
  hook-pre-tool

# Pinning a suffix needs a leading dot; without it a star names ordinary files.
expect_json_status 0 "Bash extension glob shared with a protected file name remains allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"ls *.json"}}' \
  hook-pre-tool

expect_json_status 0 "Bash any-character regex before a word remains allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"sed -n '\''s/.*version: //p'\'' notes.txt"}}' \
  hook-pre-tool

# A `[` opens a bracket expression that matches one character, so the word
# after it does not start a file name: a CSS attribute substring selector is
# not a star over an SSH key entry, quoted or not.
expect_json_status 0 "Bash single-quoted CSS attribute substring selector remains allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"tool query --selector '\''div[id*=\"amount\"] >> nth=0'\''"}}' \
  hook-pre-tool

expect_json_status 0 "Bash double-quoted CSS attribute substring selector remains allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"tool query --selector \"div[id*='\''amount'\'']\""}}' \
  hook-pre-tool

expect_json_status 0 "Bash piped CSS attribute substring selector remains allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"tool query --selector '\''td[id*=\"x\"]'\'' 2>&1 | tail -1"}}' \
  hook-pre-tool

expect_json_status 0 "Bash chained CSS attribute substring selectors remain allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"tool query --selector '\''div[id*=\"a\"][id*=\"b\"]'\''"}}' \
  hook-pre-tool

expect_json_status 0 "Bash unquoted CSS attribute substring selector remains allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"tool query --selector div[id*=x]"}}' \
  hook-pre-tool

expect_json_status 0 "Bash CSS attribute prefix selector remains allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"tool query --selector '\''div[id^=\"x\"]'\''"}}' \
  hook-pre-tool

expect_json_status 0 "Bash CSS class substring selector remains allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"tool query --selector '\''div[class*=\"x\"]'\''"}}' \
  hook-pre-tool

expect_json_status 2 "Bash star after an SSH key prefix is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat id*"}}' \
  hook-pre-tool

expect_json_status 2 "Bash star after an SSH key prefix in the SSH directory is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat ~/.ssh/id*"}}' \
  hook-pre-tool

expect_json_status 2 "Bash bracket glob that pins an SSH key prefix is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat ~/.ssh/[i]d*"}}' \
  hook-pre-tool

expect_json_status 2 "Bash bracket glob inside an SSH key prefix is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat ~/.ssh/i[d]*"}}' \
  hook-pre-tool

expect_json_status 0 "ripgrep negative glob over a denied extension is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"rg --files -g '\''!*.pem'\''"}}' \
  hook-pre-tool

expect_json_status 0 "command-wrapped ripgrep negative glob is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"command rg --files --glob='\''!*.pem'\''"}}' \
  hook-pre-tool

expect_json_status 2 "ripgrep positive glob over a denied extension remains blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"rg --files -g '\''*.pem'\''"}}' \
  hook-pre-tool

# A star that stands for one entry character must come with a pinned letter,
# and a jq filter's field names are not file operands. Each case runs through
# both hosts' native event shapes.
star_stand_in_cases="$TESTTMP/bash-star-stand-in.cases"
star_stand_in_dir="$TESTTMP/bash-star-stand-in"
mkdir -p "$star_stand_in_dir"
: >"$star_stand_in_cases"
for star_stand_in_fixtures in "$ROOT/tests/fixtures/bash-star-stand-in.json" \
  "$ROOT/tests/fixtures/bash-jq-field-names.json"; do
  if jq -e 'type == "array" and length > 0' "$star_stand_in_fixtures" >/dev/null \
    && jq -c '.[]' "$star_stand_in_fixtures" >>"$star_stand_in_cases"; then
    ok "${star_stand_in_fixtures##*/} fixture corpus is valid and non-empty"
  else
    not_ok "${star_stand_in_fixtures##*/} fixture corpus is valid and non-empty"
  fi
done
while IFS= read -r star_stand_in_fixture; do
  star_stand_in_expected=$(printf '%s' "$star_stand_in_fixture" | jq -r '.expected_status')
  star_stand_in_name=$(printf '%s' "$star_stand_in_fixture" \
    | jq -r '.classification + ": " + .description')
  for star_stand_in_host in claude codex; do
    case "$star_stand_in_host" in
      codex) star_stand_in_shape='{tool_name:"Bash",tool_input:{command:$c,workdir:$d}}' ;;
      *) star_stand_in_shape='{tool_name:"Bash",tool_input:{command:$c},cwd:$d}' ;;
    esac
    printf '%s' "$star_stand_in_fixture" \
      | jq -c --arg d "$star_stand_in_dir" ".command as \$c | $star_stand_in_shape" \
      | AGENT_GUARD_HOOK_HOST=$star_stand_in_host "$AG_CLI" hook-pre-tool \
        >"$OUT" 2>"$ERR"
    star_stand_in_status=$?
    if [ "$star_stand_in_status" -eq "$star_stand_in_expected" ] \
      && { [ "$star_stand_in_expected" -eq 0 ] \
        || grep -Fq 'reason=bash_protected_path_text_match' "$ERR"; }; then
      ok "[$star_stand_in_host] $star_stand_in_name"
    else
      not_ok "[$star_stand_in_host] $star_stand_in_name (expected $star_stand_in_expected, got $star_stand_in_status)"
      sed 's/^/  stderr: /' "$ERR"
    fi
  done
done <"$star_stand_in_cases"

expect_json_status 2 "literal bang-prefixed denied path remains blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat '\''!secret.pem'\''"}}' \
  hook-pre-tool

expect_json_status 2 "negative glob does not hide a chained denied read" \
  '{"tool_name":"Bash","tool_input":{"command":"rg --files -g '\''!*.pem'\'' && cat secret.pem"}}' \
  hook-pre-tool

# The Bash path gate stays fail-closed on path-shaped text (#99). What it must
# not stay is opaque: a block has to name the deny-read entry that matched and
# the host tool for each job, without quoting the command. It must not offer a
# reworded retry: text rewritten to look unlike a path can still open the
# protected file (#507).
expect_stderr_contains() {
  expected_fragment=$1
  name=$2
  if grep -Fq "$expected_fragment" "$ERR"; then
    ok "$name"
  else
    not_ok "$name"
    sed 's/^/  stderr: /' "$ERR"
  fi
}

expect_stderr_missing() {
  unexpected_fragment=$1
  name=$2
  if grep -Fq "$unexpected_fragment" "$ERR"; then
    not_ok "$name"
    sed 's/^/  stderr: /' "$ERR"
  else
    ok "$name"
  fi
}

expect_json_status 2 "path-shaped echo operand stays blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"echo foo.key"}}' \
  hook-pre-tool
expect_stderr_contains "matched deny-read-paths entry '*.key'" \
  "Bash path block names the deny-read entry that matched"
expect_stderr_missing "in scanned text" \
  "Bash path block quotes no raw command text"
expect_stderr_missing "rewrite" \
  "Bash path block does not suggest a reworded retry"
expect_stderr_contains "Do not weaken the deny list or reshape the command to pass this check." \
  "Bash path block asks not to reshape the command"

expect_json_status 2 "yq selector false positive reports its deny-read entry" \
  '{"tool_name":"Bash","tool_input":{"command":"yq '\''.key'\'' d.yaml"}}' \
  hook-pre-tool
expect_stderr_contains "matched deny-read-paths entry '*.key'" \
  "yq selector block names the deny-read entry that matched"

expect_json_status 2 "URL path false positive reports its deny-read entry" \
  '{"tool_name":"Bash","tool_input":{"command":"curl https://example.com/a.pem"}}' \
  hook-pre-tool
expect_stderr_contains "matched deny-read-paths entry '*.pem'" \
  "URL block names the deny-read entry that matched"

expect_json_status 0 "allowed Bash command emits no deny-read diagnosis" \
  '{"tool_name":"Bash","tool_input":{"command":"ls *.md"}}' \
  hook-pre-tool
expect_stderr_missing "matched deny-read-paths entry" \
  "allowed Bash command emits no deny-read diagnosis"

# The diagnosis must not become a leak channel. Both wildcards in the match
# regex swallow whatever else shares the shell word: a deny entry's own trailing
# `*` (`.env*`) eats a URL query string, and the `<prefix>/` alternative eats a
# userinfo field or a directory component. An excerpt of the matched text can
# therefore carry a credential, and this branch exits before any scanner runs,
# so nothing downstream would redact it. The deny entry is public policy text
# and is the whole report. Token is runtime-generated: a committed literal would
# trip the repo's own scan-path CI. od -N is bounded and exits on its own; the
# tr|head urandom idiom hangs on runners that ignore SIGPIPE.
bash_diag_token=$(od -An -N18 -tx1 /dev/urandom | LC_ALL=C tr -d ' \n')

bash_diag_no_leak() { # $1 name, $2 command carrying the token
  expect_json_status 2 "$1 stays blocked" \
    "$(jq -nc --arg c "$2" '{tool_name:"Bash",tool_input:{command:$c}}')" \
    hook-pre-tool
  expect_stderr_missing "$bash_diag_token" "$1 leaks no credential to stderr"
}

bash_diag_no_leak "deny-entry wildcard eating a URL query" \
  "curl https://example.com/.env?token=$bash_diag_token"
bash_diag_no_leak "prefix wildcard eating a URL userinfo field" \
  "curl https://$bash_diag_token@example.com/.env"
bash_diag_no_leak "prefix wildcard eating a directory component" \
  "cat /home/$bash_diag_token/id_rsa"

# A quoted literal `git commit -m` message is data, not a file operand, but only
# while nothing on the line can redefine `git` (a function, alias, eval, source,
# hash or PATH change keeps the whole line in the scan). tests/
# message-value-prose.sh holds the shadowing controls.
expect_json_status 0 "a quoted git commit message is not a file operand" \
  '{"tool_name":"Bash","tool_input":{"command":"git commit -m '\''fix foo.key parse'\''"}}' \
  hook-pre-tool

expect_json_status 0 "a double-quoted git commit message is not a file operand" \
  '{"tool_name":"Bash","tool_input":{"command":"git commit -m \"fix foo.key parse\""}}' \
  hook-pre-tool

expect_json_status 2 "an unquoted git commit message is still scanned" \
  '{"tool_name":"Bash","tool_input":{"command":"git commit -m id_rsa"}}' \
  hook-pre-tool

expect_json_status 2 "attached git commit message operand is not exempt" \
  '{"tool_name":"Bash","tool_input":{"command":"git commit --message='\''drop secret.pem'\''"}}' \
  hook-pre-tool

expect_json_status 2 "git commit -F still treats its operand as a file" \
  '{"tool_name":"Bash","tool_input":{"command":"git commit -F secret.pem"}}' \
  hook-pre-tool

expect_json_status 2 "a shadowed git before a commit-shaped read stays blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"git() { cat \"$3\"; }; git commit -m id_rsa"}}' \
  hook-pre-tool

expect_json_status 2 "a commit-shaped operand chained to a real read stays blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"git commit -m ok && cat secret.pem"}}' \
  hook-pre-tool

expect_json_status 2 "Bash command literal secret is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"printf AGENT_GUARD_TEST_SECRET > leaked.txt"}}' \
  hook-pre-tool

expect_json_status 0 "myenv-like substring is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"echo myenvironment"}}' \
  hook-pre-tool

expect_json_status 0 "env VAR=value command form is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"env CGO_ENABLED=0 go build"}}' \
  hook-pre-tool

expect_json_status 2 "bare env is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"env"}}' \
  hook-pre-tool

expect_json_status 2 "git --no-verify is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"git commit --no-verify -m x"}}' \
  hook-pre-tool

expect_json_status 0 "git word plus commit text is not treated as git commit" \
  '{"tool_name":"Bash","tool_input":{"command":"git status && echo commit"}}' \
  hook-pre-tool

expect_json_status 2 "Read on tilde-path .env is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":"~/.env.local"}}' \
  hook-pre-tool

expect_json_status 2 "Read with leading ./ is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":"./.env"}}' \
  hook-pre-tool


expect_json_status 2 "Grep on explicit sensitive path is blocked" \
  '{"tool_name":"Grep","tool_input":{"pattern":"API_KEY","path":".env"}}' \
  hook-pre-tool

expect_json_status 2 "broad Grep content search for secrets is blocked" \
  '{"tool_name":"Grep","tool_input":{"pattern":"API_KEY","path":".","output_mode":"content"}}' \
  hook-pre-tool

expect_json_status 0 "broad Grep files-only search for secrets is allowed" \
  '{"tool_name":"Grep","tool_input":{"pattern":"API_KEY","path":".","output_mode":"files_with_matches"}}' \
  hook-pre-tool

expect_json_status 0 "broad Grep content search for benign text is allowed" \
  '{"tool_name":"Grep","tool_input":{"pattern":"TODO","path":".","output_mode":"content"}}' \
  hook-pre-tool

# #187: a Grep content pattern is a regex, not a read target; only path-shaped
# fields (path, glob) and unknown fields go through the deny-path gate.
expect_json_status 0 "#187 Grep pattern that looks like a deny-listed name is allowed" \
  '{"tool_name":"Grep","tool_input":{"pattern":".key","path":"."}}' \
  hook-pre-tool

expect_json_status 0 "#187 Grep pattern ending in a deny-listed extension is allowed" \
  '{"tool_name":"Grep","tool_input":{"pattern":"foo.key"}}' \
  hook-pre-tool

expect_json_status 0 "#187 Grep pattern naming a deny-listed basename is allowed" \
  '{"tool_name":"Grep","tool_input":{"pattern":".env","path":".","output_mode":"files_with_matches"}}' \
  hook-pre-tool

expect_json_status 0 "#187 Grep pattern naming a deny-listed key file is allowed" \
  '{"tool_name":"Grep","tool_input":{"pattern":"id_rsa","path":"."}}' \
  hook-pre-tool

expect_json_status 2 "#187 Grep path on a deny-listed file still blocks with a benign pattern" \
  '{"tool_name":"Grep","tool_input":{"pattern":"TODO","path":".env"}}' \
  hook-pre-tool

expect_json_status 2 "#187 Grep glob selecting deny-listed files still blocks" \
  '{"tool_name":"Grep","tool_input":{"pattern":"TODO","path":".","glob":"*.pem"}}' \
  hook-pre-tool

expect_json_status 2 "#187 Grep unknown string field naming a deny-listed path still blocks" \
  '{"tool_name":"Grep","tool_input":{"pattern":"TODO","path":".","extra":"id_rsa"}}' \
  hook-pre-tool

expect_json_status 2 "#187 Glob pattern is a path glob and still blocks" \
  '{"tool_name":"Glob","tool_input":{"pattern":"*.pem","path":"."}}' \
  hook-pre-tool

expect_json_status 2 "#187 Glob pattern naming dotenv files still blocks" \
  '{"tool_name":"Glob","tool_input":{"pattern":".env*"}}' \
  hook-pre-tool

expect_json_status 2 "#187 Grep with a JSON-encoded tool_input still blocks on path" \
  '{"tool_name":"Grep","tool_input":"{\"pattern\":\"TODO\",\"path\":\".env\"}"}' \
  hook-pre-tool

expect_json_status 0 "#187 Grep with a JSON-encoded tool_input still exempts pattern" \
  '{"tool_name":"Grep","tool_input":"{\"pattern\":\".key\",\"path\":\".\"}"}' \
  hook-pre-tool

# The exemption covers a content regex only: an option-shaped pattern could make
# ripgrep read patterns FROM a file on a host that passes it positionally, and a
# non-string pattern is not a regex. Both stay under the every-leaf gate.
expect_json_status 2 "#187 Grep option-shaped pattern naming a deny-listed file still blocks" \
  '{"tool_name":"Grep","tool_input":{"pattern":"--file=.env","path":"."}}' \
  hook-pre-tool

expect_json_status 2 "#187 Grep short-option pattern naming a deny-listed file still blocks" \
  '{"tool_name":"Grep","tool_input":{"pattern":"-f.env","path":"."}}' \
  hook-pre-tool

expect_json_status 2 "#187 Grep object-valued pattern naming a deny-listed path still blocks" \
  '{"tool_name":"Grep","tool_input":{"pattern":{"path":".env"}}}' \
  hook-pre-tool

expect_json_status 2 "#187 Grep array-valued pattern naming a deny-listed path still blocks" \
  '{"tool_name":"Grep","tool_input":{"pattern":[".env"]}}' \
  hook-pre-tool

expect_json_status 2 "#187 Grep secret-shaped pattern in broad content mode still blocks" \
  '{"tool_name":"Grep","tool_input":{"pattern":"private.key","path":".","output_mode":"content"}}' \
  hook-pre-tool

expect_json_status 2 "Codex Add File payload secret is blocked" \
  '{"tool_name":"apply_patch","tool_input":{"patch":"*** Begin Patch\n*** Add File: x\nAGENT_GUARD_TEST_SECRET\n*** End Patch"}}' \
  hook-pre-tool

expect_json_status 2 "Codex double-plus added secret is blocked" \
  '{"tool_name":"apply_patch","tool_input":{"patch":"*** Begin Patch\n*** Update File: x\n@@\n++AGENT_GUARD_TEST_SECRET\n*** End Patch"}}' \
  hook-pre-tool

# Issue #128: the unified-diff fallback (no *** Add/Update File: envelope) told a
# `+++ b/path` header from added content by SHAPE, so an added line whose content
# is `++ SECRET` — which git prefixes to `+++ SECRET` — was skipped as a header
# and never scanned. Drive the real hook with a plain unified diff so the fallback
# branch runs.
expect_json_status 2 "apply_patch unified-diff double-plus added secret is blocked" \
  '{"tool_name":"apply_patch","tool_input":{"patch":"diff --git a/secrets.txt b/secrets.txt\n--- a/secrets.txt\n+++ b/secrets.txt\n@@ -0,0 +1 @@\n+++ AGENT_GUARD_TEST_SECRET"}}' \
  hook-pre-tool

expect_json_status 2 "apply_patch unified-diff plain added secret is blocked" \
  '{"tool_name":"apply_patch","tool_input":{"patch":"diff --git a/secrets.txt b/secrets.txt\n--- a/secrets.txt\n+++ b/secrets.txt\n@@ -0,0 +1 @@\n+AGENT_GUARD_TEST_SECRET"}}' \
  hook-pre-tool

expect_json_status 0 "apply_patch unified-diff clean added content is allowed" \
  '{"tool_name":"apply_patch","tool_input":{"patch":"diff --git a/secrets.txt b/secrets.txt\n--- a/secrets.txt\n+++ b/secrets.txt\n@@ -0,0 +1 @@\n+example_token"}}' \
  hook-pre-tool

expect_json_status 2 "apply_patch Add File double-plus secret stays blocked" \
  '{"tool_name":"apply_patch","tool_input":{"patch":"*** Begin Patch\n*** Add File: x\n+++ AGENT_GUARD_TEST_SECRET\n*** End Patch"}}' \
  hook-pre-tool

expect_json_status 0 "apply_patch Add File double-plus clean content stays allowed" \
  '{"tool_name":"apply_patch","tool_input":{"patch":"*** Begin Patch\n*** Add File: x\n+++ example_token\n*** End Patch"}}' \
  hook-pre-tool

expect_json_status 2 "MCP input secret is blocked" \
  '{"tool_name":"mcp__server__tool","tool_input":{"token":"AGENT_GUARD_TEST_SECRET"}}' \
  hook-pre-tool

expect_json_status 2 "Agent delegation input secret is blocked" \
  '{"tool_name":"Agent","tool_input":{"subagent_type":"Explore","prompt":"inspect AGENT_GUARD_TEST_SECRET"}}' \
  hook-pre-tool

expect_json_status 2 "legacy Task delegation input secret is blocked" \
  '{"tool_name":"Task","tool_input":{"subagent_type":"Explore","prompt":"inspect AGENT_GUARD_TEST_SECRET"}}' \
  hook-pre-tool

expect_json_status 0 "benign Agent delegation input is allowed" \
  '{"tool_name":"Agent","tool_input":{"subagent_type":"Explore","prompt":"map the public API"}}' \
  hook-pre-tool

expect_json_status 2 "WebFetch file URL to sensitive path is blocked" \
  '{"tool_name":"WebFetch","tool_input":{"url":"file:///.env","prompt":"summarize"}}' \
  hook-pre-tool

expect_json_status 2 "WebSearch query with secret is blocked" \
  '{"tool_name":"WebSearch","tool_input":{"query":"AGENT_GUARD_TEST_SECRET"}}' \
  hook-pre-tool

expect_json_status 0 "WebSearch benign query is allowed" \
  '{"tool_name":"WebSearch","tool_input":{"query":"agent guard documentation"}}' \
  hook-pre-tool

run_expect 0 "prompt assignment errors follow infrastructure policy" sh "$ROOT/tests/prompt-assignment-failure.sh"

# --- Prompt guard (hook-user-prompt) ---------------------------------------
# Ground truth: default mode must block a secret-bearing prompt on BOTH hosts
# and must pass a benign prompt untouched. Neither host supports rewriting the
# submitted prompt, so mask degrades to block everywhere; warn passes with a
# host-shaped notice. The PII input gate runs independently of the secret mode.
# Runtime-generated fake credential value: a committed literal would trip the
# repo's own CI secret scan. The probe keys off the DB_PASSWORD name, and the
# mock gitleaks deliberately does not match it (these cases test the probe).
# od -N reads a bounded amount and exits on its own; the tr|head urandom idiom
# hangs on runners that ignore SIGPIPE (tr never learns the reader is gone).
prompt_guard_fake_value=$(od -An -N12 -tx1 /dev/urandom | LC_ALL=C tr -d ' \n')
prompt_guard_env_json=$(jq -nc --arg v "$prompt_guard_fake_value" \
  '{prompt: ("pasted .env:\nDB_PASSWORD=" + $v)}')
prompt_guard_placeholders_json=$(jq -nc --arg prompt \
  'API_KEY=example_token
TOKEN="Example-Key"
CLIENT_SECRET=DUMMY_SECRET
PASSWORD=not-a-real-password' \
  '{prompt:$prompt}')
prompt_guard_placeholder_lookalike_json=$(jq -nc \
  --arg prompt 'API_KEY=example_token_value_long' '{prompt:$prompt}')

# Values another tool already masked are not credentials; a real-shaped body
# after the same prefix still is. The bodies are generated at run time so no
# committed literal resembles a live token.
prompt_guard_masked_json=$(jq -nc --arg prompt \
  'gh auth status
  - Token: ghu_****************************
  - Token: github_pat_xxxxxxxxxxxxxxxxxxxxxxxx
password: <redacted>
token: ***
Token: ghp_••••••••••••
api_key: sk-XXXXXXXXXXXX
secret:
running: false
type: agent' \
  '{prompt:$prompt}')
prompt_guard_token_body=$(od -An -N20 -tx1 /dev/urandom | LC_ALL=C tr -d ' \n')
prompt_guard_real_ghu_json=$(jq -nc --arg v "$prompt_guard_token_body" \
  '{prompt: ("Token: ghu_" + $v)}')
prompt_guard_partial_mask_json=$(jq -nc --arg v "$prompt_guard_token_body" \
  '{prompt: ("Token: ghu_****" + $v)}')
prompt_guard_real_pat_json=$(jq -nc --arg v "$prompt_guard_token_body" \
  '{prompt: ("token=github_pat_" + $v)}')
prompt_guard_generic_json=$(jq -nc --arg v "$prompt_guard_token_body" \
  '{prompt: ("password: " + $v)}')

for pg_h in claude codex; do
  run_expect 2 "prompt guard blocks a pasted secret by default ($pg_h)" \
    prompt_guard_case "$pg_h" '' '' '{"prompt":"my key is AGENT_GUARD_TEST_SECRET"}'

  run_expect 2 "prompt guard blocks a pasted env-style assignment ($pg_h)" \
    prompt_guard_case "$pg_h" '' '' "$prompt_guard_env_json"

  run_expect 0 "prompt guard allows exact documentation placeholders ($pg_h)" \
    prompt_guard_case "$pg_h" '' '' "$prompt_guard_placeholders_json"

  run_expect 2 "prompt guard blocks a decorated placeholder lookalike ($pg_h)" \
    prompt_guard_case "$pg_h" '' '' "$prompt_guard_placeholder_lookalike_json"

  run_expect 0 "prompt guard allows masked token samples and empty values ($pg_h)" \
    prompt_guard_case "$pg_h" '' '' "$prompt_guard_masked_json"

  run_expect 2 "prompt guard blocks a real-shaped ghu_ token ($pg_h)" \
    prompt_guard_case "$pg_h" '' '' "$prompt_guard_real_ghu_json"

  run_expect 2 "prompt guard blocks a partly masked token with a real tail ($pg_h)" \
    prompt_guard_case "$pg_h" '' '' "$prompt_guard_partial_mask_json"

  run_expect 2 "prompt guard blocks a real-shaped github_pat_ token ($pg_h)" \
    prompt_guard_case "$pg_h" '' '' "$prompt_guard_real_pat_json"

  run_expect 2 "prompt guard blocks a generic high-entropy password ($pg_h)" \
    prompt_guard_case "$pg_h" '' '' "$prompt_guard_generic_json"

  prompt_guard_case "$pg_h" '' '' '{"prompt":"please refactor the login handler"}' >"$OUT" 2>"$ERR"
  if [ $? -eq 0 ] && [ ! -s "$OUT" ]; then
    ok "prompt guard passes a benign prompt silently ($pg_h)"
  else
    not_ok "prompt guard passes a benign prompt silently ($pg_h)"
    sed 's/^/  stdout: /' "$OUT"; sed 's/^/  stderr: /' "$ERR"
  fi

  prompt_guard_case "$pg_h" off '' '{"prompt":"my key is AGENT_GUARD_TEST_SECRET"}' >"$OUT" 2>"$ERR"
  if [ $? -eq 0 ] && [ ! -s "$OUT" ]; then
    ok "prompt guard off mode is a no-op ($pg_h)"
  else
    not_ok "prompt guard off mode is a no-op ($pg_h)"
    sed 's/^/  stdout: /' "$OUT"; sed 's/^/  stderr: /' "$ERR"
  fi

  # No host documents prompt rewriting, so mask must degrade to a block with a
  # message naming the degrade; emitting ignored JSON would silently fail open.
  prompt_guard_case "$pg_h" mask '' '{"prompt":"my key is AGENT_GUARD_TEST_SECRET"}' >"$OUT" 2>"$ERR"
  if [ $? -eq 2 ] && grep -qi 'degrades to block' "$ERR" && ! grep -q 'updatedPrompt' "$OUT"; then
    ok "prompt guard mask mode degrades to block ($pg_h)"
  else
    not_ok "prompt guard mask mode degrades to block ($pg_h)"
    sed 's/^/  stdout: /' "$OUT"; sed 's/^/  stderr: /' "$ERR"
  fi

  run_expect 0 "prompt guard mask mode leaves a benign prompt untouched ($pg_h)" \
    prompt_guard_case "$pg_h" mask '' '{"prompt":"benign prompt with no secrets"}'

  run_expect 2 "prompt guard dies loudly on an unsupported mode ($pg_h)" \
    prompt_guard_case "$pg_h" nonsense '' '{"prompt":"hello"}'
done

# Claude Code also submits messages nobody typed (a background task's
# notification, a subagent hand-back). Blocking one must still block, name what
# was lost without echoing the value, and tell the model on the next prompt
# that passes; an ordinary blocked prompt queues nothing.
injected_case() { # $1 session id, $2 prompt
  jq -nc --arg s "$1" --arg p "$2" '{session_id:$s, prompt:$p}' \
    | AGENT_GUARD_HOOK_HOST=claude AGENT_GUARD_PROMPT_GUARD_MODE= AGENT_GUARD_PII_HOOK_MODE= \
      AGENT_GUARD_WARNING_DIR="$TESTTMP/injected-warnings" \
      "$AG_CLI" hook-user-prompt
}
injected_handback=$(printf '<agent-message from="a1b2c3d4">\n[Subagent hand-back] The report follows:\n  DB_PASSWORD=%s\n' "$prompt_guard_fake_value")
injected_case inj-handback "$injected_handback" >"$OUT" 2>"$ERR"
if [ $? -eq 2 ] && grep -q 'blocked a subagent hand-back from agent a1b2c3d4' "$ERR" \
   && grep -q 'KEY=value or key: value assignment' "$ERR" \
   && ! grep -q "$prompt_guard_fake_value" "$ERR" "$OUT"; then
  ok "prompt guard names a blocked subagent hand-back without its value"
else
  not_ok "prompt guard names a blocked subagent hand-back without its value"
  sed 's/^/  stdout: /' "$OUT"; sed 's/^/  stderr: /' "$ERR"
fi
injected_case inj-handback 'what happened to the report?' >"$OUT" 2>"$ERR"
if [ $? -eq 0 ] \
   && jq -e '.hookSpecificOutput.additionalContext
             | test("blocked a subagent hand-back from agent a1b2c3d4 earlier")
               and test("ask agent a1b2c3d4 to resend")' "$OUT" >/dev/null 2>&1 \
   && ! grep -q "$prompt_guard_fake_value" "$OUT"; then
  ok "prompt guard tells the model about a blocked hand-back on the next prompt"
else
  not_ok "prompt guard tells the model about a blocked hand-back on the next prompt"
  sed 's/^/  stdout: /' "$OUT"; sed 's/^/  stderr: /' "$ERR"
fi
injected_case inj-handback 'and now?' >"$OUT" 2>"$ERR"
if [ $? -eq 0 ] && [ ! -s "$OUT" ]; then
  ok "prompt guard delivers a blocked-injection notice once"
else
  not_ok "prompt guard delivers a blocked-injection notice once"
  sed 's/^/  stdout: /' "$OUT"; sed 's/^/  stderr: /' "$ERR"
fi

injected_task_file=/tmp/claude-1/-repo/0a1b2c3d-0000-4000-8000-000000000000/tasks/b9x8y7.output
injected_task=$(printf '<task-notification>\n<task-id>b9x8y7</task-id>\n<output-file>%s</output-file>\n<status>completed</status>\n<result>my key is AGENT_GUARD_TEST_SECRET</result>\n</task-notification>' "$injected_task_file")
injected_case inj-task "$injected_task" >"$OUT" 2>"$ERR"
if [ $? -eq 2 ] && grep -q 'background task notification (task b9x8y7)' "$ERR" \
   && grep -q 'gitleaks rule' "$ERR" && grep -qF "read $injected_task_file with the Read tool" "$ERR" \
   && ! grep -q 'AGENT_GUARD_TEST_SECRET' "$ERR" "$OUT"; then
  ok "prompt guard points a blocked task notification at its output file"
else
  not_ok "prompt guard points a blocked task notification at its output file"
  sed 's/^/  stdout: /' "$OUT"; sed 's/^/  stderr: /' "$ERR"
fi
injected_case inj-task 'continue' >/dev/null 2>&1
injected_forged=$(printf '<task-notification>\n<task-id>b9x8y7</task-id>\n<output-file>/etc/b9x8y7.output</output-file>\n<result>my key is AGENT_GUARD_TEST_SECRET</result>\n</task-notification>')
injected_case inj-forged "$injected_forged" >"$OUT" 2>"$ERR"
if [ $? -eq 2 ] && grep -q 'read that task output file' "$ERR" && ! grep -q '/etc/' "$ERR"; then
  ok "prompt guard does not echo an output path outside the task layout"
else
  not_ok "prompt guard does not echo an output path outside the task layout"
  sed 's/^/  stdout: /' "$OUT"; sed 's/^/  stderr: /' "$ERR"
fi

# Ids and the output path reach the block reason, the queue file and the
# model, so a secret-like or overlong one is dropped, not echoed.
injected_long_id=abcdefghijklmnopqrstuvwxyz0123456789
for injected_secretish in \
  "$(printf '<agent-message from="AGENT_GUARD_TEST_SECRET">\n[Subagent hand-back] The report follows:\n  my key is AGENT_GUARD_TEST_SECRET\n')" \
  "$(printf '<agent-message from="%s">\n[Subagent hand-back] The report follows:\n  my key is AGENT_GUARD_TEST_SECRET\n' "$injected_long_id")" \
  "$(printf '<task-notification>\n<task-id>AGENT_GUARD_TEST_SECRET</task-id>\n<result>my key is AGENT_GUARD_TEST_SECRET</result>\n</task-notification>')" \
  "$(printf '<task-notification>\n<task-id>b1</task-id>\n<output-file>/tmp/AGENT_GUARD_TEST_SECRET/x/tasks/b1.output</output-file>\n<result>my key is AGENT_GUARD_TEST_SECRET</result>\n</task-notification>')"; do
  rm -rf "$TESTTMP/injected-warnings"
  injected_case inj-secretish "$injected_secretish" >"$OUT" 2>"$ERR"
  injected_block_status=$?
  injected_queue=$(cat "$TESTTMP"/injected-warnings/blocked-injection-* 2>/dev/null)
  injected_case inj-secretish 'next' >"$OUT.next" 2>/dev/null
  if [ "$injected_block_status" -eq 2 ] && [ -n "$injected_queue" ] \
     && ! grep -q "AGENT_GUARD_TEST_SECRET\|$injected_long_id" "$ERR" "$OUT.next" \
     && ! printf '%s' "$injected_queue" | grep -q "AGENT_GUARD_TEST_SECRET\|$injected_long_id" \
     && jq -e '.hookSpecificOutput.additionalContext | test("blocked a ")' "$OUT.next" >/dev/null 2>&1; then
    ok "prompt guard drops a secret-like or overlong id or path from the notice"
  else
    not_ok "prompt guard drops a secret-like or overlong id or path from the notice"
    sed 's/^/  stderr: /' "$ERR"; sed 's/^/  next: /' "$OUT.next"
  fi
done

# The queue is read back into the model's context, so a warnings directory
# that is not private to this user is refused rather than trusted.
mkdir -p "$TESTTMP/injected-shared"
chmod 755 "$TESTTMP/injected-shared"
printf '%s' "$injected_handback" | jq -Rsc '{session_id:"inj-shared", prompt:.}' \
  | AGENT_GUARD_HOOK_HOST=claude AGENT_GUARD_PROMPT_GUARD_MODE= AGENT_GUARD_PII_HOOK_MODE= \
    AGENT_GUARD_WARNING_DIR="$TESTTMP/injected-shared" \
    "$AG_CLI" hook-user-prompt >"$OUT" 2>"$ERR"
injected_shared_status=$?
if [ "$injected_shared_status" -eq 2 ] && [ -z "$(ls -A "$TESTTMP/injected-shared")" ]; then
  ok "prompt guard queues nothing in a warnings directory that is not 0700"
else
  not_ok "prompt guard queues nothing in a warnings directory that is not 0700"
  ls -la "$TESTTMP/injected-shared"
fi

injected_case inj-human 'my key is AGENT_GUARD_TEST_SECRET' >"$OUT" 2>"$ERR"
injected_status=$?
injected_case inj-human 'retrying without it' >"$OUT" 2>"$ERR"
injected_next_status=$?
if [ "$injected_status" -eq 2 ] && [ "$injected_next_status" -eq 0 ] && [ ! -s "$OUT" ]; then
  ok "prompt guard queues no notice for a typed prompt"
else
  not_ok "prompt guard queues no notice for a typed prompt"
  sed 's/^/  stdout: /' "$OUT"; sed 's/^/  stderr: /' "$ERR"
fi

# Prose from real hand-backs that the assignment probe blocked: a placeholder
# in angle brackets, and a config word with a Korean particle glued on. The
# same shapes with a random value must keep blocking.
injected_random_letters=$(od -An -N20 -tu1 /dev/urandom \
  | awk '{ for (i = 1; i <= NF; i++) printf "%c", 97 + $i % 26 }')
for prose in \
  '- the docs say refresh-token: enabled가 켜져 있으면 silent refresh 합니다.' \
  '- values look like `x-access-token:<token>` in the config' \
  '- set `api_token: <your-api-token>`, then rerun' \
  '- 값은 refresh-token: <token>, 그리고 저장' \
  '- the flag is api_token: true가 켜져 있으면'; do
  run_expect 0 "prompt guard allows prose: $prose" \
    prompt_guard_case claude '' '' "$(jq -nc --arg p "$prose" '{prompt:$p}')"
done
recall_n=0
for recall in \
  "- api_token: <$injected_random_letters>" \
  "- refresh-token: ${prompt_guard_fake_value}가 켜져 있으면" \
  "- refresh-token: enabled$prompt_guard_fake_value" \
  "- api_token: $prompt_guard_fake_value."; do
  recall_n=$((recall_n + 1))
  run_expect 2 "prompt guard still blocks a random value in a prose shape ($recall_n)" \
    prompt_guard_case claude '' '' "$(jq -nc --arg p "$recall" '{prompt:$p}')"
done

# A config word or placeholder with a non-prose suffix, and an arbitrary word
# in angle brackets, are values: only quoting, a comma and a known particle
# come off before the benign checks. Both the prompt guard and output masking
# share the classifier.
for suffixed in 'true비밀' 'none패스워드' 'Enabled!' 'disabled.' 'dummy_password!' \
                '<aBcDeFgHiJkL>' '<correct-horse-battery>'; do
  run_expect 2 "prompt guard blocks a suffixed or non-placeholder value: $suffixed" \
    prompt_guard_case claude '' '' "$(jq -nc --arg p "- set api_token: $suffixed" '{prompt:$p}')"
  jq -nc --arg t "api_token: $suffixed" \
    '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$t,stderr:"",interrupted:false,isImage:false}}' \
    | (cd "$TMP_ROOT" && AGENT_GUARD_HOOK_HOST=claude \
        "$AG_CLI" hook-post-tool) >"$OUT" 2>"$ERR"
  if [ $? -eq 0 ] && grep -q 'REDACTED' "$OUT" && ! grep -qF -- "$suffixed" "$OUT"; then
    ok "post-tool masks a suffixed or non-placeholder value: $suffixed"
  else
    not_ok "post-tool masks a suffixed or non-placeholder value: $suffixed"
    sed 's/^/  out: /' "$OUT"
  fi
done

# A malformed host payload is an infrastructure failure, not a benign empty
# prompt. In particular, the opt-in closed policy must not collapse a jq parse
# error inside command substitution into prompt="" and return success.
malformed_prompt_json=$(printf '{"prompt":"pasted DB_PASSWORD=%s"' "$prompt_guard_fake_value")
printf '%s' "$malformed_prompt_json" \
  | AGENT_GUARD_HOOK_HOST=claude AGENT_GUARD_INFRA_FAILURE_MODE=closed \
    AGENT_GUARD_WARNING_DIR="$TESTTMP/prompt-malformed-closed" \
    "$AG_CLI" hook-user-prompt >"$OUT" 2>"$ERR"
malformed_prompt_status=$?
if [ "$malformed_prompt_status" -eq 2 ] && [ ! -s "$OUT" ] \
   && grep -q 'prompt hook input could not be parsed' "$ERR"; then
  ok "prompt guard closed policy blocks a malformed host payload"
else
  not_ok "prompt guard closed policy blocks malformed input (status $malformed_prompt_status)"
  sed 's/^/  stdout: /' "$OUT"; sed 's/^/  stderr: /' "$ERR"
fi

# The default open policy may continue, but it must emit one valid host-shaped
# notice instead of treating the parse failure as a clean prompt.
printf '%s' "$malformed_prompt_json" \
  | AGENT_GUARD_HOOK_HOST=codex AGENT_GUARD_INFRA_FAILURE_MODE=open \
    AGENT_GUARD_WARNING_DIR="$TESTTMP/prompt-malformed-open" \
    "$AG_CLI" hook-user-prompt >"$OUT" 2>"$ERR"
malformed_prompt_status=$?
if [ "$malformed_prompt_status" -eq 0 ] \
   && [ "$(jq -s 'length' <"$OUT" 2>/dev/null)" = 1 ] \
   && jq -e '.hookSpecificOutput.additionalContext
             | contains("prompt hook input could not be parsed")' "$OUT" >/dev/null 2>&1; then
  ok "prompt guard open policy reports a malformed host payload once"
else
  not_ok "prompt guard open policy reports malformed input (status $malformed_prompt_status)"
  sed 's/^/  stdout: /' "$OUT"; sed 's/^/  stderr: /' "$ERR"
fi

# warn emits the host-appropriate notice shape: Claude renders systemMessage;
# Codex documents hookSpecificOutput.additionalContext as its context channel.
prompt_guard_case claude warn '' '{"prompt":"my key is AGENT_GUARD_TEST_SECRET"}' >"$OUT" 2>"$ERR"
if [ $? -eq 0 ] && grep -q 'systemMessage' "$OUT"; then
  ok "prompt guard warn mode passes with a systemMessage notice (claude)"
else
  not_ok "prompt guard warn mode passes with a systemMessage notice (claude)"
  sed 's/^/  stdout: /' "$OUT"; sed 's/^/  stderr: /' "$ERR"
fi

prompt_guard_case codex warn '' '{"prompt":"my key is AGENT_GUARD_TEST_SECRET"}' >"$OUT" 2>"$ERR"
if [ $? -eq 0 ] && grep -q 'additionalContext' "$OUT" && ! grep -q 'systemMessage' "$OUT"; then
  ok "prompt guard warn mode passes with an additionalContext notice (codex)"
else
  not_ok "prompt guard warn mode passes with an additionalContext notice (codex)"
  sed 's/^/  stdout: /' "$OUT"; sed 's/^/  stderr: /' "$ERR"
fi

# The PII gate is governed by AGENT_GUARD_PII_HOOK_MODE alone: it must fire even
# when the secret guard is off, and an invalid PII mode must die loudly instead
# of silently disabling the gate (die inside $() only kills a subshell).
run_expect 2 "prompt PII gate blocks an SSN even with the secret guard off" \
  prompt_guard_case claude off block '{"prompt":"my ssn is 123-45-6789"}'

run_expect 2 "prompt PII mask mode hard-blocks Tier-2 PII" \
  prompt_guard_case claude '' mask '{"prompt":"card 4111 1111 1111 1111"}'

run_expect 0 "prompt PII mask mode lets Tier-1 PII through" \
  prompt_guard_case claude '' mask '{"prompt":"mail bob@example.com about the release"}'

run_expect 2 "prompt guard dies loudly on an unsupported PII mode" \
  prompt_guard_case claude '' Bogus '{"prompt":"hello"}'

# A scanner-infrastructure failure must not clobber the configured mode: with a
# broken gitleaks and the explicit open policy, warn stays warn (the assignment
# probe still detects) instead of silently hardening into a block.
#
# The same run is the ground truth for the ONE-response rule. This path raises
# an infrastructure notice AND a warn message, and a hook may write at most one
# top-level JSON object: emitting the notice at the point of failure left two
# concatenated documents on stdout, so a host parsing stdout as one document
# dropped the promised warning entirely. Assert a single document that still
# carries both facts — `grep systemMessage` alone passes on the broken shape.
printf '%s\n' \
  '#!/bin/sh' \
  'case "${1:-}" in' \
  '  version) printf "%s\\n" "8.30.1"; exit 0 ;;' \
  '  *) exit 3 ;;' \
  'esac' >"$MOCK_BIN/gitleaks-broken"
chmod +x "$MOCK_BIN/gitleaks-broken"
prompt_infra_case() { # $1 host, $2 warning dir
  printf '%s' "$prompt_guard_env_json" \
    | AGENT_GUARD_HOOK_HOST="$1" AGENT_GUARD_PROMPT_GUARD_MODE=warn \
      AGENT_GUARD_INFRA_FAILURE_MODE=open \
      AGENT_GUARD_GITLEAKS_BIN="$MOCK_BIN/gitleaks-broken" \
      AGENT_GUARD_WARNING_DIR="$2" \
      "$AG_CLI" hook-user-prompt
}

prompt_infra_case claude "$TESTTMP/prompt-warn-dir" >"$OUT" 2>"$ERR"
if [ $? -eq 0 ] && grep -q 'systemMessage' "$OUT"; then
  ok "prompt guard warn mode survives a scanner infrastructure failure"
else
  not_ok "prompt guard warn mode survives a scanner infrastructure failure"
  sed 's/^/  stdout: /' "$OUT"; sed 's/^/  stderr: /' "$ERR"
fi
if [ "$(jq -s 'length' <"$OUT" 2>/dev/null)" = 1 ] \
   && jq -e '.systemMessage | test("scanner failed") and test("PROMPT_GUARD_MODE=warn")' "$OUT" >/dev/null 2>&1 \
   && jq -e '.hookSpecificOutput.additionalContext
             | test("scanner failed") and test("PROMPT_GUARD_MODE=warn")' "$OUT" >/dev/null 2>&1; then
  ok "prompt guard emits one response carrying both the infra notice and the warning (claude)"
else
  not_ok "prompt guard emits one response carrying both the infra notice and the warning (claude)"
  sed 's/^/  stdout: /' "$OUT"
fi

prompt_infra_case codex "$TESTTMP/prompt-warn-dir-codex" >"$OUT" 2>"$ERR"
if [ $? -eq 0 ] && [ "$(jq -s 'length' <"$OUT" 2>/dev/null)" = 1 ] \
   && ! grep -q 'systemMessage' "$OUT" \
   && jq -e '.hookSpecificOutput.additionalContext
             | test("scanner failed") and test("PROMPT_GUARD_MODE=warn")' "$OUT" >/dev/null 2>&1; then
  ok "prompt guard emits one response carrying both the infra notice and the warning (codex)"
else
  not_ok "prompt guard emits one response carrying both the infra notice and the warning (codex)"
  sed 's/^/  stdout: /' "$OUT"
fi

# Block mode after the same infrastructure failure must not leave a stray
# response object on stdout either: exit 2 carries the reason on stderr.
printf '%s' "$prompt_guard_env_json" \
  | AGENT_GUARD_HOOK_HOST=claude AGENT_GUARD_GITLEAKS_BIN="$MOCK_BIN/gitleaks-broken" \
    AGENT_GUARD_INFRA_FAILURE_MODE=open \
    AGENT_GUARD_WARNING_DIR="$TESTTMP/prompt-warn-dir-block" \
    "$AG_CLI" hook-user-prompt >"$OUT" 2>"$ERR"
if [ $? -eq 2 ] && [ ! -s "$OUT" ] && grep -q 'scanner failed' "$ERR"; then
  ok "prompt guard block mode writes no stdout response after an infra failure"
else
  not_ok "prompt guard block mode writes no stdout response after an infra failure"
  sed 's/^/  stdout: /' "$OUT"; sed 's/^/  stderr: /' "$ERR"
fi

# An oversized prompt must not burn the host hook timeout in the assignment
# probe (super-linear on one large leaf): above the shared scan cap the probe
# is skipped and the infra-failure policy applies — open passes with the
# gitleaks verdict, closed blocks.
big_prompt_payload=$(LC_ALL=C awk 'BEGIN {
  for (i = 0; i < 8000; i++)
    printf "line %d of an innocuous log dump with nothing sensitive\n", i
}' | jq -Rsc '{prompt: .}')
big_prompt_start=$(date +%s)
printf '%s' "$big_prompt_payload" \
  | AGENT_GUARD_HOOK_HOST=claude AGENT_GUARD_WARNING_DIR="$TESTTMP/prompt-cap-dir" \
    AGENT_GUARD_INFRA_FAILURE_MODE=open \
    "$AG_CLI" hook-user-prompt >"$OUT" 2>"$ERR"
big_prompt_status=$?
big_prompt_elapsed=$(( $(date +%s) - big_prompt_start ))
if [ "$big_prompt_status" -eq 0 ] && [ "$big_prompt_elapsed" -le 8 ]; then
  ok "prompt guard skips the probe above the scan cap within the hook budget (${big_prompt_elapsed}s)"
else
  not_ok "prompt guard skips the probe above the scan cap within the hook budget (status $big_prompt_status, ${big_prompt_elapsed}s)"
  sed 's/^/  stderr: /' "$ERR"
fi

# Every tool/stop hook must reject malformed JSON independently of the scanner
# infrastructure policy. The input cannot be inspected safely, so default-open
# must not forward it and repeated failures must each remain visible.
for malformed_case in \
  'hook-pre-tool:PreToolUse' \
  'hook-post-tool:PostToolUse' \
  'hook-stop:Stop'; do
  malformed_cmd=${malformed_case%%:*}
  malformed_event=${malformed_case#*:}
  printf '%s' '{not-json' \
    | AGENT_GUARD_INFRA_FAILURE_MODE=closed \
      AGENT_GUARD_WARNING_DIR="$TESTTMP/malformed-$malformed_cmd-closed" \
      "$AG_CLI" "$malformed_cmd" >"$OUT" 2>"$ERR"
  malformed_status=$?
  if [ "$malformed_status" -eq 2 ] \
     && grep -q "$malformed_event hook input was not a JSON object" "$ERR"; then
    ok "$malformed_cmd closed policy blocks malformed JSON"
  else
    not_ok "$malformed_cmd closed policy blocks malformed JSON (status $malformed_status)"
    sed 's/^/  stdout: /' "$OUT"
    sed 's/^/  stderr: /' "$ERR"
  fi

  printf '%s' '[]' \
    | AGENT_GUARD_INFRA_FAILURE_MODE=open \
      AGENT_GUARD_WARNING_DIR="$TESTTMP/malformed-$malformed_cmd-open" \
      "$AG_CLI" "$malformed_cmd" >"$OUT" 2>"$ERR"
  malformed_status=$?
  if [ "$malformed_status" -eq 2 ] \
     && grep -q "$malformed_event hook input was not a JSON object" "$ERR"; then
    ok "$malformed_cmd blocks a non-object JSON payload under open infrastructure policy"
  else
    not_ok "$malformed_cmd blocks a non-object JSON payload under open infrastructure policy (status $malformed_status)"
    sed 's/^/  stdout: /' "$OUT"
    sed 's/^/  stderr: /' "$ERR"
  fi
done

# A process of that object check killed by a signal is not malformed input:
# jq is asked once more, and a second death follows the event's
# infrastructure-failure policy. The stand-in jq dies by SIGSEGV, for the
# object check only, as many times as its count file says. The inputs are over
# the field cache limit, so every hook reaches the check.
CRASH_JQ_DIR="$TESTTMP/crash-jq"
mkdir -p "$CRASH_JQ_DIR/bin" "$CRASH_JQ_DIR/cwd"
{
  printf '%s\n' '#!/bin/sh'
  printf '%s\n' 'case "$*" in'
  printf '%s\n' '  *"type == \"object\""*)'
  printf '%s\n' '    left=0'
  printf '%s\n' '    IFS= read -r left <"${CRASH_JQ_LEFT:?}" || :'
  printf '%s\n' '    if [ "$left" -gt 0 ]; then'
  printf '%s\n' '      echo $((left - 1)) >"$CRASH_JQ_LEFT"'
  printf '%s\n' '      kill -s SEGV $$'
  printf '%s\n' '    fi ;;'
  printf '%s\n' 'esac'
  printf '%s\n' 'exec "${AGENT_GUARD_TEST_REAL_JQ:?}" "$@"'
} >"$CRASH_JQ_DIR/bin/jq"
chmod +x "$CRASH_JQ_DIR/bin/jq"
LC_ALL=C awk 'BEGIN {
  for (i = 0; i < 4500; i++)
    printf "plain words of an ordinary reply, nothing to find here in line %d\n", i
}' >"$CRASH_JQ_DIR/pad"
crash_jq_input() {
  jq -nc --arg d "$CRASH_JQ_DIR/cwd" --rawfile p "$CRASH_JQ_DIR/pad" "$2" >"$CRASH_JQ_DIR/$1"
}
crash_jq_input stop '{session_id:"crash-jq",transcript_path:($d + "/transcript.jsonl"),cwd:$d,
  permission_mode:"default",hook_event_name:"Stop",stop_hook_active:false,last_assistant_message:$p}'
crash_jq_input pre '{session_id:"crash-jq",cwd:$d,hook_event_name:"PreToolUse",tool_name:"Read",
  tool_input:{file_path:($d + "/notes.txt"),note:$p}}'
crash_jq_input post '{session_id:"crash-jq",cwd:$d,hook_event_name:"PostToolUse",tool_name:"Read",
  tool_input:{file_path:($d + "/notes.txt")},
  tool_response:{type:"text",file:{filePath:($d + "/notes.txt"),content:$p}}}'
printf '%s' '[]' >"$CRASH_JQ_DIR/array"
# $1 hook command, $2 input, $3 deaths, $4 policy (empty: unset). Sets
# crash_jq_status and crash_jq_left, the deaths the stand-in still owes.
crash_jq_run() {
  echo "$3" >"$CRASH_JQ_DIR/left"
  rm -rf "$CRASH_JQ_DIR/warn"
  (
    unset AGENT_GUARD_INFRA_FAILURE_MODE
    [ -z "$4" ] || export AGENT_GUARD_INFRA_FAILURE_MODE="$4"
    cd "$CRASH_JQ_DIR/cwd" || exit 97
    PATH="$CRASH_JQ_DIR/bin:$PATH" AGENT_GUARD_TEST_REAL_JQ="$REAL_JQ" \
      CRASH_JQ_LEFT="$CRASH_JQ_DIR/left" AGENT_GUARD_HOOK_HOST=claude \
      AGENT_GUARD_WARNING_DIR="$CRASH_JQ_DIR/warn" \
      "$AG_CLI" "$1" <"$CRASH_JQ_DIR/$2" >"$OUT" 2>"$ERR"
  )
  crash_jq_status=$?
  IFS= read -r crash_jq_left <"$CRASH_JQ_DIR/left"
}
# $1 label, $2 status, $3 what stderr says after the reason ('' for no
# reason at all), $4 the event of that reason.
crash_jq_check() {
  cj_reason="a process checking the ${4:-} hook input died by a signal twice, so the input could not be checked;"
  if [ "$crash_jq_status" -eq "$2" ] && [ "$crash_jq_left" = 0 ] \
     && ! grep -Fq 'was not a JSON object' "$OUT" "$ERR" \
     && ! grep -Fq 'replaced the complete tool output' "$ERR" \
     && if [ -n "$3" ]; then grep -Fq "$cj_reason $3" "$ERR"; else ! grep -Fq 'could not be checked' "$OUT" "$ERR"; fi; then
    ok "$1"
  else
    not_ok "$1 (status $crash_jq_status, deaths left $crash_jq_left)"
    cut -c1-400 "$OUT" | sed 's/^/  stdout: /'
    cut -c1-400 "$ERR" | sed 's/^/  stderr: /'
  fi
}
crash_jq_run hook-stop stop 1 ''
crash_jq_check 'hook-stop asks jq again after an object check killed by a signal and stops as with no crash' 0 ''
crash_jq_run hook-stop stop 2 ''
crash_jq_check 'hook-stop continues with a notice after an object check killed twice (open by default for Stop)' 0 \
  'continuing because AGENT_GUARD_INFRA_FAILURE_MODE=open (the default for this check).' Stop
crash_jq_run hook-stop stop 2 closed
crash_jq_check 'hook-stop closed policy blocks after an object check killed twice, naming the crash' 2 \
  'Blocking because AGENT_GUARD_INFRA_FAILURE_MODE=closed.' Stop
crash_jq_run hook-pre-tool pre 1 ''
crash_jq_check 'hook-pre-tool asks jq again after an object check killed by a signal and allows as with no crash' 0 ''
crash_jq_run hook-pre-tool pre 2 ''
crash_jq_check 'hook-pre-tool blocks by default after an object check killed twice, naming the crash' 2 \
  'Blocking because the secret scan did not run (the default when AGENT_GUARD_INFRA_FAILURE_MODE is unset).' PreToolUse
crash_jq_run hook-pre-tool pre 2 open
crash_jq_check 'hook-pre-tool open policy continues with a notice after an object check killed twice' 0 \
  'continuing because AGENT_GUARD_INFRA_FAILURE_MODE=open.' PreToolUse
crash_jq_run hook-post-tool post 1 ''
crash_jq_check 'hook-post-tool asks jq again after an object check killed by a signal and keeps the output' 0 ''
# Control: the stand-in does not hide a real malformed input, with no death
# and after one.
for crash_jq_deaths in 0 1; do
  crash_jq_run hook-stop array "$crash_jq_deaths" ''
  if [ "$crash_jq_status" -eq 2 ] && [ "$crash_jq_left" = 0 ] \
     && grep -Fq 'Stop hook input was not a JSON object' "$ERR"; then
    ok "hook-stop still blocks a non-object JSON payload after $crash_jq_deaths killed object checks"
  else
    not_ok "hook-stop still blocks a non-object JSON payload after $crash_jq_deaths killed object checks (status $crash_jq_status, deaths left $crash_jq_left)"
    sed 's/^/  stderr: /' "$ERR"
  fi
done

make_deep_post_tool_input() {
  deep_count=$1
  printf '%s' '{"session_id":"deep-repeat","tool_name":"Read","tool_input":{},"tool_response":'
  awk -v count="$deep_count" 'BEGIN { for (i = 0; i < count; i++) printf "[" }'
  printf '"%s%s%s%s"' 'PASS' 'WORD=' 'K7mQ2vN9xR4c' 'T8pL6sW3'
  awk -v count="$deep_count" 'BEGIN { for (i = 0; i < count; i++) printf "]" }'
  printf '%s' '}'
}

run_expect 0 "post-tool serialization recovers from the retained envelope" \
  sh "$ROOT/tests/post-tool-serialization-recovery.sh"
run_expect 0 "a whole-output mask names its cause on Claude, Codex and exec" \
  sh "$ROOT/tests/whole-mask-reason.sh"

make_deep_post_tool_expected() {
  deep_count=$1
  deep_leaf=${2:-'PASSWORD=[REDACTED]'}
  printf '%s' '{"hookSpecificOutput":{"hookEventName":"PostToolUse","updatedToolOutput":'
  awk -v count="$deep_count" 'BEGIN { for (i = 0; i < count; i++) printf "[" }'
  printf '"%s"' "$deep_leaf"
  awk -v count="$deep_count" 'BEGIN { for (i = 0; i < count; i++) printf "]" }'
  printf '%s\n' '}}'
}

deep_expected_200="$TESTTMP/deep-expected-200"
make_deep_post_tool_expected 200 >"$deep_expected_200"
make_deep_post_tool_input 200 \
  | AGENT_GUARD_INFRA_FAILURE_MODE=open \
    "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
deep_status=$?
if [ "$deep_status" -eq 0 ] \
   && cmp -s "$deep_expected_200" "$OUT"; then
  ok "post-tool masks output nested to depth 200"
else
  not_ok "post-tool masks output nested to depth 200 (status $deep_status)"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi

for deep_count in 2000 20000; do
  deep_expected="$TESTTMP/deep-expected-$deep_count"
  deep_conservative_expected="$TESTTMP/deep-conservative-expected-$deep_count"
  make_deep_post_tool_expected "$deep_count" >"$deep_expected"
  make_deep_post_tool_expected "$deep_count" '[REDACTED]' >"$deep_conservative_expected"
  make_deep_post_tool_input "$deep_count" \
    | AGENT_GUARD_INFRA_FAILURE_MODE=open \
      AGENT_GUARD_SESSION_ID=deep-repeat \
      AGENT_GUARD_WARNING_DIR="$TESTTMP/deep-repeat-warning" \
      "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
  deep_status=$?
  deep_out_bytes=$(wc -c <"$OUT" | tr -d '[:space:]')
  deep_expected_bytes=$(wc -c <"$deep_expected" | tr -d '[:space:]')
  deep_conservative_expected_bytes=$(wc -c <"$deep_conservative_expected" | tr -d '[:space:]')
  # Exact length and byte equality prove both native nested-array shape and one
  # top-level document without asking the runner's jq to parse this depth. A
  # bare string or any appended JSON document necessarily fails. jq-capable
  # runners preserve the assignment label; the independent recovery parser
  # conservatively replaces the complete leaf when jq rejects the envelope.
  if [ "$deep_status" -eq 0 ] \
     && { { [ "$deep_out_bytes" = "$deep_expected_bytes" ] \
            && cmp -s "$deep_expected" "$OUT"; } \
          || { [ "$deep_out_bytes" = "$deep_conservative_expected_bytes" ] \
               && cmp -s "$deep_conservative_expected" "$OUT"; }; }; then
    ok "post-tool safely handles output nested to depth $deep_count"
  else
    not_ok "post-tool safely handles output nested to depth $deep_count (status $deep_status)"
    sed 's/^/  stdout: /' "$OUT"
    sed 's/^/  stderr: /' "$ERR"
  fi
done

# jq nesting limits vary by build, so force validation failure independently of
# depth. Both invocations use one session and warning directory: each must emit
# a complete replacement, independent of infrastructure-warning deduplication.
FAIL_VALIDATE_JQ_DIR="$TMP_ROOT/fail-validate-jq"
FAIL_VALIDATE_JQ="$FAIL_VALIDATE_JQ_DIR/jq"
mkdir -p "$FAIL_VALIDATE_JQ_DIR"
{
  printf '%s\n' '#!/bin/sh'
  printf '%s\n' 'case "$*" in'
  printf '%s\n' '  *"type == \"object\""*) exit 2 ;;'
  # The input cache parses the same input; a jq that cannot parse it fails there too.
  printf '%s\n' '  *"def cached("*) exit 2 ;;'
  printf '%s\n' 'esac'
  printf '%s\n' 'exec "${AGENT_GUARD_TEST_REAL_JQ:?}" "$@"'
} >"$FAIL_VALIDATE_JQ"
chmod +x "$FAIL_VALIDATE_JQ"

forced_validation_expected="$TESTTMP/forced-validation-expected"
make_deep_post_tool_expected 0 '[REDACTED]' >"$forced_validation_expected"
for validate_failure_attempt in 1 2; do
  make_deep_post_tool_input 0 \
    | PATH="$FAIL_VALIDATE_JQ_DIR:$PATH" \
      AGENT_GUARD_TEST_REAL_JQ="$REAL_JQ" \
      AGENT_GUARD_INFRA_FAILURE_MODE=open \
      AGENT_GUARD_SESSION_ID=forced-validation-repeat \
      AGENT_GUARD_WARNING_DIR="$TESTTMP/forced-validation-repeat" \
      "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
  forced_validation_status=$?
  if [ "$forced_validation_status" -eq 0 ] \
     && cmp -s "$forced_validation_expected" "$OUT" \
     && ! grep -q 'K7mQ2vN9xR4cT8pL6sW3' "$OUT"; then
    ok "post-tool replaces output after forced validation failure attempt $validate_failure_attempt"
  else
    not_ok "post-tool fails to replace output after forced validation failure attempt $validate_failure_attempt (status $forced_validation_status)"
    sed 's/^/  stdout: /' "$OUT"
    sed 's/^/  stderr: /' "$ERR"
  fi
done

make_formatted_deep_post_tool_input() {
  formatted_count=$1
  printf '%s\n' '{'
  printf '%s\n' '  "session_id" : "formatted-deep",'
  printf '%s\n' '  "tool_name" : "Read",'
  printf '%s\n' '  "tool_input" : {},'
  printf '%s\n' '  "tool_response" :'
  awk -v count="$formatted_count" 'BEGIN { for (i = 0; i < count; i++) print "[" }'
  printf '"%s%s%s%s"\n' 'PASS' 'WORD=' 'K7mQ2vN9xR4c' 'T8pL6sW3'
  awk -v count="$formatted_count" 'BEGIN { for (i = 0; i < count; i++) print "]" }'
  printf '%s\n' '}'
}

formatted_deep_expected="$TESTTMP/formatted-deep-expected"
make_deep_post_tool_expected 2000 '[REDACTED]' >"$formatted_deep_expected"
make_formatted_deep_post_tool_input 2000 \
  | PATH="$FAIL_VALIDATE_JQ_DIR:$PATH" \
    AGENT_GUARD_TEST_REAL_JQ="$REAL_JQ" \
    "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
formatted_deep_status=$?
if [ "$formatted_deep_status" -eq 0 ] \
   && cmp -s "$formatted_deep_expected" "$OUT"; then
  ok "post-tool validation recovery preserves a formatted depth-2000 array shape"
else
  not_ok "post-tool validation recovery loses a formatted depth-2000 array shape (status $formatted_deep_status)"
  cut -c1-400 "$OUT" | sed 's/^/  stdout: /'
  sed 's/^/  stderr: /' "$ERR"
fi

formatted_quote_free_expected="$TESTTMP/formatted-quote-free-expected"
{
  printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PostToolUse","updatedToolOutput":['
  printf '%s\n' '  0,'
  printf '%s\n' '  false,'
  printf '%s\n' '  null'
  printf '%s\n' '  ]}}'
} >"$formatted_quote_free_expected"
{
  printf '%s\n' '{'
  printf '%s\n' '  "tool_name" : "Read",'
  printf '%s\n' '  "tool_input" : {},'
  printf '%s\n' '  "tool_response" : ['
  printf '%s\n' '  9876543210123456,'
  printf '%s\n' '  true,'
  printf '%s\n' '  null'
  printf '%s\n' '  ]'
  printf '%s\n' '}'
} | PATH="$FAIL_VALIDATE_JQ_DIR:$PATH" \
    AGENT_GUARD_TEST_REAL_JQ="$REAL_JQ" \
    "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
formatted_quote_free_status=$?
if [ "$formatted_quote_free_status" -eq 0 ] \
   && cmp -s "$formatted_quote_free_expected" "$OUT" \
   && ! grep -q '9876543210123456' "$OUT"; then
  ok "post-tool validation recovery accepts formatted quote-free JSON values"
else
  not_ok "post-tool validation recovery collapses formatted quote-free JSON values (status $formatted_quote_free_status)"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi

{
  printf '%s\n' '{'
  printf '%s\n' '  "tool_name" : "Read",'
  printf '%s\n' '  "tool_input" : {},'
  printf '%s\n' '  "tool_response" : 9876543210123456'
  printf '%s\n' '}'
} | PATH="$FAIL_VALIDATE_JQ_DIR:$PATH" \
    AGENT_GUARD_TEST_REAL_JQ="$REAL_JQ" \
    "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
formatted_scalar_status=$?
if [ "$formatted_scalar_status" -eq 0 ] \
   && jq -e '.hookSpecificOutput.updatedToolOutput == 0' "$OUT" >/dev/null 2>&1 \
   && ! grep -q '9876543210123456' "$OUT"; then
  ok "post-tool validation recovery accepts a formatted top-level scalar response"
else
  not_ok "post-tool validation recovery rejects a formatted top-level scalar response (status $formatted_scalar_status)"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi

make_deep_post_tool_input 0 \
  | PATH="$FAIL_VALIDATE_JQ_DIR:$PATH" \
    AGENT_GUARD_TEST_REAL_JQ="$REAL_JQ" \
    AGENT_GUARD_HOOK_HOST=codex \
    "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
forced_validation_codex_status=$?
if [ "$forced_validation_codex_status" -eq 0 ] \
   && [ "$(jq -s 'length' <"$OUT" 2>/dev/null)" = 1 ] \
   && jq -e '
        .decision == "block"
        and (.hookSpecificOutput.additionalContext | contains("\"[REDACTED]\""))
      ' "$OUT" >/dev/null 2>&1; then
  ok "Codex post-tool emits one host-valid replacement after forced validation failure"
else
  not_ok "Codex post-tool fails to replace output after forced validation failure (status $forced_validation_codex_status)"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi

{
  printf '%s' '{"session_id":"escaped-response-key","tool_name":"Read","tool_input":{},"tool\u005fresponse":"'
  printf '%s%s%s%s' 'PASS' 'WORD=' 'K7mQ2vN9xR4c' 'T8pL6sW3'
  printf '%s' '"}'
} | PATH="$FAIL_VALIDATE_JQ_DIR:$PATH" \
    AGENT_GUARD_TEST_REAL_JQ="$REAL_JQ" \
    "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
forced_validation_escaped_key_status=$?
if [ "$forced_validation_escaped_key_status" -eq 0 ] \
   && cmp -s "$forced_validation_expected" "$OUT"; then
  ok "post-tool validation recovery decodes an escaped top-level tool_response key"
else
  not_ok "post-tool validation recovery misses an escaped top-level tool_response key (status $forced_validation_escaped_key_status)"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi

printf '%s' '{broken-json' \
  | PATH="$FAIL_VALIDATE_JQ_DIR:$PATH" \
    AGENT_GUARD_TEST_REAL_JQ="$REAL_JQ" \
    "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
forced_validation_malformed_status=$?
if [ "$forced_validation_malformed_status" -eq 2 ] && [ ! -s "$OUT" ] \
   && grep -q 'PostToolUse hook input was not a JSON object' "$ERR"; then
  ok "post-tool keeps an explicit diagnostic for a truly malformed envelope"
else
  not_ok "post-tool treats a truly malformed envelope as recovered (status $forced_validation_malformed_status)"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi

make_deep_post_tool_input 0 \
  | PATH="$FAIL_VALIDATE_JQ_DIR:$PATH" \
    AGENT_GUARD_TEST_REAL_JQ="$REAL_JQ" \
    AGENT_GUARD_GITLEAKS_BIN=/nonexistent/gitleaks \
    AGENT_GUARD_INFRA_FAILURE_MODE=open \
    "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
forced_validation_missing_gitleaks_status=$?
if [ "$forced_validation_missing_gitleaks_status" -eq 0 ] \
   && cmp -s "$forced_validation_expected" "$OUT"; then
  ok "post-tool validation recovery precedes a missing scanner dependency"
else
  not_ok "post-tool validation recovery passes through with a missing scanner dependency (status $forced_validation_missing_gitleaks_status)"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi

make_deep_post_tool_input 0 \
  | PATH="$FAIL_VALIDATE_JQ_DIR:$PATH" \
    AGENT_GUARD_TEST_REAL_JQ="$REAL_JQ" \
    AGENT_GUARD_DENY_READ_PATHS="$TESTTMP/missing-validation-policy" \
    AGENT_GUARD_INFRA_FAILURE_MODE=open \
    "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
forced_validation_missing_policy_status=$?
if [ "$forced_validation_missing_policy_status" -eq 0 ] \
   && cmp -s "$forced_validation_expected" "$OUT"; then
  ok "post-tool validation recovery precedes a missing policy dependency"
else
  not_ok "post-tool validation recovery passes through with a missing policy dependency (status $forced_validation_missing_policy_status)"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi

printf '%s' "$big_prompt_payload" \
  | AGENT_GUARD_HOOK_HOST=claude AGENT_GUARD_INFRA_FAILURE_MODE=closed \
    AGENT_GUARD_WARNING_DIR="$TESTTMP/prompt-cap-dir-closed" \
    "$AG_CLI" hook-user-prompt >"$OUT" 2>"$ERR"
if [ $? -eq 2 ]; then
  ok "closed infra policy blocks a prompt above the scan cap"
else
  not_ok "closed infra policy blocks a prompt above the scan cap"
  sed 's/^/  stderr: /' "$ERR"
fi

# --- Detection calibration & robustness (PR 1) ----------------------------
# Rank 1: reading the process environment via /proc is an env-dump bypass.
expect_json_status 2 "Bash /proc/self/environ read is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat /proc/self/environ"}}' \
  hook-pre-tool

expect_json_status 2 "Bash /proc/<pid>/environ with a shell PID is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat /proc/$$/environ"}}' \
  hook-pre-tool

expect_json_status 0 "Bash /proc/cpuinfo read is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"cat /proc/cpuinfo"}}' \
  hook-pre-tool

expect_json_status 2 "Read /proc/self/environ is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":"/proc/self/environ"}}' \
  hook-pre-tool

# Rank 2: see through no-op wrappers / assignments before the git check, so a
# hook-disabling commit cannot hide behind `env` or a `FOO=bar` prefix.
expect_json_status 2 "env-wrapped git --no-verify is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"env git commit --no-verify -m x"}}' \
  hook-pre-tool

expect_json_status 2 "assignment-prefixed git --no-verify is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"FOO=bar git commit --no-verify -m x"}}' \
  hook-pre-tool

# The flag inside code another shell or env -S runs is still the flag.
for nv_command in "bash -c 'git commit --no-verify -m x'" "env -S 'git push --no-verify'"; do
  for nv_host in claude codex; do
    jq -nc --arg c "$nv_command" '{tool_name:"Bash",tool_input:{command:$c}}' \
      | AGENT_GUARD_HOOK_HOST=$nv_host "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
    nv_status=$?
    if [ "$nv_status" -eq 2 ] && grep -q 'disables hooks/signing' "$ERR"; then
      ok "[$nv_host] $nv_command is blocked"
    else
      not_ok "[$nv_host] $nv_command is blocked (got $nv_status)"
      sed 's/^/  stderr: /' "$ERR"
    fi
  done
done

# Rank 3: cloud / secrets-manager credential-dump siblings.
expect_json_status 2 "gcloud auth print-access-token is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"gcloud auth print-access-token"}}' \
  hook-pre-tool

expect_json_status 2 "az account get-access-token is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"az account get-access-token"}}' \
  hook-pre-tool

expect_json_status 2 "aws configure export-credentials is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"aws configure export-credentials"}}' \
  hook-pre-tool

expect_json_status 2 "kubectl get secret -o yaml is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"kubectl get secret db -o yaml"}}' \
  hook-pre-tool

expect_json_status 0 "kubectl get secrets (names only) is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"kubectl get secrets"}}' \
  hook-pre-tool

expect_json_status 2 "kubectl get secret -o=yaml (equals form) is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"kubectl get secret db -o=yaml"}}' \
  hook-pre-tool

expect_json_status 2 "kubectl get secret --output yaml (long flag) is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"kubectl get secret db --output yaml"}}' \
  hook-pre-tool

expect_json_status 2 "kubectl get secret/name -o yaml (resource/name) is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"kubectl get secret/db -o yaml"}}' \
  hook-pre-tool

expect_json_status 2 "kubectl get secret -o go-template is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"kubectl get secret db -o go-template={{.data}}"}}' \
  hook-pre-tool

expect_json_status 0 "kubectl get secret -o name (names only) is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"kubectl get secret db -o name"}}' \
  hook-pre-tool

# Output flag may precede the resource (kubectl get [(-o ...)] TYPE); both orders
# must block, but a name merely containing "secret" must not false-positive.
expect_json_status 2 "kubectl get -o yaml secret/name (flag before resource) is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"kubectl get -o yaml secret/my-secret"}}' \
  hook-pre-tool

expect_json_status 2 "kubectl get -o json secrets (flag before plural type) is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"kubectl get -o json secrets"}}' \
  hook-pre-tool

expect_json_status 0 "kubectl get configmap app-secret -o yaml (name contains secret) is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"kubectl get configmap app-secret -o yaml"}}' \
  hook-pre-tool

expect_json_status 0 "kubectl get pods -o yaml (no secret resource) is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"kubectl get pods -o yaml"}}' \
  hook-pre-tool

expect_json_status 0 "gcloud auth login is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"gcloud auth login"}}' \
  hook-pre-tool

# Rank 6: env-dump FP fix — `env` inside a quoted alternation must not block.
expect_json_status 2 "env piped to a sink is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"env | grep PATH"}}' \
  hook-pre-tool

expect_json_status 0 "env inside a quoted regex alternation is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"grep -E \"a|env|b\" notes.txt"}}' \
  hook-pre-tool

expect_json_status 0 "python venv creation is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"python -m venv .venv"}}' \
  hook-pre-tool

expect_json_status 2 "env redirected to a file is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"env > dump.txt"}}' \
  hook-pre-tool

expect_json_status 2 "env piped to a non-listed sink (gzip) is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"env | gzip"}}' \
  hook-pre-tool

expect_json_status 0 "env VAR=x cmd piped (wrapped command, not bare env) is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"env FOO=bar printf %s done | cat"}}' \
  hook-pre-tool

# Bash provides one opaque command string, so source operands that look like
# protected paths stay blocked; only the search pattern of a plain grep/rg and
# a new openssl output path are left out. These policy-only fixtures verify both
# the actionable diagnosis and the supported structured/script alternatives;
# none of the embedded commands is executed. The ground-truth script runs them.
run_expect 0 "hook process shortcuts answer exactly as the processes they replace (#407)" \
  sh "$ROOT/tests/hook-spawn-reduction.sh"
run_expect 0 "literal backquotes in quoted text read by echo or cat pass, runnable ones stay blocked" \
  sh "$ROOT/tests/literal-substitution-text.sh"
run_expect 0 "a failed quoted-bracket normalization keeps the protected-path verdict" \
  sh "$ROOT/tests/quoted-bracket-fallback.sh"
run_expect 0 "status words and named placeholders are prose, real values still block" \
  sh "$ROOT/tests/prompt-prose-placeholder.sh"
run_expect 0 "empty values, key-file paths and obvious placeholders are not values, real ones still block" \
  sh "$ROOT/tests/prompt-empty-path-placeholder.sh"
run_expect 0 "a colon key that opens a JSON string value is read, an empty one is not (#657)" \
  sh "$ROOT/tests/json-string-colon-key.sh"
ambiguous_bash_fixtures="$ROOT/tests/fixtures/ambiguous-bash-protected-path.json"
ambiguous_bash_cases="$TESTTMP/ambiguous-bash-protected-path.cases"
if jq -e 'type == "array" and length > 0' "$ambiguous_bash_fixtures" >/dev/null \
  && jq -c '.[]' "$ambiguous_bash_fixtures" >"$ambiguous_bash_cases"; then
  ok "ambiguous Bash protected-path fixture corpus is valid and non-empty"
else
  not_ok "ambiguous Bash protected-path fixture corpus is valid and non-empty"
fi
while IFS= read -r ambiguous_bash_fixture; do
  ambiguous_bash_description=$(printf '%s' "$ambiguous_bash_fixture" \
    | jq -r '.classification + ": " + .description')
  expect_json_status "$(printf '%s' "$ambiguous_bash_fixture" | jq -r '.expected_status')" \
    "$ambiguous_bash_description" \
    "$(printf '%s' "$ambiguous_bash_fixture" | jq -c '.event')" \
    hook-pre-tool

  ambiguous_bash_reason=$(printf '%s' "$ambiguous_bash_fixture" \
    | jq -r '.expected_reason // empty')
  if [ -n "$ambiguous_bash_reason" ]; then
    if grep -Fq "reason=$ambiguous_bash_reason" "$ERR"; then
      ok "$ambiguous_bash_description emits a stable reason"
    else
      not_ok "$ambiguous_bash_description emits a stable reason"
      sed 's/^/  stderr: /' "$ERR"
    fi
  elif grep -Fq 'reason=bash_protected_path_text_match' "$ERR"; then
    not_ok "$ambiguous_bash_description does not emit the Bash path-text reason"
    sed 's/^/  stderr: /' "$ERR"
  else
    ok "$ambiguous_bash_description does not emit the Bash path-text reason"
  fi
done <"$ambiguous_bash_cases"

# Rank 7: allow explicitly named environment templates, but never a real env
# file.
expect_json_status 0 "Read .env.example template is allowed" \
  '{"tool_name":"Read","tool_input":{"file_path":".env.example"}}' \
  hook-pre-tool

expect_json_status 0 "Read .env.sample template is allowed" \
  '{"tool_name":"Read","tool_input":{"file_path":".env.sample"}}' \
  hook-pre-tool

expect_json_status 2 "Read bare .env is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":".env"}}' \
  hook-pre-tool

expect_json_status 0 "Bash cat .env.example is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"cat .env.example"}}' \
  hook-pre-tool

expect_json_status 2 "Bash cat of a template plus a real .env still blocks" \
  '{"tool_name":"Bash","tool_input":{"command":"cat .env.example .env"}}' \
  hook-pre-tool

expect_json_status 2 "Bash cp of a template to .env.local still blocks" \
  '{"tool_name":"Bash","tool_input":{"command":"cp .env.example .env.local"}}' \
  hook-pre-tool

expect_json_status 2 "Bash cat of .env.local (not a template) is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat .env.local"}}' \
  hook-pre-tool

# Prefix-template convention and reverse-extension runtime names. A leading
# sample/example/template marker is allowed only when `.env` or `.envrc` is the
# final extension; a final runtime marker such as `.local` remains blocked.
expect_json_status 0 "Read sample.env template is allowed" \
  '{"tool_name":"Read","tool_input":{"file_path":"sample.env"}}' \
  hook-pre-tool

expect_json_status 0 "Read example.envrc template is allowed" \
  '{"tool_name":"Read","tool_input":{"file_path":"example.envrc"}}' \
  hook-pre-tool

expect_json_status 0 "Read local.env.example template is allowed" \
  '{"tool_name":"Read","tool_input":{"file_path":"local.env.example"}}' \
  hook-pre-tool

# Issue #426: a named template under a directory (`<name>.env.example`) is the
# same template for a Bash read on both hosts, directly and after a static
# `./` cd. A runtime sibling in the same command keeps the block.
for env_example_host in claude codex; do
  for env_example_case in \
    "0|cat infra/test-ops.env.example" \
    "0|sed -n 1,80p infra/test-ops.env.example" \
    "0|cd ./infra && cat test-ops.env.example" \
    "2|cat infra/test-ops.env.example infra/test-ops.env"; do
    env_example_expected=${env_example_case%%|*}
    env_example_command=${env_example_case#*|}
    jq -nc --arg c "$env_example_command" '{tool_name:"Bash",tool_input:{command:$c}}' \
      | AGENT_GUARD_HOOK_HOST=$env_example_host \
          "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
    env_example_status=$?
    if [ "$env_example_status" -eq "$env_example_expected" ]; then
      ok "Bash $env_example_command exits $env_example_expected ($env_example_host)"
    else
      not_ok "Bash $env_example_command exits $env_example_expected ($env_example_host, got $env_example_status)"
      sed 's/^/  stderr: /' "$ERR"
    fi
  done
done

expect_json_status 0 "Bash cat template.env is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"cat template.env"}}' \
  hook-pre-tool

expect_json_status 0 "Bash cat of a single-quoted sample.env is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"cat \u0027sample.env\u0027"}}' \
  hook-pre-tool

expect_json_status 0 "Bash cat of a double-quoted sample.env is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"cat \"sample.env\""}}' \
  hook-pre-tool

# Dynamic unquoted tokens are not literal template paths. Keeping them in the
# deny scan prevents expansions from reading a protected file before producing
# an otherwise allowed template basename.
expect_json_status 2 "Bash command substitution cannot hide .env behind sample.env" \
  '{"tool_name":"Bash","tool_input":{"command":"echo $(<.env)/sample.env"}}' \
  hook-pre-tool

expect_json_status 2 "Bash command substitution cannot hide .env behind .env.example" \
  '{"tool_name":"Bash","tool_input":{"command":"echo $(<.env)/.env.example"}}' \
  hook-pre-tool

expect_json_status 2 "Bash variable expansion is not treated as a literal sample.env path" \
  '{"tool_name":"Bash","tool_input":{"command":"cat $HOME/sample.env"}}' \
  hook-pre-tool

expect_json_status 2 "Bash glob is not treated as a literal sample.env path" \
  '{"tool_name":"Bash","tool_input":{"command":"cat */sample.env"}}' \
  hook-pre-tool

expect_json_status 2 "Bash eval cannot reactivate a quoted command substitution" \
  '{"tool_name":"Bash","tool_input":{"command":"eval echo \u0027$(<.env)/sample.env\u0027"}}' \
  hook-pre-tool

expect_json_status 2 "Bash eval cannot reactivate a quoted variable expansion" \
  '{"tool_name":"Bash","tool_input":{"command":"eval cat \u0027$HOME/sample.env\u0027"}}' \
  hook-pre-tool

expect_json_status 2 "Bash eval cannot reactivate double quotes inside single quotes" \
  '{"tool_name":"Bash","tool_input":{"command":"eval cat \u0027\".env\"/sample.env\u0027"}}' \
  hook-pre-tool

expect_json_status 2 "Bash eval cannot reactivate single quotes inside double quotes" \
  '{"tool_name":"Bash","tool_input":{"command":"eval cat \"\u0027.env\u0027/sample.env\""}}' \
  hook-pre-tool

expect_json_status 2 "Bash quoted runtime env path with whitespace stays blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat \u0027sample env.env\u0027"}}' \
  hook-pre-tool

expect_json_status 2 "Write sample.env with secret-like content is still blocked" \
  '{"tool_name":"Write","tool_input":{"file_path":"sample.env","content":"AGENT_GUARD_TEST_SECRET"}}' \
  hook-pre-tool

expect_json_status 2 "Read local.env runtime file is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":"local.env"}}' \
  hook-pre-tool

expect_json_status 2 "Read local.envrc runtime file is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":"local.envrc"}}' \
  hook-pre-tool

expect_json_status 2 "Read env.local runtime file is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":"env.local"}}' \
  hook-pre-tool

expect_json_status 2 "Read env.production runtime file is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":"env.production"}}' \
  hook-pre-tool

expect_json_status 2 "Read env.preview runtime file is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":"env.preview"}}' \
  hook-pre-tool

expect_json_status 2 "Read envrc.uat runtime file is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":"envrc.uat"}}' \
  hook-pre-tool

expect_json_status 2 "Read app.env.local runtime file is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":"app.env.local"}}' \
  hook-pre-tool

expect_json_status 2 "Read example.env.local (template marker not final) is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":"example.env.local"}}' \
  hook-pre-tool

expect_json_status 2 "Read sample.env.bak (template marker not final) is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":"sample.env.bak"}}' \
  hook-pre-tool

expect_json_status 0 "Read config.env.ts source module is allowed" \
  '{"tool_name":"Read","tool_input":{"file_path":"config.env.ts"}}' \
  hook-pre-tool

expect_json_status 0 "Bash cat config.env.ts source module is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"cat config.env.ts"}}' \
  hook-pre-tool

expect_json_status 2 "Read schema.env.json data file stays blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":"schema.env.json"}}' \
  hook-pre-tool

# A source module may carry one intermediate segment between the env stem and
# the code extension: `env.d.ts` (Vite/Next), `env.server.ts`, `env.spec.ts`.
# The final extension must still be code, so data/config suffixes and a bare
# `env.d` stay blocked, and `.env.d.ts` keeps the protected leading-dot form.
expect_json_status 0 "Read env.d.ts source module is allowed" \
  '{"tool_name":"Read","tool_input":{"file_path":"env.d.ts"}}' \
  hook-pre-tool

expect_json_status 0 "Read env.server.ts source module is allowed" \
  '{"tool_name":"Read","tool_input":{"file_path":"env.server.ts"}}' \
  hook-pre-tool

expect_json_status 0 "Read env.spec.ts source module is allowed" \
  '{"tool_name":"Read","tool_input":{"file_path":"env.spec.ts"}}' \
  hook-pre-tool

expect_json_status 0 "Read app.env.config.ts source module is allowed" \
  '{"tool_name":"Read","tool_input":{"file_path":"app.env.config.ts"}}' \
  hook-pre-tool

expect_json_status 0 "Bash cat env.d.ts source module is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"cat env.d.ts"}}' \
  hook-pre-tool

expect_json_status 2 "Bash cat env.d.ts plus bare .env still blocks" \
  '{"tool_name":"Bash","tool_input":{"command":"cat env.d.ts .env"}}' \
  hook-pre-tool

# The intermediate wildcard is limited to exactly one segment: names with two
# or more dot segments between the env stem and the code extension stay on the
# deny globs.
expect_json_status 2 "Read env.production.backup.ts (two segments) stays blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":"env.production.backup.ts"}}' \
  hook-pre-tool

expect_json_status 2 "Read app.env.local.copy.js (two segments) stays blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":"app.env.local.copy.js"}}' \
  hook-pre-tool

expect_json_status 2 "Bash cat env.production.backup.ts (two segments) stays blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat env.production.backup.ts"}}' \
  hook-pre-tool

expect_json_status 2 "Bash cat app.env.local.copy.js (two segments) stays blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat app.env.local.copy.js"}}' \
  hook-pre-tool

expect_json_status 2 "Read env.d without a code extension stays blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":"env.d"}}' \
  hook-pre-tool

expect_json_status 2 "Read .env.d.ts runtime variant stays blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":".env.d.ts"}}' \
  hook-pre-tool

# A settings module named env.py is source code on every surface, and a
# directory named `env` does not make its children protected. A directory
# matching a dotenv rule still protects a source-module name inside it.
expect_json_status 0 "Read nested settings env.py source module is allowed" \
  '{"tool_name":"Read","tool_input":{"file_path":"pkg/app/settings/env.py"}}' \
  hook-pre-tool

expect_json_status 0 "Bash git add of a nested settings env.py is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"git add pkg/app/settings/env.py"}}' \
  hook-pre-tool

expect_json_status 0 "Read a file under an env directory is allowed" \
  '{"tool_name":"Read","tool_input":{"file_path":"pkg/env/settings.py"}}' \
  hook-pre-tool

# CR, VT and FF inside a quoted word split nothing; re-parsing such a word for
# hidden cwd changes must terminate instead of recursing on the same token.
for env_blankless_ws in '\r' '\u000b' '\f'; do
  expect_json_status 0 "Bash quoted word with $env_blankless_ws terminates the cwd re-parse" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo \\\"a${env_blankless_ws}b\\\" && cat pkg/app/settings/env.py\"}}" \
    hook-pre-tool
done

expect_json_status 2 "Read env.py inside a .env directory stays blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":"config/.env/env.py"}}' \
  hook-pre-tool

expect_json_status 2 "Bash git add of a runtime .env.local stays blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"git add pkg/app/.env.local"}}' \
  hook-pre-tool

expect_json_status 2 "Read env.local.json data file stays blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":"env.local.json"}}' \
  hook-pre-tool

expect_json_status 2 "Bash cat env.d without a code extension stays blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat env.d"}}' \
  hook-pre-tool

expect_json_status 2 "Bash cat local.env runtime file is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat local.env"}}' \
  hook-pre-tool

expect_json_status 2 "Bash cat env.local runtime file is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat env.local"}}' \
  hook-pre-tool

expect_json_status 2 "Bash cat of a template plus local.env still blocks" \
  '{"tool_name":"Bash","tool_input":{"command":"cat sample.env local.env"}}' \
  hook-pre-tool

# Other environment-file conventions follow the same explicit-marker rule.
expect_json_status 0 "Read .flaskenv.example template is allowed" \
  '{"tool_name":"Read","tool_input":{"file_path":".flaskenv.example"}}' \
  hook-pre-tool

expect_json_status 2 "Read bare .flaskenv is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":".flaskenv"}}' \
  hook-pre-tool

expect_json_status 0 "Read .flaskenvironment near-miss is allowed" \
  '{"tool_name":"Read","tool_input":{"file_path":".flaskenvironment"}}' \
  hook-pre-tool

expect_json_status 0 "Read .dev.vars.example template is allowed" \
  '{"tool_name":"Read","tool_input":{"file_path":".dev.vars.example"}}' \
  hook-pre-tool

expect_json_status 2 "Read .dev.vars.production is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":".dev.vars.production"}}' \
  hook-pre-tool

expect_json_status 0 "Read .dev.varsheet near-miss is allowed" \
  '{"tool_name":"Read","tool_input":{"file_path":".dev.varsheet"}}' \
  hook-pre-tool

# Suffix rule: any `.env*` basename ending with a template suffix is allowed,
# but the suffix must be final and the bare names stay blocked.
expect_json_status 0 "Read .envrc.sample template is allowed" \
  '{"tool_name":"Read","tool_input":{"file_path":".envrc.sample"}}' \
  hook-pre-tool

expect_json_status 0 "Read .env.local.example template is allowed" \
  '{"tool_name":"Read","tool_input":{"file_path":".env.local.example"}}' \
  hook-pre-tool

expect_json_status 2 "Read bare .envrc is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":".envrc"}}' \
  hook-pre-tool

expect_json_status 2 "Read .env.example.bak (suffix not final) is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":".env.example.bak"}}' \
  hook-pre-tool

expect_json_status 0 "Bash cat .envrc.sample is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"cat .envrc.sample"}}' \
  hook-pre-tool

expect_json_status 0 "Bash cat .env.local.example is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"cat .env.local.example"}}' \
  hook-pre-tool

expect_json_status 2 "Bash cat .envrc is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat .envrc"}}' \
  hook-pre-tool

expect_json_status 2 "Bash cat .env.example.bak (suffix not final) is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat .env.example.bak"}}' \
  hook-pre-tool

# Marker vocabulary: `tpl`/`tmpl` markers and `-`/`_` separators are template
# grammar too (`.env-example` ~20k repos, `.env_example` ~12k, `.env.tpl` ~1.3k
# on GitHub). The marker must still be final and the stem must stay env-family;
# `.env.default(s)` stays blocked because dotenv-defaults loads it at runtime.
expect_json_status 0 "Read .env-example (hyphen separator) is allowed" \
  '{"tool_name":"Read","tool_input":{"file_path":".env-example"}}' \
  hook-pre-tool

expect_json_status 0 "Read .env_sample (underscore separator) is allowed" \
  '{"tool_name":"Read","tool_input":{"file_path":".env_sample"}}' \
  hook-pre-tool

expect_json_status 0 "Read .env.tpl template marker is allowed" \
  '{"tool_name":"Read","tool_input":{"file_path":".env.tpl"}}' \
  hook-pre-tool

expect_json_status 0 "Read .env.tmpl template marker is allowed" \
  '{"tool_name":"Read","tool_input":{"file_path":".env.tmpl"}}' \
  hook-pre-tool

expect_json_status 0 "Read .envrc-example (hyphen separator) is allowed" \
  '{"tool_name":"Read","tool_input":{"file_path":".envrc-example"}}' \
  hook-pre-tool

expect_json_status 2 "Read .env-local (separator without template marker) is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":".env-local"}}' \
  hook-pre-tool

expect_json_status 2 "Read .env-example.bak (hyphen marker not final) is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":".env-example.bak"}}' \
  hook-pre-tool

expect_json_status 2 "Read .env.tpl.bak (tpl marker not final) is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":".env.tpl.bak"}}' \
  hook-pre-tool

expect_json_status 2 "Read .env.defaults (runtime-loaded, not a template) is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":".env.defaults"}}' \
  hook-pre-tool

expect_json_status 2 "Read .env.default (runtime-loaded, not a template) is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":".env.default"}}' \
  hook-pre-tool

expect_json_status 0 "Bash cat .env-example is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"cat .env-example"}}' \
  hook-pre-tool

expect_json_status 0 "Bash cat .env.tpl is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"cat .env.tpl"}}' \
  hook-pre-tool

expect_json_status 2 "Bash cat .env-example .env still blocks on the bare .env token" \
  '{"tool_name":"Bash","tool_input":{"command":"cat .env-example .env"}}' \
  hook-pre-tool

expect_json_status 2 "Bash cat .env.tpl.bak (tpl marker not final) is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat .env.tpl.bak"}}' \
  hook-pre-tool

# #99 asked for the deny-read globs to stop matching words that are not read
# operands: `echo foo.key` and `jq -r .key data.json` block as if a private key
# had been opened, and nothing is read in either case.
#
# A command-position narrowing was written for this and is deliberately NOT
# here. Every revision of it leaked a real read, eight times over, because the
# gate is a text test and the shell is not: newline and `&` start another
# command, `|` hands the dropped word to `xargs cat`, a path- or quote-qualified
# name resolves to a different program than the one compared, an external
# binary resolves through PATH at execution time, and — the one that ended it —
# an exported Bash function named `echo` or `printf` beats the builtin, so even
# a builtin name does not identify what will run. A gate that cannot name the
# program cannot safely drop its operands, so it drops none: the #99 false
# positive stays, and the read stays blocked.
#
# One deliberate exception: bash_neutralize_jq_field_names drops field names
# from the filter of a plain `jq` (also `command jq` or a jq under a fixed
# system directory such as /usr/bin) in a fully literal command (its fixture is
# tests/fixtures/bash-jq-field-names.json). It does not drop an operand; every
# other word, the jq file operands included, is still checked, and any
# redefinition of jq in the command text keeps the old block. What it cannot
# see is a jq function or PATH shim left by an earlier command. The owner
# accepted that residual (2026-10-27): earlier-command state already gets past
# this text gate without jq, for example a path assembled from variables set in
# a previous call.
#
# The exts are composed at runtime because a literal in this file would trip the
# gate under test.
NONPATH_KEY=$(printf 'k%s' 'ey')
NONPATH_PEM=$(printf 'p%s' 'em')

# The accepted cost of the decision above: a word that merely ends in a listed
# extension still blocks, whatever command it sits under. Pinned so that any
# future narrowing has to change these lines on purpose.
for nonpath_case in \
  "echo foo.$NONPATH_KEY" \
  "echo see also foo.$NONPATH_PEM" \
  "echo see also foo.env" \
  "printf '%s' foo.$NONPATH_KEY" \
  "yq -r .$NONPATH_KEY data.yaml" \
  "./jq .$NONPATH_KEY"; do
  expect_json_status 2 "#99 Bash '$nonpath_case' keeps the accepted false positive" \
    "$(jq -nc --arg c "$nonpath_case" \
      '{tool_name:"Bash",tool_input:{command:$c}}')" \
    hook-pre-tool
done

# Every case below reads the file for real (verified with `bash -c` against a
# fixture directory) and was ALLOWED by some revision of the narrowing. They all
# block trivially now that nothing is stripped; they stay as the standing
# counter-examples any re-attempt has to answer. Bare `jq .env` left this list
# with the jq exception above: it reads the file only through a jq function or
# shim defined before the command, the residual named there.
nonpath_newline_env=$(printf 'echo hi\ncat .env')
nonpath_newline_ssh=$(printf 'echo one\necho two\ncat .ssh/id_rsa')
nonpath_newline_sec=$(printf 'printf x\ncat secrets.json')
for nonpath_case in \
  "cat .env" \
  "cat foo.$NONPATH_PEM" \
  "jq . .env" \
  "jq -r .name .env" \
  "jq -f prog.jq .env" \
  "cat .env | jq .$NONPATH_KEY" \
  "echo \$(cat .env)" \
  "echo x > .env" \
  "echo x >.env" \
  "$nonpath_newline_env" \
  "$nonpath_newline_ssh" \
  "$nonpath_newline_sec" \
  "echo a & cat .env" \
  "echo a&cat .ssh/id_rsa" \
  "echo a & cat .netrc" \
  "echo a & cat .git-credentials" \
  "echo a & head -c 100 secrets.json" \
  "echo .env | xargs cat" \
  "printf %s .env | xargs cat" \
  "echo .ssh/id_rsa | xargs cat" \
  "echo .env | xargs -I{} cat {}" \
  "command echo .env | xargs cat" \
  "sudo echo .env | xargs cat" \
  "FOO=1 echo .env | xargs cat" \
  "./echo .env" \
  "/tmp/printf .env" \
  "./jq .env" \
  "bin/echo .env" \
  "/usr/bin/echo .env" \
  "'echo foo' .env" \
  "\"echo foo\" .env" \
  "'echo' .env" \
  "\"echo\" .env" \
  "yq .env" \
  "yq -r .env" \
  "gojq . .env" \
  "jaq . .env"; do
  expect_json_status 2 \
    "#99 Bash a read target still blocks: '$(printf '%s' "$nonpath_case" | tr '\n' '~')'" \
    "$(jq -nc --arg c "$nonpath_case" \
      '{tool_name:"Bash",tool_input:{command:$c}}')" \
    hook-pre-tool
done

# Path-prefixed candidates go through basename stripping before the suffix match.
expect_json_status 0 "Read config/.env.local.example (path-prefixed template) is allowed" \
  '{"tool_name":"Read","tool_input":{"file_path":"config/.env.local.example"}}' \
  hook-pre-tool

expect_json_status 0 "Bash cat config/.envrc.sample (path-prefixed template) is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"cat config/.envrc.sample"}}' \
  hook-pre-tool

expect_json_status 2 "Read config/.env.local (path-prefixed, not a template) is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":"config/.env.local"}}' \
  hook-pre-tool

# A template basename never exempts a file inside a deny-listed directory.
expect_json_status 2 "Read template inside a deny-listed directory is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":".env.production/.envrc.sample"}}' \
  hook-pre-tool

expect_json_status 2 "Read template under a deny-listed mid-path component is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":"app/.env/.env.local.example"}}' \
  hook-pre-tool

expect_json_status 2 "Bash cat of a template inside a deny-listed directory is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat .env.production/.envrc.sample"}}' \
  hook-pre-tool

expect_json_status 2 "Read template below a nested reverse-env ancestor is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":"local.env/sub/sample.env"}}' \
  hook-pre-tool

expect_json_status 2 "Bash template below a nested reverse-env ancestor is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat local.env/sub/sample.env"}}' \
  hook-pre-tool

expect_json_status 2 "Read env template cannot bypass a built-in SSH key deny" \
  '{"tool_name":"Read","tool_input":{"file_path":".ssh/id_rsa.env.example"}}' \
  hook-pre-tool

expect_json_status 2 "Bash env template cannot bypass a built-in SSH key deny" \
  '{"tool_name":"Bash","tool_input":{"command":"cat .ssh/id_rsa.env.example"}}' \
  hook-pre-tool

# --- Claude block reason JSON (#294, #297) -----------------------------------
# On Claude Code >= 2.1.214 (read from AI_AGENT) a blocking hook keeps exit 2
# and its stderr and adds a JSON reason on stdout, so the host shows the reason
# instead of "[<hooks.json command>]: <stderr>", and a blocked prompt is not
# echoed back. Every other host, version or unknown version must stay
# byte-for-byte stderr-only: before 2.1.214 an exit-2 hook with JSON that failed
# schema validation could stop blocking.
cbr_new=claude-code_2-1-289_harness
cbr_dir="$TESTTMP/claude-block-reason"
mkdir -p "$cbr_dir/stop-repo"
git -C "$cbr_dir/stop-repo" init -q
printf 'token = AGENT_GUARD_TEST_SECRET\n' >"$cbr_dir/stop-repo/untracked.txt"
cbr_pre_json='{"session_id":"cbr-pre","hook_event_name":"PreToolUse","tool_name":"Read","tool_input":{"file_path":"config/.env.local"}}'
cbr_ups_json='{"session_id":"cbr-ups","hook_event_name":"UserPromptSubmit","prompt":"my key is AGENT_GUARD_TEST_SECRET"}'
cbr_stop_json=$(jq -nc --arg d "$cbr_dir/stop-repo" \
  '{session_id:"cbr-stop",hook_event_name:"Stop",stop_hook_active:false,cwd:$d}')

cbr_run() { # $1 host, $2 AI_AGENT ('' = unset), $3 subcommand, $4 json, $5 output prefix
  if [ -n "$2" ]; then
    printf '%s' "$4" | AI_AGENT="$2" AGENT_GUARD_HOOK_HOST="$1" \
      "$AG_CLI" "$3" >"$5.out" 2>"$5.err"
  else
    printf '%s' "$4" | env -u AI_AGENT AGENT_GUARD_HOOK_HOST="$1" \
      "$AG_CLI" "$3" >"$5.out" 2>"$5.err"
  fi
}

cbr_check_json() { # $1 name, $2 subcommand, $3 json, $4 jq shape test
  cbr_run claude '' "$2" "$3" "$cbr_dir/base"
  cbr_base_status=$?
  cbr_run claude "$cbr_new" "$2" "$3" "$cbr_dir/new"
  cbr_status=$?
  if [ "$cbr_base_status" -eq 2 ] && [ "$cbr_status" -eq 2 ] \
     && [ ! -s "$cbr_dir/base.out" ] && [ -s "$cbr_dir/base.err" ] \
     && cmp -s "$cbr_dir/base.err" "$cbr_dir/new.err" \
     && [ "$(jq -s 'length' <"$cbr_dir/new.out" 2>/dev/null)" = 1 ] \
     && jq -e --rawfile e "$cbr_dir/new.err" "$4" "$cbr_dir/new.out" >/dev/null 2>&1 \
     && ! grep -q 'my key is' "$cbr_dir/new.out"; then
    ok "$1"
  else
    not_ok "$1 (status $cbr_base_status/$cbr_status)"
    sed 's/^/  stdout: /' "$cbr_dir/new.out"; sed 's/^/  stderr: /' "$cbr_dir/new.err"
  fi
}

cbr_check_json "Claude >= 2.1.214 PreToolUse block adds a deny reason equal to stderr" \
  hook-pre-tool "$cbr_pre_json" \
  '.hookSpecificOutput == {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: ($e | rtrimstr("\n"))}'
cbr_check_json "Claude >= 2.1.214 prompt block adds a reason and suppressOriginalPrompt" \
  hook-user-prompt "$cbr_ups_json" \
  '. == {decision: "block", reason: ($e | rtrimstr("\n")), hookSpecificOutput: {hookEventName: "UserPromptSubmit", suppressOriginalPrompt: true}}'
cbr_check_json "Claude >= 2.1.214 Stop block adds a block reason equal to stderr" \
  hook-stop "$cbr_stop_json" \
  '. == {decision: "block", reason: ($e | rtrimstr("\n"))}'

# Boundary and newer versions get the JSON (must-pass).
for cbr_agent in claude-code_2-1-214_harness claude-code_2-2-0_harness claude-code_3-0-0_agent; do
  cbr_run claude "$cbr_agent" hook-pre-tool "$cbr_pre_json" "$cbr_dir/v"
  if [ $? -eq 2 ] && jq -e '.hookSpecificOutput.permissionDecision == "deny"' "$cbr_dir/v.out" >/dev/null 2>&1; then
    ok "Claude block reason JSON is added for AI_AGENT=$cbr_agent"
  else
    not_ok "Claude block reason JSON is added for AI_AGENT=$cbr_agent"
    sed 's/^/  stdout: /' "$cbr_dir/v.out"; sed 's/^/  stderr: /' "$cbr_dir/v.err"
  fi
done

# Older, unknown or malformed versions and other hosts stay stderr-only
# (must-fail: any stdout here could turn a block into a pass on an old host).
for cbr_case in \
  "claude|claude-code_2-1-213_harness" "claude|claude-code_1-9-999_harness" \
  "claude|" "claude|garbage" "claude|claude-code_2-1-x_harness" \
  "claude|claude-code_2-1-9999999_harness" "claude|claude-code_2-1_harness" \
  "codex|$cbr_new"; do
  cbr_host=${cbr_case%%|*}
  cbr_agent=${cbr_case#*|}
  for cbr_sub in hook-pre-tool hook-user-prompt hook-stop; do
    case "$cbr_sub" in
      hook-pre-tool) cbr_json=$cbr_pre_json ;;
      hook-user-prompt) cbr_json=$cbr_ups_json ;;
      *) cbr_json=$cbr_stop_json ;;
    esac
    cbr_run claude '' "$cbr_sub" "$cbr_json" "$cbr_dir/base"
    cbr_run "$cbr_host" "$cbr_agent" "$cbr_sub" "$cbr_json" "$cbr_dir/v"
    cbr_status=$?
    if [ "$cbr_status" -eq 2 ] && [ ! -s "$cbr_dir/v.out" ] \
       && cmp -s "$cbr_dir/base.err" "$cbr_dir/v.err"; then
      ok "$cbr_sub stays stderr-only for host=$cbr_host AI_AGENT='$cbr_agent'"
    else
      not_ok "$cbr_sub stays stderr-only for host=$cbr_host AI_AGENT='$cbr_agent' (status $cbr_status)"
      sed 's/^/  stdout: /' "$cbr_dir/v.out"; sed 's/^/  stderr: /' "$cbr_dir/v.err"
    fi
  done
done

# Pass-through: allowed calls, unknown tools and a handler's own stdout are untouched.
cbr_run claude "$cbr_new" hook-pre-tool \
  '{"session_id":"cbr-ok","hook_event_name":"PreToolUse","tool_name":"Read","tool_input":{"file_path":"README.md"}}' "$cbr_dir/v"
if [ $? -eq 0 ] && [ ! -s "$cbr_dir/v.out" ]; then
  ok "Claude block reason capture passes an allowed tool call silently"
else
  not_ok "Claude block reason capture passes an allowed tool call silently"
  sed 's/^/  stdout: /' "$cbr_dir/v.out"; sed 's/^/  stderr: /' "$cbr_dir/v.err"
fi
cbr_run claude "$cbr_new" hook-pre-tool \
  '{"session_id":"cbr-unknown","hook_event_name":"PreToolUse","tool_name":"FutureTool","tool_input":{"anything":1}}' "$cbr_dir/v"
if [ $? -eq 0 ] && [ ! -s "$cbr_dir/v.out" ]; then
  ok "Claude block reason capture passes an unknown tool through"
else
  not_ok "Claude block reason capture passes an unknown tool through"
  sed 's/^/  stdout: /' "$cbr_dir/v.out"; sed 's/^/  stderr: /' "$cbr_dir/v.err"
fi
# A non-blocking exit that only writes stderr must not gain a JSON reason:
# decision "block" on exit 0 would itself block.
cbr_run claude "$cbr_new" hook-stop \
  '{"session_id":"cbr-active","hook_event_name":"Stop","stop_hook_active":true}' "$cbr_dir/v"
if [ $? -eq 0 ] && [ ! -s "$cbr_dir/v.out" ] && [ -s "$cbr_dir/v.err" ]; then
  ok "Claude block reason capture adds no JSON to a stderr-only exit 0"
else
  not_ok "Claude block reason capture adds no JSON to a stderr-only exit 0"
  sed 's/^/  stdout: /' "$cbr_dir/v.out"; sed 's/^/  stderr: /' "$cbr_dir/v.err"
fi

# An allowed PreToolUse that writes its own JSON (here the infra-policy notice
# for a commit whose target cannot be resolved) must be byte-for-byte the same
# with and without the capture.
mkdir -p "$cbr_dir/ctx-repo"
git -C "$cbr_dir/ctx-repo" init -q
for cbr_agent in '' "$cbr_new"; do
  cbr_tag=${cbr_agent:+new}
  # The notice is shown once per session, so each run needs fresh session ids.
  jq -nc --arg d "$cbr_dir/ctx-repo" --arg s "cbr-ctx-${cbr_tag:-base}-${TESTTMP##*.}" \
    --arg c 'git -C "$(pwd)" commit -m x' \
    '{session_id:$s,hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c},cwd:$d}' \
    >"$cbr_dir/ctx.json"
  cbr_run claude "$cbr_agent" hook-pre-tool "$(cat "$cbr_dir/ctx.json")" "$cbr_dir/ctx-${cbr_tag:-base}"
  printf '%s\n' "$?" >"$cbr_dir/ctx-${cbr_tag:-base}.status"
done
if [ "$(cat "$cbr_dir/ctx-base.status")" = 0 ] && [ "$(cat "$cbr_dir/ctx-new.status")" = 0 ] \
   && jq -e '.hookSpecificOutput.additionalContext' "$cbr_dir/ctx-base.out" >/dev/null 2>&1 \
   && cmp -s "$cbr_dir/ctx-base.out" "$cbr_dir/ctx-new.out" \
   && cmp -s "$cbr_dir/ctx-base.err" "$cbr_dir/ctx-new.err"; then
  ok "Claude block reason capture keeps an allowed PreToolUse's own stdout byte-for-byte"
else
  not_ok "Claude block reason capture keeps an allowed PreToolUse's own stdout byte-for-byte"
  sed 's/^/  base stdout: /' "$cbr_dir/ctx-base.out"; sed 's/^/  new stdout: /' "$cbr_dir/ctx-new.out"
  sed 's/^/  new stderr: /' "$cbr_dir/ctx-new.err"
fi

printf '%s' "$cbr_ups_json" | AI_AGENT="$cbr_new" AGENT_GUARD_HOOK_HOST=claude \
  AGENT_GUARD_PROMPT_GUARD_MODE=warn "$AG_CLI" hook-user-prompt \
  >"$cbr_dir/v.out" 2>"$cbr_dir/v.err"
if [ $? -eq 0 ] && [ "$(jq -s 'length' <"$cbr_dir/v.out" 2>/dev/null)" = 1 ] \
   && jq -e '.systemMessage and (has("decision") | not)' "$cbr_dir/v.out" >/dev/null 2>&1; then
  ok "Claude block reason capture keeps a non-blocking hook's own JSON unchanged"
else
  not_ok "Claude block reason capture keeps a non-blocking hook's own JSON unchanged"
  sed 's/^/  stdout: /' "$cbr_dir/v.out"; sed 's/^/  stderr: /' "$cbr_dir/v.err"
fi

# Fail-closed paths keep exit 2: malformed host input still blocks, now with a reason.
cbr_run claude "$cbr_new" hook-pre-tool '"not an object"' "$cbr_dir/v"
if [ $? -eq 2 ] && jq -e '.hookSpecificOutput.permissionDecisionReason | contains("not a JSON object")' \
     "$cbr_dir/v.out" >/dev/null 2>&1; then
  ok "Claude block reason capture keeps a malformed-input block at exit 2"
else
  not_ok "Claude block reason capture keeps a malformed-input block at exit 2"
  sed 's/^/  stdout: /' "$cbr_dir/v.out"; sed 's/^/  stderr: /' "$cbr_dir/v.err"
fi

# The Git hook entry point (scan-staged) is not a host hook and is unaffected.
mkdir -p "$cbr_dir/git-repo"
git -C "$cbr_dir/git-repo" init -q
printf 'token = AGENT_GUARD_TEST_SECRET\n' >"$cbr_dir/git-repo/staged.txt"
git -C "$cbr_dir/git-repo" add staged.txt
(cd "$cbr_dir/git-repo" && AI_AGENT="$cbr_new" "$AG_CLI" scan-staged) \
  >"$cbr_dir/v.out" 2>"$cbr_dir/v.err"
cbr_status=$?
if [ "$cbr_status" -ne 0 ] && ! grep -q 'permissionDecision\|"decision"' "$cbr_dir/v.out"; then
  ok "Git hook scan-staged output is unaffected by AI_AGENT"
else
  not_ok "Git hook scan-staged output is unaffected by AI_AGENT (status $cbr_status)"
  sed 's/^/  stdout: /' "$cbr_dir/v.out"; sed 's/^/  stderr: /' "$cbr_dir/v.err"
fi

# About 120 hook runs. Partition 1, not 3: partition 3 is near the 25-minute
# macOS limit (see CONTRIBUTING.md#test-partitions).
run_expect 0 "policy packs deny, warn, audit and count on both hosts from the organization and personal layers, stop a call when a pack cannot be used, and offer the native core a call beside one unless a settings file exists" \
  sh "$ROOT/tests/policy-packs.sh"

fi # end of shard 1

if in_shard 6; then
# Moved from partition 1, whose macOS job alone ran 21 to 25 minutes against the
# 25-minute job limit. Each is a self-contained suite run. tests/partition-membership.sh
# keeps every suite in exactly one partition.
# About 100 hook runs, a minute on macOS.
run_expect 0 "personal exceptions let one deny-read entry or one heuristic finding through only in their scope, audited first" \
  sh "$ROOT/tests/personal-exceptions.sh"
run_expect 0 "large hook inputs stay within a control-relative budget" env AGENT_GUARD_TEST_REQUIRE_AWKS= AGENT_GUARD_TEST_LONG_INPUT_AWKS=default sh "$ROOT/tests/long-input.sh"
run_expect 0 "host plugin lifecycle delegates safely" sh "$ROOT/tests/plugin-management.sh"
run_expect 0 "set-repo-owner.sh keeps the CLI's legacy repository path" sh "$ROOT/tests/set-repo-owner.sh"
run_expect 0 "grep/rg search patterns and new openssl outputs leave out no protected read" \
  sh "$ROOT/tests/search-operand-ground-truth.sh"
run_expect 0 "a protected name matched only with quotes removed must fall inside one shell word; real reads stay blocked" \
  sh "$ROOT/tests/dequoted-word-boundary.sh"
run_expect 0 "runtime environment objects and jq interpolation leave out no protected read" \
  sh "$ROOT/tests/runtime-global-text.sh"
run_expect 0 "CLAUDE_JOB_DIR lookups pass while ORCA_ lookups and secret dumps stay blocked" \
  sh "$ROOT/tests/env-lookup-allowlist.sh"
run_expect 0 "eval of a deferred substitution or one named variable passes; indirect names and secret sources stay blocked" \
  sh "$ROOT/tests/eval-deferred-capture.sh"
run_expect 0 "a Codex or review session stays out of listed container stacks and database clients while a plain session keeps them" \
  sh "$ROOT/tests/container-session-boundary.sh"
run_expect 0 "cat/tee here-document bodies leave out no protected read" \
  sh "$ROOT/tests/heredoc-body-text.sh"
run_expect 0 "a gh --jq value is a jq filter and does not stop a later jq rewrite; real reads stay blocked" \
  sh "$ROOT/tests/gh-jq-option.sh"
run_expect 0 "a quoted word rg, grep or echo only reads is data for the deny patterns; real variable dumps stay blocked" \
  sh "$ROOT/tests/deny-pattern-data-words.sh"
run_expect 0 "a secret name read per command: one in another command passes; one curl or wget carries or is fed stays blocked" \
  sh "$ROOT/tests/network-command-secret-names.sh"
run_expect 0 "a variable dump in text a shell runs stays blocked when it starts after a quote or inside a substitution" \
  sh "$ROOT/tests/shell-fed-dump-text.sh"
run_expect 0 "an empty call named like a protected extension inside quoted code passes; quoted file names, redirects, globs and calls with arguments stay blocked" \
  sh "$ROOT/tests/empty-call-text.sh"
run_expect 0 "a jq in any segment or loop body reads its program as jq text while nothing can change which jq runs; real reads stay blocked" \
  sh "$ROOT/tests/jq-program-segments.sh"
run_expect 0 "a protected name split by brace expansion is held like the name written out; ordinary lists and literal braces pass" \
  sh "$ROOT/tests/brace-expansion-paths.sh"
run_expect 0 "a jq filter that prints the whole environment object is blocked quoted or not; one named member passes" \
  sh "$ROOT/tests/jq-env-dump.sh"
fi # end of shard 6

if in_shard 2; then
# Rank 8: shell builtins that print the whole environment.
expect_json_status 2 "export -p is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"export -p"}}' \
  hook-pre-tool

expect_json_status 2 "declare -p is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"declare -p"}}' \
  hook-pre-tool

expect_json_status 2 "bare set is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"set"}}' \
  hook-pre-tool

expect_json_status 0 "set -e is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"set -e"}}' \
  hook-pre-tool

expect_json_status 0 "set -o pipefail is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"set -o pipefail"}}' \
  hook-pre-tool

for set_dump in 'set | grep -i tok' 'set > out.txt' 'set|base64' 'x; set | head'; do
  expect_json_status 2 "piped or redirected set is blocked: $set_dump" \
    "$(jq -nc --arg c "$set_dump" '{tool_name:"Bash",tool_input:{command:$c}}')" \
    hook-pre-tool
done
expect_json_status 0 "a regex alternation naming set is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"grep -E \"a|set|b\" notes.txt"}}' \
  hook-pre-tool

# The 1Password CLI must be its own word: prose such as `stop reading` is not.
for op_case in '2|op read op://v/i/f' '2|/usr/local/bin/op read op://v/i/f' \
  '2|x; op item get foo' "0|echo 'we stop reading now'" '0|echo "loop item getter"'; do
  expect_json_status "${op_case%%|*}" "1Password CLI word boundary: ${op_case#*|}" \
    "$(jq -nc --arg c "${op_case#*|}" '{tool_name:"Bash",tool_input:{command:$c}}')" \
    hook-pre-tool
done

expect_json_status 0 "export of a single variable is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"export FOO=bar"}}' \
  hook-pre-tool

# Rank 9: additional high-value secret file types.
expect_json_status 2 "Read a PKCS#8 .p8 key is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":"AuthKey.p8"}}' \
  hook-pre-tool

expect_json_status 2 "Read terraform state is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":"terraform.tfstate"}}' \
  hook-pre-tool

expect_json_status 2 "Read .pgpass is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":".pgpass"}}' \
  hook-pre-tool

expect_json_status 0 "Read a terraform module file is allowed" \
  '{"tool_name":"Read","tool_input":{"file_path":"main.tf"}}' \
  hook-pre-tool

# Rank 10: package-manager credential stores (deny-read) and credential dump
# commands (deny-bash). Each blocked case pairs with a nearby benign control.
expect_json_status 2 "cat ~/.bundle/config is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat ~/.bundle/config"}}' \
  hook-pre-tool

expect_json_status 2 "Read project .bundle/config is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":".bundle/config"}}' \
  hook-pre-tool

expect_json_status 0 "cat Gemfile.lock is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"cat Gemfile.lock"}}' \
  hook-pre-tool

expect_json_status 2 "Read .gem/credentials is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":".gem/credentials"}}' \
  hook-pre-tool

expect_json_status 0 "gem list is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"gem list"}}' \
  hook-pre-tool

expect_json_status 2 "cat ~/.cargo/credentials.toml is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat ~/.cargo/credentials.toml"}}' \
  hook-pre-tool

expect_json_status 0 "cat ~/.cargo/config.toml is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"cat ~/.cargo/config.toml"}}' \
  hook-pre-tool

expect_json_status 2 "cat ~/.composer/auth.json is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat ~/.composer/auth.json"}}' \
  hook-pre-tool

expect_json_status 2 "Read ~/.config/composer/auth.json is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":"/home/u/.config/composer/auth.json"}}' \
  hook-pre-tool

expect_json_status 0 "cat tests/fixtures/auth.json is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"cat tests/fixtures/auth.json"}}' \
  hook-pre-tool

expect_json_status 2 "Read ~/.m2/settings.xml is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":"/home/u/.m2/settings.xml"}}' \
  hook-pre-tool

expect_json_status 0 "cat pom.xml is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"cat pom.xml"}}' \
  hook-pre-tool

expect_json_status 2 "cat ~/.gradle/gradle.properties is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"cat ~/.gradle/gradle.properties"}}' \
  hook-pre-tool

expect_json_status 0 "project-root gradle.properties stays readable" \
  '{"tool_name":"Read","tool_input":{"file_path":"gradle.properties"}}' \
  hook-pre-tool

expect_json_status 2 "Read pip.conf is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":"/home/u/.config/pip/pip.conf"}}' \
  hook-pre-tool

expect_json_status 0 "cat requirements.txt is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"cat requirements.txt"}}' \
  hook-pre-tool

expect_json_status 2 "Read pypoetry/auth.toml is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":"/home/u/.config/pypoetry/auth.toml"}}' \
  hook-pre-tool

expect_json_status 0 "cat pyproject.toml is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"cat pyproject.toml"}}' \
  hook-pre-tool

expect_json_status 2 "Read ~/.terraformrc is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":"/home/u/.terraformrc"}}' \
  hook-pre-tool

expect_json_status 2 "bundle config list is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"bundle config list"}}' \
  hook-pre-tool

expect_json_status 2 "bare bundle config is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"bundle config"}}' \
  hook-pre-tool

expect_json_status 2 "bundle config get github.com is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"bundle config get github.com"}}' \
  hook-pre-tool

expect_json_status 2 "bundle config legacy host read is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"bundle config github.com"}}' \
  hook-pre-tool

expect_json_status 0 "bundle config set --local path is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"bundle config set --local path vendor/bundle"}}' \
  hook-pre-tool

expect_json_status 0 "bundle install is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"bundle install"}}' \
  hook-pre-tool

expect_json_status 2 "npm config get _authToken is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"npm config get //npm.pkg.github.com/:_authToken"}}' \
  hook-pre-tool

expect_json_status 0 "npm config get registry is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"npm config get registry"}}' \
  hook-pre-tool

expect_json_status 0 "npm config list is allowed (npm redacts protected keys)" \
  '{"tool_name":"Bash","tool_input":{"command":"npm config list"}}' \
  hook-pre-tool

expect_json_status 2 "yarn config get npmAuthToken is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"yarn config get npmAuthToken"}}' \
  hook-pre-tool

expect_json_status 0 "yarn config get nodeLinker is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"yarn config get nodeLinker"}}' \
  hook-pre-tool

expect_json_status 2 "git credential fill is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"printf %s url=https://github.com | git credential fill"}}' \
  hook-pre-tool

expect_json_status 2 "git credential-store get is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"git credential-store get"}}' \
  hook-pre-tool

expect_json_status 0 "git config credential.helper is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"git config credential.helper"}}' \
  hook-pre-tool

expect_json_status 2 "pip config list is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"pip config list"}}' \
  hook-pre-tool

expect_json_status 0 "pip install -r requirements.txt is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"pip install -r requirements.txt"}}' \
  hook-pre-tool

expect_json_status 2 "composer config github-oauth read is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"composer config -g github-oauth.github.com"}}' \
  hook-pre-tool

expect_json_status 0 "composer install is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"composer install"}}' \
  hook-pre-tool

expect_json_status 0 "composer config repositories is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"composer config repositories.foo vcs https://example.com/repo.git"}}' \
  hook-pre-tool

expect_json_status 2 "mvn effective-settings with showPasswords is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"mvn help:effective-settings -DshowPasswords=true"}}' \
  hook-pre-tool

expect_json_status 0 "mvn help:effective-settings (masked default) is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"mvn help:effective-settings"}}' \
  hook-pre-tool

expect_json_status 2 "security find-internet-password is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"security find-internet-password -s github.com -w"}}' \
  hook-pre-tool

bash_cmd_case() { # $1 expected status, $2 name, $3 command
  expect_json_status "$1" "$2" \
    "$(jq -nc --arg c "$3" '{tool_name:"Bash",tool_input:{command:$c}}')" \
    hook-pre-tool
}

# No keychain path in these commands, so only the deny-bash line can block them.
bash_cmd_case 2 "security dump-keychain is blocked" "security dump-keychain"
bash_cmd_case 2 "security dump-keychain -d is blocked" "security dump-keychain -d"
bash_cmd_case 2 "security with a leading option before dump-keychain is blocked" \
  "security -q dump-keychain"
bash_cmd_case 2 "security dump-keychain by absolute path is blocked" \
  "/usr/bin/security dump-keychain"
bash_cmd_case 2 "security find-generic-password without -w stays blocked" \
  "security find-generic-password -s svc"

# Both keychain lines share one left boundary (#469): a longer command name
# that only ends in `security` is another program. Both hosts read the same
# boundary.
bash_cmd_host_case() { # $1 host, $2 expected status, $3 name, $4 command
  jq -nc --arg c "$4" '{tool_name:"Bash",tool_input:{command:$c}}' \
    | AGENT_GUARD_HOOK_HOST="$1" "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq "$2" ]; then
    ok "$1: $3"
  else
    not_ok "$1: $3 (expected $2, got $status)"
    sed 's/^/  stdout: /' "$OUT"
    sed 's/^/  stderr: /' "$ERR"
  fi
}
for keychain_host in claude codex; do
  bash_cmd_host_case "$keychain_host" 2 "security find-generic-password -w is blocked" \
    "security find-generic-password -s svc -w"
  bash_cmd_host_case "$keychain_host" 2 "security find-generic-password by absolute path is blocked" \
    "/usr/bin/security find-generic-password -s svc -w"
  bash_cmd_host_case "$keychain_host" 2 "security find-internet-password after a separator is blocked" \
    "cd /tmp && security find-internet-password -s example.com"
  bash_cmd_host_case "$keychain_host" 0 "my-security find-generic-password is another command" \
    "my-security find-generic-password"
  bash_cmd_host_case "$keychain_host" 0 "mysecurity find-generic-password is another command" \
    "mysecurity find-generic-password -s svc -w"
  bash_cmd_host_case "$keychain_host" 0 "my_security find-internet-password is another command" \
    "my_security find-internet-password"
  bash_cmd_host_case "$keychain_host" 0 "my-security dump-keychain is another command" \
    "my-security dump-keychain"
done
bash_cmd_case 0 "security list-keychains is allowed" "security list-keychains"
bash_cmd_case 0 "security dump-trust-settings is allowed" "security dump-trust-settings"
bash_cmd_case 0 "security find-certificate is allowed" "security find-certificate -c acme"
bash_cmd_case 0 "a commit message naming dump-keychain is allowed" \
  "git commit -m 'docs: security dump-keychain is denied'"

# A URL whose userinfo carries a password puts it in argv and the transcript.
bash_cmd_case 2 "git clone with user:password in the URL is blocked" \
  "git clone https://deploy:pw@example.com/acme/api.git"
bash_cmd_case 2 "git remote set-url with user:password in the URL is blocked" \
  "git remote set-url origin https://x:y@example.com/acme/api.git"
bash_cmd_case 2 "a database URL with user:password is blocked" \
  "psql postgres://app:pw@db.example.com/acme"
bash_cmd_case 2 "a URL with an empty user and a password is blocked" \
  "redis-cli -u redis://:pw@cache.example.com:6379"
bash_cmd_case 2 "an upper-case URL scheme with user:password is blocked" \
  "curl HTTPS://u:p@example.com/"
bash_cmd_case 2 "a password given as a shell variable is blocked" \
  'git clone https://deploy:$GIT_PW@example.com/acme/api.git'
bash_cmd_case 2 "a password given as a braced shell variable is blocked" \
  'docker run -e DATABASE_URL=postgres://app:${PG_PW}@db/acme acme/api'
bash_cmd_case 0 "a URL with a user and no password is allowed" \
  "git clone ssh://git@example.com/acme/api.git"
bash_cmd_case 0 "an scp-style git remote is allowed" \
  "git clone git@example.com:acme/api.git"
bash_cmd_case 0 "an @ in a URL path is allowed" \
  "curl https://example.com/users/@alice"
bash_cmd_case 0 "an @ in a URL query is allowed" \
  "curl 'https://example.com/search?q=a:b@c'"
bash_cmd_case 0 "an @ in a query right after a port is allowed" \
  "curl 'https://example.com:8443?next=a@b'"
bash_cmd_case 0 "an @ in a path after a port is allowed" \
  "curl https://example.com:8443/@alice"
bash_cmd_case 0 "an IPv6 host with a port is allowed" \
  "curl 'http://[::1]:8080/health'"
bash_cmd_case 0 "an email address in a commit message is allowed" \
  "git commit -m 'Reported-by: alice@example.com'"
bash_cmd_case 0 "a userinfo URL inside a commit message is not a deny-bash match" \
  "git commit -m 'see https://u:p@example.com'"
bash_cmd_case 0 "a URL and a later email in one compact JSON word are allowed" \
  "curl -d '{\"callback\":\"http://localhost:3000\",\"email\":\"alice@example.com\"}' https://example.com/hooks"
bash_cmd_case 0 "a URL and an email in one compact jq object are allowed" \
  "jq -n '{\"homepage\":\"https://example.com\",\"author\":\"alice@example.com\"}'"

# #470: curl basic auth with a password puts it in argv, and the shell removes
# quotes inside a word before it runs it, so a quoted scheme or a quote-split
# command name reaches the process as the plain name the patterns know. The
# values are placeholders. The tool name is joined at run time so the
# repository's own scan (the gitleaks basic-auth rule) finds no literal here.
qj_curl=$(printf '%s%s' cu rl)
for qj_host in claude codex; do
  for qj_cmd in \
    "$qj_curl -u USER_PH:PASS_PH https://example.com/api" \
    "$qj_curl --user USER_PH:PASS_PH https://example.com/api" \
    "$qj_curl --user=USER_PH:PASS_PH https://example.com/api" \
    "$qj_curl -uUSER_PH:PASS_PH https://example.com/api" \
    "$qj_curl -su USER_PH:PASS_PH https://example.com/api" \
    "$qj_curl -u :PASS_PH https://example.com/api" \
    "$qj_curl -u \"USER_PH:PASS_PH\" https://example.com/api" \
    "$qj_curl -u \"\$API_USER:\$API_PASS\" https://example.com/api" \
    "/usr/bin/$qj_curl -fsS -u USER_PH:PASS_PH https://example.com/api" \
    "git clone 'http's'://USER_PH:PASS_PH@example.com/r.git" \
    "git clone 'http''s'://USER_PH:PASS_PH@example.com/r.git" \
    'git clone "https"://USER_PH:PASS_PH@example.com/r.git' \
    'git clone https://USER_PH:"$GIT_PW"@example.com/r.git' \
    "c'u'rl -H \"Authorization: Bearer \$API_TOKEN\" https://example.com" \
    'cu\rl -H "Authorization: Bearer $API_TOKEN" https://example.com' \
    '"sec"urity dump-keychain' \
    "s'ecurity' find-generic-password -s x -w" \
    '"security" dump-keychain' \
    "cd /tmp && 'security' find-internet-password -s example.com" \
    "\$'sec'urity dump-keychain"
  do
    bash_cmd_host_case "$qj_host" 2 "blocked: $qj_cmd" "$qj_cmd"
  done
  for qj_cmd in \
    'curl -u alice https://example.com/api' \
    'curl -u alice https://example.com:8443/api' \
    'curl --user alice https://example.com/api' \
    'curl -u alice: https://example.com/api' \
    'curl --negotiate -u : https://example.com/api' \
    'curl -u "$CREDS" https://example.com/api' \
    'sort -u a:b file' \
    "curl -H 'Accept: application/json' https://example.com/api" \
    "curl -d '{\"callback\":\"http://localhost:3000\",\"email\":\"alice@example.com\"}' https://example.com/hooks" \
    'curl -d "{\"callback\":\"http://localhost:3000\",\"email\":\"alice@example.com\"}" https://example.com/hooks' \
    'grep -rn "printenv" src' \
    "grep -E 'a|env|b' file" \
    'grep -w "set" file' \
    'echo "load the env"' \
    "echo 'use (env)'" \
    "echo it's fine" \
    "find . -name '*.sh' -exec grep -l x {} \\;" \
    "jq -r '.env' package.json" \
    'FOO="bar" ls' \
    "my-'security' find-generic-password" \
    "git commit -m \"docs: c'u'rl and \\\"sec\\\"urity dump-keychain are denied\""
  do
    bash_cmd_host_case "$qj_host" 0 "allowed: $qj_cmd" "$qj_cmd"
  done
done

expect_json_status 2 "gcloud auth print-refresh-token is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"gcloud auth print-refresh-token"}}' \
  hook-pre-tool

# Rank 10 hardening: alias/flag/version/helper bypass variants and the
# over-block carve-outs the patterns are anchored to avoid.
expect_json_status 2 "bundler alias config list is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"bundler config list"}}' \
  hook-pre-tool

expect_json_status 2 "bundle config in a subshell is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"x=$(bundle config list)"}}' \
  hook-pre-tool

expect_json_status 2 "bundle config with a trailing fd redirect is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"bundle config 2>&1"}}' \
  hook-pre-tool

expect_json_status 0 "bundle legacy set form (dotted key with value) is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"bundle config github.com user:sometoken"}}' \
  hook-pre-tool

expect_json_status 0 "bundle config unset is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"bundle config unset github.com"}}' \
  hook-pre-tool

expect_json_status 2 "npm config get with the key placed second is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"npm config get registry //npm.pkg.github.com/:_authToken"}}' \
  hook-pre-tool

expect_json_status 2 "npm c alias get of a token is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"npm c get //npm.pkg.github.com/:_authToken"}}' \
  hook-pre-tool

expect_json_status 2 "npm get alias of a token is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"npm get //npm.pkg.github.com/:_authToken"}}' \
  hook-pre-tool

expect_json_status 2 "yarn config get npmRegistries (nested tokens) is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"yarn config get npmRegistries"}}' \
  hook-pre-tool

expect_json_status 2 "git credential-libsecret get is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"git credential-libsecret get"}}' \
  hook-pre-tool

expect_json_status 2 "git -C dir credential fill is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"git -C /repo credential fill"}}' \
  hook-pre-tool

expect_json_status 0 "git config credential.helper (read of a non-secret) is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"git config --get credential.helper"}}' \
  hook-pre-tool

expect_json_status 2 "version-suffixed pip3.12 config list is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"pip3.12 config list"}}' \
  hook-pre-tool

expect_json_status 2 "pip config with a scope flag before list is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"pip config --user list"}}' \
  hook-pre-tool

expect_json_status 0 "pipx config is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"pipx config list"}}' \
  hook-pre-tool

expect_json_status 2 "composer config --list dump is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"composer config -g --list"}}' \
  hook-pre-tool

expect_json_status 0 "composer repository key containing bearer is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"composer config repositories.bearer vcs https://example.com/x.git"}}' \
  hook-pre-tool

expect_json_status 2 "mvn effective-settings with reversed flag order is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"mvn -DshowPasswords=true help:effective-settings"}}' \
  hook-pre-tool

expect_json_status 0 "a filename mentioning effective-settings and showPasswords is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"cat notes-effective-settings-showPasswords.md"}}' \
  hook-pre-tool

expect_json_status 2 "security find-generic-password stays blocked after merge" \
  '{"tool_name":"Bash","tool_input":{"command":"security find-generic-password -s svc -w"}}' \
  hook-pre-tool

expect_json_status 2 "Read terraform.rc is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":"terraform.rc"}}' \
  hook-pre-tool

expect_json_status 2 "pnpm config get _authToken is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"pnpm config get //npm.pkg.github.com/:_authToken"}}' \
  hook-pre-tool

expect_json_status 2 "pnpm config list (unmasked) is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"pnpm config list"}}' \
  hook-pre-tool

expect_json_status 0 "pnpm config get registry is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"pnpm config get registry"}}' \
  hook-pre-tool

expect_json_status 2 "Read ~/.bunfig.toml is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":"/home/u/.bunfig.toml"}}' \
  hook-pre-tool

expect_json_status 0 "project-root bunfig.toml stays readable" \
  '{"tool_name":"Read","tool_input":{"file_path":"bunfig.toml"}}' \
  hook-pre-tool

# Codex cross-validation: leading global options and alternate invocation
# forms an agent may emit, plus the showPasswords=false safe-default control.
expect_json_status 2 "bundle config with a leading flag before the key is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"bundle config --parseable github.com"}}' \
  hook-pre-tool

expect_json_status 2 "npm with a global option before config get is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"npm --location=user config get //npm.pkg.github.com/:_authToken"}}' \
  hook-pre-tool

expect_json_status 2 "direct git-credential helper executable is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"git-credential-osxkeychain get"}}' \
  hook-pre-tool

expect_json_status 2 "pip config debug is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"pip3 config debug"}}' \
  hook-pre-tool

expect_json_status 2 "php composer.phar config credential read is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"php composer.phar config -g github-oauth.github.com"}}' \
  hook-pre-tool

expect_json_status 2 "mvnw wrapper effective-settings showPasswords is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"./mvnw help:effective-settings -DshowPasswords=true"}}' \
  hook-pre-tool

expect_json_status 0 "mvn effective-settings showPasswords=false is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"mvn help:effective-settings -DshowPasswords=false"}}' \
  hook-pre-tool

expect_json_status 2 "security with a leading option before the subcommand is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"security -q find-internet-password -s github.com -w"}}' \
  hook-pre-tool

expect_json_status 2 "gcloud with a global flag before auth print-token is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"gcloud --quiet auth print-refresh-token"}}' \
  hook-pre-tool

# Second Codex pass: the "leading global options" contract above held for npm,
# pip, pnpm and yarn but NOT for composer and bundler, whose patterns required
# `config` to follow the binary immediately. Composer's documented
# `global <command>` wrapper runs against COMPOSER_HOME, which is where the
# stored OAuth token lives, so these read the credential store with no path and
# no secret anywhere in the command for a later scan to catch.
expect_json_status 2 "composer global wrapper before config is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"composer global config github-oauth.github.com"}}' \
  hook-pre-tool

expect_json_status 2 "composer global wrapper before a config dump is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"composer global config -l"}}' \
  hook-pre-tool

expect_json_status 2 "composer with a global option before config is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"composer --no-ansi config --global github-oauth.github.com"}}' \
  hook-pre-tool

expect_json_status 2 "composer.phar global wrapper before config is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"php composer.phar global config http-basic"}}' \
  hook-pre-tool

expect_json_status 2 "bundle with a global option before config is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"bundle --verbose config --parseable"}}' \
  hook-pre-tool

# Over-block controls for the widened prefixes: a wrapper or option run that
# never reaches a `config` subcommand must stay allowed.
expect_json_status 0 "composer global require is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"composer global require phpunit/phpunit"}}' \
  hook-pre-tool

expect_json_status 0 "composer require of a config-named package is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"composer require --dev config/foo"}}' \
  hook-pre-tool

expect_json_status 0 "bundle with a global option before install is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"bundle --verbose install"}}' \
  hook-pre-tool

expect_json_status 0 "bundle config set is allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"bundle config set path vendor/bundle"}}' \
  hook-pre-tool

expect_json_status 2 "Read XDG gem/credentials is blocked" \
  '{"tool_name":"Read","tool_input":{"file_path":"/home/u/.local/share/gem/credentials"}}' \
  hook-pre-tool

expect_json_status 0 "a vendored gem/credentials directory stays readable" \
  '{"tool_name":"Bash","tool_input":{"command":"cat vendor/gem/credentials"}}' \
  hook-pre-tool

expect_json_status 0 "PII hook mode defaults off" \
  '{"tool_name":"Write","tool_input":{"file_path":"note.txt","content":"email jane@example.com"}}' \
  hook-pre-tool

printf '%s' '{"tool_name":"Write","tool_input":{"file_path":"note.txt","content":"email jane@example.com"}}' \
  | AGENT_GUARD_PII_HOOK_MODE=block "$AG_CLI" hook-pre-tool \
    >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "PII hook block mode blocks proposed Write content"
else
  not_ok "PII hook block mode blocks proposed Write content (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# A hook takes the provider only from the personal settings file, which holds
# none but regex, http or pleno: one from the environment is ignored, and the
# default regex provider still blocks.
printf '%s' '{"tool_name":"Write","tool_input":{"file_path":"note.txt","content":"email jane@example.com"}}' \
  | AGENT_GUARD_PII_HOOK_MODE=block \
    AGENT_GUARD_PII_PROVIDER=unsupported \
    "$AG_CLI" hook-pre-tool \
    >"$OUT" 2>"$ERR"
status=$?
count=$(grep -c 'unsupported provider' "$ERR")
if [ "$status" -eq 2 ] && [ "$count" -eq 0 ] && grep -q 'PII' "$ERR"; then
  ok "PII hook block mode ignores an unknown provider from the environment and still blocks"
else
  not_ok "PII hook block mode ignores an unknown provider from the environment and still blocks (expected 2, got $status)"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi

printf '%s' '{"tool_name":"NotebookEdit","tool_input":{"notebook_path":"nb.ipynb","new_source":"contact jane@example.com"}}' \
  | AGENT_GUARD_PII_HOOK_MODE=block "$AG_CLI" hook-pre-tool \
    >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "PII hook block mode blocks proposed NotebookEdit content"
else
  not_ok "PII hook block mode blocks proposed NotebookEdit content (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

printf '%s' '{"tool_name":"WebSearch","tool_input":{"query":"look up 203.0.113.42"}}' \
  | AGENT_GUARD_PII_HOOK_MODE=block "$AG_CLI" hook-pre-tool \
    >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "PII hook block mode blocks WebSearch input"
else
  not_ok "PII hook block mode blocks WebSearch input (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

printf '%s' '{"tool_name":"mcp__server__tool","tool_input":{"note":"call 555-123-4567"}}' \
  | AGENT_GUARD_PII_HOOK_MODE=block "$AG_CLI" hook-pre-tool \
    >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "PII hook block mode blocks MCP input"
else
  not_ok "PII hook block mode blocks MCP input (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

printf '%s' '{"tool_name":"Write","tool_input":{"file_path":"note.txt","content":"AGENT_GUARD_TEST_SECRET jane@example.com"}}' \
  | AGENT_GUARD_PII_HOOK_MODE=block "$AG_CLI" hook-pre-tool \
    >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ] && grep -q 'secret-like' "$ERR"; then
  ok "secret scanning runs before PII hook scanning"
else
  not_ok "secret scanning runs before PII hook scanning (expected secret-like block, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# mask mode: clean input passes through (nothing to block on the way in).
printf '%s' '{"tool_name":"Write","tool_input":{"file_path":"note.txt","content":"clean"}}' \
  | AGENT_GUARD_PII_HOOK_MODE=mask "$AG_CLI" hook-pre-tool \
    >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 0 ]; then
  ok "PII mask mode allows clean input"
else
  not_ok "PII mask mode allows clean input (expected 0, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# mask mode: Tier-1 PII (email) is allowed IN — it gets masked on output instead.
printf '%s' '{"tool_name":"Write","tool_input":{"file_path":"note.txt","content":"contact jane@example.com"}}' \
  | AGENT_GUARD_PII_HOOK_MODE=mask "$AG_CLI" hook-pre-tool \
    >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 0 ]; then
  ok "PII mask mode allows Tier-1 PII (email) input"
else
  not_ok "PII mask mode allows Tier-1 PII (email) input (expected 0, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# mask mode: Tier-2 PII (KR resident registration number) is hard-blocked on input.
printf '%s' '{"tool_name":"Write","tool_input":{"file_path":"note.txt","content":"id 900101-1234567"}}' \
  | AGENT_GUARD_PII_HOOK_MODE=mask "$AG_CLI" hook-pre-tool \
    >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ] && grep -q 'high-sensitivity PII' "$ERR"; then
  ok "PII mask mode blocks Tier-2 PII (resident reg. no.) input"
else
  not_ok "PII mask mode blocks Tier-2 PII input (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# mask mode: Tier-2 credit card is hard-blocked on input.
# (Card number assembled at runtime so this test file holds no contiguous PAN.)
cc="4111 1111 ""1111 1111"
printf '%s' "{\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"note.txt\",\"content\":\"card $cc\"}}" \
  | AGENT_GUARD_PII_HOOK_MODE=mask "$AG_CLI" hook-pre-tool \
    >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ] && grep -q 'high-sensitivity PII' "$ERR"; then
  ok "PII mask mode blocks Tier-2 PII (credit card) input"
else
  not_ok "PII mask mode blocks Tier-2 PII (credit card) input (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# mask mode: a 15-digit Amex card is hard-blocked on input (not just 16-digit).
# (Assembled at runtime so this test file holds no contiguous PAN.)
amex="3782 ""822463 ""10005"
printf '%s' "{\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"note.txt\",\"content\":\"card $amex\"}}" \
  | AGENT_GUARD_PII_HOOK_MODE=mask "$AG_CLI" hook-pre-tool \
    >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ] && grep -q 'high-sensitivity PII' "$ERR"; then
  ok "PII mask mode blocks Tier-2 PII (15-digit Amex) input"
else
  not_ok "PII mask mode blocks Tier-2 PII (15-digit Amex) input (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# mask mode: Tier-2 US SSN is hard-blocked on input.
printf '%s' '{"tool_name":"Write","tool_input":{"file_path":"note.txt","content":"ssn 123-45-6789"}}' \
  | AGENT_GUARD_PII_HOOK_MODE=mask "$AG_CLI" hook-pre-tool \
    >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ] && grep -q 'high-sensitivity PII' "$ERR"; then
  ok "PII mask mode blocks Tier-2 PII (US SSN) input"
else
  not_ok "PII mask mode blocks Tier-2 PII (US SSN) input (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# mask mode fails closed: a Tier-2 detector that errors blocks even clean input.
# The stub fails only the gate's own awk program, so the dependency checks stay
# green and this isolates block_on_pii_text from an infra-degraded exit.
if [ -x /usr/bin/awk ]; then
  PII_STUB_BIN="$TMP_ROOT/pii-stub-bin"
  mkdir -p "$PII_STUB_BIN"
  printf '%s\n' '#!/bin/sh' 'for a in "$@"; do' \
    '  case $a in *mask_tier2*) exit 3 ;; esac' 'done' \
    'exec /usr/bin/awk "$@"' > "$PII_STUB_BIN/awk"
  chmod +x "$PII_STUB_BIN/awk"
  printf '%s' '{"tool_name":"Write","tool_input":{"file_path":"note.txt","content":"clean"}}' \
    | PATH="$PII_STUB_BIN:$PATH" AGENT_GUARD_PII_HOOK_MODE=mask \
      "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 2 ] && grep -q 'Tier-2 PII detector failed' "$ERR"; then
    ok "PII mask mode fails closed when the Tier-2 detector errors"
  else
    not_ok "PII mask mode fails closed when the Tier-2 detector errors (expected 2, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi
fi

TEST_REPO="$TMP_ROOT/repo"
mkdir -p "$TEST_REPO"
(
  cd "$TEST_REPO" || exit 2
  git init -q
  git config user.email test@example.com
  git config user.name test
  printf '%s\n' "clean" > README.md
  git add README.md
  git commit -q -m init

  printf '%s\n' "AGENT_GUARD_TEST_SECRET" > staged.txt
  git add staged.txt
  "$AG_CLI" scan-staged >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 1 ]; then
  ok "scan-staged detects staged secret"
else
  not_ok "scan-staged detects staged secret (expected 1, got $status)"
fi

(
  cd "$TEST_REPO" || exit 2
  git reset -q
  rm -f staged.txt
  printf '%s\n' "AGENT_GUARD_TEST_SECRET" > untracked.txt
  "$AG_CLI" scan-working-tree >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 1 ]; then
  ok "scan-working-tree detects untracked secret"
else
  not_ok "scan-working-tree detects untracked secret (expected 1, got $status)"
fi

# Every untracked or lockfile name reaches its reader whole, however long.
LONG_REPO="$TMP_ROOT/long-name-repo"
long_seg=$(printf '%0100d' 0)
long_dir="$LONG_REPO/deep/$long_seg/$long_seg"
long_file="$long_dir/$(printf '%060d' 0).txt"
mkdir -p "$long_dir"
git -C "$LONG_REPO" init -q
printf '%s\n' '{"lockfileVersion": 3, "packages": {}}' >"$long_dir/package-lock.json"
printf '%s\n' "port = 8080" >"$long_file"
long_case() {  # $1 = expected status, $2 = name, $3... = CLI arguments, run in LONG_REPO
  lc_expected=$1
  lc_name=$2
  shift 2
  (cd "$LONG_REPO" && "$AG_CLI" "$@") >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq "$lc_expected" ]; then
    ok "$lc_name"
  else
    not_ok "$lc_name (expected $lc_expected, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi
}
long_case 0 "scan-working-tree reads clean untracked files with long names" scan-working-tree
long_case 0 "scan-path filters a lockfile with a long path" scan-path "$LONG_REPO/deep"
printf '%s\n' "AGENT_GUARD_TEST_SECRET" >"$long_file"
long_case 1 "scan-working-tree finds a secret in an untracked file with a long name" scan-working-tree
printf '%s\n' "port = 8080" >"$long_file"
printf '%s\n' "AGENT_GUARD_TEST_SECRET" >"$LONG_REPO/short.txt"
long_case 1 "scan-working-tree finds a secret beside an untracked file with a long name" scan-working-tree

# A staged line whose own content begins with "++ " reaches git diff as
# "+++ ..." — the added-line filter must scan it, not mistake it for a
# "+++ b/path" file header and drop it.
(
  cd "$TEST_REPO" || exit 2
  git reset -q
  rm -f staged.txt untracked.txt
  printf '%s\n' "++ AGENT_GUARD_TEST_SECRET" > plusplus.txt
  sed 's|^++ |++ b/|' plusplus.txt > plusplus.tmp
  mv plusplus.tmp plusplus.txt
  git add plusplus.txt
  "$AG_CLI" scan-staged >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 1 ]; then
  ok "scan-staged scans an added line whose content starts with '++ '"
else
  not_ok "scan-staged scans an added line whose content starts with '++ ' (expected 1, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# Same "++ " line, exercised through the working-tree diff path (a tracked
# modification, not an untracked file which takes the cat path instead).
(
  cd "$TEST_REPO" || exit 2
  git reset -q
  printf '%s\n' "benign baseline" > plusplus.txt
  git add plusplus.txt
  git commit -q -m plusplus-baseline
  printf '%s\n' "benign baseline" "++ AGENT_GUARD_TEST_SECRET" > plusplus.txt
  "$AG_CLI" scan-working-tree >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 1 ]; then
  ok "scan-working-tree scans a tracked '++ ' line in a modified file"
else
  not_ok "scan-working-tree scans a tracked '++ ' line in a modified file (expected 1, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi
(
  cd "$TEST_REPO" || exit 2
  git rm -q plusplus.txt >/dev/null 2>&1
  git commit -q -m drop-plusplus >/dev/null 2>&1
)

(
  cd "$TEST_REPO" || exit 2
  printf '%s' '{"stop_hook_active":true}' | "$AG_CLI" hook-stop >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 0 ]; then
  ok "hook-stop loop protection allows active stop hook"
else
  not_ok "hook-stop loop protection allows active stop hook (expected 0, got $status)"
fi

(
  cd "$TEST_REPO" || exit 2
  git reset -q
  rm -f staged.txt untracked.txt
  printf '%s\n' "AGENT_GUARD_TEST_SECRET" > leak.txt
  git add leak.txt
  printf '%s' '{"tool_name":"Bash","tool_input":{"command":"git -c user.name=x commit -m leak"}}' \
    | "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 2 ]; then
  ok "git -c option-form commit with staged secret is intercepted"
else
  not_ok "git -c option-form commit with staged secret is intercepted (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

(
  cd "$TEST_REPO" || exit 2
  printf '%s' '{"tool_name":"Bash","tool_input":{"command":"git -C . push origin main"}}' \
    | "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 2 ]; then
  ok "git -C option-form push with staged secret is intercepted"
else
  not_ok "git -C option-form push with staged secret is intercepted (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# `git -C` is relative to the command's execution directory, not the hook's
# process cwd. The target repo must win over a clean hook cwd.
(
  cd "$TMP_ROOT" || exit 2
  test_repo_rel=${TEST_REPO#"$TMP_ROOT"/}
  jq -nc --arg command "git -C $test_repo_rel commit -m leak" --arg workdir "$TMP_ROOT" \
    '{tool_name:"Bash",tool_input:{command:$command,workdir:$workdir}}' \
    | "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 2 ] && grep -q 'staged changes contain secret-like values' "$ERR"; then
  ok "git -C resolves relative to tool_input.workdir before staged scanning"
else
  not_ok "git -C resolves relative to tool_input.workdir (expected staged-secret block, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# Quoted and backslash-escaped -C values are one shell word. Preserve that word
# while resolving the repository instead of splitting it at the embedded space.
ln -s "$TEST_REPO" "$TMP_ROOT/git-c target"
jq -nc --arg command "git -C 'git-c'\\ target commit -m leak" --arg workdir "$TMP_ROOT" \
  '{tool_name:"Bash",tool_input:{command:$command,workdir:$workdir}}' \
  | "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "git -C preserves quoted and escaped paths while scanning staged changes"
else
  not_ok "git -C preserves quoted and escaped paths (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# env changes cwd before launching git. Apply its -C/--chdir first so a clean
# repo at the unadjusted path cannot hide a staged secret in the real target.
mkdir -p "$TMP_ROOT/env-c-parent/base" "$TMP_ROOT/target"
ln -s "$TEST_REPO" "$TMP_ROOT/env-c-parent/base/target"
(cd "$TMP_ROOT/target" && git init -q)
jq -nc \
  --arg command 'env -C env-c-parent env --chdir=base git -C target commit -m leak' \
  --arg workdir "$TMP_ROOT" \
  '{tool_name:"Bash",tool_input:{command:$command,workdir:$workdir}}' \
  | "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "env cwd options are applied before git -C staged scanning"
else
  not_ok "env cwd options are applied before git -C (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

printf '%s' '{"tool_name":"Bash","tool_input":{"command":"git -C \"$REPO\" commit -m leak"}}' \
  | AGENT_GUARD_INFRA_FAILURE_MODE=closed \
      "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ] && grep -q 'could not be resolved safely' "$ERR"; then
  ok "dynamic git cwd follows the configured infrastructure failure policy"
else
  not_ok "dynamic git cwd follows infrastructure policy (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# Compound lines whose commit or push the scan can follow reach the staged
# scan in closed mode: a cd after gh, a continued line, a here-document only
# gh reads, and a $HOME or ~ variable. The secret repository still blocks.
compound_clean="$TMP_ROOT/compound-clean"
git init -q "$compound_clean"
for compound_case in "$TEST_REPO 2" "$compound_clean 0"; do
  compound_repo=${compound_case% *}
  compound_want=${compound_case##* }
  for shell_cmd in \
    "gh auth status 2>&1 | grep -E scopes; cd $compound_repo && git push -q origin HEAD:release/x 2>&1 | tail -2; git ls-remote origin release/x" \
    "cd $compound_repo && git add README.md && git commit -S -q -m docs && git push -q -u origin HEAD" \
    "$(printf 'cd %s && \\\ngit commit -q -m docs' "$compound_repo")" \
    "$(printf 'cat > %s/b.md <<%s\nRan `npm test`\nEOF\n/opt/homebrew/bin/gh pr edit 1 --body-file %s/b.md; git -C %s push' "$TMP_ROOT" "'EOF'" "$TMP_ROOT" "$compound_repo")" \
    "R=\$HOME/${compound_repo#"$TMP_ROOT"/}; git -C \$R commit -q -m docs" \
    "R=~/${compound_repo#"$TMP_ROOT"/}; git -C \$R commit -q -m docs"; do
    jq -nc --arg command "$shell_cmd" --arg cwd "$TMP_ROOT" \
      '{tool_name:"Bash",cwd:$cwd,tool_input:{command:$command}}' \
      | HOME="$TMP_ROOT" AGENT_GUARD_INFRA_FAILURE_MODE=closed \
          "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
    status=$?
    if [ "$compound_want" -eq 2 ]; then
      if [ "$status" -eq 2 ] && grep -q 'secret-like values' "$ERR"; then
        ok "compound git command reaches the staged scan: ${shell_cmd%%[ ;]*}"
      else
        not_ok "compound git command reaches the staged scan: ${shell_cmd%%[ ;]*} (expected secret block, got $status)"
        sed 's/^/  stderr: /' "$ERR"
      fi
    elif [ "$status" -eq 0 ] && ! grep -q 'agent-guard' "$ERR"; then
      ok "compound git command in a clean repository passes: ${shell_cmd%%[ ;]*}"
    else
      not_ok "compound git command in a clean repository passes: ${shell_cmd%%[ ;]*} (got $status)"
      sed 's/^/  stderr: /' "$ERR"
    fi
  done
done

# A repository this command creates does not exist when the hook runs.
jq -nc --arg command "git init -q $TMP_ROOT/later; git -C $TMP_ROOT/later commit -q -m x" \
  '{tool_name:"Bash",tool_input:{command:$command}}' \
  | AGENT_GUARD_INFRA_FAILURE_MODE=closed \
      "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ] && grep -q 'does not exist or is not a git repository when the hook runs' "$ERR"; then
  ok "a commit in a repository the same command creates says why it is blocked"
else
  not_ok "a commit in a repository the same command creates says why it is blocked (got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# Codex runs hooks from the task root, which can differ from exec_command's
# workdir. Honor the tool payload so the staged scan runs in the target repo.
(
  cd "$TMP_ROOT" || exit 2
  jq -nc --arg workdir "$TEST_REPO" \
    '{tool_name:"Bash",tool_input:{command:"git commit -m leak",workdir:$workdir}}' \
    | "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 2 ] && grep -q 'staged changes contain secret-like values' "$ERR"; then
  ok "Codex hook scans staged changes from tool_input.workdir"
else
  not_ok "Codex hook scans staged changes from tool_input.workdir (expected staged-secret block, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

(
  cd "$TMP_ROOT" || exit 2
  jq -nc --arg cwd "$TEST_REPO" \
    '{tool_name:"Bash",cwd:$cwd,tool_input:{command:"git push origin main"}}' \
    | "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 2 ] && grep -q 'staged changes contain secret-like values' "$ERR"; then
  ok "host hook scans staged changes from top-level cwd"
else
  not_ok "host hook scans staged changes from top-level cwd (expected staged-secret block, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# A linked worktree stores .git as a gitdir pointer file. Exercise the real
# commit and push after PreToolUse runs from a non-repository sandbox cwd; a
# clean staged change must be scanned in tool_input.workdir and allowed.
LINKED_BASE="$TMP_ROOT/linked-base"
LINKED_WT="$TMP_ROOT/linked-worktree"
LINKED_REMOTE="$TMP_ROOT/linked-remote.git"
mkdir -p "$LINKED_BASE"
(
  cd "$LINKED_BASE" || exit 2
  git init -q
  git config user.email linked@example.com
  git config user.name linked
  printf '%s\n' "baseline" > README.md
  git add README.md
  git commit -q -m init
  git worktree add -q -b linked-clean "$LINKED_WT"
  git init -q --bare "$LINKED_REMOTE"
  git remote add origin "$LINKED_REMOTE"
)
if [ -f "$LINKED_WT/.git" ]; then
  ok "linked worktree fixture uses a gitdir pointer file"
else
  not_ok "linked worktree fixture uses a gitdir pointer file"
fi
printf '%s\n' "clean linked change" >"$LINKED_WT/clean.txt"
git -C "$LINKED_WT" add clean.txt
(
  cd "$TMP_ROOT" || exit 2
  jq -nc --arg workdir "$LINKED_WT" \
    '{session_id:"linked-session",tool_name:"Bash",tool_input:{command:"git commit -m clean",workdir:$workdir}}' \
    | "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 0 ] && git -C "$LINKED_WT" commit -q -m clean; then
  ok "commit passes after a clean linked-worktree scan from a different hook cwd"
else
  not_ok "commit passes after a clean linked-worktree scan from a different hook cwd (hook status $status)"
  sed 's/^/  stderr: /' "$ERR"
fi
(
  cd "$TMP_ROOT" || exit 2
  jq -nc --arg workdir "$LINKED_WT" \
    '{session_id:"linked-session",tool_name:"Bash",tool_input:{command:"git push -u origin linked-clean",workdir:$workdir}}' \
    | "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 0 ] && git -C "$LINKED_WT" push -q -u origin linked-clean; then
  ok "push passes after a clean linked-worktree scan from a different hook cwd"
else
  not_ok "push passes after a clean linked-worktree scan from a different hook cwd (hook status $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

(
  cd "$TEST_REPO" || exit 2
  printf '%s' '{"tool_name":"Bash","tool_input":{"command":"git status && git -C . push origin main"}}' \
    | "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 2 ]; then
  ok "chained git push after non-mutating git command is intercepted"
else
  not_ok "chained git push after non-mutating git command is intercepted (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

(
  cd "$TEST_REPO" || exit 2
  printf '%s' '{"tool_name":"Bash","tool_input":{"command":"git status&&git -C . push origin main"}}' \
    | "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 2 ]; then
  ok "chained git push without separator spaces is intercepted"
else
  not_ok "chained git push without separator spaces is intercepted (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

expect_json_status 2 "git hook bypass without separator spaces is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"git commit --no-verify&&echo done"}}' \
  hook-pre-tool

expect_json_status 2 "quoted git hook bypass option is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"git commit '\''--no-verify'\''"}}' \
  hook-pre-tool

# #127: is_git_commit_or_push reset its command_start flag only on `; && || |`,
# so a `git commit` after a bare `&`, a newline, or inside `( )` grouping was
# never recognized as a command head -- both the staged scan and the
# --no-verify block were skipped. These drive the real hook end to end.
expect_json_status 2 "git commit after bare & is detected (--no-verify blocked)" \
  '{"tool_name":"Bash","tool_input":{"command":"echo ok & git commit --no-verify"}}' \
  hook-pre-tool
expect_json_status 2 "git commit inside ( ) grouping is detected (--no-verify blocked)" \
  '{"tool_name":"Bash","tool_input":{"command":"echo ok; ( git commit --no-verify )"}}' \
  hook-pre-tool
# The newline form is the one #127/#138 called out as the most natural way to
# write a two-line command. It needed a second fix beyond the detector:
# check_bash_command's global `cmd` was clobbered by bash_matches_deny_path /
# bash_matches_deny_path_mode (POSIX sh has no local scope), whose strip helpers
# rejoin tokens with single spaces -- collapsing the newline to a space before
# check_git_command ran. A bare `&` survives that rejoin as its own token, which
# is why `&` worked while the newline silently leaked. check_bash_command now
# keeps a pristine `raw_cmd` for every downstream check.
expect_json_status 2 "git commit after a newline is detected (--no-verify blocked)" \
  '{"tool_name":"Bash","tool_input":{"command":"echo ok\ngit commit --no-verify"}}' \
  hook-pre-tool
# Control: a newline-separated command with no git commit stays allowed, so the
# pristine-cmd change does not turn newlines themselves into a block signal.
expect_json_status 0 "newline-separated non-commit command stays allowed" \
  '{"tool_name":"Bash","tool_input":{"command":"echo ok\ngit status"}}' \
  hook-pre-tool
# Control: boundary normalization must not over-detect. `echo commit` after
# `git status &&` is a separate command head, not a `git commit`.
expect_json_status 0 "git status followed by echo commit is not a git commit" \
  '{"tool_name":"Bash","tool_input":{"command":"git status && echo commit"}}' \
  hook-pre-tool

# R2: wrapper/assignment-prefixed commits with NO --no-verify must still reach
# the staged scan via is_git_commit_or_push (not via the hook-bypass shortcut).
# leak.txt is still staged from the harness above.
(
  cd "$TEST_REPO" || exit 2
  printf '%s' '{"tool_name":"Bash","tool_input":{"command":"env git commit -m leak"}}' \
    | "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 2 ]; then
  ok "env-wrapped git commit with staged secret triggers staged scan"
else
  not_ok "env-wrapped git commit with staged secret triggers staged scan (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

(
  cd "$TEST_REPO" || exit 2
  printf '%s' '{"tool_name":"Bash","tool_input":{"command":"FOO=bar git commit -m leak"}}' \
    | "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 2 ]; then
  ok "assignment-prefixed git commit with staged secret triggers staged scan"
else
  not_ok "assignment-prefixed git commit with staged secret triggers staged scan (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

(
  cd "$TEST_REPO" || exit 2
  printf '%s' '{"tool_name":"Bash","tool_input":{"command":"env -u HOME git commit -m leak"}}' \
    | "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 2 ]; then
  ok "env-with-option-wrapped git commit with staged secret triggers staged scan"
else
  not_ok "env-with-option-wrapped git commit with staged secret triggers staged scan (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# NOTE (#127/#138): a plain `git commit` on its own line reaching the staged
# scan is NOT covered here for the same reason as the newline --no-verify case
# above -- check_bash_command clobbers `cmd` via bash_matches_deny_path and the
# newline is collapsed to a space before check_git_command / is_git_commit_or_push
# ever run. Belongs to the separate #138 effort (preserve pristine cmd upstream).

(
  cd "$TEST_REPO" || exit 2
  printf '%s' '{"tool_name":"Bash","tool_input":{"command":"env git status"}}' \
    | "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 0 ]; then
  ok "env-wrapped git status (not commit/push) is allowed"
else
  not_ok "env-wrapped git status (not commit/push) is allowed (expected 0, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# #483, #484: each wrapper reads its own option grammar and operands, so the
# git behind it still reaches the staged scan; a git commit or push the gate
# cannot follow, behind a code runner or a command name it does not know,
# goes to the infrastructure policy and the scan of the hook's directory.
GATE_CLEAN="$TMP_ROOT/gitgate-clean"
mkdir -p "$GATE_CLEAN"
(
  cd "$GATE_CLEAN" || exit 2
  git init -q
  printf 'clean\n' > a.txt
  git add a.txt
)
# A warning directory per call: the open policy warns once per session.
gate_n=0
gate_hook() {
  gate_n=$((gate_n + 1))
  jq -nc --arg c "$4" --arg d "$3" '{tool_name:"Bash",cwd:$d,tool_input:{command:$c,workdir:$d}}' \
    | (cd "$3" && AGENT_GUARD_HOOK_HOST=$1 AGENT_GUARD_INFRA_FAILURE_MODE=$2 \
        AGENT_GUARD_WARNING_DIR="$TMP_ROOT/gitgate-warn.$gate_n" \
        "$AG_CLI" hook-pre-tool) >"$OUT" 2>"$ERR"
}
# The verdicts come from the parser both hosts share, so each row runs once,
# on claude; the rows after them run on both hosts, one of each verdict.
gate_expect_flag() {
  gate_hook "$1" open "$GATE_CLEAN" "$2"
  status=$?
  if [ "$status" -eq 2 ] && grep -q 'disables hooks/signing' "$ERR"; then
    ok "[$1] $2 is blocked"
  else
    not_ok "[$1] $2 is blocked (got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi
}
gate_expect_scan() {
  gate_hook "$1" open "$TEST_REPO" "$2"
  status=$?
  if [ "$status" -eq 2 ] && grep -q 'secret-like values' "$ERR"; then
    ok "[$1] $2 reaches the staged scan"
  else
    not_ok "[$1] $2 reaches the staged scan (expected 2, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi
}
gate_expect_unresolved() {
  gate_hook "$1" "$2" "$GATE_CLEAN" "$3"
  status=$?
  if [ "$2" = closed ]; then
    if [ "$status" -eq 2 ] && grep -q 'could not be resolved safely' "$ERR"; then
      ok "[$1] closed policy blocks the unresolved $3"
    else
      not_ok "[$1] closed policy blocks the unresolved $3 (expected 2, got $status)"
      sed 's/^/  stderr: /' "$ERR"
    fi
  elif [ "$status" -eq 0 ] && grep -q 'could not be resolved safely' "$ERR" \
    && grep -q 'continuing because AGENT_GUARD_INFRA_FAILURE_MODE=open' "$ERR"; then
    ok "[$1] open policy warns about the unresolved $3"
  else
    not_ok "[$1] open policy warns about the unresolved $3 (expected 0 and a warning, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi
}
gate_expect_clean() {
  gate_hook "$1" closed "$GATE_CLEAN" "$2"
  status=$?
  if [ "$status" -eq 0 ] && ! grep -q 'agent-guard' "$ERR"; then
    ok "[$1] clean $2 passes"
  else
    not_ok "[$1] clean $2 passes (expected 0, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi
}
# The flag behind any wrapper, option grammar, code runner or command name
# the gate does not know is still the flag.
for gate_command in \
  "sudo -n git commit --no-verify -m x" "sudo -S git commit --no-verify -m x" \
  "sudo -g wheel git commit --no-verify -m x" "sudo --user root git commit --no-verify -m x" \
  "sudo --user=root git commit --no-verify -m x" "sudo -nu root git commit --no-verify -m x" \
  "sudo -u root git commit --no-verify -m x" "sudo git commit --no-verify -m x" \
  "xargs -P 2 git commit --no-verify -m x" "xargs -n 1 git commit --no-verify -m x" \
  "nice -n 5 git commit --no-verify -m x" "nice git commit --no-verify -m x" \
  "nice -5 git commit --no-verify -m x" "nice --adjustment=5 git commit --no-verify -m x" \
  "env -i git commit --no-verify -m x" "env -u X git commit --no-verify -m x" \
  "env -iu X git commit --no-verify -m x" "env -C /tmp git commit --no-verify -m x" \
  "nohup git commit --no-verify -m x" "command git commit --no-verify -m x" \
  "command -p git commit --no-verify -m x" "time git commit --no-verify -m x" \
  "time -p git commit --no-verify -m x" "builtin command git commit --no-verify -m x" \
  "timeout 10 git push --no-verify" \
  "timeout -s KILL 10 git commit --no-verify -m x" "timeout -- 10 git commit --no-verify -m x" \
  "/usr/bin/timeout 10 git commit --no-verify -m x" "doas git commit --no-verify -m x" \
  "stdbuf -oL git commit --no-verify -m x" "ionice -c 3 git commit --no-verify -m x" \
  "setsid git commit --no-verify -m x" "chronic git commit --no-verify -m x" \
  "unbuffer git commit --no-verify -m x" "exec git commit --no-verify -m x" \
  "flock /tmp/l git commit --no-verify -m x" "flock /tmp/l -c 'git commit --no-verify -m x'" \
  "caffeinate git commit --no-verify -m x" "nsenter -t 1 git commit --no-verify -m x" \
  "chroot / git commit --no-verify -m x" "taskset 1 git commit --no-verify -m x" \
  "sudo timeout 5 git commit --no-verify -m x" "timeout 5 sudo git commit --no-verify -m x" \
  "busybox sh -c 'git commit --no-verify -m x'" "script -c 'git commit --no-verify -m x' /dev/null" \
  "su -c 'git commit --no-verify -m x'" "su root -c 'git commit --no-verify -m x'" \
  "watch git commit --no-verify -m x" "parallel git commit --no-verify -m x ::: a" \
  "fish --command 'git commit --no-verify -m x'" \
  "nu -c 'git commit --no-verify -m x'" "pwsh -c 'git commit --no-verify -m x'" \
  "pwsh -Command 'git push --no-verify'" "find . -exec git commit --no-verify {} ;" \
  "sh -c 'git commit --no-verify -m x'" "dash -c 'git commit --no-verify -m x'" \
  "ksh -c 'git commit --no-verify -m x'" "zsh -c 'git commit --no-verify -m x'" \
  "mksh -c 'git commit --no-verify -m x'" "eval 'git commit --no-verify -m x'" \
  "watch 'git commit --no-verify -m x #:--' true"; do
  gate_expect_flag claude "$gate_command"
done
for gate_command in "timeout 10 git push" \
  "/usr/bin/timeout 10 git commit -m leak" "timeout -s KILL 10 git commit -m leak" \
  "doas git commit -m leak" "stdbuf -oL git commit -m leak" "stdbuf -o L git commit -m leak" \
  "sudo -n git commit -m leak" "sudo -g wheel git commit -m leak" "sudo --user root git commit -m leak" \
  "xargs -P 2 git commit -m leak" "ionice -c 3 git commit -m leak" "setsid git commit -m leak" \
  "exec git commit -m leak" "chronic git commit -m leak" "unbuffer git commit -m leak" \
  "flock /tmp/l git commit -m leak" "taskset 1 git commit -m leak" "caffeinate -t 5 git commit -m leak" \
  "sudo timeout 5 git commit -m leak" "timeout 5 sudo git commit -m leak" \
  "busybox timeout 5 git commit -m leak" "fish -c 'git commit -m leak'" \
  "nu -c 'git commit -m leak'" "watch git commit -m leak" "chroot / git commit -m leak" \
  "timeout \$T git push" "nsenter -t \$P git commit -m leak" \
  "sudo -D \"\$D\" git commit -m leak" "env -iC \"\$D\" git commit -m leak" \
  "env -C \"\$D\" git commit -m leak" "nice -n \$N git commit -m leak"; do
  gate_expect_scan claude "$gate_command"
done
for gate_command in "fish -c 'git commit -m x'" "fish --command 'git push'" "nu -c 'git commit -m x'" \
  "pwsh -c 'git commit -m x'" "su -c 'git commit -m x'" "su root -c 'git push'" \
  "script -c 'git commit -m x' /dev/null" "parallel git commit -m x ::: a" \
  "flock /tmp/l -c 'git commit -m x'" "find . -exec git commit -m x {} ;" "ssh host git push" \
  "chroot / git commit -m x" "nsenter -t 1 git commit -m x" "sudo -R / git commit -m x" \
  "sudo -D /tmp git commit -m x" "env -iC /tmp git commit -m x" "timeout \$T git commit -m x" \
  "nsenter -t \$P git commit -m x" "sudo -D \"\$D\" git commit -m x" "env -C \"\$D\" git commit -m x" \
  "su -c 'echo hi; git push'" "su -c 'echo git commit' -s /usr/bin/fish" "su -s /bin/sh -c 'echo git commit'" \
  "watch -x git commit -m x" "watch 'echo \"\$(git push)\"'" "su -c 'echo \`git push\`'" \
  "fish -c 'echo git commit'" "parallel -j2 echo {} ::: git commit" \
  "watch 'git push #:--' true" "watch -n 5 'git commit -m x #:--' date" "su root 'git push #:watch:x'"; do
  gate_expect_unresolved claude closed "$gate_command"
  gate_expect_unresolved claude open "$gate_command"
done
for gate_command in "git commit -m x" "sudo -n git commit -m x" \
  "xargs -P 2 git commit -m x" "stdbuf -oL git commit -m x" "doas git commit -m x" \
  "timeout 5 git status" "fish -c 'echo hi'" "echo 'git commit --no-verify'" \
  "grep -r \"git commit\" ." "printf '%s\\n' git commit" \
  "git commit -m 'docs: never run git push --no-verify'" \
  "timeout 5 git commit -m 'docs: never run git push --no-verify'" \
  "gh pr view 1 --json body" "for w in git commit; do echo \$w; done" \
  "su -c \"echo 'git commit'\"" "make && git status" \
  "man git push" "tldr git commit" "info git commit" \
  "watch -n 5 'echo git push'" "watch -dn5 echo git push" "su -c 'echo git commit'" \
  "su root -c 'echo git push'" "su -l -c 'printf \"%s\\n\" git push'" \
  "su -c 'echo git commit --no-verify'" "script -qc 'echo git commit' /dev/null" \
  "script --command='echo git push'"; do
  gate_expect_clean claude "$gate_command"
done
# #499: the other spellings that skip the hooks of a commit or push. A
# variable that skips only some hooks of a manager is not one of them.
for gate_command in "git commit -nm x" "git commit -anm x" "git commit -an" \
  "git commit -m x -n" "git commit --no-veri -m x" "git commit --no-verif -m x" \
  "git commit --no-g -m x" "git commit --no-gpg-sig -m x" "git push --no-veri" "git push --no-verif" \
  "git -c core.hooksPath=/dev/null commit -m x" "git -c CORE.HOOKSPATH= commit -m x" \
  "git --config-env=core.hooksPath=HP push" "git --config-env core.hooksPath=HP commit -m x" \
  "GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=/dev/null git commit -m x" \
  "GIT_CONFIG_PARAMETERS=\"'core.hooksPath'='/dev/null'\" git commit -m x" \
  "git config core.hooksPath /dev/null && git commit -m x" "git config --unset core.hooksPath; git push" \
  "git -c commit.gpgsign=false commit -m x" "git -c commit.gpgSign= commit -m x" \
  "HUSKY_SKIP_HOOKS=1 git commit -m x" \
  "LEFTHOOK=0 git commit -m x" "OVERCOMMIT_DISABLE=1 git commit -m x" "env HUSKY=0 git commit -m x" \
  "f=--no-verify; git commit \$f -m x" "f=-n; git commit \$f -m x" \
  "timeout 10 git commit -n -m x" "timeout 5 git -c core.hooksPath=/dev/null commit -m x" \
  "HUSKY=0 timeout 5 git commit -m x" "fish -c 'git commit -n -m x'" "fish -c 'git push --no-verif'" \
  "fish -c 'git -c core.hooksPath=/dev/null commit -m x'" "fish -c 'HUSKY=0 git commit -m x'" \
  "HUSKY=0 fish -c 'git commit -m x'" "ssh host HUSKY=0 git commit -m x" "sh -c 'git commit -anm x'"; do
  gate_expect_flag claude "$gate_command"
done
for gate_command in "git push -n origin main" "git push -nf origin main" \
  "git cherry-pick -n abc" "git commit -m n" "git commit -mn" "git commit -m \"-n\"" \
  "git commit -m -n" "git commit -Cn" "git commit -un -m x" "git commit -Sn -m x" \
  "git commit --message -n" "git commit -m x -- -n" "git commit -m \"use --no-verify never\"" \
  "git commit --no-edit" "git commit --no-status -m x" "git commit --no-post-rewrite -m x" \
  "git commit -v" "git commit --no-verbose -m x" "git commit -S -m x" "git log -n 5" \
  "git add -n ." "git clean -n" "git rm -n x" "git fetch -n" "git commit -a>/dev/null -m x" \
  "git config core.hooksPath .githooks" "git config --get core.hooksPath && git commit -m x" \
  "git -c core.pager=cat commit -m x" "git -c user.name=x commit -m x" \
  "git -c commit.gpgsign=true commit -m x" "git -c core.hooksPath=/dev/null status" \
  "HUSKY=1 git commit -m x" "HUSKY=0 npm install && git commit -m x" \
  "PRE_COMMIT_ALLOW_NO_CONFIG=1 git commit -m x" "git commit -m 'HUSKY=0 is bad'" \
  "SKIP=lint git push" "LEFTHOOK_EXCLUDE=lint git commit -m x"; do
  gate_expect_clean claude "$gate_command"
done
for gate_host in claude codex; do
  gate_expect_flag "$gate_host" "timeout 10 git commit --no-verify -m x"
  gate_expect_flag "$gate_host" "fish -c 'git commit --no-verify -m x'"
  gate_expect_scan "$gate_host" "timeout 10 git commit -m leak"
  gate_expect_scan "$gate_host" "timeout \$T git commit -m leak"
  gate_expect_unresolved "$gate_host" closed "watch git commit -m x"
  gate_expect_unresolved "$gate_host" open "watch git commit -m x"
  gate_expect_clean "$gate_host" "timeout 5 git commit -m x"
  gate_expect_clean "$gate_host" "man git commit"
  gate_expect_flag "$gate_host" "git commit -n -m x"
  gate_expect_flag "$gate_host" "HUSKY=0 git commit -m x"
  gate_expect_clean "$gate_host" "git push -n"
  gate_expect_clean "$gate_host" "SKIP=flake8 git commit -m x"
done

run_expect 0 "deny-read mask allow list shows only allowed values from a private user file" sh "$ROOT/tests/deny-read-mask-allow.sh"
# The owner and permission checks differ by platform; keep their lines in the log.
grep -E 'mode [0-9]|owned|owner|access control|directory above|work tree|HOME inside' "$OUT" | sed 's/^/  /'

fi # end of shard 2

if in_shard 3; then
run_expect 0 "the commit/push gate reads a word that may be git, =git and a git-commit or git-push file as git" \
  sh "$ROOT/tests/gate-git-words.sh"

# `git commit -a`, a pathspec, --include and --only make Git stage tracked
# work-tree changes after PreToolUse has run. The gate must scan what the
# commit would record (must-fail), allow the same shapes when the unstaged
# change is clean (must-pass), and leave the index and work tree byte-identical.
# Each verdict is checked against ground truth: the command is then really run
# and the new commits are searched for the marker. other.conf is stat-dirty
# throughout, so a work-tree diff that refreshed the index would show up.
AUTOSTAGE_REPO="$TMP_ROOT/autostage-repo"
mkdir -p "$AUTOSTAGE_REPO/sub"
(
  cd "$AUTOSTAGE_REPO" || exit 2
  git init -q
  git config user.email test@example.com
  git config user.name test
  git config core.hooksPath "$TMP_ROOT/autostage-no-hooks"
  printf 'a=1\n' > settings.conf
  printf 'n=1\n' > other.conf
  printf 's=1\n' > sub/nested.conf
  printf 'g=1\n' > '>'
  printf 'h=1\n' > ';'
  git add .
  git commit -q -m init
  # An ignored file named like an option, for the glob case below.
  : > ./-a
  printf '/-a\n/ignored.conf\n' >> .git/info/exclude
)
AUTOSTAGE_BASE=$(git -C "$AUTOSTAGE_REPO" rev-parse HEAD)

# autostage_case HOST MODE EXPECTED COMMAND [FILE] [SUBDIR]
# MODE secret appends the marker to FILE unstaged; clean appends a benign line.
autostage_case() {
  as_host=$1
  as_mode=$2
  as_expected=$3
  as_command=$4
  as_file=${5:-settings.conf}
  as_dir=$AUTOSTAGE_REPO${6:+/$6}
  as_name="auto-stage [$as_host] $as_mode: $as_command"
  (
    cd "$AUTOSTAGE_REPO" || exit 2
    git reset -q --hard "$AUTOSTAGE_BASE"
    git clean -q -f
    rm -f ignored.conf
    printf 'b=2\n' >> settings.conf
    git add settings.conf
    case "$as_mode" in
      secret) printf '%s\n' "AGENT_GUARD_TEST_SECRET" >> "$as_file" ;;
      *) printf 'c=3\n' >> "$as_file" ;;
    esac
    touch -t 200001010000 other.conf
  ) || { not_ok "$as_name (setup failed)"; return; }
  as_before=$(cd "$AUTOSTAGE_REPO" && cat .git/index settings.conf other.conf sub/nested.conf | cksum)
  case "$as_host" in
    codex)
      jq -nc --arg c "$as_command" --arg d "$as_dir" \
        '{tool_name:"Bash",tool_input:{command:$c,workdir:$d}}' \
        | (cd "$TMP_ROOT" && AGENT_GUARD_HOOK_HOST=codex AGENT_GUARD_INFRA_FAILURE_MODE=closed \
            "$AG_CLI" hook-pre-tool) >"$OUT" 2>"$ERR"
      ;;
    *)
      jq -nc --arg c "$as_command" --arg d "$as_dir" \
        '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}' \
        | (cd "$TMP_ROOT" && AGENT_GUARD_HOOK_HOST=claude AGENT_GUARD_INFRA_FAILURE_MODE=closed \
            "$AG_CLI" hook-pre-tool) >"$OUT" 2>"$ERR"
      ;;
  esac
  as_status=$?
  as_after=$(cd "$AUTOSTAGE_REPO" && cat .git/index settings.conf other.conf sub/nested.conf | cksum)
  # bash, as the agent's shell tool uses: brace expansion is part of the case.
  (cd "$as_dir" && bash -c "$as_command") >/dev/null 2>&1
  if git -C "$AUTOSTAGE_REPO" log -p "$AUTOSTAGE_BASE..HEAD" | grep -q AGENT_GUARD_TEST_SECRET; then
    as_leaks=2
  else
    as_leaks=0
  fi
  if [ "$as_status" -ne "$as_expected" ]; then
    not_ok "$as_name (expected $as_expected, got $as_status)"
    sed 's/^/  stderr: /' "$ERR"
  elif [ "$as_status" -eq 2 ] && ! grep -q 'contain secret-like values' "$ERR"; then
    not_ok "$as_name (blocked, but not on a secret finding)"
    sed 's/^/  stderr: /' "$ERR"
  elif [ "$as_before" != "$as_after" ]; then
    not_ok "$as_name (the scan changed the index or work tree)"
  elif [ "$as_leaks" -ne "$as_expected" ]; then
    not_ok "$as_name (ground truth disagrees: the command leaks=$as_leaks)"
  else
    ok "$as_name"
  fi
}

for as_host in claude codex; do
  for as_command in \
    'git commit -a -m x' \
    'git commit -am x' \
    'git commit --all -m x' \
    'git commit -m x settings.conf' \
    'git commit -m x -- settings.conf' \
    'git commit -i -m x settings.conf' \
    'git commit --include -m x settings.conf' \
    'git commit -o -m x settings.conf' \
    'git commit --only -m x settings.conf'
  do
    autostage_case "$as_host" secret 2 "$as_command"
    autostage_case "$as_host" clean 0 "$as_command"
  done
done
# A pathspec commit is scanned by its pathspec: an unrelated unstaged secret
# stays out of both the commit and the verdict.
autostage_case claude secret 0 'git commit -m x settings.conf' other.conf
# Without auto-staging, an unstaged secret is not committed and not blocked.
autostage_case claude secret 0 'git commit -m x'
# A later auto-staging commit must not hide behind an earlier plain one.
autostage_case claude secret 2 'git commit -m ok && git commit -am x'
# The tokenizer splits `2>&1` at `&`; the pathspec after it is still seen.
autostage_case claude secret 2 'git commit -m x 2>&1 settings.conf'
# Brace expansion can name any tracked file.
autostage_case claude secret 2 'git commit -m x {settings,other}.conf'
# A subshell's closing parenthesis ends the arguments without hiding them.
autostage_case codex secret 2 '(git commit -m x settings.conf)'
# The scan follows a shell cd, so a pathspec after one resolves against it.
autostage_case claude secret 2 'cd sub && git commit -m x nested.conf' sub/nested.conf
autostage_case codex clean 0 'cd sub && git commit -m x nested.conf' sub/nested.conf
# --interactive can add untracked files, which no diff shows.
autostage_case claude secret 2 "printf '4\\n1\\n\\n7\\n' | git commit --interactive -m x" untracked.conf
autostage_case codex clean 0 "printf '4\\n1\\n\\n7\\n' | git commit --interactive -m x" untracked.conf
# A glob can expand to an option-named file: here `-?` becomes `-a`.
autostage_case claude secret 2 'git commit -m x -?'
autostage_case codex clean 0 'git commit -m x -?'
# A quoted pathspec that looks like a redirection is still a pathspec.
autostage_case codex secret 2 "git commit -m x -- '>'" '>'
autostage_case claude secret 2 "git commit -m x -- ';'" ';'
autostage_case codex secret 0 "git commit -m x -- ';'" untracked.conf
# The pathspec file lies outside the repository (closed policy: no false failure).
printf 'settings.conf\n' >"$TMP_ROOT/autostage-pathspecs"
autostage_case claude secret 2 "git commit -m x --pathspec-from-file $TMP_ROOT/autostage-pathspecs"
autostage_case claude clean 0 "git commit -m x --pathspec-from-file $TMP_ROOT/autostage-pathspecs"
# A git add earlier in the same command stages after PreToolUse too.
autostage_case claude secret 2 'git add untracked.conf && git commit -m x' untracked.conf
autostage_case codex clean 0 'git add untracked.conf && git commit -m x' untracked.conf
# `git add -f` can stage an ignored file, which the untracked scan skips.
autostage_case claude secret 2 'git add -f ignored.conf && git commit -m x' ignored.conf
autostage_case codex clean 0 'git add --force ignored.conf && git commit -m x' ignored.conf
autostage_case claude secret 2 'git add 2>&1 -f ignored.conf && git commit -m x' ignored.conf
autostage_case codex secret 2 'git add -f> /dev/null ignored.conf && git commit -m x' ignored.conf
# `settings.conf>/dev/null` is the pathspec settings.conf plus a redirection.
autostage_case claude secret 2 'git commit -m x settings.conf>/dev/null'
autostage_case codex secret 2 'git commit -a>/dev/null -m x'
# A glob can expand to an option-named file: here `-[f]` becomes `-f`.
(cd "$AUTOSTAGE_REPO" && : > ./-f && printf '/-f\n' >> .git/info/exclude)
autostage_case claude secret 2 'git add -[f] ignored.conf && git commit -m x' ignored.conf
(cd "$AUTOSTAGE_REPO" && rm -f ./-f)
# A glob under a directory cannot expand to an option, so it stays a
# pathspec and adds no ignored-file scan.
autostage_case codex secret 2 'git commit -m x sub/*.conf' sub/nested.conf
autostage_case claude secret 0 'git add sub/*.conf && git commit -m x' ignored.conf
# A redirection target is not a pathspec (closed policy: no false failure).
autostage_case claude clean 0 'git commit -am x >/dev/null 2>&1'
# Pathspecs resolve against the command cwd, not the repository root.
autostage_case codex secret 2 'git commit -m x nested.conf' sub/nested.conf sub
# The code a shell runs from -c or a here-string, and eval's arguments, go
# through the same checks.
for as_host in claude codex; do
  for as_command in \
    'bash -c "git commit -am x"' \
    "sh -c 'git commit -am x'" \
    "eval 'git commit -am x'" \
    'eval git commit -am x' \
    "bash -e -c 'true && git commit -am x' _" \
    "bash <<< 'git commit -am x'" \
    "env -S 'git commit -am x'" \
    "bash<<<'git commit -am x'" \
    'git>/dev/null commit -am x' \
    'git 2>&1 commit -am x' \
    "git commit -m ';' -a"
  do
    autostage_case "$as_host" secret 2 "$as_command"
    autostage_case "$as_host" clean 0 "$as_command"
  done
done
# An option value that may split may yield --interactive; a quoted one,
# including the usual here-document message, is one word and adds no scan of
# untracked files.
autostage_case claude secret 2 "F='x --interactive'; printf '4\\n1\\n\\n7\\n' | git commit -m \$F" untracked.conf
autostage_case codex clean 0 "F='x --interactive'; printf '4\\n1\\n\\n7\\n' | git commit -m \$F" untracked.conf
autostage_case codex secret 2 "printf '4\\n1\\n\\n7\\n' | bash -c 'git commit -m \$1' _ 'x --interactive'" untracked.conf
autostage_case claude secret 0 "F='x --interactive'; printf '4\\n1\\n\\n7\\n' | git commit -m \"\$F\"" untracked.conf
autostage_case codex secret 0 "F='x --interactive'; printf '4\\n1\\n\\n7\\n' | git commit -m \"\${F:-x y}\"" untracked.conf
autostage_case codex secret 0 "printf '4\\n1\\n\\n7\\n' | bash -c 'git commit -m \"\$1\"' _ 'x --interactive'" untracked.conf
autostage_case claude secret 0 "git commit -m \"\$(cat <<'EOF'
x --interactive
EOF
)\"" untracked.conf

# A dynamic word may expand to -a, --interactive or a pathspec, so it widens
# the scan to every tracked change and to untracked files.
(
  cd "$AUTOSTAGE_REPO" || exit 2
  git reset -q --hard "$AUTOSTAGE_BASE"
  printf '%s\n' "AGENT_GUARD_TEST_SECRET" >> settings.conf
)
jq -nc --arg d "$AUTOSTAGE_REPO" '{tool_name:"Bash",tool_input:{command:"git commit $FLAGS -m x"},cwd:$d}' \
  | "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ] && grep -q 'would stage contain secret-like values' "$ERR"; then
  ok "auto-stage: a dynamic git commit argument scans every tracked change"
else
  not_ok "auto-stage: a dynamic git commit argument scans every tracked change (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi
(
  cd "$AUTOSTAGE_REPO" || exit 2
  git reset -q --hard "$AUTOSTAGE_BASE"
  printf '%s\n' "AGENT_GUARD_TEST_SECRET" > untracked.conf
)
for as_command in 'git commit $FLAGS -m x' 'git commit --{interactive,} -m x' 'printf x | xargs git commit -m x'; do
  jq -nc --arg c "$as_command" --arg d "$AUTOSTAGE_REPO" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}' \
    | "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 2 ] && grep -q 'would stage contain secret-like values' "$ERR"; then
    ok "auto-stage: $as_command may be --interactive, so untracked files are scanned"
  else
    not_ok "auto-stage: $as_command may be --interactive, so untracked files are scanned (expected 2, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi
done

# An untracked input over the scan budget must not mask a tracked finding.
(
  cd "$AUTOSTAGE_REPO" || exit 2
  git clean -q -f
  git reset -q --hard "$AUTOSTAGE_BASE"
  printf '%s\n' "AGENT_GUARD_TEST_SECRET" >> settings.conf
  awk 'BEGIN { for (i = 0; i < 130000; i++) print "oversized-untracked-line-payload" }' >oversized.log
)
jq -nc --arg d "$AUTOSTAGE_REPO" '{tool_name:"Bash",tool_input:{command:"git commit --interactive -m x"},cwd:$d}' \
  | AGENT_GUARD_INFRA_FAILURE_MODE=open "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ] && grep -q 'would stage contain secret-like values' "$ERR"; then
  ok "auto-stage: an untracked scan failure does not mask a tracked secret"
else
  not_ok "auto-stage: an untracked scan failure does not mask a tracked secret (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi
(cd "$AUTOSTAGE_REPO" && git clean -q -f)

# Before the first commit there is no HEAD to diff against.
AUTOSTAGE_UNBORN="$TMP_ROOT/autostage-unborn"
mkdir -p "$AUTOSTAGE_UNBORN"
(
  cd "$AUTOSTAGE_UNBORN" || exit 2
  git init -q
  printf 'a=1\n' > settings.conf
  git add settings.conf
  printf '%s\n' "AGENT_GUARD_TEST_SECRET" >> settings.conf
)
jq -nc --arg d "$AUTOSTAGE_UNBORN" '{tool_name:"Bash",tool_input:{command:"git commit -am x"},cwd:$d}' \
  | "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ] && grep -q 'would stage contain secret-like values' "$ERR"; then
  ok "auto-stage: git commit -a before the first commit scans unstaged changes"
else
  not_ok "auto-stage: git commit -a before the first commit scans unstaged changes (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# A resolvable command variable stays resolvable whatever the locale and
# whatever text its arguments carry: BSD awk fails on multibyte text under a
# UTF-8 locale, and the gate read that failure as an unknown command name.
# The cwd has a staged secret, so 0 means no commit was assumed; U means a
# closed-policy block on an unknown command.
VARCMD_REPO="$TMP_ROOT/varcmd"
(
  mkdir -p "$VARCMD_REPO" && cd "$VARCMD_REPO" || exit 2
  git init -q
  printf '%s\n' "AGENT_GUARD_TEST_SECRET" > settings.conf
  git add settings.conf
) || not_ok "varcmd: setup failed"
varcmd_session=0
# varcmd_case EXPECTED LOCALE COMMAND; C sets LC_ALL, others set LANG alone.
varcmd_case() {
  varcmd_session=$((varcmd_session + 1))
  case "$2" in
    C) set -- "$1" "$2" "$3" env LC_ALL=C ;;
    *) set -- "$1" "$2" "$3" env -u LC_ALL -u LC_CTYPE LANG="$2" ;;
  esac
  case "$2" in
    C.UTF-8|en_US.UTF-8) varcmd_filter='{session_id:$s,tool_name:"Bash",tool_input:{command:$c,workdir:$d}}'; varcmd_host=codex ;;
    *) varcmd_filter='{session_id:$s,tool_name:"Bash",tool_input:{command:$c},cwd:$d}'; varcmd_host=claude ;;
  esac
  varcmd_name="var command [$varcmd_host $2]: $3"
  varcmd_expected=$1
  varcmd_command=$3
  shift 3
  jq -nc --arg c "$varcmd_command" --arg d "$VARCMD_REPO" --arg s "varcmd-$$-$varcmd_session" "$varcmd_filter" \
    | (cd "$TMP_ROOT" && "$@" AGENT_GUARD_HOOK_HOST=$varcmd_host AGENT_GUARD_INFRA_FAILURE_MODE=closed \
        "$AG_CLI" hook-pre-tool) >"$OUT" 2>"$ERR"
  varcmd_status=$?
  case "$varcmd_expected:$varcmd_status" in
    0:0) ok "$varcmd_name" ;;
    U:2) if grep -q 'could not' "$ERR"; then ok "$varcmd_name"; else
           not_ok "$varcmd_name (blocked, but not as unresolved)"; sed 's/^/  stderr: /' "$ERR"; fi ;;
    *) not_ok "$varcmd_name (expected $varcmd_expected, got $varcmd_status)"; sed 's/^/  stderr: /' "$ERR" ;;
  esac
}
varcmd_nfd=$(printf 'cafe\314\201')
for varcmd_locale in C C.UTF-8 en_US.UTF-8 ja_JP.UTF-8; do
  for varcmd_command in \
    'T="mytool"; $T run "テスト"' \
    'T="mytool"; "$T" run "テスト"' \
    'T="mytool --profile dev"; $T run "δοκιμή"' \
    "T=\"mytool\"; \$T call --data '{\"title\":\"확인 항목\"}'" \
    'T="mytool"; $T log "■ step（1）「check」"' \
    'T="mytool"; $T fill "café"' \
    "T=\"mytool\"; \$T fill \"$varcmd_nfd\"" \
    'T="mytool"; $T fill "ﾃｽﾄ 🎉"' \
    'T="mytool"; V=$($T get --selector ".x" 2>&1 | tail -1); [ "$V" = "保存" ] || echo "失敗"' \
    'T="mytool"; for i in 1 2; do $T call --data "{\"name\":\"項目${i}\"}"; done' \
    "T=\"mytool\"; \$T click --selector \"[data-test='group-a'] [aria-label='メニューを開く']\"" \
    "T=\"mytool\"; \$T click \":text('新規') >> nth=1\"" \
    'T="mytool"; $T eval "document.title"' \
    'T="mytool"; $T read x' \
    'T="mytool"; $T source list' \
    'T="mytool"; $T wait idle' \
    'X=$(date +%s); T="mytool"; $T run' \
    'X="$(date)"; T="mytool"; $T run' \
    'X=$((1+2)); T="mytool"; $T run' \
    'diff <(echo a) <(echo b); T="mytool"; $T run' \
    'cat 0<&0 2>&1; T="mytool"; $T run' \
    "T=\"mytool\"; \$T click --selector '.card >> nth=0 >> img[src*=\"icon_v2\"]'" \
    'T="mytool"; $T call --data "{\"email\":\"${EMAIL}\",\"password\":\"${PASS}\"}"' \
    "T=\"mytool\"; \$T fill 'input[autocomplete=\"cc-number\"]' \"4242424242424242\"" \
    "mytool eval \"document.querySelector('#popup')?.remove()\""
  do
    varcmd_case 0 "$varcmd_locale" "$varcmd_command"
  done
done
# git or a shell behind the variable, or a word that hides git, stays unknown
# in every locale. A builtin-named word is only safe as an argument of an
# ordinary command; a paren closed before the assignment says nothing about
# it, and one still open, or a condition, does. A brace group never counts as
# closed: an argument } looks the same as the one that ends it. git anywhere
# in the line, a forwarding function and a trap keep the variable unknown.
# A ) in a here-document body closes nothing.
varcmd_nl='
'
for varcmd_locale in C ja_JP.UTF-8; do
  for varcmd_command in \
    'G="git"; $G commit -m "日本語のメッセージ"' \
    'G="git"; $G push origin HEAD' \
    'S="bash"; $S -c "git commit -m x"' \
    'G="gi""t"; $G commit -m "テスト"' \
    'T="mytool"; eval "$T commit"' \
    'T="git"; $T eval' \
    'T=noglob; $T eval "X=git"; $X commit -m x' \
    'X=$(T=git); $T commit' \
    '( T="mytool" ); $T commit' \
    '{ T="mytool"; }; $T commit' \
    'false && { echo }; T=mytool; }; $T commit' \
    'false && { echo }; T=mytool; }; $T --version' \
    'f() { echo }; T=mytool; }; $T commit' \
    'false && { printf "%s\n" a }; T=mytool; }; $T commit' \
    'false && { echo ${X}}; T=mytool; }; $T commit' \
    'true && T="mytool"; $T run' \
    'X=$(case a in a) echo ;; esac; T=mytool); $T commit' \
    'X=$( (T=mytool) ); $T commit' \
    'T="mytool"; f() { "$@" 2>&1 | tail -1; }; V=$(f $T get --selector ".y")' \
    'T="mytool"; on_exit() { "$T" summary || true; }; trap on_exit EXIT; $T run' \
    "trap 'git commit -am x' EXIT; T=\"mytool\"; \$T run" \
    'f() { git "$@"; }; f commit -m x' \
    'T="mytool"; $T run; git commit -m "x"' \
    "( cat <<E${varcmd_nl})${varcmd_nl}E${varcmd_nl}T=mytool${varcmd_nl}); \$T commit" \
    "X=\$(cat <<E${varcmd_nl})${varcmd_nl}E${varcmd_nl}T=mytool${varcmd_nl}); \$T commit" \
    "( cat <<'E'${varcmd_nl})${varcmd_nl}E${varcmd_nl}T=mytool${varcmd_nl}); \$T commit" \
    "( cat <<-E${varcmd_nl}	)${varcmd_nl}	E${varcmd_nl}T=mytool${varcmd_nl}); \$T commit" \
    "false && ( cat <<E${varcmd_nl})${varcmd_nl}E${varcmd_nl}T=mytool${varcmd_nl}); \$T commit"
  do
    varcmd_case U "$varcmd_locale" "$varcmd_command"
  done
done
varcmd_case 0 C "T=mytool; cat <<E${varcmd_nl})${varcmd_nl}E${varcmd_nl}\$T run"
expect_json_status 2 "a secret in an argument of a resolved command variable is still caught" \
  '{"tool_name":"Bash","tool_input":{"command":"T=\"mytool\"; $T call --data \"{\\\"password\\\":\\\"AGENT_GUARD_TEST_SECRET\\\"}\""}}' \
  hook-pre-tool
# A resolver that cannot run is reported as such, not as an unknown name.
varcmd_awk_dir="$TMP_ROOT/varcmd-awk-fail"
mkdir -p "$varcmd_awk_dir"
printf '#!/bin/sh\n[ -z "${GGCV_CMD+x}" ] || exit 2\nexec %s "$@"\n' "$(command -v awk)" > "$varcmd_awk_dir/awk"
chmod +x "$varcmd_awk_dir/awk"
jq -nc --arg d "$VARCMD_REPO" '{session_id:"varcmd-awk-fail",tool_name:"Bash",tool_input:{command:"T=mytool; $T run"},cwd:$d}' \
  | (cd "$TMP_ROOT" && PATH="$varcmd_awk_dir:$PATH" AGENT_GUARD_INFRA_FAILURE_MODE=closed \
      "$AG_CLI" hook-pre-tool) >"$OUT" 2>"$ERR"
varcmd_status=$?
if [ "$varcmd_status" -eq 2 ] && grep -q 'awk failed' "$ERR"; then
  ok "a failing command-variable resolver is reported as an awk failure"
else
  not_ok "a failing command-variable resolver is reported as an awk failure (got $varcmd_status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# Runs here rather than beside the other redaction suites in partition 1.
# It makes several hundred hook runs, and the run time of partitions 1 and 3
# sets the time of the core jobs (one job on Linux, one each on macOS), so
# it goes where there is room: see CONTRIBUTING.md#test-partitions.
run_expect 0 "a field value that repeats the field name is code on both hosts; config literals stay masked" \
  sh "$ROOT/tests/key-name-masking.sh"


fi # end of shard 3

if in_shard 2; then
run_expect 0 "a \$ that no shell expands is a literal word character; every other \$ stays an expansion" \
  sh "$ROOT/tests/dollar-literal-words.sh"
run_expect 0 "a command the tokenizer cannot read closes the relative path exceptions and reaches the git gate's failure policy" \
  sh "$ROOT/tests/tokenizer-failure.sh"
# A git alias runs the git command it expands to, read from the configuration
# that command reads: its -c options and GIT_CONFIG_* variables, the repository
# it runs in, include files and the global file. The hook runs with cwd=a and
# the command is then really run there; both repositories' new commits are
# searched for the marker.
ALIAS_ROOT="$TMP_ROOT/alias"
ALIAS_GLOBAL="$ALIAS_ROOT/global.gitconfig"
mkdir -p "$ALIAS_ROOT"
printf '[alias]\n\tgci = commit\n' >"$ALIAS_GLOBAL"
for al_repo in a b; do
  mkdir -p "$ALIAS_ROOT/$al_repo"
  (
    cd "$ALIAS_ROOT/$al_repo" || exit 2
    git init -q
    git config user.email test@example.com
    git config user.name test
    git config core.hooksPath "$TMP_ROOT/alias-no-hooks"
    printf 'a=1\n' > settings.conf
    printf 'n=1\n' > other.conf
    git add .
    git commit -q -m init
  )
done
(
  cd "$ALIAS_ROOT/a" || exit 2
  git config alias.ci commit
  git config alias.ca 'commit -a'
  git config alias.c2 ci
  git config alias.nv 'commit --no-verify'
  git config alias.st 'status -s'
  git config alias.sc '!git commit -m x'
  # Git ignores an alias that hides a built-in command.
  git config alias.status commit
  printf '[alias]\n\tinc-ci = commit\n' > .git/alias.inc
  git config include.path alias.inc
)
git -C "$ALIAS_ROOT/b" config alias.bci commit
ALIAS_BASE_A=$(git -C "$ALIAS_ROOT/a" rev-parse HEAD)
ALIAS_BASE_B=$(git -C "$ALIAS_ROOT/b" rev-parse HEAD)
al_session=0

# alias_case HOST MODE EXPECTED COMMAND [REPO]
# MODE secret stages the marker in REPO (default a); autostage stages a benign
# line and leaves the marker unstaged in a tracked file; clean stages a benign
# line. EXPECTED is 0, 2 (blocked on the finding), N (blocked for disabling
# hooks), or U0/U2: blocked under the closed policy because the alias cannot be
# resolved; the open one still scans the index of the hook's directory a, so
# the digit is the open status (2 on the finding, 0 with a notice) and the
# ground truth.
alias_case() {
  al_host=$1
  al_mode=$2
  al_expected=$3
  al_command=$4
  al_repo=$ALIAS_ROOT/${5:-a}
  al_name="git alias [$al_host] $al_mode: $al_command"
  (
    for al_reset in a:"$ALIAS_BASE_A" b:"$ALIAS_BASE_B"; do
      cd "$ALIAS_ROOT/${al_reset%%:*}" || exit 2
      git reset -q --hard "${al_reset#*:}" || exit 2
    done
    cd "$al_repo" || exit 2
    case "$al_mode" in
      secret) printf '%s\n' "AGENT_GUARD_TEST_SECRET" >> settings.conf ;;
      *) printf 'c=3\n' >> settings.conf ;;
    esac
    git add settings.conf
    [ "$al_mode" != autostage ] || printf '%s\n' "AGENT_GUARD_TEST_SECRET" >> other.conf
  ) || { not_ok "$al_name (setup failed)"; return; }
  case "$al_host" in
    codex) al_filter='{session_id:$s,tool_name:"Bash",tool_input:{command:$c,workdir:$d}}' ;;
    *) al_filter='{session_id:$s,tool_name:"Bash",tool_input:{command:$c},cwd:$d}' ;;
  esac
  case "$al_expected" in
    U*) al_policies='open closed' ;;
    *) al_policies=closed ;;
  esac
  # An inherited GIT_CONFIG_COUNT, _KEY_0 or _VALUE_0 would keep
  # `${GIT_CONFIG_COUNT:=1}` and the like from assigning. GIT_CONFIG_GLOBAL
  # points at the file with alias.gci.
  for al_policy in $al_policies; do
    al_session=$((al_session + 1))
    jq -nc --arg c "$al_command" --arg d "$ALIAS_ROOT/a" --arg s "alias-$$-$al_session" "$al_filter" \
      | (cd "$TMP_ROOT" && GIT_CONFIG_GLOBAL=$ALIAS_GLOBAL AGENT_GUARD_HOOK_HOST=$al_host \
          AGENT_GUARD_INFRA_FAILURE_MODE=$al_policy \
          env -u GIT_CONFIG_COUNT -u GIT_CONFIG_KEY_0 -u GIT_CONFIG_VALUE_0 \
          "$AG_CLI" hook-pre-tool) >"$OUT" 2>"$ERR"
    al_status=$?
    if [ "$al_policy" = open ]; then
      al_open_status=$al_status
      cp "$ERR" "$ERR.open"
    fi
  done
  (cd "$ALIAS_ROOT/a" && GIT_CONFIG_GLOBAL=$ALIAS_GLOBAL \
    env -u GIT_CONFIG_COUNT -u GIT_CONFIG_KEY_0 -u GIT_CONFIG_VALUE_0 bash -c "$al_command") >/dev/null 2>&1
  al_leaks=0
  for al_check in a:"$ALIAS_BASE_A" b:"$ALIAS_BASE_B"; do
    if git -C "$ALIAS_ROOT/${al_check%%:*}" log -p "${al_check#*:}..HEAD" | grep -q AGENT_GUARD_TEST_SECRET; then
      al_leaks=2
    fi
  done
  case "$al_expected" in
    U*)
      if [ "$al_status" -ne 2 ] || ! grep -q 'could not' "$ERR"; then
        not_ok "$al_name (expected an unresolved-alias block under the closed policy, got $al_status)"
        sed 's/^/  stderr: /' "$ERR"
      elif [ "$al_open_status" -ne "${al_expected#U}" ] || ! grep -q 'could not' "$ERR.open" \
        || { [ "$al_open_status" -eq 2 ] && ! grep -q 'contain secret-like values' "$ERR.open"; }; then
        not_ok "$al_name (expected the open policy to give ${al_expected#U} after scanning the index, got $al_open_status)"
        sed 's/^/  stderr: /' "$ERR.open"
      elif [ "$al_leaks" -ne "${al_expected#U}" ]; then
        not_ok "$al_name (ground truth disagrees: the command leaks=$al_leaks)"
      else
        ok "$al_name"
      fi
      ;;
    N)
      if [ "$al_status" -ne 2 ] || ! grep -q 'disables hooks' "$ERR"; then
        not_ok "$al_name (expected a block for disabling hooks, got $al_status)"
        sed 's/^/  stderr: /' "$ERR"
      else
        ok "$al_name"
      fi
      ;;
    *)
      if [ "$al_status" -ne "$al_expected" ]; then
        not_ok "$al_name (expected $al_expected, got $al_status)"
        sed 's/^/  stderr: /' "$ERR"
      elif [ "$al_status" -eq 2 ] && ! grep -q 'contain secret-like values' "$ERR"; then
        not_ok "$al_name (blocked, but not on a secret finding)"
        sed 's/^/  stderr: /' "$ERR"
      elif [ "$al_leaks" -ne "$al_expected" ]; then
        not_ok "$al_name (ground truth disagrees: the command leaks=$al_leaks)"
      else
        ok "$al_name"
      fi
      ;;
  esac
}

for al_host in claude codex; do
  for al_command in \
    'git -c alias.k=commit k -m x' \
    'git ci -m x' \
    'git gci -m x' \
    'GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=alias.k GIT_CONFIG_VALUE_0=commit git k -m x'
  do
    alias_case "$al_host" secret 2 "$al_command"
    alias_case "$al_host" clean 0 "$al_command"
  done
  alias_case "$al_host" autostage 2 'git ca -m x'
  alias_case "$al_host" clean 0 'git ca -m x'
done
alias_case claude autostage 2 "git -c 'alias.k=commit -m x' k other.conf"
# An alias may name another alias, match in any case, or come from an include.
alias_case codex secret 2 'git c2 -m x'
alias_case claude secret 2 'git CI -m x'
alias_case codex secret 2 'git inc-ci -m x'
# The alias is read where the command runs, and in shell code it passes on.
alias_case claude secret 2 'cd ../b && git bci -m x' b
alias_case codex secret 2 'git -C ../b bci -m x' b
alias_case claude secret 2 "bash -c 'git ci -m x'"
# An alias that adds --no-verify is refused like the flag itself.
alias_case codex clean N 'git nv -m x'
# A shell alias, an autocorrected typo, and an alias the same line may change
# or define in the environment cannot be resolved before the command runs.
alias_case claude secret U2 'git sc'
alias_case claude clean U0 'git sc'
alias_case codex secret U2 'git -c help.autocorrect=immediate comit -m x'
alias_case codex secret U2 'export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=alias.k GIT_CONFIG_VALUE_0=commit; git k -m x'
alias_case claude secret U2 'set -a; : "${GIT_CONFIG_COUNT:=1}" "${GIT_CONFIG_KEY_0:=alias.k}" "${GIT_CONFIG_VALUE_0:=commit}"; git k -m x'
alias_case claude secret U2 'git config alias.k commit && git k -m x'
git -C "$ALIAS_ROOT/a" config --unset-all alias.k
alias_case claude secret U2 "printf '[alias]\\n\\tk = commit\\n' >> .git/config && git k -m x"
git -C "$ALIAS_ROOT/a" config --unset-all alias.k
# Built-ins, plain aliases and unknown commands commit nothing: no notice.
alias_case codex secret 0 'git status'
alias_case claude secret 0 'git st'
alias_case codex secret 0 'git nosuch'

run_expect 0 "mask-file masks values per format and fails closed" sh "$ROOT/tests/mask-file.sh"
run_expect 0 "deny-read mask mode returns a masked view or blocks without content" sh "$ROOT/tests/deny-read-mask.sh"
run_expect 0 "deny-read mask rules mask matches or block without content" sh "$ROOT/tests/deny-read-mask-rules.sh"
# Moved from partition 2, then from partition 7, then from partition 6, whose
# macOS job ran 24 minutes with it; 448 seconds. The partition 2 job took 10
# minutes without it. tests/partition-membership.sh keeps it here.
run_expect 0 "sed addresses, echo words and plain heredoc expansions are data; real reads stay blocked" \
  sh "$ROOT/tests/bash-path-text-data.sh"

fi # end of shard 2

if in_shard 7; then
# Moved from partition 3, whose macOS job ran 23 to 25 minutes against the
# 25-minute job limit; this suite took 457 seconds of it. Not partition 8:
# on Linux it shares the command runner with this partition, and
# tests/gate-producer-signal.sh already makes it the slowest one there.
# tests/partition-membership.sh keeps it here.
run_expect 0 "gh/git message values leave out no protected read" \
  sh "$ROOT/tests/message-value-prose.sh"
run_expect 0 "a commit concluding a merge scans only lines new to every parent; new values still block" \
  sh "$ROOT/tests/merge-commit-candidate.sh"
# handback-values.sh moved from partition 2, whose macOS job ran 22.7 minutes
# (1357 seconds, 271 of them outside the timed suites); about 6 minutes.
# The other two moved from partition 3, which reached 21 minutes; about 4
# minutes. tests/partition-membership.sh keeps all three here.
run_expect 0 "hand-back reports that name credential settings without values pass, real values still block" \
  sh "$ROOT/tests/handback-values.sh"
run_expect 0 "every tool a shipped PreToolUse matcher sends reaches a check" \
  sh "$ROOT/tests/tool-coverage.sh"
run_expect 0 "a gh query program in any segment or loop body reads as program text while nothing can change which gh runs; real reads stay blocked" \
  sh "$ROOT/tests/gh-program-segments.sh"
fi # end of shard 7

if in_shard 8; then
# Partition 3 took 17 to 19 minutes on macOS before this suite joined it, and
# the suite alone took 433 seconds there: the job hit its 25-minute limit at
# the v3.15.1 release. tests/partition-membership.sh keeps it here.
run_expect 0 "a deny-read rule matches whole characters in every shell and locale" \
  sh "$ROOT/tests/deny-rule-characters.sh"
run_expect 0 "the failed-process record belongs to one hook call and keeps a marked run out of the caches" \
  sh "$ROOT/tests/producer-signal-unit.sh"
run_expect 0 "a hook input lost to a killed reader, a killed git repository check and a killed PII check follow the policy" \
  sh "$ROOT/tests/hook-input-unit.sh"
run_expect 0 "a hook process that dies by a signal reads the event again or follows the policy, for Claude and Codex" \
  sh "$ROOT/tests/hook-input-signal.sh"
# Moved from partition 4, whose macOS job ran 17 to 21 minutes of the 25 allowed;
# about 2 minutes on macOS, 1 on Linux. It uses a fake scanner, so it needs
# nothing from partition 4.
run_expect 0 "logging off writes no state unless AGENT_GUARD_SCAN_CACHE=on, which caches without an event log (#510)" \
  "$REAL_SH" "$ROOT/tests/log-off-state-cache.sh"
# Moved from partition 3 (22 of 25 minutes on macOS), then from partition 6,
# whose macOS job reached 21 minutes; about 5 minutes here, in the lightest
# macOS partition. tests/partition-membership.sh keeps it here.
run_expect 0 "the protected-path regex cache only rules commands out and never changes a verdict" \
  sh "$ROOT/tests/deny-path-regex-cache.sh"
# About 40 hook runs with the stub scanner, in the lightest macOS partition.
run_expect 0 "AGENT_GUARD_WRITE_SECRET_MODE=suggest blocks a Claude file write and shows it with found values replaced, or shows nothing it cannot replace exactly" \
  sh "$ROOT/tests/write-secret-suggest.sh"
fi # end of shard 8

# Linux only (it skips elsewhere): about 9 minutes, so it has a runner of its
# own and partition 8 stays short. tests/partition-membership.sh keeps it here.
if in_shard 9; then
run_expect 0 "a Bash check process that dies by a signal is run again, never read as nothing to block" \
  sh "$ROOT/tests/gate-producer-signal.sh"
fi # end of shard 9

if in_shard 5; then
# Moved from partition 1, whose macOS job ran 20 to 25 minutes against the
# 25-minute job limit; this suite took 644 to 692 seconds of it. The Claude
# navigation job takes about 2 minutes on macOS. Once, not per host.
# tests/partition-membership.sh keeps it here.
if in_navigation_host claude; then
run_expect 0 "plugin hook launcher selects a complete root and applies the infrastructure policy" \
  sh "$ROOT/tests/hook-launcher.sh"
# Moved from partition 2, whose macOS job ran 20 to 21 minutes; about 4 minutes
# of suites. tests/partition-membership.sh keeps them here.
run_expect 0 "a committed file is not blocked by its name; untracked, linked, outside and remote paths stay blocked" \
  sh "$ROOT/tests/tracked-file-exception.sh"
run_expect 0 "program text of known tools is not a path operand; operands, literals that name a file and shell code stay blocked" \
  sh "$ROOT/tests/path-operands-only.sh"
run_expect 0 "bracketed values mask whole and spaced angle placeholders are judged as one value on both hosts" \
  sh "$ROOT/tests/redaction-wrapped-values.sh"
fi
# A shell cd moves the commit to another repository: the scan must follow a
# literal cd and fail per the infrastructure policy (closed here) on one it
# cannot resolve. The hook runs with cwd=a; the command is then really run
# there and both repositories' new commits are searched for the marker.
SHELLCD_ROOT="$TMP_ROOT/shellcd"
for sc_repo in a b; do
  mkdir -p "$SHELLCD_ROOT/$sc_repo/sub"
  (
    cd "$SHELLCD_ROOT/$sc_repo" || exit 2
    git init -q
    git config user.email test@example.com
    git config user.name test
    git config core.hooksPath "$TMP_ROOT/autostage-no-hooks"
    printf 'a=1\n' > settings.conf
    printf 's=1\n' > sub/nested.conf
    git add .
    git commit -q -m init
  )
done
SHELLCD_BASE_A=$(git -C "$SHELLCD_ROOT/a" rev-parse HEAD)
SHELLCD_BASE_B=$(git -C "$SHELLCD_ROOT/b" rev-parse HEAD)
sc_session=0
ln -s ../b/sub "$SHELLCD_ROOT/a/link"
printf '/link\n' >> "$SHELLCD_ROOT/a/.git/info/exclude"

# shellcd_case HOST MODE EXPECTED COMMAND [REPO]
# MODE secret stages the marker in REPO (default b); clean stages a benign
# line. EXPECTED is 0, 2 (blocked on the finding), or U0/U2: blocked because
# the working directory is unknown, allowed under the open policy, and the
# digit is the ground truth under bash (HOME is b, so `cd` alone moves there),
# or x where it differs between bash versions. UF is U2, except that the open
# policy still blocks on the finding in another git command of the line.
# SC_HOME replaces that HOME for both the hook and bash; `-` unsets it.
sc_with_home() {
  case "${SC_HOME-$SHELLCD_ROOT/b}" in
    -) env -u HOME "$@" ;;
    *) HOME=${SC_HOME-$SHELLCD_ROOT/b} "$@" ;;
  esac
}
shellcd_case() {
  sc_host=$1
  sc_mode=$2
  sc_expected=$3
  sc_command=$4
  in_navigation_host "$sc_host" || return 0
  sc_repo=$SHELLCD_ROOT/${5:-b}
  sc_name="shell cd [$sc_host] $sc_mode: $sc_command"
  (
    for sc_reset in a:"$SHELLCD_BASE_A" b:"$SHELLCD_BASE_B"; do
      cd "$SHELLCD_ROOT/${sc_reset%%:*}" || exit 2
      git reset -q --hard "${sc_reset#*:}" || exit 2
    done
    cd "$sc_repo" || exit 2
    case "$sc_mode" in
      secret) printf '%s\n' "AGENT_GUARD_TEST_SECRET" >> settings.conf ;;
      *) printf 'c=3\n' >> settings.conf ;;
    esac
    git add settings.conf
  ) || { not_ok "$sc_name (setup failed)"; return; }
  # A fresh session per call: the infrastructure notice is printed once per
  # session, and the default session key is shared with later tests.
  case "$sc_host" in
    codex) sc_filter='{session_id:$s,tool_name:"Bash",tool_input:{command:$c,workdir:$d}}' ;;
    *) sc_filter='{session_id:$s,tool_name:"Bash",tool_input:{command:$c},cwd:$d}' ;;
  esac
  # Only an unknown cwd differs between the policies.
  case "$sc_expected" in
    U*) sc_policies='open closed' ;;
    *) sc_policies=closed ;;
  esac
  for sc_policy in $sc_policies; do
    sc_session=$((sc_session + 1))
    jq -nc --arg c "$sc_command" --arg d "$SHELLCD_ROOT/a" --arg s "shellcd-$$-$sc_session" "$sc_filter" \
      | (cd "$TMP_ROOT" && sc_with_home env AGENT_GUARD_HOOK_HOST=$sc_host AGENT_GUARD_INFRA_FAILURE_MODE=$sc_policy \
          "$AG_CLI" hook-pre-tool) >"$OUT" 2>"$ERR"
    sc_status=$?
    if [ "$sc_policy" = open ]; then
      sc_open_status=$sc_status
      cp "$ERR" "$ERR.open"
    fi
  done
  (cd "$SHELLCD_ROOT/a" && sc_with_home bash -c "$sc_command") >/dev/null 2>&1
  sc_leaks=0
  for sc_check in a:"$SHELLCD_BASE_A" b:"$SHELLCD_BASE_B"; do
    if git -C "$SHELLCD_ROOT/${sc_check%%:*}" log -p "${sc_check#*:}..HEAD" | grep -q AGENT_GUARD_TEST_SECRET; then
      sc_leaks=2
    fi
  done
  case "$sc_expected" in
    U*)
      if [ "$sc_status" -ne 2 ] || ! grep -q 'could not' "$ERR"; then
        not_ok "$sc_name (expected an unknown-cwd block under the closed policy, got $sc_status)"
        sed 's/^/  stderr: /' "$ERR"
      elif [ "$sc_expected" = UF ] && { [ "$sc_open_status" -ne 2 ] \
          || ! grep -q 'contain secret-like values' "$ERR.open" || ! grep -q 'could not' "$ERR.open"; }; then
        not_ok "$sc_name (expected the open policy to block on the finding with a notice, got $sc_open_status)"
        sed 's/^/  stderr: /' "$ERR.open"
      elif [ "$sc_expected" != UF ] && { [ "$sc_open_status" -ne 0 ] || ! grep -q 'could not' "$ERR.open"; }; then
        not_ok "$sc_name (expected the open policy to allow it with a notice, got $sc_open_status)"
        sed 's/^/  stderr: /' "$ERR.open"
      elif [ "${sc_expected#U}" != x ] && [ "$sc_leaks" -ne "$(printf '%s' "${sc_expected#U}" | tr F 2)" ]; then
        not_ok "$sc_name (ground truth disagrees: the command leaks=$sc_leaks)"
      else
        ok "$sc_name"
      fi
      ;;
    *)
      if [ "$sc_status" -ne "$sc_expected" ]; then
        not_ok "$sc_name (expected $sc_expected, got $sc_status)"
        sed 's/^/  stderr: /' "$ERR"
      elif [ "$sc_status" -eq 2 ] && ! grep -q 'contain secret-like values' "$ERR"; then
        not_ok "$sc_name (blocked, but not on a secret finding)"
        sed 's/^/  stderr: /' "$ERR"
      elif [ "$sc_leaks" -ne "$sc_expected" ]; then
        not_ok "$sc_name (ground truth disagrees: the command leaks=$sc_leaks)"
      else
        ok "$sc_name"
      fi
      ;;
  esac
}

for sc_host in claude codex; do
  for sc_command in \
    'cd ../b && git commit -m x' \
    'cd ../b; git commit -m x' \
    'git status && cd ../b && git commit -m x' \
    'cd ../b 2>/dev/null && git commit -m x' \
    '(cd ../b && git commit -m x)'
  do
    shellcd_case "$sc_host" secret 2 "$sc_command"
    shellcd_case "$sc_host" clean 0 "$sc_command"
  done
done
# A pathspec after the cd resolves against the new directory.
shellcd_case claude secret 2 'cd ../b/sub && git commit -m x ../settings.conf'
# A cd holds across separators, and a second one moves on from the first.
shellcd_case codex secret 2 'cd .. && cd b && git commit -m x'
# A subshell, a here-document and a comment do not move later commands.
shellcd_case claude secret 0 '(cd ../b); git commit -m x'
shellcd_case codex secret 2 '(cd ../b); git commit -m x' a
shellcd_case claude secret 2 "cat >/dev/null <<'EOF'
cd ../b
EOF
git commit -m x" a
shellcd_case codex secret 2 'true # ; cd ../b
git commit -m x' a
# A cd whose target or effect only run time knows fails per the policy.
shellcd_case claude secret U2 'cd $SC_UNSET_DIR && git commit -m x'
# An unquoted `~` or `~/...` is HOME (b) before any other command (#341);
# quoting after the first `/` does not stop the expansion.
mkdir "$SHELLCD_ROOT/b/my dir"
for sc_host in claude codex; do
  for sc_command in \
    'cd ~ && git commit -m x' \
    'cd ~/sub && git commit -m x ../settings.conf' \
    'cd ~/"my dir" && git commit -m x' \
    'cd ~/s"u"b && git commit -m x ../settings.conf' \
    'cd /tmp && cd ~ && git commit -m x' \
    'SC_X=1 cd ~ && git commit -m x' \
    'SC_X=1; cd ~ && git commit -m x' \
    'cd ~ && git commit -m x && git push --dry-run origin main'
  do
    shellcd_case "$sc_host" secret 2 "$sc_command"
    shellcd_case "$sc_host" clean 0 "$sc_command"
  done
  shellcd_case "$sc_host" clean 0 'cd ~/sub && git push --dry-run origin main'
done
rmdir "$SHELLCD_ROOT/b/my dir"
# A quoted or escaped tilde is a literal directory in a, here a link back to
# a, so following HOME instead would scan b while the commit lands in a.
# bash keeps `~""` and `~"/sub"` literal; zsh expands them.
ln -s . "$SHELLCD_ROOT/a/~"
printf '/~\n' >> "$SHELLCD_ROOT/a/.git/info/exclude"
for sc_command in \
  'cd "~" && git commit -m x' \
  "cd '~' && git commit -m x" \
  'cd \~ && git commit -m x' \
  'cd ~"" && git commit -m x' \
  'cd "~/sub" && git commit -m x' \
  'cd ~"/sub" && git commit -m x' \
  'cd ~+ && git commit -m x' \
  'SC_X=1 cd "~" && git commit -m x' \
  'HOME=. ; cd ~ && git commit -m x' \
  'export HOME=.; cd ~ && git commit -m x'
do
  shellcd_case claude secret U2 "$sc_command" a
  shellcd_case codex secret U2 "$sc_command" a
done
# A tilde -C operand is left unresolved.
for sc_host in claude codex; do
  shellcd_case "$sc_host" secret U2 'git -C ~/sub commit -m x'
  shellcd_case "$sc_host" secret U2 'git -C ~ commit -m x'
done
shellcd_case claude secret U0 'cd ~agent-guard-no-such-user && git commit -m x' a
shellcd_case codex secret Ux 'cd ~- && git commit -m x' a
shellcd_case claude secret Ux 'cd ~1 && git commit -m x' a
shellcd_case codex secret Ux 'HOME=. cd ~ && git commit -m x' a
# Any earlier command may change HOME; this one does not, but stays unknown.
shellcd_case claude secret U2 'true; cd ~ && git commit -m x'
# A command in a subshell cannot change this shell's HOME; one in the same
# subshell as the cd can.
for sc_host in claude codex; do
  shellcd_case "$sc_host" secret 2 '(true); cd ~ && git commit -m x'
  shellcd_case "$sc_host" clean 0 '(true); cd ~ && git commit -m x'
  shellcd_case "$sc_host" secret U2 '(HOME=. ; cd ~ && git commit -m x)' a
done
# A HOME that is empty, unset or relative is not followed.
SC_HOME=.
shellcd_case codex secret U2 'cd ~ && git commit -m x' a
SC_HOME=
shellcd_case claude secret Ux 'cd ~ && git commit -m x' a
SC_HOME=-
shellcd_case codex secret Ux 'cd ~ && git commit -m x' a
unset SC_HOME
rm "$SHELLCD_ROOT/a/~"
# A quoted tilde pathspec stays one literal path, so an untracked file outside
# it is not scanned.
printf '%s\n' "AGENT_GUARD_TEST_SECRET" > "$SHELLCD_ROOT/a/untracked.conf"
for sc_host in claude codex; do
  shellcd_case "$sc_host" clean 0 'git commit -m x -- "~nofile"' a
  shellcd_case "$sc_host" clean 0 'git commit -m x -- \~nofile' a
  shellcd_case "$sc_host" clean 0 "git commit -m x -- '~no file'" a
  shellcd_case "$sc_host" clean 0 'git commit -m cd -- "~nofile"' a
done
rm "$SHELLCD_ROOT/a/untracked.conf"
# Absolute and relative -C operands are still followed.
for sc_host in claude codex; do
  for sc_pair in secret:2 clean:0; do
    shellcd_case "$sc_host" "${sc_pair%:*}" "${sc_pair#*:}" "git -C $SHELLCD_ROOT/b commit -m x"
    shellcd_case "$sc_host" "${sc_pair%:*}" "${sc_pair#*:}" 'git -C sub commit -m x' a
  done
done
shellcd_case claude secret U2 "cd \$'../b' && git commit -m x"
# A continued line is one line.
shellcd_case codex secret 2 'cd ../\
b && git commit -m x'
shellcd_case claude clean 0 'cd ../\
b && git commit -m x'
shellcd_case claude secret U2 'cd ../b && cd /tmp && cd - && git commit -m x'
shellcd_case codex secret U2 'true && cd ../b; git commit -m x'
shellcd_case claude secret U2 'false || cd ../b && git commit -m x'
shellcd_case codex secret U2 '{ cd ../b; }; git commit -m x'
shellcd_case claude secret U2 'if true; then cd ../b; fi; git commit -m x'
shellcd_case codex secret U2 'builtin cd ../b && git commit -m x'
# zsh runs the last pipeline element in the current shell; bash does not.
shellcd_case claude secret U0 'true | cd ../b; git commit -m x'
# A backgrounded cd runs in a subshell, so this commit stays in a.
shellcd_case codex secret U2 'cd ../b & wait; git commit -m x' a
# `..` after a symlink: logical under bash's default, physical under set -P.
shellcd_case claude secret U0 'cd link/.. && git commit -m x'
# A failed redirection or a brace-expanded extra operand skips the cd, so
# following it would scan b while the commit stays in a.
shellcd_case codex secret U2 'cd ../b <missing; git commit -m x' a
# bash 3.2 ignores the extra operands; bash 5 and zsh refuse the cd (x: either).
shellcd_case claude secret Ux 'cd ../b {x,y}; git commit -m x' a
# A comment may follow a subshell's `)`, and `<<''` ends at the first empty line.
shellcd_case claude secret 2 '(true)# ; cd ../b
git commit -m x' a
shellcd_case codex secret 2 "cat >/dev/null <<''
x; cd ../b

git commit -m x" a
# In a `[[ =~ ]]` pattern, `(x)#` is regex, not a subshell and a comment.
shellcd_case claude secret 2 '[[ x =~ (x)#y ]]; git commit -m x' a
# Shell options do not move the cd target.
shellcd_case codex secret 2 'set -e; cd ../b && git commit -m x'
# A descriptor closed by exec makes the cd's `2>&1` fail, so the cd is skipped.
shellcd_case claude secret U2 'exec 1>&-; cd ../b 2>&1; git commit -m x' a
# An earlier command may relink the cd target after the scan resolved it.
ln -s ../b "$SHELLCD_ROOT/a/relink"
printf '/relink\n' >> "$SHELLCD_ROOT/a/.git/info/exclude"
shellcd_case codex secret U2 'ln -sfn . relink && cd relink && git commit -m x' a
# A commit that runs because its cd failed: the scan's cd fails the same way.
shellcd_case claude secret U2 'cd missing || git commit -m x' a
# A redirection before the command name does not hide the commit.
shellcd_case codex secret 2 '>/dev/null git commit -m x' a
# A shell's cd does not leave it, but an earlier cd, or env -C, applies to it;
# eval runs in this shell, so its cd does move a later commit.
shellcd_case claude secret 2 "bash -c 'cd ../b && git commit -m x'"
shellcd_case codex secret 2 "cd ../b && bash -c 'git commit -m x'"
shellcd_case claude secret 2 "env -C ../b sh -c 'git commit -m x'"
shellcd_case codex secret 2 "bash -c 'cd ../b'; git commit -m x" a
shellcd_case claude secret 0 "bash -c 'cd ../b'; git commit -m x"
shellcd_case codex secret U2 "eval 'cd ../b'; git commit -m x"
# A stray parenthesis in the script must not restore the outer subshell's cd.
shellcd_case claude secret U2 "(cd ../b; bash -c ')'; git commit -m x)"
# Code, a command name, or a git word only run time knows fails per the policy.
shellcd_case codex secret U2 "bash -c '\$1' _ 'git commit -m x'" a
shellcd_case claude secret U2 'G=git; $G commit -m x' a
shellcd_case codex secret U2 '"$(command -v git)" commit -m x' a
shellcd_case codex secret U2 "C='git commit -m x'; bash -c \"\$C\"" a
shellcd_case claude secret U2 "C='git commit -m x'; eval \"\$C\"" a
# eval parses a quoted operator among its arguments as one.
shellcd_case codex secret 2 "eval true ';' 'git commit -m x'" a
shellcd_case claude secret 2 "eval >/dev/null -- 'git commit -m x'" a
shellcd_case codex secret U2 "C='git commit -m x'; env -S \"\$C\"" a
shellcd_case claude secret U2 "env -S 'git\\_commit\\_-m\\_x'" a
shellcd_case codex secret U2 "env -S 'git$(printf '\013')commit -m x'" a
shellcd_case claude secret U2 "echo 'git commit -m x' | xargs -I{} sh -c '{}'" a
shellcd_case codex secret U2 "X='commit -m x'; git \$X" a
shellcd_case claude secret U2 "X='core.x=1 commit'; git -c \$X -m x" a
shellcd_case codex secret U2 "X='V -C ../b'; env -u \$X git commit -m x"
# A command name with a literal last component is that command.
shellcd_case claude secret 2 'D=$(dirname "$(command -v git)"); "$D/git" commit -m x' a
shellcd_case codex secret 2 "/usr/bin/env git commit -m x" a
# A variable assigned once, earlier in the line, a plain literal that names an
# ordinary command, is that command wherever it is the command name: a
# user-built CLI held in a variable, in a function, behind a launcher.
for sc_command in \
  'CLI="echo"; $CLI sub arg' \
  "CLI=\"echo --port 9223\"
\$CLI pages x load" \
  'CLI="echo"; run() { $CLI "$@"; }; run sub "$PWD"' \
  'TOOL=./bin/mytool; $TOOL deploy' \
  'CLI=echo; ${CLI} sub' \
  'CLI=echo; "$CLI" sub "$PWD"' \
  'CLI=echo; command $CLI sub "$PWD"' \
  'CLI=echo; env $CLI sub "$PWD"' \
  'CLI=echo; nice $CLI sub' \
  'CLI=echo; time $CLI sub' \
  'CLI=echo; xargs $CLI sub </dev/null' \
  'RUNNER=npx; $RUNNER mytool sub' \
  'CLI=echo; $CLI sub "$PWD" 2>&1 | tail -1' \
  "set -e
CLI=\"echo --port 9223\"
export SC_SESSION=\"\$(basename \"\$PWD\")_\$\$\"
\$CLI pages \"\$PWD\" load >/dev/null"
do
  shellcd_case claude secret 0 "$sc_command" a
done
# A shell's script operand held in such a variable is that script file, as
# when it is written out: a helper run once per item in a loop.
for sc_command in \
  'S=/dev/null; bash "$S" 1 body-1.md results' \
  'S="/dev/null"; for n in 1 2 3; do bash "$S" $n body-$n.md results; done' \
  'S=/dev/null; sh $S' \
  'S=/dev/null; bash -- "${S}" x'
do
  shellcd_case claude secret 0 "$sc_command" a
done
# The value is substituted, not trusted as a file: an option still reads the
# words after it, and any other way of setting the variable stays unknown.
shellcd_case codex secret 2 "S=-c; bash \"\$S\" 'git commit -m x'" a
for sc_command in \
  "S=/dev/null; S=-c; bash \"\$S\" 'git commit -m x'" \
  "S=\$(printf -- -c); bash \"\$S\" 'git commit -m x'" \
  "S=/dev/null; read S <<<-c; bash \"\$S\" 'git commit -m x'"
do
  shellcd_case claude secret U2 "$sc_command" a
done
shellcd_case codex secret Ux "bash \"\$SC_UNSET\" 'git commit -m x'" a
shellcd_case claude secret Ux "S=/dev/null; bash -c 'bash \"\$S\" \"git commit -m x\"'" a
# A quoted command word whose value is unknown is one word, git at worst: it
# fails per the policy only when its arguments could commit or push.
shellcd_case codex secret 0 '"$SC_UNSET" deploy --env prod' a
shellcd_case claude secret 0 '"${SC_UNSET}" deploy' a
for sc_command in \
  'G=git; "$G" commit -m x' \
  'G=git; "$G" -c alias.ci=commit ci -m x' \
  'G=git; "$G" -C ../a commit -m x' \
  'G=env; "$G" git commit -m x' \
  "S=sh; printf 'git commit -m x\\n' | \"\$S\"" \
  "S=sh; \"\$S\" <<<'git commit -m x'" \
  "S=bash; \"\$S\" -c 'git commit -m x'" \
  "S=sh; printf 'git commit -m x\\n' | { \"\$S\"; }" \
  "S=sh; printf 'git commit -m x\\n' | ( \"\$S\" )" \
  "S=sh; f() { \"\$S\"; }; printf 'git commit -m x\\n' | f"
do
  shellcd_case codex secret U2 "$sc_command" a
done
# A hook-skipping flag is blocked outright, whatever the command name.
if in_navigation_host claude; then
expect_json_status 2 "quoted unknown command word with a hook-skipping flag is blocked" \
  '{"tool_name":"Bash","tool_input":{"command":"G=git; \"$G\" commit --no-verify -m x"}}' \
  hook-pre-tool
fi
# Anything else about the variable leaves the command name unknown.
for sc_command in \
  'X=$(echo git); $X commit -m x' \
  'X=${SC_UNSET:-git}; $X commit -m x' \
  'X=echo; X=git; $X commit -m x' \
  "X=git; export X; bash -c '\$X commit -m x'" \
  "X=echo; bash -c '\$X git commit -m x'" \
  'X=echo; read X <<<git; $X commit -m x' \
  'X=echo; unset X; $X git commit -m x' \
  'X=echo; declare "$(printf X)=git"; $X commit -m x' \
  'X=echo; f() { X=git; }; f; $X commit -m x' \
  'false && X=echo; $X git commit -m x' \
  '(X=echo); $X git commit -m x' \
  '$X git commit -m x; X=echo' \
  "X='env git'; \$X commit -m x" \
  'IFS=_; X=git_commit; $X -m x' \
  '$SC_UNSET git commit -m x' \
  '_=echo; true "$(command -v git)"; $_ commit -m x' \
  'REPLY=echo; read <<<git; $REPLY commit -m x' \
  'OPTARG=echo; getopts a: o -agit; $OPTARG commit -m x'
do
  shellcd_case claude secret U2 "$sc_command" a
done
for sc_command in \
  'X=$(true); $X commit -m x' \
  'eval "$X commit -m x"' \
  '$SC_UNSET commit -m x' \
  '$SC_UNSET -C ../b push' \
  '$SC_UNSET -c alias.ci=commit ci' \
  '"$SC_UNSET" commit -m x' \
  'X="g?t"; $X commit -m x' \
  'MAPFILE=echo; mapfile -t <<<git; $MAPFILE commit -m x' \
  'X=GIT; $X commit -m x' \
  'X==git; $X commit -m x' \
  "X=echo; alias e=eval; e \"\$(printf '\\\\x58')=git\"; \$X commit -m x" \
  'exec <sc-no-such-input; "$SC_UNSET"'
do
  shellcd_case codex secret Ux "$sc_command" a
done
# The open policy still scans the git commands whose directory is known.
shellcd_case claude secret UF 'git commit -m x; cd $SC_UNSET_DIR && git commit -m y' a
shellcd_case codex secret UF 'eval "$(true)"; git commit -m x' a

# A word whose name part is quoted or escaped is a command name, not an
# assignment, so the cd after it is one of its arguments and git commits in a.
for sc_host in claude codex; do
  for sc_command in \
    '"SC_X=1" cd ../b; git commit -m x' \
    "'SC_X=1' cd ../b; git commit -m x" \
    'SC_X\=1 cd ../b; git commit -m x' \
    '\SC_X=1 cd ../b; git commit -m x' \
    'SC_"X"=1 cd ../b; git commit -m x' \
    "\"SC_X\"=1 cd $SHELLCD_ROOT/b; git commit -m x" \
    'true; "SC_X=1" cd ../b; git commit -m x' \
    '"SC_X=1">/dev/null cd ../b; git commit -m x' \
    "'SC_X=\$X' true; git commit -m x" \
    "bash -c '\"SC_X=1\" cd ../b; git commit -m x'"
  do
    shellcd_case "$sc_host" secret 2 "$sc_command" a
    shellcd_case "$sc_host" clean 0 "$sc_command" a
  done
  # The unknown command may change the tree before the cd that follows it.
  shellcd_case "$sc_host" secret U2 '"SC_X=1" true; cd ../b && git commit -m x'
  # A glob may leave no word, so the next word may be the command name.
  shellcd_case "$sc_host" secret 2 'shopt -s nullglob; "SC_X="agent-guard-no-such-* git commit -m x' a
  shellcd_case "$sc_host" clean 0 'shopt -s nullglob; "SC_X="agent-guard-no-such-* git commit -m x' a
  shellcd_case "$sc_host" secret U2 '"SC_X="agent-guard-no-such-* cd ../b; git commit -m x' a
  # A quoted or escaped `$` or glob character cannot remove the word.
  for sc_command in \
    '"SC_X=$PWD" cd ../b; git commit -m x' \
    '"SC_X="\* cd ../b; git commit -m x'
  do
    shellcd_case "$sc_host" secret 2 "$sc_command" a
    shellcd_case "$sc_host" clean 0 "$sc_command" a
  done
  shellcd_case "$sc_host" secret 0 "shopt -s nullglob; 'SC_X=\$X' git commit -m x" a
  shellcd_case "$sc_host" secret 2 "shopt -s nullglob; X='agent-guard-no-such-*'; \"SC_X=\"\$X git commit -m x" a
  shellcd_case "$sc_host" clean 0 "shopt -s nullglob; X='agent-guard-no-such-*'; \"SC_X=\"\$X git commit -m x" a
done
# Unquoted names stay assignments, whatever the value's quoting.
for sc_host in claude codex; do
  for sc_command in \
    "SC_X=1 cd $SHELLCD_ROOT/b; git commit -m x" \
    'SC_X="1 2" cd ../b; git commit -m x' \
    'SC_X="$PWD" cd ../b; git commit -m x' \
    'SC_X=$PWD cd ../b; git commit -m x'
  do
    shellcd_case "$sc_host" secret 2 "$sc_command"
    shellcd_case "$sc_host" clean 0 "$sc_command"
  done
  for sc_command in \
    'GIT_CONFIG_NOSYSTEM=1 git commit -m x' \
    'GIT_DIR=.git git commit -m x' \
    '"GIT_DIR=.git" git commit -m x; git commit -m y'
  do
    shellcd_case "$sc_host" secret 2 "$sc_command" a
    shellcd_case "$sc_host" clean 0 "$sc_command" a
  done
done

# A command substitution inside double quotes runs too, where its command runs.
# Each command runs under one host, alternating, to bound the shard's time.
sc_nl='
'
sc_alt=codex
sc_next_host() {
  case "$sc_alt" in
    claude) sc_alt=codex ;;
    *) sc_alt=claude ;;
  esac
}
for sc_command in \
  'echo "$(git commit -m x)"' \
  'SC_X="$(git commit -m x)"' \
  'true "$(git commit -m x)"' \
  '"SC_X=$(git commit -m x)" true' \
  'echo "`git commit -m x`"' \
  'echo "$(printf ")"; git commit -m x)"' \
  "bash -c 'echo \"\$(git commit -m x)\"'" \
  "echo \"\$(${sc_nl}git commit -m x${sc_nl})\"" \
  'echo $(git commit -m x)'
do
  sc_next_host
  shellcd_case "$sc_alt" secret 2 "$sc_command" a
done
for sc_alt in claude codex; do
  shellcd_case "$sc_alt" clean 0 'echo "$(git commit -m x)"' a
done
for sc_command in \
  'cd ../b && echo "$(git commit -m x)"' \
  'echo "$(cd ../b && git commit -m x)"' \
  "echo \"\$(cd ../b${sc_nl}git commit -m x)\""
do
  sc_next_host
  shellcd_case "$sc_alt" secret 2 "$sc_command"
done
shellcd_case claude clean 0 'cd ../b && echo "$(git commit -m x)"'
shellcd_case codex secret 0 'cd ../b && echo "$(git commit -m x)"' a
# Text that only looks like one, and code that commits nothing, change nothing.
for sc_command in \
  'echo "$(date)"' \
  "echo '\$(git commit -m x)'" \
  'echo "\$(git commit -m x)"'
do
  sc_next_host
  shellcd_case "$sc_alt" secret 0 "$sc_command" a
done
for sc_command in \
  'git commit -m "$(git log -1 --format="%h %s")"' \
  "git commit -m \"\$(cat <<'EOF'${sc_nl}fix: a thing${sc_nl}${sc_nl}More text (with parens) and \"quotes\".${sc_nl}EOF${sc_nl})\""
do
  for sc_alt in claude codex; do
    shellcd_case "$sc_alt" secret 2 "$sc_command" a
    shellcd_case "$sc_alt" clean 0 "$sc_command" a
  done
done
# Text behind a quoted here-document delimiter that cat, tee or python reads
# runs nothing; a shell reading it, or this shell expanding it, still does.
for sc_command in \
  "cat >/dev/null <<'EOF'${sc_nl}| \`tool land\` | \$(tool merge) |${sc_nl}git commit -m x${sc_nl}EOF" \
  "python3 - <<'PY'${sc_nl}print('\`x\` \$(y) git commit -m x')${sc_nl}PY" \
  "tee /dev/null <<\\EOF >/dev/null${sc_nl}(\`x\`)${sc_nl}EOF"
do
  sc_next_host
  shellcd_case "$sc_alt" secret 0 "$sc_command" a
done
for sc_command in \
  "bash <<'EOF'${sc_nl}git commit -m x${sc_nl}EOF" \
  "cat <<'EOF' | bash${sc_nl}git commit -m x${sc_nl}EOF" \
  "cat <<'EOF' \\${sc_nl}| bash${sc_nl}git commit -m x${sc_nl}EOF" \
  "cat >sc-run.sh <<'EOF'${sc_nl}git commit -m x${sc_nl}EOF${sc_nl}bash sc-run.sh" \
  "cat >sc-run.sh <<'EOF'${sc_nl}git commit -m x${sc_nl}EOF${sc_nl}. ./sc-run.sh"
do
  sc_next_host
  shellcd_case "$sc_alt" secret 2 "$sc_command" a
  shellcd_case "$sc_alt" clean 0 "$sc_command" a
done
sc_next_host
shellcd_case "$sc_alt" secret U2 "bash <<'EOF'${sc_nl}\`echo git\` commit -m x${sc_nl}EOF" a
sc_next_host
shellcd_case "$sc_alt" secret 2 "cat >/dev/null <<EOF${sc_nl}\$(git commit -m x)${sc_nl}EOF" a
shellcd_case "$sc_alt" clean 0 "cat >/dev/null <<EOF${sc_nl}\$(git commit -m x)${sc_nl}EOF" a
# An unquoted variable git argument set to one plain word is that word; one
# that may split stays unknown.
for sc_command in \
  'SC_R=../b; git -C $SC_R commit -m x' \
  'SC_R=commit; git -C ../b $SC_R -m x'
do
  sc_next_host
  shellcd_case "$sc_alt" secret 2 "$sc_command"
  shellcd_case "$sc_alt" clean 0 "$sc_command"
done
sc_next_host
shellcd_case "$sc_alt" secret 0 'SC_R=../b; git -C $SC_R log -1 >/dev/null; echo "$(git -C $SC_R branch --show-current)"'
sc_next_host
shellcd_case "$sc_alt" secret U2 "SC_R='../b commit'; git -C \$SC_R -m x"
sc_next_host
shellcd_case "$sc_alt" secret U0 "SC_R=../b; sh -c 'git -C \$SC_R commit -m x'"

# Code in a quoted substitution may stage what a later commit takes.
for sc_alt in claude codex; do
  in_navigation_host "$sc_alt" || continue
  for sc_mode in secret clean; do
    (
      cd "$SHELLCD_ROOT/a" || exit 2
      git reset -q --hard "$SHELLCD_BASE_A"
      case "$sc_mode" in
        secret) printf '%s\n' "AGENT_GUARD_TEST_SECRET" >> settings.conf ;;
        *) printf 'c=3\n' >> settings.conf ;;
      esac
    )
    sc_command='echo "$(git add settings.conf)"; git commit -m x'
    sc_session=$((sc_session + 1))
    jq -nc --arg c "$sc_command" --arg d "$SHELLCD_ROOT/a" --arg s "shellcd-$$-$sc_session" \
      '{session_id:$s,tool_name:"Bash",tool_input:{command:$c},cwd:$d}' \
      | (cd "$TMP_ROOT" && AGENT_GUARD_HOOK_HOST=$sc_alt AGENT_GUARD_INFRA_FAILURE_MODE=closed \
          "$AG_CLI" hook-pre-tool) >"$OUT" 2>"$ERR"
    sc_status=$?
    (cd "$SHELLCD_ROOT/a" && bash -c "$sc_command") >/dev/null 2>&1
    sc_leaks=0
    git -C "$SHELLCD_ROOT/a" log -p "$SHELLCD_BASE_A..HEAD" | grep -q AGENT_GUARD_TEST_SECRET && sc_leaks=2
    sc_name="shell cd [$sc_alt] $sc_mode: $sc_command"
    case "$sc_mode" in
      secret) sc_want=2 ;;
      *) sc_want=0 ;;
    esac
    if [ "$sc_status" -ne "$sc_want" ] || [ "$sc_leaks" -ne "$sc_want" ]; then
      not_ok "$sc_name (expected $sc_want, got $sc_status; the command leaks=$sc_leaks)"
      sed 's/^/  stderr: /' "$ERR"
    else
      ok "$sc_name"
    fi
  done
done

# GIT_DIR and GIT_WORK_TREE, or --git-dir and --work-tree, choose the
# repository a commit uses; one only run time knows fails per the policy.
for sc_command in \
  'GIT_DIR=../b/.git GIT_WORK_TREE=../b git commit -m x' \
  'GIT_DIR=../b/.git git commit -m x' \
  'env GIT_DIR=../b/.git GIT_WORK_TREE=../b git commit -m x' \
  'git --git-dir=../b/.git --work-tree=../b commit -m x' \
  'git --git-dir ../b/.git --work-tree ../b commit -m x'
do
  sc_next_host
  shellcd_case "$sc_alt" secret 2 "$sc_command"
done
for sc_alt in claude codex; do
  shellcd_case "$sc_alt" clean 0 'GIT_DIR=../b/.git GIT_WORK_TREE=../b git commit -m x'
done
shellcd_case claude secret 0 'GIT_DIR=../b/.git GIT_WORK_TREE=../b git commit -m x' a
shellcd_case codex secret 2 'GIT_WORK_TREE=../b git commit -m x' a
shellcd_case claude secret U2 'GIT_DIR="$PWD/../b/.git" GIT_WORK_TREE=../b git commit -m x'
shellcd_case codex secret U2 'export GIT_DIR=../b/.git GIT_WORK_TREE=../b; git commit -m x'
shellcd_case claude secret U2 'GIT_DIR=~/.git git commit -m x'
shellcd_case codex secret U0 'GIT_DIR=../b/.git env -u GIT_DIR git commit -m x'

# The push gate follows the cd too. Nothing is committed, so the verdict is
# checked against the same command with git -C, which the gate already follows.
if in_navigation_host claude; then
for sc_command in 'cd ../b; git push' 'git -C ../b push'; do
  for sc_mode in secret clean; do
    (
      cd "$SHELLCD_ROOT/b" || exit 2
      git reset -q --hard "$SHELLCD_BASE_B"
      case "$sc_mode" in
        secret) printf '%s\n' "AGENT_GUARD_TEST_SECRET" >> settings.conf ;;
        *) printf 'c=3\n' >> settings.conf ;;
      esac
      git add settings.conf
    )
    jq -nc --arg c "$sc_command" --arg d "$SHELLCD_ROOT/a" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}' \
      | (cd "$TMP_ROOT" && AGENT_GUARD_INFRA_FAILURE_MODE=closed "$AG_CLI" hook-pre-tool) >"$OUT" 2>"$ERR"
    status=$?
    case "$sc_mode" in secret) sc_expected=2 ;; *) sc_expected=0 ;; esac
    if [ "$status" -eq "$sc_expected" ]; then
      ok "shell cd push $sc_mode: $sc_command"
    else
      not_ok "shell cd push $sc_mode: $sc_command (expected $sc_expected, got $status)"
      sed 's/^/  stderr: /' "$ERR"
    fi
  done
done
fi

fi # end of shard 5

if in_shard 4; then
if in_part 3; then
run_expect 0 "scanner report validation stays fail-closed" sh "$ROOT/tests/scanner-report.sh"
fi
if in_part 1; then
run_expect 0 "a hook field reader reads from a private file, and one that did not finish follows the policy" \
  sh "$ROOT/tests/hook-extract-unit.sh"
fi
if in_part 3; then
# Linux only, and about 2 minutes there: every forked process of 34 hook calls
# is killed in turn.
run_expect 0 "no killed process of a hook call lets it through unchecked, for Claude and Codex" \
  sh "$ROOT/tests/hook-extract-signal.sh"
fi
if in_part 1; then
SYMLINK_REPO="$TMP_ROOT/symlink-repo"
mkdir -p "$SYMLINK_REPO"
(
  cd "$SYMLINK_REPO" || exit 2
  printf '%s\n' "sensitive fixture" > blocked-target.txt
  ln -s blocked-target.txt safe-link
)
SYMLINK_DENY="$TESTTMP/symlink-deny-paths.txt"
printf '%s\n' 'blocked-target.txt' >"$SYMLINK_DENY"
if [ -L "$SYMLINK_REPO/safe-link" ]; then
  payload='{"tool_name":"Read","tool_input":{"file_path":"'"$SYMLINK_REPO"'/safe-link"}}'
  printf '%s' "$payload" \
    | AGENT_GUARD_DENY_READ_PATHS="$SYMLINK_DENY" "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 2 ]; then
    ok "symlink to a deny-listed target is blocked via realpath resolution"
  else
    not_ok "symlink to a deny-listed target is blocked via realpath resolution (expected 2, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi
else
  say "skipping symlink test: filesystem does not support symlinks"
fi

# --- #132: a template-named symlink to a real secret must not bypass the Bash
# path-deny gate. The Bash strip step used to drop `.env.example` by name before
# resolving it, while the Read gate already resolves the symlink and blocks. This
# asserts the Bash gate now mirrors the Read gate, while a genuine regular-file
# .env.example template keeps working (no false positive). Uses the default
# `.env*` deny policy so it exercises the shipped rule.
TEMPLATE_SYMLINK_REPO="$TMP_ROOT/template-symlink-repo"
mkdir -p "$TEMPLATE_SYMLINK_REPO/nested"
(
  cd "$TEMPLATE_SYMLINK_REPO" || exit 2
  # Real secret file with a runtime-generated value (never a committed literal).
  printf 'API_TOKEN=agtest-%s-%s\n' "$$" "${RANDOM:-0}" > .env
  # Template-named symlink pointing at the real secret -> the #132 bypass shape.
  ln -s .env .env.example
  ln -s .env sample.env
  ln -s ../.env nested/template.env
  ln -s ../.env nested/env.py
  # `cd hop/../other` enters ./other logically; realpath would see deep/other.
  mkdir -p deep/inner other
  ln -s deep/inner hop
  ln -s ../.env other/env.py
)
# Genuine regular-file template in a separate dir: must stay allowed. Ordinary
# example content, not a symlink, no real secret alongside it.
GENUINE_TEMPLATE_REPO="$TMP_ROOT/genuine-template-repo"
mkdir -p "$GENUINE_TEMPLATE_REPO/nested"
printf 'API_TOKEN=your-token-here\n' > "$GENUINE_TEMPLATE_REPO/.env.example"
printf 'API_TOKEN=your-token-here\n' > "$GENUINE_TEMPLATE_REPO/sample.env"
printf 'API_TOKEN=your-token-here\n' > "$GENUINE_TEMPLATE_REPO/nested/template.env"
mkdir -p "$GENUINE_TEMPLATE_REPO/pkg/app/settings"
printf 'API_TOKEN_KEY = "API_TOKEN"\n' > "$GENUINE_TEMPLATE_REPO/nested/env.py"
printf 'API_TOKEN_KEY = "API_TOKEN"\n' > "$GENUINE_TEMPLATE_REPO/pkg/app/settings/env.py"

if [ -L "$TEMPLATE_SYMLINK_REPO/.env.example" ]; then
  # Repro: cat of the template-named symlink must now be BLOCKED (#132).
  payload='{"tool_name":"Bash","tool_input":{"command":"cat '"$TEMPLATE_SYMLINK_REPO"'/.env.example"}}'
  printf '%s' "$payload" \
    | "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 2 ]; then
    ok "Bash cat of a template-named symlink to a real secret is blocked (#132)"
  else
    not_ok "Bash cat of a template-named symlink to a real secret is blocked (#132) (expected 2, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi

  # Control (must-pass): the real name behind the symlink is blocked regardless.
  payload='{"tool_name":"Bash","tool_input":{"command":"cat '"$TEMPLATE_SYMLINK_REPO"'/.env"}}'
  printf '%s' "$payload" \
    | "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 2 ]; then
    ok "Bash cat of the real .env behind the symlink is blocked"
  else
    not_ok "Bash cat of the real .env behind the symlink is blocked (expected 2, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi

  # Parity: the Read gate already blocks the same symlink (confirms the Bash gate
  # now matches the Read gate's resolved-target behavior).
  payload='{"tool_name":"Read","tool_input":{"file_path":"'"$TEMPLATE_SYMLINK_REPO"'/.env.example"}}'
  printf '%s' "$payload" \
    | "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 2 ]; then
    ok "Read of the template-named symlink is blocked (parity with Bash gate)"
  else
    not_ok "Read of the template-named symlink is blocked (parity with Bash gate) (expected 2, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi

  # The prefix-template spelling added for reverse-extension layouts receives
  # the same symlink treatment as `.env.example` on both hook surfaces.
  payload='{"tool_name":"Bash","tool_input":{"command":"cat '"$TEMPLATE_SYMLINK_REPO"'/sample.env"}}'
  printf '%s' "$payload" \
    | "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 2 ]; then
    ok "Bash cat of sample.env symlink to a real env file is blocked"
  else
    not_ok "Bash cat of sample.env symlink to a real env file is blocked (expected 2, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi

  payload='{"tool_name":"Read","tool_input":{"file_path":"'"$TEMPLATE_SYMLINK_REPO"'/sample.env"}}'
  printf '%s' "$payload" \
    | "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 2 ]; then
    ok "Read of sample.env symlink to a real env file is blocked"
  else
    not_ok "Read of sample.env symlink to a real env file is blocked (expected 2, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi

  # #132 gap: a RELATIVE template token resolves with realpath against the cwd
  # the deny-path check runs in. If the host dispatches the hook from a different
  # directory than the command targets, resolving `.env.example` against the
  # process cwd finds nothing, the symlink check no-ops, and the bypass reopens.
  # The gate must scan in the event workdir. Drive a relative `cat .env.example`
  # with workdir=<repo> while the hook process cwd is deliberately elsewhere.
  payload='{"tool_name":"Bash","tool_input":{"command":"cat .env.example","workdir":"'"$TEMPLATE_SYMLINK_REPO"'"}}'
  ( cd / && printf '%s' "$payload" \
      | "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR" )
  status=$?
  if [ "$status" -eq 2 ]; then
    ok "Bash cat of a relative template symlink is blocked when workdir differs from cwd (#132)"
  else
    not_ok "Bash cat of a relative template symlink is blocked when workdir differs from cwd (#132) (expected 2, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi

  # Control: the same relative form in a workdir with a GENUINE regular-file
  # template must stay allowed — the workdir cd must not itself become a block.
  payload='{"tool_name":"Bash","tool_input":{"command":"cat .env.example","workdir":"'"$GENUINE_TEMPLATE_REPO"'"}}'
  ( cd / && printf '%s' "$payload" \
      | "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR" )
  status=$?
  if [ "$status" -eq 0 ]; then
    ok "Bash cat of a relative genuine template stays allowed across workdir cd"
  else
    not_ok "Bash cat of a relative genuine template stays allowed across workdir cd (expected 0, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi

  # A command can change cwd after the hook starts. Relative template tokens
  # must not be stripped when their eventual resolution base is ambiguous.
  payload=$(jq -nc --arg workdir "$TEMPLATE_SYMLINK_REPO" \
    '{tool_name:"Bash",tool_input:{command:"cd nested && cat template.env",workdir:$workdir}}')
  printf '%s' "$payload" \
    | "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 2 ]; then
    ok "Bash inline cwd change cannot hide a relative template symlink"
  else
    not_ok "Bash inline cwd change cannot hide a relative template symlink (expected 2, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi

  run_expect 0 "every cwd option form keeps a relative template symlink blocked" \
    sh "$ROOT/tests/cwd-option-template.sh"

  # Direct relative paths still resolve against the event workdir and remain
  # usable when they point to a genuine template.
  payload=$(jq -nc --arg workdir "$GENUINE_TEMPLATE_REPO" \
    '{tool_name:"Bash",tool_input:{command:"cat nested/template.env",workdir:$workdir}}')
  printf '%s' "$payload" \
    | "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 0 ]; then
    ok "Bash direct relative genuine template stays allowed"
  else
    not_ok "Bash direct relative genuine template stays allowed (expected 0, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi

  run_expect 0 "static source-module prose keeps executable inputs protected" \
    "$REAL_SH" "$ROOT/tests/source-module-prose.sh"

  # One cwd change to a static directory is resolvable: a relative exception
  # token must be safe from both the event workdir and that directory. Source
  # modules such as a settings `env.py` then stay usable after the common
  # `cd <repo> &&` / `git -C <repo>` prefixes, while a symlink behind the same
  # name is still caught, and ambiguous bases stay conservative.
  for env_cwd_case in \
    "2|$TEMPLATE_SYMLINK_REPO|cd ./nested && cat env.py|inline cd cannot hide a source-module symlink" \
    "2|$TEMPLATE_SYMLINK_REPO|git -C nested add env.py|git -C cannot hide a source-module symlink" \
    "2|$TMP_ROOT|cd $TEMPLATE_SYMLINK_REPO/nested && cat env.py|absolute cd cannot hide a source-module symlink" \
    "2|$TEMPLATE_SYMLINK_REPO|env -C nested cat env.py|env -C cannot hide a source-module symlink" \
    "2|$TEMPLATE_SYMLINK_REPO|cd hop/../other && cat env.py|logical cd through a symlink stays conservative" \
    "2|$TEMPLATE_SYMLINK_REPO|cd >cd.log ./nested && cat env.py|redirection before the cd operand stays conservative" \
    "2|$TEMPLATE_SYMLINK_REPO|git -C 2>/dev/null nested add env.py|redirection before the -C operand stays conservative" \
    "2|$GENUINE_TEMPLATE_REPO|export C'D'PATH=/tmp; cd nested && cat env.py|bare cd target stays conservative (CDPATH, cdable_vars)" \
    "2|$GENUINE_TEMPLATE_REPO|. ./switch.sh; cd ./nested && cat env.py|sourced script stays conservative" \
    "2|$GENUINE_TEMPLATE_REPO|command source ./switch.sh && cat nested/env.py|sourced script without cd stays conservative" \
    "2|$TEMPLATE_SYMLINK_REPO|eval \"cd nested && cat env.py >/dev/null\"|eval-quoted cd cannot hide a source-module symlink" \
    "2|$TEMPLATE_SYMLINK_REPO|bash -c \"cd nested && cat template.env\"|sh -c quoted cd cannot hide a template symlink" \
    "0|$TEMPLATE_SYMLINK_REPO|echo \"rename the env.py module later\"|prose naming a source module stays allowed" \
    "0|$GENUINE_TEMPLATE_REPO|cd ./nested && cat env.py|inline cd keeps a genuine source module readable" \
    "0|$TMP_ROOT|cd $GENUINE_TEMPLATE_REPO && git add pkg/app/settings/env.py|absolute cd keeps git add of a source module allowed" \
    "0|$TMP_ROOT|git -C $GENUINE_TEMPLATE_REPO add pkg/app/settings/env.py|git -C keeps git add of a source module allowed" \
    "0|$GENUINE_TEMPLATE_REPO|cd ./nested && cat template.env|inline cd keeps a genuine template readable" \
    "2|$GENUINE_TEMPLATE_REPO|cd \$DIR && cat env.py|dynamic cd target stays conservative" \
    "2|$GENUINE_TEMPLATE_REPO|cd ./nested && cd /tmp && cat env.py|two cwd changes stay conservative" \
    "2|$GENUINE_TEMPLATE_REPO|cd ~/nested && cat env.py|tilde cd target stays conservative" \
    "2|$GENUINE_TEMPLATE_REPO|cd nested && git add env.py .env.local|cd does not unblock a runtime dotenv"; do
    env_cwd_expect=${env_cwd_case%%|*}
    env_cwd_rest=${env_cwd_case#*|}
    env_cwd_workdir=${env_cwd_rest%%|*}
    env_cwd_rest=${env_cwd_rest#*|}
    env_cwd_command=${env_cwd_rest%%|*}
    expect_json_status "$env_cwd_expect" "Bash ${env_cwd_rest#*|}" \
      "$(jq -nc --arg workdir "$env_cwd_workdir" --arg command "$env_cwd_command" \
        '{tool_name:"Bash",tool_input:{command:$command,workdir:$workdir}}')" \
      hook-pre-tool
  done
else
  say "skipping #132 template-symlink test: filesystem does not support symlinks"
fi

# Control (must-fail as a block -> must stay ALLOWED): a genuine regular-file
# .env.example template is not a symlink to a secret and must keep working.
payload='{"tool_name":"Bash","tool_input":{"command":"cat '"$GENUINE_TEMPLATE_REPO"'/.env.example"}}'
printf '%s' "$payload" \
  | "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 0 ]; then
  ok "Bash cat of a genuine regular-file .env.example template stays allowed"
else
  not_ok "Bash cat of a genuine regular-file .env.example template stays allowed (expected 0, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

payload='{"tool_name":"Bash","tool_input":{"command":"cat '"$GENUINE_TEMPLATE_REPO"'/sample.env"}}'
printf '%s' "$payload" \
  | "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 0 ]; then
  ok "Bash cat of a genuine regular-file sample.env template stays allowed"
else
  not_ok "Bash cat of a genuine regular-file sample.env template stays allowed (expected 0, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

run_expect 0 "Action installer preserves status and cleans temporary downloads" \
  sh "$ROOT/tests/action-temp-cleanup.sh"

# action.yml shell-injection regression for AGENT_GUARD_PATHS.
INJECTION_CANARY="$TMP_ROOT/inject-canary"
rm -f "$INJECTION_CANARY"
AGENT_GUARD_PATHS=". && touch $INJECTION_CANARY" sh -c '
  set -u
  # If path splitting leaked into command execution, the canary would appear.
  set -- -- $AGENT_GUARD_PATHS
  for arg in "$@"; do
    : "$arg"
  done
' 2>/dev/null
if [ -e "$INJECTION_CANARY" ]; then
  not_ok "action.yml env-var paths pattern still allows shell injection (canary fired)"
else
  ok "action.yml env-var paths pattern resists shell injection"
fi
rm -f "$INJECTION_CANARY"

# --- CLI dispatch ----------------------------------------------------------

run_expect 0 "version subcommand prints program/version" \
  "$AG_CLI" version
case "$(cat "$OUT")" in
  agent-guard*) ok "version output starts with program name" ;;
  *) not_ok "version output unexpected: $(cat "$OUT")" ;;
esac

run_expect 0 "help subcommand exits 0" "$AG_CLI" help
run_expect 0 "no args exits 0 with usage on stderr" "$AG_CLI"
run_expect 2 "unknown subcommand exits 2" "$AG_CLI" not-a-command
if "$AG_CLI" help 2>&1 | grep -q 'smoke-test'; then
  ok "help lists smoke-test"
else
  not_ok "help lists smoke-test"
fi
if "$AG_CLI" help 2>&1 | grep -q 'pii-filter'; then
  ok "help lists pii-filter"
else
  not_ok "help lists pii-filter"
fi

run_expect 0 "check passes when deps and configs exist" "$AG_CLI" check

OLD_GITLEAKS="$TESTTMP/gitleaks-old"
cat >"$OLD_GITLEAKS" <<'STUB'
#!/usr/bin/env sh
case "${1:-}" in
  version) printf '%s\n' 'gitleaks version 7.6.1' ;;
  *) exit 2 ;;
esac
STUB
chmod +x "$OLD_GITLEAKS"
run_expect 2 "check rejects an incompatible gitleaks version" \
  env AGENT_GUARD_GITLEAKS_BIN="$OLD_GITLEAKS" \
  "$AG_CLI" check
if grep -q 'required >= 8.30.0' "$ERR"; then
  ok "incompatible gitleaks error reports the required version"
else
  not_ok "incompatible gitleaks error reports the required version"
  sed 's/^/  stderr: /' "$ERR"
fi

# --- pii-filter -----------------------------------------------------------

PII_SAMPLE='Contact jane@example.com at +1 (415) 555-0199, card 4111 1111 1111 1111, ssn 123-45-6789, ip 203.0.113.42.'
PII_EXPECTED='Contact [PII:EMAIL] at [PII:PHONE], card [PII:CREDIT_CARD], ssn [PII:SSN], ip [PII:IP_ADDRESS].'
printf '%s\n' "$PII_SAMPLE" | "$AG_CLI" pii-filter \
  >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 0 ] && [ "$(cat "$OUT")" = "$PII_EXPECTED" ]; then
  ok "pii-filter regex provider masks common PII"
else
  not_ok "pii-filter regex provider masks common PII (status $status)"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi

PII_CLEAN='No identifiers in this line.'
printf '%s\n' "$PII_CLEAN" | "$AG_CLI" pii-filter \
  >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 0 ] && [ "$(cat "$OUT")" = "$PII_CLEAN" ]; then
  ok "pii-filter leaves clean text unchanged"
else
  not_ok "pii-filter leaves clean text unchanged (status $status)"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi

printf '%s' "$PII_CLEAN" | "$AG_CLI" pii-filter \
  >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 0 ] && [ "$(cat "$OUT")" = "$PII_CLEAN" ]; then
  ok "pii-filter preserves clean text without trailing newline"
else
  not_ok "pii-filter preserves clean text without trailing newline (status $status)"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi

printf '%s' 'Email jane@example.com' | "$AG_CLI" pii-filter \
  >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 0 ] && [ "$(cat "$OUT")" = 'Email [PII:EMAIL]' ]; then
  ok "pii-filter preserves masked text without trailing newline"
else
  not_ok "pii-filter preserves masked text without trailing newline (status $status)"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi

run_expect 0 "pii-filter --check passes for default regex provider" \
  "$AG_CLI" pii-filter --check

run_expect 0 "pii-filter --check passes for explicit regex provider" \
  env AGENT_GUARD_PII_PROVIDER=regex "$AG_CLI" pii-filter --check

printf '%s' 'Customer jane@example.com' \
  | AGENT_GUARD_PII_PROVIDER=bogus "$AG_CLI" pii-filter \
  >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "pii-filter rejects unknown providers"
else
  not_ok "pii-filter rejects unknown providers (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

if grep -q 'expected regex, http, or pleno' "$ERR"; then
  ok "pii-filter provider error lists the accepted values"
else
  not_ok "pii-filter provider error lists the accepted values"
  sed 's/^/  stderr: /' "$ERR"
fi

if [ ! -s "$OUT" ]; then
  ok "pii-filter provider rejection does not fall through to pass-through output"
else
  not_ok "pii-filter provider rejection does not fall through to pass-through output"
  sed 's/^/  stdout: /' "$OUT"
fi

# `die` inside $( ) only exits the subshell, so a rejected provider
# used to be reported three times — twice named and once with an empty name.
count=$(grep -c 'unsupported provider' "$ERR")
if [ "$count" -eq 1 ]; then
  ok "pii-filter reports a rejected provider exactly once"
else
  not_ok "pii-filter reports a rejected provider exactly once (got $count)"
  sed 's/^/  stderr: /' "$ERR"
fi

AGENT_GUARD_PII_PROVIDER=unsupported "$AG_CLI" pii-filter --check \
  >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ] && grep -q 'unsupported provider: unsupported' "$ERR"; then
  ok "pii-filter --check rejects unknown providers"
else
  not_ok "pii-filter --check rejects unknown providers (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

if "$AG_CLI" pii-filter --help 2>&1 | grep -q 'AGENT_GUARD_PII_PROVIDER=regex|http|pleno'; then
  ok "pii-filter help lists the accepted values"
else
  not_ok "pii-filter help lists the accepted values"
fi

if "$AG_CLI" pii-filter --help 2>&1 | grep -q 'experimental bring-your-own-endpoint'; then
  ok "pii-filter help marks the http adapter experimental"
else
  not_ok "pii-filter help marks the http adapter experimental"
fi

PII_MOCK_CURL_DIR="$TMP_ROOT/pii-curl-bin"
PII_REQUEST_FILE="$TMP_ROOT/pii-request.json"
PII_URL_FILE="$TMP_ROOT/pii-url.txt"
PII_TIMEOUT_FILE="$TMP_ROOT/pii-timeout.txt"
mkdir -p "$PII_MOCK_CURL_DIR"
cat > "$PII_MOCK_CURL_DIR/curl" <<'EOSH'
#!/usr/bin/env sh
last=
for arg do
  last=$arg
done
if [ -n "${PII_MOCK_CURL_URL:-}" ]; then
  printf '%s\n' "$last" >"$PII_MOCK_CURL_URL"
fi
while [ "$#" -gt 0 ]; do
  case "$1" in
    --max-time)
      shift
      if [ -n "${PII_MOCK_CURL_TIMEOUT:-}" ]; then
        printf '%s\n' "${1:-}" >"$PII_MOCK_CURL_TIMEOUT"
      fi
      ;;
    -d|--data|--data-raw|--data-binary)
      shift
      if [ "${1:-}" = "@-" ]; then
        cat >"$PII_MOCK_CURL_REQUEST"
      fi
      ;;
  esac
  [ "$#" -gt 0 ] || break
  shift
done
case "${PII_MOCK_CURL_MODE:-ok}" in
  ok) printf '%s\n' '{"redacted_text":"masked by endpoint"}' ;;
  data) printf '%s\n' '{"data":{"redacted_text":"masked by nested endpoint"}}' ;;
  pleno) printf '%s\n' '{"text":"masked by pleno","items":["replace"]}' ;;
  empty) printf '%s\n' '{"text":""}' ;;
  empty-response) : ;;
  multi) printf '%s\n' '{"text":"first"}' '{"text":"second"}' ;;
  valid-bad-json) printf '%s\n' '{"text":"first"}' 'not json' ;;
  wrong-type) printf '%s\n' '[]' ;;
  exact) printf '%s\n' '{"text":"exact"}' ;;
  exact-newline) printf '%s\n' '{"text":"exact\n"}' ;;
  bad-json) printf '%s\n' 'not json' ;;
  bad-response) printf '%s\n' '{"unexpected":"value"}' ;;
  fail) printf '%s\n' 'synthetic curl failure' >&2; exit 7 ;;
  leak-fail) printf '%s\n' 'remote error contains SYNTHETIC_REMOTE_QA_SENTINEL' >&2; exit 22 ;;
  timeout) printf '%s\n' 'synthetic timeout' >&2; exit 28 ;;
esac
EOSH
chmod +x "$PII_MOCK_CURL_DIR/curl"

# Unknown providers must not reach the endpoint adapter even when a URL and a
# working curl are present.
rm -f "$PII_URL_FILE"
printf '%s' 'x' \
  | PATH="$PII_MOCK_CURL_DIR:$PATH" \
    AGENT_GUARD_PII_PROVIDER=unsupported \
    AGENT_GUARD_PII_REDACT_URL='http://127.0.0.1:8080/api/redact' \
    PII_MOCK_CURL_URL="$PII_URL_FILE" \
    "$AG_CLI" pii-filter \
    >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ] && [ ! -s "$OUT" ] && [ ! -e "$PII_URL_FILE" ]; then
  ok "pii-filter unknown provider does not reach the endpoint adapter"
else
  not_ok "pii-filter unknown provider does not reach the endpoint adapter (expected 2, got $status)"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi

PII_FAIL_JQ_DIR="$TMP_ROOT/pii-fail-jq-bin"
mkdir -p "$PII_FAIL_JQ_DIR"
cat >"$PII_FAIL_JQ_DIR/jq" <<'EOSH'
#!/usr/bin/env sh
if [ "${1:-}" = "-Rs" ]; then
  exit 17
fi
exec "$PII_REAL_JQ" "$@"
EOSH
chmod +x "$PII_FAIL_JQ_DIR/jq"
rm -f "$PII_URL_FILE"
printf '%s' 'x' \
  | PATH="$PII_FAIL_JQ_DIR:$PII_MOCK_CURL_DIR:$PATH" \
    PII_REAL_JQ="$REAL_JQ" \
    PII_MOCK_CURL_URL="$PII_URL_FILE" \
    AGENT_GUARD_PII_PROVIDER=http \
    AGENT_GUARD_PII_REDACT_URL='http://127.0.0.1:8080/api/redact' \
    "$AG_CLI" pii-filter \
    >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ] \
  && grep -q 'request serialization failed' "$ERR" \
  && [ ! -e "$PII_URL_FILE" ]; then
  ok "pii-filter endpoint provider fails closed before curl when request serialization fails"
else
  not_ok "pii-filter endpoint provider fails closed before curl when request serialization fails (expected 2, got $status)"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi

printf '%s' 'endpoint text jane@example.com' \
  | PATH="$PII_MOCK_CURL_DIR:$PATH" \
    AGENT_GUARD_PII_PROVIDER=http \
    AGENT_GUARD_PII_REDACT_URL='http://127.0.0.1:8080/api/redact' \
    PII_MOCK_CURL_REQUEST="$PII_REQUEST_FILE" \
    PII_MOCK_CURL_URL="$PII_URL_FILE" \
    "$AG_CLI" pii-filter \
    >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 0 ] && [ "$(cat "$OUT")" = "masked by endpoint" ]; then
  ok "pii-filter experimental http adapter uses endpoint response"
else
  not_ok "pii-filter experimental http adapter uses endpoint response (status $status)"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi
if jq -e '.text == "endpoint text jane@example.com"' "$PII_REQUEST_FILE" >/dev/null 2>&1; then
  ok "pii-filter endpoint adapter sends text JSON payload"
else
  not_ok "pii-filter endpoint adapter sends text JSON payload"
  sed 's/^/  request: /' "$PII_REQUEST_FILE"
fi
if [ "$(cat "$PII_URL_FILE")" = "http://127.0.0.1:8080/api/redact" ]; then
  ok "pii-filter endpoint adapter uses AGENT_GUARD_PII_REDACT_URL"
else
  not_ok "pii-filter endpoint adapter uses AGENT_GUARD_PII_REDACT_URL"
fi

rm -f "$PII_REQUEST_FILE" "$PII_TIMEOUT_FILE"
printf '%s' 'Contact Alice at alice@example.com' \
  | PATH="$PII_MOCK_CURL_DIR:$PATH" \
    AGENT_GUARD_PII_PROVIDER=pleno \
    AGENT_GUARD_PII_REDACT_URL='http://127.0.0.1:8080/api/redact' \
    PII_MOCK_CURL_REQUEST="$PII_REQUEST_FILE" \
    PII_MOCK_CURL_TIMEOUT="$PII_TIMEOUT_FILE" \
    PII_MOCK_CURL_MODE=pleno \
    "$AG_CLI" pii-filter \
    >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 0 ] && [ "$(cat "$OUT")" = 'masked by pleno' ]; then
  ok "pii-filter pleno provider uses the verified text response"
else
  not_ok "pii-filter pleno provider uses the verified text response (status $status)"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi
if jq -e \
  '.text == "Contact Alice at alice@example.com" and .language == "en" and (keys | sort) == ["language", "text"]' \
  "$PII_REQUEST_FILE" >/dev/null 2>&1; then
  ok "pii-filter pleno provider sends text and explicit default language"
else
  not_ok "pii-filter pleno provider sends the verified request shape"
  sed 's/^/  request: /' "$PII_REQUEST_FILE"
fi
if [ "$(cat "$PII_TIMEOUT_FILE")" = '30' ]; then
  ok "pii-filter endpoint adapter applies a bounded default timeout"
else
  not_ok "pii-filter endpoint adapter applies a bounded default timeout"
fi

printf '%s' '山田太郎のメールはtaro@example.jpです' \
  | PATH="$PII_MOCK_CURL_DIR:$PATH" \
    AGENT_GUARD_PII_PROVIDER=pleno \
    AGENT_GUARD_PII_LANGUAGE=ja \
    AGENT_GUARD_PII_REDACT_URL='http://127.0.0.1:8080/api/redact' \
    PII_MOCK_CURL_REQUEST="$PII_REQUEST_FILE" \
    PII_MOCK_CURL_MODE=pleno \
    "$AG_CLI" pii-filter \
    >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 0 ] && jq -e '.language == "ja"' "$PII_REQUEST_FILE" >/dev/null 2>&1; then
  ok "pii-filter pleno provider accepts explicit Japanese language"
else
  not_ok "pii-filter pleno provider accepts explicit Japanese language (status $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

rm -f "$PII_URL_FILE"
printf '%s' 'x' \
  | PATH="$PII_MOCK_CURL_DIR:$PATH" \
    AGENT_GUARD_PII_PROVIDER=pleno \
    AGENT_GUARD_PII_LANGUAGE=ko \
    AGENT_GUARD_PII_REDACT_URL='http://127.0.0.1:8080/api/redact' \
    PII_MOCK_CURL_URL="$PII_URL_FILE" \
    "$AG_CLI" pii-filter \
    >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ] && [ ! -s "$OUT" ] && [ ! -e "$PII_URL_FILE" ]; then
  ok "pii-filter pleno provider rejects invalid language before network access"
else
  not_ok "pii-filter pleno provider rejects invalid language before network access (expected 2, got $status)"
fi

printf '%s' 'x' \
  | PATH="$PII_MOCK_CURL_DIR:$PATH" \
    AGENT_GUARD_PII_PROVIDER=pleno \
    AGENT_GUARD_PII_REDACT_URL='http://127.0.0.1:8080/api/redact' \
    PII_MOCK_CURL_MODE=empty \
    "$AG_CLI" pii-filter \
    >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 0 ] && [ "$(cat "$OUT")" = '' ]; then
  ok "pii-filter pleno provider accepts an empty string response"
else
  not_ok "pii-filter pleno provider accepts an empty string response (status $status)"
fi

printf '%s' 'x' \
  | PATH="$PII_MOCK_CURL_DIR:$PATH" \
    AGENT_GUARD_PII_PROVIDER=pleno \
    AGENT_GUARD_PII_REDACT_URL='http://127.0.0.1:8080/api/redact' \
    PII_MOCK_CURL_MODE=ok \
    "$AG_CLI" pii-filter \
    >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ] && [ ! -s "$OUT" ]; then
  ok "pii-filter pleno provider rejects generic http response aliases"
else
  not_ok "pii-filter pleno provider rejects generic http response aliases (expected 2, got $status)"
fi

printf '%s' 'x' \
  | PATH="$PII_MOCK_CURL_DIR:$PATH" \
    AGENT_GUARD_PII_PROVIDER=pleno \
    AGENT_GUARD_PII_REDACT_URL='http://127.0.0.1:8080/api/redact' \
    PII_MOCK_CURL_MODE=bad-json \
    "$AG_CLI" pii-filter \
    >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ] && [ ! -s "$OUT" ]; then
  ok "pii-filter pleno provider fails closed on malformed JSON"
else
  not_ok "pii-filter pleno provider fails closed on malformed JSON (expected 2, got $status)"
fi

for provider in http pleno; do
  for mode in empty-response multi valid-bad-json wrong-type; do
    printf '%s' 'x' \
      | PATH="$PII_MOCK_CURL_DIR:$PATH" \
        AGENT_GUARD_PII_PROVIDER="$provider" \
        AGENT_GUARD_PII_REDACT_URL='http://127.0.0.1:8080/api/redact' \
        PII_MOCK_CURL_MODE="$mode" \
        "$AG_CLI" pii-filter \
        >"$OUT" 2>"$ERR"
    status=$?
    if [ "$status" -eq 2 ] && [ ! -s "$OUT" ]; then
      ok "pii-filter $provider provider fails closed without partial output on $mode response"
    else
      not_ok "pii-filter $provider provider fails closed without partial output on $mode response (expected 2, got $status)"
      sed 's/^/  stdout: /' "$OUT"
      sed 's/^/  stderr: /' "$ERR"
    fi
  done
done

printf '%s' 'x' \
  | PATH="$PII_MOCK_CURL_DIR:$PATH" \
    AGENT_GUARD_PII_PROVIDER=http \
    AGENT_GUARD_PII_REDACT_URL='http://127.0.0.1:8080/api/redact' \
    PII_MOCK_CURL_MODE=empty \
    "$AG_CLI" pii-filter \
    >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 0 ] && [ "$(cat "$OUT")" = '' ]; then
  ok "pii-filter http provider accepts an empty string response"
else
  not_ok "pii-filter http provider accepts an empty string response (status $status)"
fi

PII_EXACT_FILE="$TMP_ROOT/pii-exact.txt"
for provider in http pleno; do
  for mode in exact exact-newline; do
    if [ "$mode" = exact ]; then
      printf '%s' 'exact' >"$PII_EXACT_FILE"
    else
      printf 'exact\n' >"$PII_EXACT_FILE"
    fi
    printf '%s' 'x' \
      | PATH="$PII_MOCK_CURL_DIR:$PATH" \
        AGENT_GUARD_PII_PROVIDER="$provider" \
        AGENT_GUARD_PII_REDACT_URL='http://127.0.0.1:8080/api/redact' \
        PII_MOCK_CURL_MODE="$mode" \
        "$AG_CLI" pii-filter \
        >"$OUT" 2>"$ERR"
    status=$?
    if [ "$status" -eq 0 ] && cmp -s "$OUT" "$PII_EXACT_FILE"; then
      ok "pii-filter $provider provider preserves exact response bytes for $mode text"
    else
      not_ok "pii-filter $provider provider preserves exact response bytes for $mode text (status $status)"
    fi
  done
done

PATH="$PII_MOCK_CURL_DIR:$PATH" \
  AGENT_GUARD_PII_PROVIDER=pleno \
  AGENT_GUARD_PII_REDACT_URL='http://127.0.0.1:8080/api/redact' \
  PII_MOCK_CURL_MODE=pleno \
  "$AG_CLI" pii-filter --check \
  >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 0 ]; then
  ok "pii-filter pleno provider passes endpoint check"
else
  not_ok "pii-filter pleno provider passes endpoint check (expected 0, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

printf '%s' '{"tool_name":"Write","tool_input":{"file_path":"note.txt","content":"Contact Alice"}}' \
  | PATH="$PII_MOCK_CURL_DIR:$PATH" \
    AGENT_GUARD_PII_HOOK_MODE=block \
    AGENT_GUARD_PII_PROVIDER=pleno \
    AGENT_GUARD_PII_TIMEOUT_SECONDS=30 \
    AGENT_GUARD_PII_REDACT_URL='http://127.0.0.1:8080/api/redact' \
    PII_MOCK_CURL_TIMEOUT="$PII_TIMEOUT_FILE" \
    PII_MOCK_CURL_MODE=pleno \
    "$AG_CLI" hook-pre-tool \
    >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ] && grep -q 'blocked PII' "$ERR"; then
  ok "PII hook block mode uses the pleno provider"
else
  not_ok "PII hook block mode uses the pleno provider (expected 2, got $status)"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi
if [ "$(cat "$PII_TIMEOUT_FILE")" = 5 ]; then
  ok "PII hook endpoint request is capped below the host timeout"
else
  not_ok "PII hook endpoint request is capped below the host timeout"
fi

printf '%s' 'x' \
  | PATH="$PII_MOCK_CURL_DIR:$PATH" \
    AGENT_GUARD_PII_PROVIDER=pleno \
    AGENT_GUARD_PII_TIMEOUT_SECONDS=1 \
    AGENT_GUARD_PII_REDACT_URL='http://127.0.0.1:8080/api/redact' \
    PII_MOCK_CURL_MODE=timeout \
    "$AG_CLI" pii-filter \
    >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ] && [ ! -s "$OUT" ]; then
  ok "pii-filter pleno provider fails closed on timeout"
else
  not_ok "pii-filter pleno provider fails closed on timeout (expected 2, got $status)"
fi

printf '%s' 'x' \
  | PATH="$PII_MOCK_CURL_DIR:$PATH" \
    AGENT_GUARD_PII_PROVIDER=pleno \
    AGENT_GUARD_PII_REDACT_URL='http://127.0.0.1:8080/api/redact' \
    PII_MOCK_CURL_MODE=fail \
    "$AG_CLI" pii-filter \
    >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ] && [ ! -s "$OUT" ]; then
  ok "pii-filter pleno provider fails closed on HTTP failure"
else
  not_ok "pii-filter pleno provider fails closed on HTTP failure (expected 2, got $status)"
fi

printf '%s' 'x' \
  | PATH="$PII_MOCK_CURL_DIR:$PATH" \
    AGENT_GUARD_PII_PROVIDER=pleno \
    AGENT_GUARD_PII_REDACT_URL='https://user:SYNTHETIC_URL_QA_SENTINEL@example.invalid/api/redact?key=SYNTHETIC_URL_QA_SENTINEL' \
    PII_MOCK_CURL_MODE=leak-fail \
    "$AG_CLI" pii-filter \
    >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ] \
  && [ ! -s "$OUT" ] \
  && grep -q 'pleno provider request failed' "$ERR" \
  && ! grep -q 'SYNTHETIC_.*_QA_SENTINEL' "$ERR"; then
  ok "pii-filter endpoint failure hides URL credentials and remote stderr"
else
  not_ok "pii-filter endpoint failure hides URL credentials and remote stderr (expected 2, got $status)"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi

printf '%s' 'x' \
  | env -u AGENT_GUARD_PII_REDACT_URL AGENT_GUARD_PII_PROVIDER=pleno \
    "$AG_CLI" pii-filter \
    >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ] && [ ! -s "$OUT" ]; then
  ok "pii-filter pleno provider fails closed when URL is missing"
else
  not_ok "pii-filter pleno provider fails closed when URL is missing (expected 2, got $status)"
fi

rm -f "$PII_URL_FILE"
printf '%s' 'x' \
  | PATH="$PII_MOCK_CURL_DIR:$PATH" \
    AGENT_GUARD_PII_PROVIDER=pleno \
    AGENT_GUARD_PII_TIMEOUT_SECONDS=0 \
    AGENT_GUARD_PII_REDACT_URL='http://127.0.0.1:8080/api/redact' \
    PII_MOCK_CURL_URL="$PII_URL_FILE" \
    "$AG_CLI" pii-filter \
    >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ] && [ ! -s "$OUT" ] && [ ! -e "$PII_URL_FILE" ]; then
  ok "pii-filter pleno provider rejects invalid timeout before network access"
else
  not_ok "pii-filter pleno provider rejects invalid timeout before network access (expected 2, got $status)"
fi

PATH="$PII_MOCK_CURL_DIR:$PATH" \
  AGENT_GUARD_PII_PROVIDER=http \
  AGENT_GUARD_PII_REDACT_URL='http://127.0.0.1:8080/api/redact' \
  PII_MOCK_CURL_REQUEST="$PII_REQUEST_FILE" \
  PII_MOCK_CURL_MODE=data \
  "$AG_CLI" pii-filter --check \
  >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 0 ]; then
  ok "pii-filter experimental http adapter passes endpoint check"
else
  not_ok "pii-filter experimental http adapter passes endpoint check (expected 0, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

printf '%s' 'x' \
  | env -u AGENT_GUARD_PII_REDACT_URL AGENT_GUARD_PII_PROVIDER=http \
    "$AG_CLI" pii-filter \
    >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "pii-filter endpoint provider fails closed when URL is missing"
else
  not_ok "pii-filter endpoint provider fails closed when URL is missing (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

printf '%s' 'x' \
  | PATH="$PII_MOCK_CURL_DIR:$PATH" \
    AGENT_GUARD_PII_PROVIDER=http \
    AGENT_GUARD_PII_REDACT_URL='http://127.0.0.1:8080/api/redact' \
    PII_MOCK_CURL_REQUEST="$PII_REQUEST_FILE" \
    PII_MOCK_CURL_MODE=fail \
    "$AG_CLI" pii-filter \
    >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "pii-filter endpoint provider fails closed on HTTP failure"
else
  not_ok "pii-filter endpoint provider fails closed on HTTP failure (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

printf '%s' 'x' \
  | PATH="$PII_MOCK_CURL_DIR:$PATH" \
    AGENT_GUARD_PII_PROVIDER=http \
    AGENT_GUARD_PII_REDACT_URL='http://127.0.0.1:8080/api/redact' \
    PII_MOCK_CURL_REQUEST="$PII_REQUEST_FILE" \
    PII_MOCK_CURL_MODE=bad-response \
    "$AG_CLI" pii-filter \
    >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "pii-filter endpoint provider fails closed on bad response shape"
else
  not_ok "pii-filter endpoint provider fails closed on bad response shape (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

NO_CURL_BIN="$TMP_ROOT/no-curl-bin"
mkdir -p "$NO_CURL_BIN"
ln -s "$REAL_SH" "$NO_CURL_BIN/sh"
ln -s "$REAL_DIRNAME" "$NO_CURL_BIN/dirname"
ln -s "$REAL_PWD" "$NO_CURL_BIN/pwd"
ln -s "$REAL_JQ" "$NO_CURL_BIN/jq"
PATH="$NO_CURL_BIN" \
  AGENT_GUARD_PII_PROVIDER=http \
  AGENT_GUARD_PII_REDACT_URL='http://127.0.0.1:8080/api/redact' \
  "$AG_CLI" pii-filter --check \
  >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "pii-filter endpoint provider fails closed when curl is missing"
else
  not_ok "pii-filter endpoint provider fails closed when curl is missing (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

if [ -n "$REAL_CURL" ]; then
  NO_JQ_BIN="$TMP_ROOT/no-jq-bin"
  mkdir -p "$NO_JQ_BIN"
  ln -s "$REAL_SH" "$NO_JQ_BIN/sh"
  ln -s "$REAL_DIRNAME" "$NO_JQ_BIN/dirname"
  ln -s "$REAL_PWD" "$NO_JQ_BIN/pwd"
  ln -s "$REAL_CURL" "$NO_JQ_BIN/curl"
  PATH="$NO_JQ_BIN" \
    AGENT_GUARD_PII_PROVIDER=http \
    AGENT_GUARD_PII_REDACT_URL='http://127.0.0.1:8080/api/redact' \
    "$AG_CLI" pii-filter --check \
    >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 2 ]; then
    ok "pii-filter endpoint provider fails closed when jq is missing"
  else
    not_ok "pii-filter endpoint provider fails closed when jq is missing (expected 2, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi
else
  say "real curl not available; skipped missing-jq endpoint dependency test"
fi

# --- setup -----------------------------------------------------------------

run_expect 0 "setup --help exits 0" "$AG_CLI" setup --help
run_expect 2 "setup unknown flag exits 2" "$AG_CLI" setup --bogus
run_expect 0 "setup with all deps present exits 0" "$AG_CLI" setup

# --- doctor reports release staleness --------------------------------------

RELEASE_BIN="$TMP_ROOT/release-bin"
mkdir -p "$RELEASE_BIN"
RELEASE_CURL_LOG="$TMP_ROOT/release-curl.log"
cat >"$RELEASE_BIN/curl" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$MOCK_RELEASE_LOG"
printf '%s' "$MOCK_RELEASE_URL"
exit "${MOCK_RELEASE_STATUS:-0}"
EOF
chmod +x "$RELEASE_BIN/curl"
export MOCK_RELEASE_LOG="$RELEASE_CURL_LOG"
INSTALLED_VERSION=$("$AG_CLI" version | awk 'NR == 1 { print $2 }')
NEWER_VERSION=$(printf '%s\n' "$INSTALLED_VERSION" | awk -F. '{ printf "%s.%s.%s", $1, $2, $3 + 1 }')
RELEASE_TAG_URL='https://github.com/94soon/agent-guard/releases/tag/v'

run_release_doctor() {
  : >"$RELEASE_CURL_LOG"
  MOCK_RELEASE_URL=$1 MOCK_RELEASE_STATUS=${2:-0} AGENT_GUARD_RELEASE_CHECK=${3:-on} \
    PATH="$RELEASE_BIN:$PATH" "$AG_CLI" doctor >"$OUT" 2>"$ERR"
}

AGENT_GUARD_RELEASE_CHECK=off "$AG_CLI" doctor >"$OUT" 2>"$ERR"
doctor_baseline_status=$?

run_release_doctor "$RELEASE_TAG_URL$NEWER_VERSION"
status=$?
if [ "$status" -eq "$doctor_baseline_status" ] \
   && grep -Fxq "agent-guard: release: $INSTALLED_VERSION installed; $NEWER_VERSION is available" "$ERR"; then
  ok "doctor reports a newer release without changing its exit status"
else
  not_ok "doctor reports a newer release without changing its exit status (status $status vs $doctor_baseline_status)"
  sed 's/^/  stderr: /' "$ERR"
fi

run_release_doctor "$RELEASE_TAG_URL$INSTALLED_VERSION"
if grep -Fxq "agent-guard: release: $INSTALLED_VERSION installed; latest release is $INSTALLED_VERSION" "$ERR" \
   && grep -q -- '--max-time 5' "$RELEASE_CURL_LOG"; then
  ok "doctor reports the latest release when it matches the installed version, with a bounded lookup"
else
  not_ok "doctor reports the latest release when it matches the installed version, with a bounded lookup"
  sed 's/^/  stderr: /' "$ERR"
  sed 's/^/  curl: /' "$RELEASE_CURL_LOG"
fi

# A dev build ahead of the published release must not be called "latest".
run_release_doctor "${RELEASE_TAG_URL}0.0.1"
if grep -Fxq "agent-guard: release: $INSTALLED_VERSION installed; latest release is 0.0.1" "$ERR" \
   && ! grep -Fq 'is available' "$ERR"; then
  ok "doctor prints an older published release verbatim instead of claiming latest"
else
  not_ok "doctor prints an older published release verbatim instead of claiming latest"
  sed 's/^/  stderr: /' "$ERR"
fi

NO_CURL_BIN="$TMP_ROOT/no-curl-bin"
mkdir -p "$NO_CURL_BIN"
# Same PATH minus curl for both runs, so the status comparison isolates the
# release lookup from whatever else do_setup finds on PATH.
for tool in sh awk grep sed jq mktemp rm cat dirname pwd printf uname tr head wc ls mkdir chmod cp mv ln readlink date od git; do
  real=$(command -v "$tool" 2>/dev/null) && ln -sf "$real" "$NO_CURL_BIN/$tool"
done
for mock in "$MOCK_BIN"/*; do
  [ -e "$mock" ] && [ "${mock##*/}" != curl ] && ln -sf "$mock" "$NO_CURL_BIN/${mock##*/}"
done
AGENT_GUARD_RELEASE_CHECK=off PATH="$NO_CURL_BIN" "$AG_CLI" doctor >"$OUT" 2>"$ERR"
no_curl_baseline_status=$?
AGENT_GUARD_RELEASE_CHECK=on PATH="$NO_CURL_BIN" "$AG_CLI" doctor >"$OUT" 2>"$ERR"
status=$?
if ! PATH="$NO_CURL_BIN" command -v curl >/dev/null 2>&1 \
   && [ "$status" -eq "$no_curl_baseline_status" ] \
   && grep -Fq "installed; latest unknown" "$ERR"; then
  ok "doctor reports latest unknown when curl is absent from PATH"
else
  not_ok "doctor reports latest unknown when curl is absent from PATH (status $status vs $no_curl_baseline_status)"
  sed 's/^/  stderr: /' "$ERR"
fi

run_release_doctor '' 1
status=$?
if [ "$status" -eq "$doctor_baseline_status" ] \
   && grep -Fxq "agent-guard: release: $INSTALLED_VERSION installed; latest unknown (release lookup unavailable or AGENT_GUARD_RELEASE_CHECK=off)" "$ERR"; then
  ok "doctor reports latest unknown when the release lookup fails"
else
  not_ok "doctor reports latest unknown when the release lookup fails (status $status vs $doctor_baseline_status)"
  sed 's/^/  stderr: /' "$ERR"
fi

for bad_url in 'https://evil.example/releases/tag/v9.9.9' \
               "${RELEASE_TAG_URL}1.2.3.4" \
               "${RELEASE_TAG_URL}9.9.9/../../evil" \
               "${RELEASE_TAG_URL}9.9.9/extra" \
               "${RELEASE_TAG_URL}9.9.9 " \
               'https://github.com/94soon/agent-guard/releases/tag/9.9.9'; do
  run_release_doctor "$bad_url"
  if grep -Fq 'installed; latest unknown' "$ERR" \
     && ! grep -Fq "$bad_url" "$ERR" && ! grep -Fq 'is available' "$ERR"; then
    ok "doctor rejects unexpected redirect target and never echoes it"
  else
    not_ok "doctor rejects unexpected redirect target and never echoes it ($bad_url)"
    sed 's/^/  stderr: /' "$ERR"
  fi
done

run_release_doctor "$RELEASE_TAG_URL$NEWER_VERSION" 0 off
if [ ! -s "$RELEASE_CURL_LOG" ] \
   && grep -Fq 'installed; latest unknown' "$ERR"; then
  ok "AGENT_GUARD_RELEASE_CHECK=off skips the release lookup entirely"
else
  not_ok "AGENT_GUARD_RELEASE_CHECK=off skips the release lookup entirely"
  sed 's/^/  curl: /' "$RELEASE_CURL_LOG"
fi

run_release_doctor "$RELEASE_TAG_URL$NEWER_VERSION"
if grep -q -- '-fsSI' "$RELEASE_CURL_LOG" && grep -q 'releases/latest' "$RELEASE_CURL_LOG" \
   && [ "$(wc -l <"$RELEASE_CURL_LOG" | tr -d ' ')" -eq 1 ]; then
  ok "doctor performs exactly one HEAD lookup against releases/latest"
else
  not_ok "doctor performs exactly one HEAD lookup against releases/latest"
  sed 's/^/  curl: /' "$RELEASE_CURL_LOG"
fi

# --- scan-path -------------------------------------------------------------

CLEAN_DIR="$TMP_ROOT/clean-dir"
mkdir -p "$CLEAN_DIR"
printf '%s\n' "ok content" > "$CLEAN_DIR/safe.txt"
run_expect 0 "scan-path is clean for benign directory" \
  "$AG_CLI" scan-path "$CLEAN_DIR"

DIRTY_DIR="$TMP_ROOT/dirty-dir"
mkdir -p "$DIRTY_DIR"
printf '%s\n' "AGENT_GUARD_TEST_SECRET" > "$DIRTY_DIR/leak.txt"
run_expect 1 "scan-path detects secret via mock gitleaks" \
  "$AG_CLI" scan-path "$DIRTY_DIR"

run_expect 1 "scan-path with multiple paths returns 1 if any has a leak" \
  "$AG_CLI" scan-path "$CLEAN_DIR" "$DIRTY_DIR"

run_expect 0 "scan-path accepts -- arg terminator before paths" \
  "$AG_CLI" scan-path -- "$CLEAN_DIR"

run_expect 2 "scan-path dies when given a missing path" \
  "$AG_CLI" scan-path "$TMP_ROOT/does-not-exist"

run_expect 2 "scan-path dies with no paths" "$AG_CLI" scan-path

# --- hook_pre_tool routing & passthroughs ---------------------------------

expect_json_status 0 "empty stdin to hook-pre-tool is allowed" "" hook-pre-tool
expect_json_status 0 "unknown tool name passes through hook-pre-tool" \
  '{"tool_name":"FutureTool","tool_input":{"x":1}}' \
  hook-pre-tool

expect_json_status 0 "Read on benign path passes" \
  '{"tool_name":"Read","tool_input":{"file_path":"src/app.ts"}}' \
  hook-pre-tool

expect_json_status 0 "Bash on benign command passes" \
  '{"tool_name":"Bash","tool_input":{"command":"ls -la"}}' \
  hook-pre-tool

expect_json_status 2 "live PreToolUse sentinel is blocked before execution" \
  '{"tool_name":"Bash","tool_input":{"command":"printf %s AGENT_GUARD_LIVE_PRE_TOOL_PROBE"}}' \
  hook-pre-tool

expect_json_status 2 "MultiEdit with one secret edit is blocked" \
  '{"tool_name":"MultiEdit","tool_input":{"edits":[{"new_string":"clean line"},{"new_string":"AGENT_GUARD_TEST_SECRET"}]}}' \
  hook-pre-tool

expect_json_status 0 "MultiEdit with all-clean edits passes" \
  '{"tool_name":"MultiEdit","tool_input":{"edits":[{"new_string":"alpha"},{"new_string":"beta"}]}}' \
  hook-pre-tool

expect_json_status 0 "Write with no content key passes" \
  '{"tool_name":"Write","tool_input":{"file_path":"x.txt"}}' \
  hook-pre-tool

expect_json_status 0 "Edit with clean new_string passes" \
  '{"tool_name":"Edit","tool_input":{"new_string":"const x = 1"}}' \
  hook-pre-tool

expect_json_status 2 "NotebookEdit with secret new_source is blocked" \
  '{"tool_name":"NotebookEdit","tool_input":{"notebook_path":"nb.ipynb","new_source":"AGENT_GUARD_TEST_SECRET"}}' \
  hook-pre-tool

expect_json_status 0 "NotebookEdit with clean new_source passes" \
  '{"tool_name":"NotebookEdit","tool_input":{"notebook_path":"nb.ipynb","new_source":"print(1)"}}' \
  hook-pre-tool

# --- hook_post_tool routing -----------------------------------------------

POST_REPO="$TMP_ROOT/post-repo"
mkdir -p "$POST_REPO"
(
  cd "$POST_REPO" || exit 2
  git init -q
  git config user.email t@e
  git config user.name t
  printf '%s\n' "ok" > README.md
  git add README.md
  git commit -q -m init
)

(
  cd "$POST_REPO" || exit 2
  printf '%s' '{"tool_name":"Read","tool_input":{"file_path":"README.md"}}' \
    | "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 0 ]; then
  ok "hook-post-tool ignores non-mutation tools"
else
  not_ok "hook-post-tool ignores non-mutation tools (expected 0, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

(
  cd "$POST_REPO" || exit 2
  printf '%s\n' "AGENT_GUARD_TEST_SECRET" > leaked.txt
  printf '%s' '{"tool_name":"Write","tool_input":{"file_path":"leaked.txt"}}' \
    | "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 2 ]; then
  ok "hook-post-tool blocks when working tree has a new secret"
else
  not_ok "hook-post-tool blocks when working tree has a new secret (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# --- hook_stop ------------------------------------------------------------

(
  cd "$POST_REPO" || exit 2
  rm -f leaked.txt
  printf '%s' '{"stop_hook_active":false}' | "$AG_CLI" hook-stop >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 0 ]; then
  ok "hook-stop allows clean working tree when not active"
else
  not_ok "hook-stop allows clean working tree when not active (expected 0, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

(
  cd "$POST_REPO" || exit 2
  printf '%s\n' "AGENT_GUARD_TEST_SECRET" > stop-leak.txt
  printf '%s' '{"stop_hook_active":false}' | "$AG_CLI" hook-stop >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 2 ]; then
  ok "hook-stop blocks when working tree has a secret and not active"
else
  not_ok "hook-stop blocks when working tree has a secret and not active (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# --- hook silent-skip outside a git work tree ------------------------------
# Regression: when the agent runs in a non-git cwd (e.g. ~), hook-post-tool
# and hook-stop must exit 0 silently instead of erroring on every Stop event.

NO_GIT_DIR="$TMP_ROOT/no-git"
mkdir -p "$NO_GIT_DIR"

(
  cd "$NO_GIT_DIR" || exit 2
  printf '%s' '{"tool_name":"Write","tool_input":{"file_path":"x.txt","content":"x"}}' \
    | "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 0 ] && [ ! -s "$ERR" ]; then
  ok "hook-post-tool silently skips when cwd is not a git work tree"
else
  not_ok "hook-post-tool silently skips when cwd is not a git work tree (expected 0 + empty stderr, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

(
  cd "$NO_GIT_DIR" || exit 2
  printf '%s' '{"stop_hook_active":false}' \
    | "$AG_CLI" hook-stop >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 0 ] && [ ! -s "$ERR" ]; then
  ok "hook-stop silently skips when cwd is not a git work tree"
else
  not_ok "hook-stop silently skips when cwd is not a git work tree (expected 0 + empty stderr, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# PostToolUse and Stop honor the payload workdir, and scans started in a nested
# directory cover the whole repository instead of only `-- .` below that cwd.
mkdir -p "$POST_REPO/nested/deeper"
printf '%s\n' "AGENT_GUARD_TEST_SECRET" >"$POST_REPO/root-leak.txt"
(
  cd "$TMP_ROOT" || exit 2
  jq -nc --arg cwd "$POST_REPO/nested/deeper" \
    '{tool_name:"Write",cwd:$cwd,tool_input:{file_path:"clean.txt"}}' \
    | "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 2 ]; then
  ok "hook-post-tool scans the repository root from payload cwd subdirectories"
else
  not_ok "hook-post-tool scans the repository root from payload cwd (expected 2, got $status)"
fi
(
  cd "$TMP_ROOT" || exit 2
  jq -nc --arg workdir "$POST_REPO/nested/deeper" \
    '{stop_hook_active:false,tool_input:{workdir:$workdir}}' \
    | "$AG_CLI" hook-stop >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 2 ]; then
  ok "hook-stop scans the repository root from payload workdir subdirectories"
else
  not_ok "hook-stop scans the repository root from payload workdir (expected 2, got $status)"
fi
rm -f "$POST_REPO/root-leak.txt"

# --- PostToolUse scans the path this tool call actually wrote --------------
# `git diff` and `git ls-files --others --exclude-standard` both skip ignored
# paths, and neither reaches past the repository boundary, so the working-tree
# backstop never looked at either write. PostToolUse knows the path the tool
# just wrote, so exactly that one file is scanned directly.

IGN_REPO="$TMP_ROOT/vcs-skipped-repo"
OUTSIDE_DIR="$TMP_ROOT/outside-any-repo"
mkdir -p "$IGN_REPO/vault" "$OUTSIDE_DIR"
(
  cd "$IGN_REPO" || exit 2
  git init -q
  git config user.email t@e
  git config user.name t
  printf '%s\n' "vault/" > .gitignore
  printf '%s\n' "ok" > README.md
  git add .gitignore README.md
  git commit -q -m init
)

post_target_status() {  # $1 = session id, $2 = tool JSON, $3 = cwd
  printf '%s' "$2" \
    | jq -c --arg s "$1" --arg d "$3" '. + {session_id:$s, cwd:$d}' \
    | AGENT_GUARD_HOOK_HOST=claude AGENT_GUARD_WARNING_DIR="$TESTTMP/post-target-warn" \
        "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
}

expect_post_target() {  # $1 = expected status, $2 = name, $3 = session, $4 = JSON, $5 = cwd
  post_target_status "$3" "$4" "$5"
  status=$?
  if [ "$status" -eq "$1" ]; then
    ok "$2"
  else
    not_ok "$2 (expected $1, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi
}

printf '%s\n' "AGENT_GUARD_TEST_SECRET" >"$IGN_REPO/vault/creds.txt"
expect_post_target 2 "hook-post-tool blocks a Write to a path git skips" \
  vcs-skipped-secret \
  '{"tool_name":"Write","tool_input":{"file_path":"vault/creds.txt"}}' "$IGN_REPO"

printf '%s\n' "port = 8080" >"$IGN_REPO/vault/settings.txt"
expect_post_target 0 "hook-post-tool allows a clean Write to a path git skips" \
  vcs-skipped-clean \
  '{"tool_name":"Write","tool_input":{"file_path":"vault/settings.txt"}}' "$IGN_REPO"

# The marginal case the working-tree backstop cannot reach at all: the Edit
# fragment itself was clean, but the file it landed in is not.
expect_post_target 2 "hook-post-tool blocks an Edit whose skipped target file holds a secret" \
  vcs-skipped-edit \
  '{"tool_name":"Edit","tool_input":{"file_path":"vault/creds.txt","new_string":"port = 8080"}}' \
  "$IGN_REPO"

# A tracked, non-ignored file stays on the existing working-tree path: the
# whole file is not re-scanned, so committed content is not re-reported.
printf '%s\n' "AGENT_GUARD_TEST_SECRET" >"$IGN_REPO/legacy.txt"
(
  cd "$IGN_REPO" || exit 2
  git add legacy.txt
  git commit -q -m legacy
)
expect_post_target 0 "hook-post-tool leaves committed tracked content to the working-tree backstop" \
  vcs-tracked-committed \
  '{"tool_name":"Write","tool_input":{"file_path":"legacy.txt"}}' "$IGN_REPO"

# `git update-index --skip-worktree` / `--assume-unchanged` make `git diff HEAD`
# report nothing for the path while `check-ignore` still calls it not-ignored.
# Judging coverage by ignore status alone left these tracked-but-index-excluded
# files scanned by neither backstop.
(
  cd "$IGN_REPO" || exit 2
  printf '%s\n' "port = 8080" > skipped-conf.txt
  printf '%s\n' "port = 8080" > assumed-conf.txt
  printf '%s\n' "port = 8080" > skipped-clean.txt
  printf '%s\n' "port = 8080" > assumed-clean.txt
  git add skipped-conf.txt assumed-conf.txt skipped-clean.txt assumed-clean.txt
  git commit -q -m index-excluded
  git update-index --skip-worktree skipped-conf.txt skipped-clean.txt
  git update-index --assume-unchanged assumed-conf.txt assumed-clean.txt
)
printf '%s\n' "AGENT_GUARD_TEST_SECRET" >"$IGN_REPO/skipped-conf.txt"
expect_post_target 2 "hook-post-tool blocks an Edit to a skip-worktree tracked file" \
  vcs-skip-worktree-secret \
  '{"tool_name":"Edit","tool_input":{"file_path":"skipped-conf.txt"}}' "$IGN_REPO"

printf '%s\n' "AGENT_GUARD_TEST_SECRET" >"$IGN_REPO/assumed-conf.txt"
expect_post_target 2 "hook-post-tool blocks an Edit to an assume-unchanged tracked file" \
  vcs-assume-unchanged-secret \
  '{"tool_name":"Edit","tool_input":{"file_path":"assumed-conf.txt"}}' "$IGN_REPO"

printf '%s\n' "timeout = 30" >"$IGN_REPO/skipped-clean.txt"
expect_post_target 0 "hook-post-tool allows a clean Edit to a skip-worktree tracked file" \
  vcs-skip-worktree-clean \
  '{"tool_name":"Edit","tool_input":{"file_path":"skipped-clean.txt"}}' "$IGN_REPO"

printf '%s\n' "timeout = 30" >"$IGN_REPO/assumed-clean.txt"
expect_post_target 0 "hook-post-tool allows a clean Edit to an assume-unchanged tracked file" \
  vcs-assume-unchanged-clean \
  '{"tool_name":"Edit","tool_input":{"file_path":"assumed-clean.txt"}}' "$IGN_REPO"

# A tracked file that also matches .gitignore stays on the working-tree path:
# `git diff HEAD` reports tracked paths whatever the ignore rules say, so the
# direct scan must not duplicate it — and the secret must not be lost either.
(
  cd "$IGN_REPO" || exit 2
  printf '%s\n' "port = 8080" > vault/tracked.txt
  git add -f vault/tracked.txt
  git commit -q -m tracked-ignored
)
printf '%s\n' "AGENT_GUARD_TEST_SECRET" >"$IGN_REPO/vault/tracked.txt"
expect_post_target 2 "hook-post-tool still catches a tracked file that matches .gitignore" \
  vcs-tracked-ignored-secret \
  '{"tool_name":"Edit","tool_input":{"file_path":"vault/tracked.txt"}}' "$IGN_REPO"
# The two backstops report under different names and the working-tree one exits
# first, so its message is proof the tracked path was not rescanned directly.
if grep -q 'changed files contain secret-like values' "$ERR"; then
  ok "hook-post-tool leaves a tracked ignored file to the working-tree backstop"
else
  not_ok "hook-post-tool leaves a tracked ignored file to the working-tree backstop"
  sed 's/^/  stderr: /' "$ERR"
fi
printf '%s\n' "port = 8080" >"$IGN_REPO/vault/tracked.txt"

# Coverage is asked for the written file's own name, never as a pattern.
printf '%s\n' "AGENT_GUARD_TEST_SECRET" >"$IGN_REPO/vault/t*.txt"
expect_post_target 2 "hook-post-tool blocks a Write to a skipped file whose name is a pattern for a tracked one" \
  vcs-skipped-pattern-secret \
  '{"tool_name":"Write","tool_input":{"file_path":"vault/t*.txt"}}' "$IGN_REPO"
printf '%s\n' "port = 8080" >"$IGN_REPO/vault/t*.txt"
expect_post_target 0 "hook-post-tool allows a clean Write to a skipped file whose name is a pattern" \
  vcs-skipped-pattern-clean \
  '{"tool_name":"Write","tool_input":{"file_path":"vault/t*.txt"}}' "$IGN_REPO"
printf '%s\n' "AGENT_GUARD_TEST_SECRET" >"$IGN_REPO/legacy[1].txt"
(
  cd "$IGN_REPO" || exit 2
  git add 'legacy[1].txt'
  git commit -q -m pattern-name
)
expect_post_target 0 "hook-post-tool leaves a committed file whose name is a pattern to the working-tree backstop" \
  vcs-tracked-pattern-committed \
  '{"tool_name":"Write","tool_input":{"file_path":"legacy[1].txt"}}' "$IGN_REPO"

# A symlink inside a skipped directory must not launder the target.
printf '%s\n' "AGENT_GUARD_TEST_SECRET" >"$OUTSIDE_DIR/linked-secret.txt"
ln -sf "$OUTSIDE_DIR/linked-secret.txt" "$IGN_REPO/vault/link.txt"
expect_post_target 2 "hook-post-tool follows a symlink out of a skipped directory" \
  vcs-skipped-symlink \
  '{"tool_name":"Write","tool_input":{"file_path":"vault/link.txt"}}' "$IGN_REPO"

printf '%s\n' "AGENT_GUARD_TEST_SECRET" >"$OUTSIDE_DIR/leak.txt"
expect_post_target 2 "hook-post-tool blocks a Write outside any git repository" \
  outside-repo-secret \
  "$(jq -nc --arg p "$OUTSIDE_DIR/leak.txt" \
      '{tool_name:"Write",tool_input:{file_path:$p}}')" "$OUTSIDE_DIR"

printf '%s\n' "port = 8080" >"$OUTSIDE_DIR/clean.txt"
expect_post_target 0 "hook-post-tool allows a clean Write outside any git repository" \
  outside-repo-clean \
  "$(jq -nc --arg p "$OUTSIDE_DIR/clean.txt" \
      '{tool_name:"Write",tool_input:{file_path:$p}}')" "$OUTSIDE_DIR"

# A write into a *different* repository is outside the scanned work tree too.
OTHER_REPO="$TMP_ROOT/other-repo"
mkdir -p "$OTHER_REPO"
(
  cd "$OTHER_REPO" || exit 2
  git init -q
  git config user.email t@e
  git config user.name t
)
printf '%s\n' "AGENT_GUARD_TEST_SECRET" >"$OTHER_REPO/leak.txt"
expect_post_target 2 "hook-post-tool blocks a Write into a different repository" \
  other-repo-secret \
  "$(jq -nc --arg p "$OTHER_REPO/leak.txt" \
      '{tool_name:"Write",tool_input:{file_path:$p}}')" "$IGN_REPO"

# A path the tool never created, and a non-regular target, stay silent.
(
  cd "$OUTSIDE_DIR" || exit 2
  printf '%s' '{"tool_name":"Write","tool_input":{"file_path":"never-written.txt"}}' \
    | "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 0 ] && [ ! -s "$ERR" ]; then
  ok "hook-post-tool stays silent when the written path does not exist"
else
  not_ok "hook-post-tool stays silent for a missing written path (expected 0 + empty stderr, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

ln -sf /dev/null "$OUTSIDE_DIR/device-link.txt"
expect_post_target 0 "hook-post-tool skips a written path that is not a regular file" \
  outside-repo-device \
  "$(jq -nc --arg p "$OUTSIDE_DIR/device-link.txt" \
      '{tool_name:"Write",tool_input:{file_path:$p}}')" "$OUTSIDE_DIR"

# An unscannable target is an infrastructure failure, not a pass: it follows
# AGENT_GUARD_INFRA_FAILURE_MODE like every other scanner outage.
printf '%s\n' "AGENT_GUARD_TEST_SECRET" >"$OUTSIDE_DIR/unreadable.txt"
chmod 000 "$OUTSIDE_DIR/unreadable.txt"
if [ -r "$OUTSIDE_DIR/unreadable.txt" ]; then
  say "# skipping unreadable written-path policy checks (file stayed readable)"
else
  unreadable_json=$(jq -nc --arg p "$OUTSIDE_DIR/unreadable.txt" --arg d "$OUTSIDE_DIR" \
    '{session_id:"unreadable-open",tool_name:"Write",tool_input:{file_path:$p},cwd:$d}')
  printf '%s' "$unreadable_json" \
    | AGENT_GUARD_HOOK_HOST=claude AGENT_GUARD_INFRA_FAILURE_MODE=open \
        AGENT_GUARD_WARNING_DIR="$TESTTMP/post-target-warn" \
        "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 0 ] && grep -q 'AGENT_GUARD_INFRA_FAILURE_MODE=open' "$ERR"; then
    ok "hook-post-tool continues on an unscannable written path when the policy is open"
  else
    not_ok "hook-post-tool open policy on an unscannable written path (expected 0 + notice, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi
  printf '%s' "$unreadable_json" \
    | jq -c '.session_id = "unreadable-closed"' \
    | AGENT_GUARD_HOOK_HOST=claude AGENT_GUARD_INFRA_FAILURE_MODE=closed \
        AGENT_GUARD_WARNING_DIR="$TESTTMP/post-target-warn" \
        "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 2 ]; then
    ok "hook-post-tool blocks an unscannable written path when the policy is closed"
  else
    not_ok "hook-post-tool closed policy on an unscannable written path (expected 2, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi
  chmod 644 "$OUTSIDE_DIR/unreadable.txt"
fi

# A failed git diff means the scanner did not run. Direct scan commands expose
# status 3 so hook callers can apply the configured infrastructure policy.
DIFF_FAIL_BIN="$TESTTMP/diff-fail-bin"
mkdir -p "$DIFF_FAIL_BIN"
cat >"$DIFF_FAIL_BIN/git" <<'EOSH'
#!/usr/bin/env sh
if [ "${1:-}" = diff ] || [ "${3:-}" = diff ]; then
  exit 42
fi
exec "$AGENT_GUARD_TEST_REAL_GIT" "$@"
EOSH
chmod +x "$DIFF_FAIL_BIN/git"
# A staged secret, so status 3 means the diff failed rather than a finding.
DIFF_FAIL_REPO="$TMP_ROOT/diff-fail-repo"
mkdir -p "$DIFF_FAIL_REPO"
(
  cd "$DIFF_FAIL_REPO" || exit 2
  git init -q
  git config user.email test@example.com
  git config user.name test
  printf '%s\n' "clean" > README.md
  git add README.md
  git commit -q -m init
  printf '%s\n' "AGENT_GUARD_TEST_SECRET" > staged.txt
  git add staged.txt
)
(
  cd "$DIFF_FAIL_REPO" || exit 2
  PATH="$DIFF_FAIL_BIN:$PATH" AGENT_GUARD_TEST_REAL_GIT="$REAL_GIT" \
    "$AG_CLI" scan-staged >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 3 ]; then
  ok "scan-staged reports unavailable when git diff fails"
else
  not_ok "scan-staged reports unavailable on git diff failure (expected 3, got $status)"
fi
(
  cd "$DIFF_FAIL_REPO" || exit 2
  PATH="$DIFF_FAIL_BIN:$PATH" AGENT_GUARD_TEST_REAL_GIT="$REAL_GIT" \
    "$AG_CLI" scan-working-tree >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 3 ]; then
  ok "scan-working-tree reports unavailable when git diff fails"
else
  not_ok "scan-working-tree reports unavailable on git diff failure (expected 3, got $status)"
fi

# Git is required only for the repository backstop. PreTool secret checks and
# PostTool output redaction continue to work when git itself is absent.
NO_GIT_BIN="$TESTTMP/no-git-bin"
NO_GIT_WARN_DIR="$TESTTMP/no-git-warnings"
mkdir -p "$NO_GIT_BIN" "$NO_GIT_WARN_DIR"
# id, ls, stat and uname let the CLI check a personal settings file, which a
# run with AGENT_GUARD_RUST_CORE_BIN set (tests/native-suite.sh) writes.
for no_git_cmd in sh dirname pwd readlink jq sed awk grep cat mktemp mkdir rmdir chmod rm sort tail cut head sleep wc tr setsid perl id ls stat uname; do
  no_git_path=$(command -v "$no_git_cmd" 2>/dev/null || true)
  [ -n "$no_git_path" ] && ln -s "$no_git_path" "$NO_GIT_BIN/$no_git_cmd"
done
cp "$MOCK_BIN/gitleaks" "$NO_GIT_BIN/gitleaks"
# Outside a Git work tree: inside one, a personal settings file cannot be
# checked without git, and every call is refused.
no_git_cwd=$(pwd)
cd "$NO_GIT_WARN_DIR" || exit 1
PATH="$NO_GIT_BIN" printf '%s' \
  '{"tool_name":"Write","tool_input":{"content":"AGENT_GUARD_TEST_SECRET"}}' \
  | PATH="$NO_GIT_BIN" AGENT_GUARD_WARNING_DIR="$NO_GIT_WARN_DIR" \
      "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "non-git PreTool secret checks remain active when git is unavailable"
else
  not_ok "non-git PreTool secret checks remain active without git (expected 2, got $status)"
fi
printf '%s' \
  '{"session_id":"pre-git-missing-open","tool_name":"Bash","tool_input":{"command":"git commit -m clean"}}' \
  | PATH="$NO_GIT_BIN" AGENT_GUARD_WARNING_DIR="$NO_GIT_WARN_DIR" \
      "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 0 ] && grep -q 'AGENT_GUARD_INFRA_FAILURE_MODE=open' "$ERR"; then
  ok "git-only PreTool gating follows the default open policy when git is unavailable"
else
  not_ok "git-only PreTool gating follows open policy without git (status $status)"
fi
printf '%s' \
  '{"session_id":"pre-git-missing-closed","tool_name":"Bash","tool_input":{"command":"git push"}}' \
  | PATH="$NO_GIT_BIN" AGENT_GUARD_WARNING_DIR="$NO_GIT_WARN_DIR" \
      AGENT_GUARD_INFRA_FAILURE_MODE=closed \
    "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "git-only PreTool gating supports closed policy when git is unavailable"
else
  not_ok "git-only PreTool gating supports closed policy without git (expected 2, got $status)"
fi
printf '%s' \
  '{"session_id":"post-no-git","tool_name":"Write","tool_input":{"file_path":"note.txt"},"tool_response":"AGENT_GUARD_TEST_SECRET"}' \
  | PATH="$NO_GIT_BIN" AGENT_GUARD_WARNING_DIR="$NO_GIT_WARN_DIR" \
      "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 0 ] && grep -q '\[REDACTED\]' "$OUT" \
   && grep -q 'AGENT_GUARD_INFRA_FAILURE_MODE=open' "$ERR"; then
  ok "PostTool repository gating follows open policy and output redaction remains active without git"
else
  not_ok "PostTool output redaction remains active without git (status $status)"
fi
cd "$no_git_cwd" || exit 1

# --- #125: scan_* fail CLOSED on a git-diff-specific failure ----------------
# POSIX sh has no pipefail, so `git diff | extract_added_lines` used to take
# awk's exit, not git's. A git-diff error therefore looked like an empty (clean)
# diff and the scan passed OPEN. A fake `git` that fails ONLY on `diff` (repo and
# HEAD checks still succeed) must now make the scan fail closed, not report clean.
REAL_GIT_125=$(command -v git)
FAIL125_GITDIR="$TMP_ROOT/fail125-fakegit"
mkdir -p "$FAIL125_GITDIR"
cat >"$FAIL125_GITDIR/git" <<EOF
#!/usr/bin/env sh
{ [ "\${1:-}" = diff ] || [ "\${3:-}" = diff ]; } && exit 7
exec "$REAL_GIT_125" "\$@"
EOF
chmod +x "$FAIL125_GITDIR/git"

FAIL125_REPO="$TMP_ROOT/fail125-repo"
mkdir -p "$FAIL125_REPO"
(
  cd "$FAIL125_REPO" || exit 2
  git init -q
  git config user.email t@e
  git config user.name t
  printf '%s\n' "clean" > README.md
  git add README.md
  git commit -q -m init
  printf '%s\n' "AGENT_GUARD_TEST_SECRET" > staged.txt
  git add staged.txt
)

# MUST-PASS control: real git + staged secret is caught.
(
  cd "$FAIL125_REPO" || exit 2
  "$AG_CLI" scan-staged >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 1 ]; then
  ok "#125 control: scan-staged catches a staged secret with real git"
else
  not_ok "#125 control: scan-staged catches a staged secret with real git (expected 1, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# REGRESSION: only `git diff` fails -> must fail closed (SCAN_STATUS_UNAVAILABLE=3),
# never report clean (0).
(
  cd "$FAIL125_REPO" || exit 2
  PATH="$FAIL125_GITDIR:$PATH" "$AG_CLI" scan-staged >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 3 ]; then
  ok "#125 scan-staged fails closed when git diff fails"
else
  not_ok "#125 scan-staged fails closed when git diff fails (expected 3, got $status)"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi

# scan_working_tree, tracked-modification path: same targeted git-diff failure.
(
  cd "$FAIL125_REPO" || exit 2
  git reset -q
  rm -f staged.txt
  printf '%s\n' "baseline" > tracked.txt
  git add tracked.txt
  git commit -q -m base
  printf '%s\n' "baseline" "AGENT_GUARD_TEST_SECRET" > tracked.txt
)
# MUST-PASS control: real git catches the tracked-modification secret.
(
  cd "$FAIL125_REPO" || exit 2
  "$AG_CLI" scan-working-tree >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 1 ]; then
  ok "#125 control: scan-working-tree catches a tracked-mod secret with real git"
else
  not_ok "#125 control: scan-working-tree catches a tracked-mod secret with real git (expected 1, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi
# REGRESSION: git diff fails -> fail closed.
(
  cd "$FAIL125_REPO" || exit 2
  PATH="$FAIL125_GITDIR:$PATH" "$AG_CLI" scan-working-tree >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 3 ]; then
  ok "#125 scan-working-tree fails closed when git diff fails"
else
  not_ok "#125 scan-working-tree fails closed when git diff fails (expected 3, got $status)"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi
# MUST-FAIL control: clean tree with real git is allowed.
(
  cd "$FAIL125_REPO" || exit 2
  git checkout -q -- tracked.txt
  "$AG_CLI" scan-working-tree >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 0 ]; then
  ok "#125 control: scan-working-tree allows a clean tree with real git"
else
  not_ok "#125 control: scan-working-tree allows a clean tree with real git (expected 0, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# --- #126: scans cover the repo ROOT, not just the caller's cwd subtree -----
# Historically the diffs used `-- .` (cwd subtree) and ls-files ran in the raw
# cwd, so a secret staged/untracked OUTSIDE the caller's subdir was never seen,
# and the Stop/PostToolUse backstops scanned the process cwd instead of the
# event workdir. Both must now resolve the repo root and honor the event cwd.
ROOT126="$TMP_ROOT/root126"
mkdir -p "$ROOT126"
(
  cd "$ROOT126" || exit 2
  git init -q
  git config user.email t@e
  git config user.name t
  printf '%s\n' "clean" > README.md
  git add README.md
  git commit -q -m init
  mkdir -p sub
  printf '%s\n' "hello" > sub/other.txt
  printf '%s\n' "AGENT_GUARD_TEST_SECRET" > root-secret.txt
  git add root-secret.txt
)

# REGRESSION: scan-staged run from a subdir must catch a secret staged at root.
(
  cd "$ROOT126/sub" || exit 2
  "$AG_CLI" scan-staged >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 1 ]; then
  ok "#126 scan-staged from a subdir catches a secret staged at repo root"
else
  not_ok "#126 scan-staged from a subdir catches a secret staged at repo root (expected 1, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# MUST-FAIL control: same subdir, clean tree -> allowed.
(
  cd "$ROOT126" || exit 2
  git reset -q
  rm -f root-secret.txt
)
(
  cd "$ROOT126/sub" || exit 2
  "$AG_CLI" scan-staged >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 0 ]; then
  ok "#126 control: scan-staged from a subdir allows a clean tree"
else
  not_ok "#126 control: scan-staged from a subdir allows a clean tree (expected 0, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# REGRESSION: scan-working-tree from a subdir must catch an untracked secret at root.
(
  cd "$ROOT126" || exit 2
  printf '%s\n' "AGENT_GUARD_TEST_SECRET" > root-untracked.txt
)
(
  cd "$ROOT126/sub" || exit 2
  "$AG_CLI" scan-working-tree >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 1 ]; then
  ok "#126 scan-working-tree from a subdir catches an untracked secret at repo root"
else
  not_ok "#126 scan-working-tree from a subdir catches an untracked secret at repo root (expected 1, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi
rm -f "$ROOT126/root-untracked.txt"

# REGRESSION: commit gate driven from a subdir (no workdir in payload) must
# block a secret staged at repo root -> proves scan_staged is repo-root-scoped.
(
  cd "$ROOT126" || exit 2
  printf '%s\n' "AGENT_GUARD_TEST_SECRET" > root-secret.txt
  git add root-secret.txt
)
(
  cd "$ROOT126/sub" || exit 2
  printf '%s' '{"tool_name":"Bash","tool_input":{"command":"git commit -m x"}}' \
    | "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 2 ] && grep -q 'staged changes contain secret-like values' "$ERR"; then
  ok "#126 commit gate from a subdir blocks a secret staged at repo root"
else
  not_ok "#126 commit gate from a subdir blocks a secret staged at repo root (expected 2 + block msg, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi
(
  cd "$ROOT126" || exit 2
  git reset -q
  rm -f root-secret.txt
)

# REGRESSION: hook_post_tool must honor the event workdir. Process cwd is a
# non-repo dir; the repo (with a secret) is named only in tool_input.workdir.
POST126="$TMP_ROOT/post126"
POST126_OTHER="$TMP_ROOT/post126-elsewhere"
mkdir -p "$POST126" "$POST126_OTHER"
(
  cd "$POST126" || exit 2
  git init -q
  git config user.email t@e
  git config user.name t
  printf '%s\n' "clean" > README.md
  git add README.md
  git commit -q -m init
  printf '%s\n' "AGENT_GUARD_TEST_SECRET" > leaked.txt
)
(
  cd "$POST126_OTHER" || exit 2
  jq -nc --arg wd "$POST126" \
    '{tool_name:"Write",tool_input:{file_path:"leaked.txt",workdir:$wd}}' \
    | "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 2 ] && grep -q 'changed files contain secret-like values' "$ERR"; then
  ok "#126 hook-post-tool scans the event workdir repo, not the process cwd"
else
  not_ok "#126 hook-post-tool scans the event workdir repo, not the process cwd (expected 2 + block msg, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi
# MUST-FAIL control: clean event-workdir repo -> allowed (exit 0).
(
  cd "$POST126" || exit 2
  rm -f leaked.txt
)
(
  cd "$POST126_OTHER" || exit 2
  jq -nc --arg wd "$POST126" \
    '{tool_name:"Write",tool_input:{file_path:"README.md",workdir:$wd}}' \
    | "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 0 ]; then
  ok "#126 control: hook-post-tool allows a clean event-workdir repo"
else
  not_ok "#126 control: hook-post-tool allows a clean event-workdir repo (expected 0, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# REGRESSION: hook_stop must honor the event workdir. Process cwd is a subdir of
# the repo; the event cwd (top-level .cwd) is the repo root; the secret is at
# root, outside the subdir subtree -> Stop must block.
(
  cd "$ROOT126" || exit 2
  printf '%s\n' "AGENT_GUARD_TEST_SECRET" > root-untracked.txt
)
(
  cd "$ROOT126/sub" || exit 2
  jq -nc --arg cwd "$ROOT126" '{stop_hook_active:false,cwd:$cwd}' \
    | "$AG_CLI" hook-stop >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 2 ] && grep -q 'changed files contain secret-like values' "$ERR"; then
  ok "#126 hook-stop scans the event workdir root, not the process cwd subdir"
else
  not_ok "#126 hook-stop scans the event workdir root, not the process cwd subdir (expected 2 + block msg, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi
# MUST-FAIL control: clean repo via event cwd -> allowed.
(
  cd "$ROOT126" || exit 2
  rm -f root-untracked.txt
)
(
  cd "$ROOT126/sub" || exit 2
  jq -nc --arg cwd "$ROOT126" '{stop_hook_active:false,cwd:$cwd}' \
    | "$AG_CLI" hook-stop >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 0 ]; then
  ok "#126 control: hook-stop allows a clean event-workdir repo"
else
  not_ok "#126 control: hook-stop allows a clean event-workdir repo (expected 0, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# --- gitleaks fail-closed when scanner errors ------------------------------

ERROR_BIN="$TMP_ROOT/error-bin"
mkdir -p "$ERROR_BIN"
cat > "$ERROR_BIN/gitleaks" <<'EOSH'
#!/usr/bin/env sh
if [ "${1:-}" = version ]; then
  printf '%s\n' '8.30.1-error-fixture'
  exit 0
fi
echo "synthetic gitleaks failure" >&2
exit 3
EOSH
chmod +x "$ERROR_BIN/gitleaks"

PATH="$ERROR_BIN:$PATH" "$AG_CLI" scan-path "$CLEAN_DIR" >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "scan-path fail-closes when gitleaks itself errors"
else
  not_ok "scan-path fail-closes when gitleaks itself errors (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

ERROR_ZERO_BIN="$TMP_ROOT/error-zero-bin"
mkdir -p "$ERROR_ZERO_BIN"
cat > "$ERROR_ZERO_BIN/gitleaks" <<'EOSH'
#!/usr/bin/env sh
if [ "${1:-}" = version ]; then
  printf '%s\n' '8.30.1-error-zero-fixture'
  exit 0
fi
echo "ERR skipping file: synthetic unreadable fixture" >&2
exit 0
EOSH
chmod +x "$ERROR_ZERO_BIN/gitleaks"

PATH="$ERROR_ZERO_BIN:$PATH" "$AG_CLI" scan-path "$CLEAN_DIR" >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "scan-path fail-closes when gitleaks exits 0 but reports an error"
else
  not_ok "scan-path fail-closes on gitleaks exit-0 error output (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

PATH="$ERROR_BIN:$PATH" sh -c '
  printf "%s" "{\"session_id\":\"scanner-error-open\",\"tool_name\":\"Write\",\"tool_input\":{\"content\":\"x\"}}" \
    | AGENT_GUARD_WARNING_DIR="'"$TESTTMP"'/scanner-error-warnings" \
      "'"$PLUGIN_ROOT"'/bin/agent-guard" hook-pre-tool
' >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ] && grep -q 'Blocking because the secret scan did not run' "$ERR"; then
  ok "hook-pre-tool blocks by default when gitleaks errors"
else
  not_ok "hook-pre-tool blocks by default when gitleaks errors (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

PATH="$ERROR_BIN:$PATH" AGENT_GUARD_INFRA_FAILURE_MODE=closed sh -c '
  printf "%s" "{\"session_id\":\"scanner-error-closed\",\"tool_name\":\"Write\",\"tool_input\":{\"content\":\"x\"}}" \
    | AGENT_GUARD_WARNING_DIR="'"$TESTTMP"'/scanner-error-warnings" \
      "'"$PLUGIN_ROOT"'/bin/agent-guard" hook-pre-tool
' >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "hook-pre-tool supports opt-in closed policy when gitleaks errors"
else
  not_ok "hook-pre-tool supports opt-in closed policy when gitleaks errors (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# --- deny-bash-patterns fail-closed on invalid ERE -------------------------
# Regression guard: an invalid line in a custom deny file must NOT silently
# disable the rest of the policy. The combined `grep -f` exits with status 2,
# which we translate to a hard block instead of treating it as "no match".
BAD_PATTERNS_FILE="$TMP_ROOT/bad-deny-bash.txt"
printf '%s\n' '[unterminated-bracket' >"$BAD_PATTERNS_FILE"
printf '%s' '{"tool_name":"Bash","tool_input":{"command":"echo hi"}}' \
  | AGENT_GUARD_DENY_BASH_PATTERNS="$BAD_PATTERNS_FILE" \
    "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "deny-bash-patterns invalid ERE fails closed"
else
  not_ok "deny-bash-patterns invalid ERE fails closed (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# --- deny-read-paths Bash scan fail-closed on invalid generated ERE --------
# Parity with the deny-bash guard above: a custom deny-read entry that converts
# to a grep-rejected ERE (here a trailing backslash) must hard-block during a
# Bash command scan, not silently allow the rest of the deny-read check.
BAD_READ_FILE="$TMP_ROOT/bad-deny-read.txt"
printf '%s\n' 'x\' >"$BAD_READ_FILE"
printf '%s' '{"tool_name":"Bash","tool_input":{"command":"echo hi"}}' \
  | AGENT_GUARD_DENY_READ_PATHS="$BAD_READ_FILE" \
    "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "deny-read-paths invalid generated ERE fails closed in Bash scan"
else
  not_ok "deny-read-paths invalid generated ERE fails closed in Bash scan (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# No-regression: a valid custom deny-read file must still allow benign commands
# and still block a deny-listed path, so the fail-closed change does not over-block.
GOOD_READ_FILE="$TMP_ROOT/good-deny-read.txt"
printf '%s\n' '.env' >"$GOOD_READ_FILE"
printf '%s' '{"tool_name":"Bash","tool_input":{"command":"echo hi"}}' \
  | AGENT_GUARD_DENY_READ_PATHS="$GOOD_READ_FILE" \
    "$AG_CLI" hook-pre-tool >/dev/null 2>&1
status=$?
if [ "$status" -eq 0 ]; then
  ok "valid deny-read file still allows a benign Bash command"
else
  not_ok "valid deny-read file still allows a benign Bash command (expected 0, got $status)"
fi
printf '%s' '{"tool_name":"Bash","tool_input":{"command":"cat .env"}}' \
  | AGENT_GUARD_DENY_READ_PATHS="$GOOD_READ_FILE" \
    "$AG_CLI" hook-pre-tool >/dev/null 2>&1
status=$?
if [ "$status" -eq 2 ]; then
  ok "valid deny-read file still blocks a deny-listed path in a Bash command"
else
  not_ok "valid deny-read file still blocks a deny-listed path in a Bash command (expected 2, got $status)"
fi

# A custom deny policy is operator intent and must stay authoritative even when
# a basename otherwise qualifies for the bundled environment-template exception.
CUSTOM_TEMPLATE_DENY="$TMP_ROOT/custom-template-deny.txt"
printf '%s\n' 'sample.env' 'secrets/*' >"$CUSTOM_TEMPLATE_DENY"
printf '%s' '{"tool_name":"Read","tool_input":{"file_path":"sample.env"}}' \
  | AGENT_GUARD_DENY_READ_PATHS="$CUSTOM_TEMPLATE_DENY" \
    "$AG_CLI" hook-pre-tool >/dev/null 2>&1
status=$?
if [ "$status" -eq 2 ]; then
  ok "custom deny-read policy overrides a Read template exception"
else
  not_ok "custom deny-read policy overrides a Read template exception (expected 2, got $status)"
fi
printf '%s' '{"tool_name":"Bash","tool_input":{"command":"cat sample.env"}}' \
  | AGENT_GUARD_DENY_READ_PATHS="$CUSTOM_TEMPLATE_DENY" \
    "$AG_CLI" hook-pre-tool >/dev/null 2>&1
status=$?
if [ "$status" -eq 2 ]; then
  ok "custom deny-read policy overrides a Bash template exception"
else
  not_ok "custom deny-read policy overrides a Bash template exception (expected 2, got $status)"
fi
printf '%s' '{"tool_name":"Read","tool_input":{"file_path":"secrets/sample.env"}}' \
  | AGENT_GUARD_DENY_READ_PATHS="$CUSTOM_TEMPLATE_DENY" \
    "$AG_CLI" hook-pre-tool >/dev/null 2>&1
status=$?
if [ "$status" -eq 2 ]; then
  ok "custom directory deny overrides a nested template exception"
else
  not_ok "custom directory deny overrides a nested template exception (expected 2, got $status)"
fi

# The same authority holds for the source-module exception: an operator who
# deny-lists `env.d.ts` keeps it blocked on both hook surfaces.
CUSTOM_MODULE_DENY="$TMP_ROOT/custom-module-deny.txt"
printf '%s\n' 'env.d.ts' >"$CUSTOM_MODULE_DENY"
printf '%s' '{"tool_name":"Read","tool_input":{"file_path":"env.d.ts"}}' \
  | AGENT_GUARD_DENY_READ_PATHS="$CUSTOM_MODULE_DENY" \
    "$AG_CLI" hook-pre-tool >/dev/null 2>&1
status=$?
if [ "$status" -eq 2 ]; then
  ok "custom deny-read policy overrides a Read source-module exception"
else
  not_ok "custom deny-read policy overrides a Read source-module exception (expected 2, got $status)"
fi
printf '%s' '{"tool_name":"Bash","tool_input":{"command":"cat env.d.ts"}}' \
  | AGENT_GUARD_DENY_READ_PATHS="$CUSTOM_MODULE_DENY" \
    "$AG_CLI" hook-pre-tool >/dev/null 2>&1
status=$?
if [ "$status" -eq 2 ]; then
  ok "custom deny-read policy overrides a Bash source-module exception"
else
  not_ok "custom deny-read policy overrides a Bash source-module exception (expected 2, got $status)"
fi

# Loop-level fail-closed: a bad-ERE entry placed AFTER a valid one must still
# hard-block, even for a command that matches neither entry. This distinguishes
# the real behavior (the scan reaches the bad entry and exits 2) from a
# silent-skip regression where the bad entry is `continue`d and the command,
# matching no valid entry, would slip through allowed.
MULTI_READ_FILE="$TMP_ROOT/multi-deny-read.txt"
printf '%s\n' '.env' 'x\' >"$MULTI_READ_FILE"
printf '%s' '{"tool_name":"Bash","tool_input":{"command":"echo hi"}}' \
  | AGENT_GUARD_DENY_READ_PATHS="$MULTI_READ_FILE" \
    "$AG_CLI" hook-pre-tool >/dev/null 2>&1
status=$?
if [ "$status" -eq 2 ]; then
  ok "deny-read-paths loop fails closed when a bad entry follows a valid one"
else
  not_ok "deny-read-paths loop fails closed when a bad entry follows a valid one (expected 2, got $status)"
fi

# --- string-encoded tool_input is normalized, not silently skipped ----------
# A host may serialize tool_input as a JSON string. Without normalization every
# .tool_input.<field> extraction errors and yields empty, so the scan no-ops
# (fail-open). hook_pre_tool decodes a string tool_input back into an object so
# the existing checks still see the real fields. These cases take plain JSON, a
# single subcommand, and assert only on exit status, so they use the
# expect_json_status helper like the rest of the hook-pre-tool table.
expect_json_status 2 "object tool_input blocks a deny pattern (baseline)" \
  '{"tool_name":"Bash","tool_input":{"command":"printenv"}}' \
  hook-pre-tool
expect_json_status 2 "string-encoded tool_input blocks a deny pattern (no fail-open)" \
  '{"tool_name":"Bash","tool_input":"{\"command\":\"printenv\"}"}' \
  hook-pre-tool
# The normalization lives in hook_pre_tool before the per-tool dispatch, so it
# must also rescue content-scanning tools, not just Bash. A string-encoded Write
# whose decoded content holds a secret must block (without the fix, extracting
# .tool_input.content errors -> empty content -> scan finds nothing -> fail-open).
expect_json_status 2 "string-encoded Write tool_input with a secret is blocked" \
  '{"tool_name":"Write","tool_input":"{\"file_path\":\"app.txt\",\"content\":\"AGENT_GUARD_TEST_SECRET\"}"}' \
  hook-pre-tool
# Benign string-encoded commands/writes stay allowed (normalization does not over-block).
expect_json_status 0 "benign string-encoded tool_input is allowed" \
  '{"tool_name":"Bash","tool_input":"{\"command\":\"ls\"}"}' \
  hook-pre-tool
expect_json_status 0 "benign string-encoded Write tool_input is allowed" \
  '{"tool_name":"Write","tool_input":"{\"file_path\":\"app.txt\",\"content\":\"example_token\"}"}' \
  hook-pre-tool
# Only a string that decodes to an *object* is substituted. A non-object string
# (plain text, or JSON decoding to an array/scalar) is left UNCHANGED -- coercing
# it to {} would drop the leaf for the generic `.tool_input // {} | .. | strings`
# scanners (see the regression guard below). For Bash the precise .command
# extractor simply finds no field on a raw string, so there is nothing to scan.
expect_json_status 0 "non-JSON string Bash tool_input is allowed (no command to scan)" \
  '{"tool_name":"Bash","tool_input":"not json at all"}' \
  hook-pre-tool
expect_json_status 0 "array-decoding string Bash tool_input is allowed (no command to scan)" \
  '{"tool_name":"Bash","tool_input":"[1,2,3]"}' \
  hook-pre-tool
# Regression guard (P1, PR #60 review): a raw-string tool_input MUST still reach
# the generic scanners. mcp__*/WebFetch/WebSearch route through
# `.tool_input // {} | .. | strings`, which inspects the raw string leaf, so a
# string-encoded secret -- whether plain text or a JSON array/scalar that does
# not decode to an object -- must still block. Coercing such input to {} (the
# original R12 attempt) dropped the leaf and let a bare secret through.
expect_json_status 2 "raw-string MCP tool_input with a secret is blocked (no coerce-to-{} fail-open)" \
  '{"tool_name":"mcp__server__tool","tool_input":"AGENT_GUARD_TEST_SECRET"}' \
  hook-pre-tool
expect_json_status 2 "array-encoded-string MCP tool_input with a secret is blocked" \
  '{"tool_name":"mcp__server__tool","tool_input":"[\"AGENT_GUARD_TEST_SECRET\"]"}' \
  hook-pre-tool

# --- gitleaks not installed -----------------------------------------------

NO_GITLEAKS_BIN="$TMP_ROOT/no-gitleaks-bin"
mkdir -p "$NO_GITLEAKS_BIN"
ln -s "$REAL_SH" "$NO_GITLEAKS_BIN/sh"
ln -s "$REAL_DIRNAME" "$NO_GITLEAKS_BIN/dirname"
ln -s "$REAL_PWD" "$NO_GITLEAKS_BIN/pwd"
ln -s "$(command -v awk)" "$NO_GITLEAKS_BIN/awk"
for no_gitleaks_tool in sleep wc tr rm mkdir rmdir setsid perl; do
  no_gitleaks_tool_path=$(command -v "$no_gitleaks_tool" 2>/dev/null || :)
  [ -n "$no_gitleaks_tool_path" ] \
    && ln -s "$no_gitleaks_tool_path" "$NO_GITLEAKS_BIN/$no_gitleaks_tool"
done
AGENT_GUARD_GITLEAKS_BIN=/nonexistent/gitleaks PATH="$NO_GITLEAKS_BIN" \
  "$AG_CLI" scan-path "$CLEAN_DIR" >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 3 ]; then
  ok "scan-path reports unavailable when gitleaks is missing"
else
  not_ok "scan-path reports unavailable when gitleaks is missing (expected 3, got $status)"
fi

fi # end of part 1, first span
# The scanner groups below are self-contained suites; parts 2 (the readiness
# cache, over 9 minutes alone) and 3 split them so the native redactor jobs stay
# well under their time limit.
if in_part 3; then
run_expect 0 "direct scan dependency statuses and recovery" \
  "$REAL_SH" "$ROOT/tests/direct-scan-status.sh"
run_expect 0 "regular and linked executable paths select the same payload" \
  "$REAL_SH" "$ROOT/tests/script-location.sh"
run_expect 0 "deterministic gitleaks resolution and capability diagnostics" \
  "$REAL_SH" "$ROOT/tests/gitleaks-resolution.sh"
run_expect 0 "AGENT_GUARD_BIN_DIR is read as the gitleaks directory only while deprecated, with a notice" \
  "$REAL_SH" "$ROOT/tests/gitleaks-bin-dir-deprecation.sh"
run_expect 0 "a secret scan that did not run blocks by default and other infrastructure failures stay open" \
  "$REAL_SH" "$ROOT/tests/scan-failure-default.sh"
run_expect 0 "agent-facing commands take a looser setting only from the personal settings file" \
  "$REAL_SH" "$ROOT/tests/personal-settings.sh"
run_expect 0 "personal file checks read each node with one ls and give the earlier verdicts" \
  "$REAL_SH" "$ROOT/tests/mask-allow-source.sh"
# About 60 hook runs. Partition 4, not 1 with tests/policy-packs.sh: partition
# 1 is the heaviest macOS job (see CONTRIBUTING.md#test-partitions).
run_expect 0 "policy pack mask rules hide matched output text after the built-in masking on both hosts, keep checked fields, mask everything past the limits, and never pass an output they could not check" \
  "$REAL_SH" "$ROOT/tests/policy-pack-mask.sh"
run_expect 0 "completed scanner probes retain their status after parent scheduling delay" \
  "$REAL_SH" "$ROOT/tests/gitleaks-probe-completion.sh"
run_expect 0 "unreaped completed scanner probes retain their exit status" \
  "$REAL_SH" "$ROOT/tests/gitleaks-probe-zombie.sh"
fi # end of part 3, first span
if in_part 2; then
run_expect 0 "gitleaks readiness cache reuses only a fresh verdict for the same binary" \
  env AGENT_GUARD_TEST_REAL_GITLEAKS="$REAL_GITLEAKS" \
  "$REAL_SH" "$ROOT/tests/gitleaks-probe-cache.sh"
fi # end of part 2
if in_part 3; then
run_expect 0 "gitleaks clean-verdict cache skips only an identical clean scan (#407)" \
  "$REAL_SH" "$ROOT/tests/gitleaks-clean-cache.sh"
run_expect 0 "scan input comes from a private file and a scan killed by a signal runs once more" \
  "$REAL_SH" "$ROOT/tests/scan-input-signal.sh"
run_expect 0 "hook input is scanned without a repository's .gitleaksignore, and scans of the repository's own files apply it" \
  env AGENT_GUARD_TEST_REAL_GITLEAKS="$REAL_GITLEAKS" \
  "$REAL_SH" "$ROOT/tests/gitleaksignore-scope.sh"
run_expect 0 "hook input is scanned without the inline allow comment, and scans of the repository's own files honor it" \
  env AGENT_GUARD_TEST_REAL_GITLEAKS="$REAL_GITLEAKS" \
  "$REAL_SH" "$ROOT/tests/gitleaks-allow-scope.sh"
run_expect 0 "the opt-in warm-helper client gets every scan only when enabled, and a failing client is never clean (#537)" \
  "$REAL_SH" "$ROOT/tests/gitleaks-helper-routing.sh"
run_expect 0 "setup and manifest hook outcome contracts" \
  "$REAL_SH" "$ROOT/tests/hook-outcome-contract.sh"
fi # end of part 3, second span
if in_part 1; then

# Reuse NO_GITLEAKS_BIN: jq must remain reachable so setup can report jq ok
# while gitleaks is missing.
ln -sf "$(command -v jq)" "$NO_GITLEAKS_BIN/jq"
ln -sf "$(command -v git)" "$NO_GITLEAKS_BIN/git"
ln -sf "$(command -v head)" "$NO_GITLEAKS_BIN/head"
ln -sf "$(command -v command)" "$NO_GITLEAKS_BIN/command" 2>/dev/null || true
ln -sf "$(command -v uname)" "$NO_GITLEAKS_BIN/uname" 2>/dev/null || true

AGENT_GUARD_GITLEAKS_BIN=/nonexistent/gitleaks PATH="$NO_GITLEAKS_BIN" \
  "$AG_CLI" setup >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 1 ]; then
  ok "setup exits 1 when gitleaks missing"
else
  not_ok "setup exits 1 when gitleaks missing (expected 1, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

AGENT_GUARD_GITLEAKS_BIN=/nonexistent/gitleaks PATH="$NO_GITLEAKS_BIN" \
  "$AG_CLI" setup --install >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "setup --install without --gitleaks-checksum exits 2"
else
  not_ok "setup --install without --gitleaks-checksum exits 2 (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# setup is a readiness command, so a missing git executable must affect its
# status even when jq and a compatible gitleaks are already present. The
# --install path must not report success merely because no gitleaks download is
# needed.
NO_GIT_BIN="$TMP_ROOT/no-git-bin"
mkdir -p "$NO_GIT_BIN"
for no_git_tool in sh dirname pwd jq head awk mktemp sleep wc tr rm mkdir rmdir setsid perl; do
  no_git_tool_path=$(command -v "$no_git_tool" 2>/dev/null || :)
  [ -n "$no_git_tool_path" ] && ln -s "$no_git_tool_path" "$NO_GIT_BIN/$no_git_tool"
done
run_expect 1 "setup exits 1 when git is missing" \
  env PATH="$NO_GIT_BIN" AGENT_GUARD_GITLEAKS_BIN="$MOCK_BIN/gitleaks" \
  "$AG_CLI" setup
run_expect 1 "setup --install still exits 1 when git is missing" \
  env PATH="$NO_GIT_BIN" AGENT_GUARD_GITLEAKS_BIN="$MOCK_BIN/gitleaks" \
  "$AG_CLI" setup --install

# Without gitleaks, PreToolUse still runs its path and pattern checks (#506),
# which use the base POSIX tools every supported machine has, as does the
# check of the personal settings file the shim writes (it resolves the link in
# this HOME's path and asks git whether the working directory is in a
# repository). Only gitleaks stays missing from this PATH.
for no_gitleaks_tool in cat cut date git grep id ls mktemp od readlink sed sort stat tail uname uniq; do
  no_gitleaks_tool_path=$(command -v "$no_gitleaks_tool" 2>/dev/null || :)
  [ -n "$no_gitleaks_tool_path" ] \
    && ln -sf "$no_gitleaks_tool_path" "$NO_GITLEAKS_BIN/$no_gitleaks_tool"
done

DEGRADED_WARNING_DIR="$TESTTMP/degraded-warnings"
mkdir -p "$DEGRADED_WARNING_DIR"
printf '%s' '{"session_id":"degraded-session","tool_name":"Bash","tool_input":{"command":"brew install gitleaks"}}' \
  | AGENT_GUARD_WARNING_DIR="$DEGRADED_WARNING_DIR" AGENT_GUARD_INFRA_FAILURE_MODE=open \
    AGENT_GUARD_GITLEAKS_BIN=/nonexistent/gitleaks PATH="$NO_GITLEAKS_BIN" \
    "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 0 ] && grep -q 'DEGRADED' "$ERR" && grep -q 'setup-agent-guard' "$ERR" \
   && grep -q 'AGENT_GUARD_INFRA_FAILURE_MODE=open' "$ERR"; then
  ok "hook degrades open with an actionable setup warning when dependencies are missing"
else
  not_ok "hook degrades open with an actionable setup warning (status $status)"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi

codex_setup_ref="\$setup-agent-guard"
claude_setup_ref='/agent-guard:setup-agent-guard'

printf '%s' '{"tool_name":"Bash","tool_input":{"command":"brew install gitleaks"}}' \
  | AGENT_GUARD_HOOK_HOST=codex AGENT_GUARD_INFRA_FAILURE_MODE=open AGENT_GUARD_GITLEAKS_BIN=/nonexistent/gitleaks PATH="$NO_GITLEAKS_BIN" \
    "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 0 ] \
   && grep -q 'DEGRADED' "$ERR" \
   && grep -Fq "$codex_setup_ref" "$ERR" \
   && ! grep -Fq "$claude_setup_ref" "$ERR"; then
  ok "Codex hook degrades open with Codex setup guidance"
else
  not_ok "Codex hook degraded mode uses Codex setup guidance (status $status)"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi

printf '%s' '{"tool_name":"Bash","tool_input":{"command":"brew install gitleaks"}}' \
  | AGENT_GUARD_HOOK_HOST=claude AGENT_GUARD_INFRA_FAILURE_MODE=open AGENT_GUARD_GITLEAKS_BIN=/nonexistent/gitleaks PATH="$NO_GITLEAKS_BIN" \
    "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 0 ] \
   && grep -q 'DEGRADED' "$ERR" \
   && grep -Fq "$claude_setup_ref" "$ERR" \
   && ! grep -Fq "$codex_setup_ref" "$ERR"; then
  ok "Claude hook degrades open with Claude setup guidance"
else
  not_ok "Claude hook degraded mode uses Claude setup guidance (status $status)"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi

printf '%s' '{"session_id":"degraded-session","tool_name":"Bash","tool_input":{"command":"echo clean"}}' \
  | AGENT_GUARD_WARNING_DIR="$DEGRADED_WARNING_DIR" AGENT_GUARD_INFRA_FAILURE_MODE=open \
    AGENT_GUARD_GITLEAKS_BIN=/nonexistent/gitleaks PATH="$NO_GITLEAKS_BIN" \
    "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 0 ] && [ ! -s "$ERR" ] && [ ! -s "$OUT" ]; then
  ok "degraded dependency warning does not repeat within the interval"
else
  not_ok "degraded dependency warning does not repeat within the interval"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi

# #509: the open notice repeats once HOOK_WARNING_INTERVAL_SECONDS (600) have
# passed since the time its marker records, and stays quiet inside that
# window. The cases rewrite the recorded time instead of waiting for the clock.
# This PATH keeps jq, git and date but has no gitleaks, so the notice must name
# gitleaks; Claude must carry it as a user-visible systemMessage in the one
# JSON object the hook writes, and Codex keeps the model-facing channel only.
INTERVAL_BIN="$TMP_ROOT/interval-no-gitleaks-bin"
mkdir -p "$INTERVAL_BIN"
# ls and readlink let the CLI check the personal settings file the shim writes.
for interval_tool in sh dirname pwd awk jq git date sleep wc tr rm mkdir rmdir \
    setsid perl cat mktemp head tail id uname stat sed grep od cut sort xargs find chmod ls readlink; do
  interval_tool_path=$(PATH=$ORIGINAL_PATH command -v "$interval_tool" 2>/dev/null || :)
  [ -n "$interval_tool_path" ] && ln -s "$interval_tool_path" "$INTERVAL_BIN/$interval_tool"
done
INTERVAL_WARN_DIR="$TESTTMP/interval-warnings"
# The support log refuses a state directory with a symlinked component, and the
# macOS TMPDIR lives under /var -> /private/var; resolve it so logging stays on.
INTERVAL_STATE_HOME="$(CDPATH= cd -- "$TESTTMP" && pwd -P)/interval-state"
interval_hook() { # $1 host, $2 subcommand, $3 session, $4 log mode
  case "$2" in
    hook-pre-tool) interval_json='{"tool_name":"Bash","tool_input":{"command":"echo clean"}}' ;;
    hook-post-tool) interval_json='{"tool_name":"Bash","tool_input":{"command":"echo clean"},"tool_response":{"stdout":"clean"}}' ;;
    hook-post-tool-failure) interval_json='{"tool_name":"Bash","tool_input":{"command":"false"},"error":"failed"}' ;;
    hook-user-prompt) interval_json='{"prompt":"hello"}' ;;
    *) interval_json='{}' ;;
  esac
  printf '%s' "$interval_json" | jq -c --arg s "$3" '. + {session_id: $s}' \
    | env AGENT_GUARD_WARNING_DIR="$INTERVAL_WARN_DIR" AGENT_GUARD_HOOK_HOST="$1" \
        AGENT_GUARD_LOG_MODE="$4" XDG_STATE_HOME="$INTERVAL_STATE_HOME" \
        AGENT_GUARD_INFRA_FAILURE_MODE=open \
        AGENT_GUARD_GITLEAKS_BIN=/nonexistent/gitleaks PATH="$INTERVAL_BIN" \
        "$AG_CLI" "$2" >"$OUT" 2>"$ERR"
}
# The notice must be exactly one JSON document; on Claude it carries a
# systemMessage equal to the model-facing context, on Codex none.
interval_notice_shape() { # $1 host
  [ "$(jq -s 'length' <"$OUT" 2>/dev/null)" = 1 ] || return 1
  grep -q 'AGENT_GUARD_INFRA_FAILURE_MODE=open' "$ERR" || return 1
  case "$1" in
    codex) jq -e 'has("systemMessage") | not' "$OUT" >/dev/null 2>&1 \
             && jq -e '.hookSpecificOutput.additionalContext
                       | test("missing or unusable: gitleaks[.]")' "$OUT" >/dev/null 2>&1 ;;
    *) jq -e '(.systemMessage | test("missing or unusable: gitleaks[.]"))
              and (.hookSpecificOutput == null
                   or .hookSpecificOutput.additionalContext == .systemMessage)' "$OUT" >/dev/null 2>&1 ;;
  esac
}
interval_quiet() {
  [ ! -s "$OUT" ] && [ ! -s "$ERR" ]
}
interval_report() { # $1 label, $2 status, $3 check
  if [ "$2" -eq 0 ] && "$3" "${4:-}"; then
    ok "$1"
  else
    not_ok "$1 (status $2)"
    sed 's/^/  stdout: /' "$OUT"
    sed 's/^/  stderr: /' "$ERR"
  fi
}
for interval_host in claude codex; do
  for interval_log in off on; do
    interval_session="interval-$interval_host-$interval_log"
    interval_marker="$INTERVAL_WARN_DIR/infrastructure-$interval_session"
    interval_label="$interval_host, logging $interval_log"
    interval_hook "$interval_host" hook-pre-tool "$interval_session" "$interval_log"
    interval_report "degraded notice names gitleaks in one response ($interval_label)" "$?" interval_notice_shape "$interval_host"
    interval_hook "$interval_host" hook-pre-tool "$interval_session" "$interval_log"
    interval_report "degraded notice stays quiet right after it was shown ($interval_label)" "$?" interval_quiet
    # Ten seconds of margin: the hook reads its own clock after this one.
    printf '%s\n' "$(( $(date +%s) - 590 ))" >"$interval_marker"
    interval_hook "$interval_host" hook-pre-tool "$interval_session" "$interval_log"
    interval_report "degraded notice stays quiet inside the 600s interval ($interval_label)" "$?" interval_quiet
    printf '%s\n' "$(( $(date +%s) - 600 ))" >"$interval_marker"
    interval_hook "$interval_host" hook-pre-tool "$interval_session" "$interval_log"
    interval_report "degraded notice repeats once the 600s interval has passed ($interval_label)" "$?" interval_notice_shape "$interval_host"
    interval_hook "$interval_host" hook-pre-tool "$interval_session" "$interval_log"
    interval_report "a repeated degraded notice restarts the interval ($interval_label)" "$?" interval_quiet
  done
  # A marker left empty by an older release, or holding a time ahead of the
  # clock, cannot prove a recent notice, so the notice is due.
  # A zero-led time would be octal arithmetic (0999999999 is a shell error
  # and exit 2), and a FIFO or symlink must never be opened or followed.
  for interval_stale in empty future zero-led fifo symlink; do
    interval_session="interval-$interval_host-$interval_stale"
    interval_marker="$INTERVAL_WARN_DIR/infrastructure-$interval_session"
    case "$interval_stale" in
      empty) : >"$interval_marker" ;;
      future) printf '%s\n' "$(( $(date +%s) + 3600 ))" >"$interval_marker" ;;
      zero-led) printf '%s\n' 0999999999 >"$interval_marker" ;;
      fifo) mkfifo "$interval_marker" ;;
      symlink) : >"$TESTTMP/interval-link-target-$interval_host"
               ln -s "$TESTTMP/interval-link-target-$interval_host" "$interval_marker" ;;
    esac
    # A hang must fail this case, not stall the suite.
    ( interval_hook "$interval_host" hook-pre-tool "$interval_session" off ) &
    interval_pid=$!
    interval_waited=0
    while kill -0 "$interval_pid" 2>/dev/null && [ "$interval_waited" -lt 30 ]; do
      sleep 1
      interval_waited=$((interval_waited + 1))
    done
    kill "$interval_pid" 2>/dev/null
    wait "$interval_pid"
    interval_status=$?
    interval_report "a $interval_stale degraded-notice marker is due ($interval_host)" "$interval_status" interval_notice_shape "$interval_host"
  done
  if [ ! -s "$TESTTMP/interval-link-target-$interval_host" ] && [ -p "$INTERVAL_WARN_DIR/infrastructure-interval-$interval_host-fifo" ]; then
    ok "degraded-notice markers never write through a symlink or into a FIFO ($interval_host)"
  else
    not_ok "degraded-notice markers never write through a symlink or into a FIFO ($interval_host)"
  fi
  # Every hook that publishes the notice writes it in its single response.
  for interval_cmd in hook-post-tool hook-post-tool-failure hook-user-prompt hook-stop; do
    interval_hook "$interval_host" "$interval_cmd" "interval-$interval_host-$interval_cmd" off
    interval_status=$?
    if [ "$interval_host:$interval_cmd" = codex:hook-stop ]; then
      # Codex Stop keeps its stderr-only notice.
      if [ "$interval_status" -eq 0 ] && [ ! -s "$OUT" ] \
         && grep -q 'missing or unusable: gitleaks[.]' "$ERR"; then
        ok "Codex Stop keeps the degraded notice on stderr only"
      else
        not_ok "Codex Stop keeps the degraded notice on stderr only (status $interval_status)"
        sed 's/^/  stdout: /' "$OUT"
        sed 's/^/  stderr: /' "$ERR"
      fi
    else
      interval_report "$interval_cmd writes the degraded notice as one response ($interval_host)" "$interval_status" interval_notice_shape "$interval_host"
    fi
  done
done

# A Stop whose git backstop cannot run (dependencies ready, git missing) uses
# the same notice: shown on Claude, stderr-only on Codex, exit 0 on both.
INTERVAL_NO_GIT_BIN="$TMP_ROOT/interval-no-git-bin"
mkdir -p "$INTERVAL_NO_GIT_BIN"
for interval_tool in "$INTERVAL_BIN"/*; do
  [ "${interval_tool##*/}" = git ] || ln -s "$(readlink "$interval_tool")" "$INTERVAL_NO_GIT_BIN/${interval_tool##*/}"
done
# The scanner comes from PATH: without git the CLI cannot check a personal
# settings file inside this repository, so none may name it.
ln -s "$MOCK_BIN/gitleaks" "$INTERVAL_NO_GIT_BIN/gitleaks"
for interval_host in claude codex; do
  printf '%s' '{"session_id":"interval-stop-git-'"$interval_host"'"}' \
    | env AGENT_GUARD_WARNING_DIR="$INTERVAL_WARN_DIR" AGENT_GUARD_HOOK_HOST="$interval_host" \
        AGENT_GUARD_LOG_MODE=off \
        PATH="$INTERVAL_NO_GIT_BIN" "$AG_CLI" hook-stop >"$OUT" 2>"$ERR"
  interval_status=$?
  case "$interval_host" in
    claude) jq -e -s 'length == 1 and (.[0] | keys == ["systemMessage"])
                      and (.[0].systemMessage | test("git is unavailable"))' "$OUT" >/dev/null 2>&1 ;;
    *) [ ! -s "$OUT" ] ;;
  esac
  interval_shape=$?
  if [ "$interval_status" -eq 0 ] && [ "$interval_shape" -eq 0 ] && grep -q 'git is unavailable' "$ERR"; then
    ok "Stop reports a git backstop that cannot run in its single response ($interval_host)"
  else
    not_ok "Stop reports a git backstop that cannot run in its single response ($interval_host, status $interval_status)"
    sed 's/^/  stdout: /' "$OUT"
    sed 's/^/  stderr: /' "$ERR"
  fi
done

printf '%s' '{"session_id":"degraded-closed","tool_name":"Bash","tool_input":{"command":"echo clean"}}' \
  | AGENT_GUARD_WARNING_DIR="$DEGRADED_WARNING_DIR" \
    AGENT_GUARD_INFRA_FAILURE_MODE=closed \
    AGENT_GUARD_GITLEAKS_BIN=/nonexistent/gitleaks PATH="$NO_GITLEAKS_BIN" \
    "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "missing hook dependencies follow the opt-in closed infrastructure policy"
else
  not_ok "missing hook dependencies follow the opt-in closed infrastructure policy (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# #506: a missing gitleaks or gitleaks config skips only the secret scan. The
# open policy still runs the protected-path and deny-pattern checks, a block
# carries no degraded warning, and the first passing call per session warns.
# The closed policy blocks every call. Stdout is empty or one JSON object,
# also with Claude block capture on (rows with ai_agent). One row per host
# and outcome. Rows that share a session run in file order, so a warns-once
# row follows the row whose warning it expects to be suppressed.
scanner_unavailable_fixtures="$ROOT/tests/fixtures/scanner-unavailable-pre-tool.json"
scanner_unavailable_cases="$TESTTMP/scanner-unavailable-pre-tool.cases"
if jq -e 'type == "array" and length > 0
          and ([.[].host] | index("claude") != null and index("codex") != null)' \
     "$scanner_unavailable_fixtures" >/dev/null \
  && jq -c '.[]' "$scanner_unavailable_fixtures" >"$scanner_unavailable_cases"; then
  ok "scanner-unavailable PreToolUse fixture covers both hosts"
else
  not_ok "scanner-unavailable PreToolUse fixture covers both hosts"
fi
mkdir -p "$TESTTMP/scanner-unavailable-warnings"
while IFS= read -r su_row; do
  su_id=$(printf '%s' "$su_row" | jq -r '.id')
  su_host=$(printf '%s' "$su_row" | jq -r '.host')
  su_mode=$(printf '%s' "$su_row" | jq -r '.mode')
  su_expected=$(printf '%s' "$su_row" | jq -r '.expected_status')
  su_stderr=$(printf '%s' "$su_row" | jq -r '.expected_stderr // empty')
  su_stderr_also=$(printf '%s' "$su_row" | jq -r '.expected_stderr_also // empty')
  su_stdout=$(printf '%s' "$su_row" | jq -r '.expected_stdout // empty')
  su_quiet=$(printf '%s' "$su_row" | jq -r '.expected_quiet // false')
  su_ai_agent=$(printf '%s' "$su_row" | jq -r '.ai_agent // empty')
  su_gitleaks=/nonexistent/gitleaks
  su_config=$PLUGIN_ROOT/config/gitleaks.toml
  if [ "$(printf '%s' "$su_row" | jq -r '.scanner')" = config-missing ]; then
    su_gitleaks=$MOCK_BIN/gitleaks
    su_config=$TESTTMP/missing-gitleaks.toml
  fi
  printf '%s' "$su_row" | jq -c '.event + {session_id: .session}' \
    | env ${su_ai_agent:+AI_AGENT="$su_ai_agent"} \
      AGENT_GUARD_HOOK_HOST="$su_host" \
      AGENT_GUARD_INFRA_FAILURE_MODE="$su_mode" \
      AGENT_GUARD_GITLEAKS_BIN="$su_gitleaks" \
      AGENT_GUARD_GITLEAKS_CONFIG="$su_config" \
      AGENT_GUARD_WARNING_DIR="$TESTTMP/scanner-unavailable-warnings" \
      "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
  su_status=$?
  su_ok=1
  [ "$su_status" -eq "$su_expected" ] || su_ok=0
  [ -z "$su_stderr" ] || grep -Fq -- "$su_stderr" "$ERR" || su_ok=0
  [ -z "$su_stderr_also" ] || grep -Fq -- "$su_stderr_also" "$ERR" || su_ok=0
  [ -z "$su_stdout" ] || grep -Fq -- "$su_stdout" "$OUT" || su_ok=0
  if [ "$su_quiet" = true ] && { [ -s "$OUT" ] || [ -s "$ERR" ]; }; then
    su_ok=0
  fi
  if [ "$su_mode" = open ] && [ "$su_status" -eq 2 ] && grep -q DEGRADED "$ERR"; then
    su_ok=0
  fi
  if [ -s "$OUT" ] \
     && [ "$(jq -s 'map(type) == ["object"]' <"$OUT" 2>/dev/null)" != true ]; then
    su_ok=0
  fi
  if [ "$su_ok" -eq 1 ]; then
    ok "scanner unavailable: $su_id"
  else
    not_ok "scanner unavailable: $su_id (expected $su_expected, got $su_status)"
    sed 's/^/  stdout: /' "$OUT"
    sed 's/^/  stderr: /' "$ERR"
  fi
done <"$scanner_unavailable_cases"

# Malformed hook input is hostile input, not a scanner outage. jq can still
# reject it before an unrelated missing scanner or policy takes the default
# open path, and that rejection must remain visible on every event.
for malformed_missing_case in \
  'hook-pre-tool:PreToolUse' \
  'hook-post-tool:PostToolUse' \
  'hook-stop:Stop'; do
  malformed_missing_cmd=${malformed_missing_case%%:*}
  malformed_missing_event=${malformed_missing_case#*:}
  for malformed_missing_attempt in 1 2; do
    printf '%s' '{broken-json' \
      | AGENT_GUARD_GITLEAKS_BIN=/nonexistent/gitleaks \
        AGENT_GUARD_INFRA_FAILURE_MODE=open \
        AGENT_GUARD_SESSION_ID=malformed-missing-repeat \
        AGENT_GUARD_WARNING_DIR="$TESTTMP/malformed-missing-repeat" \
        PATH="$NO_GITLEAKS_BIN" \
        "$AG_CLI" "$malformed_missing_cmd" >"$OUT" 2>"$ERR"
    malformed_missing_status=$?
    if [ "$malformed_missing_status" -eq 2 ] && [ ! -s "$OUT" ] \
       && grep -q "$malformed_missing_event hook input was not a JSON object" "$ERR"; then
      ok "$malformed_missing_cmd validates before missing gitleaks attempt $malformed_missing_attempt"
    else
      not_ok "$malformed_missing_cmd passes malformed input through missing gitleaks attempt $malformed_missing_attempt (status $malformed_missing_status)"
      sed 's/^/  stdout: /' "$OUT"
      sed 's/^/  stderr: /' "$ERR"
    fi
  done
done

printf '%s' '[]' \
  | AGENT_GUARD_DENY_READ_PATHS="$TESTTMP/missing-deny-read-policy" \
    AGENT_GUARD_INFRA_FAILURE_MODE=open \
    "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
missing_policy_malformed_status=$?
if [ "$missing_policy_malformed_status" -eq 2 ] && [ ! -s "$OUT" ] \
   && grep -q 'PostToolUse hook input was not a JSON object' "$ERR"; then
  ok "post-tool validates malformed input before a missing policy file"
else
  not_ok "post-tool passes malformed input through a missing policy file (status $missing_policy_malformed_status)"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi

# A hook takes a deny-read list only from the personal settings file, and one
# it names that is missing makes the file unusable: PreToolUse refuses every
# call, whatever the infrastructure policy.
printf '%s' '{"session_id":"valid-missing-policy","tool_name":"Read","tool_input":{}}' \
  | AGENT_GUARD_DENY_READ_PATHS="$TESTTMP/missing-deny-read-policy" \
    AGENT_GUARD_INFRA_FAILURE_MODE=open \
    AGENT_GUARD_WARNING_DIR="$TESTTMP/valid-missing-policy-warning" \
    "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
valid_missing_policy_status=$?
if [ "$valid_missing_policy_status" -eq 2 ] \
   && grep -q 'AGENT_GUARD_DENY_READ_PATHS names in the personal settings' "$ERR"; then
  ok "valid hook input with a missing policy named in the personal settings is refused"
else
  not_ok "valid hook input with a missing policy named in the personal settings is not refused (status $valid_missing_policy_status)"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi

HOOK_NO_JQ_BIN="$TMP_ROOT/hook-no-jq-bin"
mkdir -p "$HOOK_NO_JQ_BIN"
# id, ls, stat, uname, readlink and git let the CLI check the personal
# settings file the shim writes.
for hook_no_jq_tool in sh awk dirname pwd id ls stat uname readlink git; do
  ln -s "$(command -v "$hook_no_jq_tool")" "$HOOK_NO_JQ_BIN/$hook_no_jq_tool"
done
mkdir -p "$TESTTMP/hook-no-jq-open" "$TESTTMP/hook-no-jq-closed"
printf '%s' '{broken-json' \
  | PATH="$HOOK_NO_JQ_BIN" \
    AGENT_GUARD_INFRA_FAILURE_MODE=open \
    AGENT_GUARD_SESSION_ID=hook-no-jq-open \
    AGENT_GUARD_WARNING_DIR="$TESTTMP/hook-no-jq-open" \
    "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
hook_no_jq_open_status=$?
if [ "$hook_no_jq_open_status" -eq 0 ] \
   && grep -q 'AGENT_GUARD_INFRA_FAILURE_MODE=open' "$ERR"; then
  ok "jq-missing hook input retains the default degraded-open policy"
else
  not_ok "jq-missing hook input changes the default degraded-open policy (status $hook_no_jq_open_status)"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi

printf '%s' '{broken-json' \
  | PATH="$HOOK_NO_JQ_BIN" \
    AGENT_GUARD_INFRA_FAILURE_MODE=closed \
    AGENT_GUARD_SESSION_ID=hook-no-jq-closed \
    AGENT_GUARD_WARNING_DIR="$TESTTMP/hook-no-jq-closed" \
    "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
hook_no_jq_closed_status=$?
if [ "$hook_no_jq_closed_status" -eq 2 ] \
   && grep -q 'AGENT_GUARD_INFRA_FAILURE_MODE=closed' "$ERR"; then
  ok "jq-missing hook input retains the opt-in degraded-closed policy"
else
  not_ok "jq-missing hook input changes the opt-in degraded-closed policy (status $hook_no_jq_closed_status)"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi

HOOK_NO_AWK_BIN="$TMP_ROOT/hook-no-awk-bin"
mkdir -p "$HOOK_NO_AWK_BIN" "$TESTTMP/hook-no-awk-open"
for hook_no_awk_tool in sh jq dirname pwd; do
  ln -s "$(command -v "$hook_no_awk_tool")" "$HOOK_NO_AWK_BIN/$hook_no_awk_tool"
done
# Without awk the CLI cannot check a personal settings file, so the scanner
# comes from PATH and the call has the default policy: it blocks.
ln -s "$MOCK_BIN/gitleaks" "$HOOK_NO_AWK_BIN/gitleaks"
printf '%s' '{"session_id":"hook-no-awk","tool_name":"Read","tool_input":{}}' \
  | PATH="$HOOK_NO_AWK_BIN" \
    AGENT_GUARD_WARNING_DIR="$TESTTMP/hook-no-awk-open" \
    "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
hook_no_awk_status=$?
if [ "$hook_no_awk_status" -eq 2 ] \
   && grep -q 'missing or unusable: awk[,.]' "$ERR"; then
  ok "hook readiness treats the portable fallback awk as a required dependency"
else
  not_ok "hook readiness ignores a missing portable fallback awk (status $hook_no_awk_status)"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi

INACTIVE_POLICY="$TESTTMP/inactive-deny-read-policy.txt"
printf ' \r\n\t# interrupted policy extraction\r\n' >"$INACTIVE_POLICY"
printf '%s' '{"session_id":"inactive-policy","tool_name":"Bash","tool_input":{"command":"echo clean"}}' \
  | AGENT_GUARD_INFRA_FAILURE_MODE=closed \
    AGENT_GUARD_DENY_READ_PATHS="$INACTIVE_POLICY" \
    AGENT_GUARD_GITLEAKS_BIN="$MOCK_BIN/gitleaks" \
    "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "hook dependencies reject a policy file with no active rules"
else
  not_ok "inactive hook policy follows the closed infrastructure policy (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

EXEC_NOT_RUN="$TESTTMP/exec-not-run.txt"
AGENT_GUARD_GITLEAKS_BIN=/nonexistent/gitleaks PATH="$NO_GITLEAKS_BIN" \
  "$AG_CLI" exec -- sh -c 'printf ran >"$1"' _ "$EXEC_NOT_RUN" >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ] && [ ! -e "$EXEC_NOT_RUN" ]; then
  ok "exec fails closed before running a command when masking dependencies are missing"
else
  not_ok "exec missing-dependency preflight prevents execution (status $status)"
fi

PRIVATE_GL_DIR="$TESTTMP/private-gitleaks-bin"
mkdir -p "$PRIVATE_GL_DIR"
cp "$ROOT/tests/fixtures/mock-gitleaks" "$PRIVATE_GL_DIR/gitleaks"
chmod +x "$PRIVATE_GL_DIR/gitleaks"
AGENT_GUARD_GITLEAKS_BIN_DIR="$PRIVATE_GL_DIR" PATH="$NO_GITLEAKS_BIN" \
  "$AG_CLI" check >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 0 ] && grep -q 'gitleaks 8.30.1' "$ERR"; then
  ok "check discovers gitleaks in Agent Guard's private install directory"
else
  not_ok "check discovers privately installed gitleaks (status $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# --- extract_patch_added_lines via apply_patch dialects -------------------

expect_json_status 0 "*** Delete File: hunk produces no scannable content" \
  '{"tool_name":"apply_patch","tool_input":{"patch":"*** Begin Patch\n*** Delete File: secrets.json\n*** End Patch"}}' \
  hook-pre-tool

expect_json_status 2 "*** Update File: hunk added line is scanned" \
  '{"tool_name":"apply_patch","tool_input":{"patch":"*** Begin Patch\n*** Update File: x\n@@\n context\n+AGENT_GUARD_TEST_SECRET\n*** End Patch"}}' \
  hook-pre-tool

expect_json_status 0 "*** Update File: context-only hunk is allowed" \
  '{"tool_name":"apply_patch","tool_input":{"patch":"*** Begin Patch\n*** Update File: x\n@@\n context line\n-removed\n*** End Patch"}}' \
  hook-pre-tool

# --- MCP edge cases -------------------------------------------------------

expect_json_status 0 "MCP input without secret passes" \
  '{"tool_name":"mcp__server__tool","tool_input":{"prompt":"hello"}}' \
  hook-pre-tool

expect_json_status 2 "MCP input with secret in nested object is blocked" \
  '{"tool_name":"mcp__server__tool","tool_input":{"config":{"auth":{"token":"AGENT_GUARD_TEST_SECRET"}}}}' \
  hook-pre-tool

# --- "could not scan" is distinguishable from "found a secret" -------------
# Direct scan commands retain exit 3. At a hook boundary, infrastructure
# failures follow AGENT_GUARD_INFRA_FAILURE_MODE (unset: closed for a secret
# scan that did not run, open for the rest), while a real detection blocks.

mkdir -p "$TMP_ROOT/not-a-repo"
# Canonicalize: $TMPDIR often ends in a slash, so "$TMP_ROOT/not-a-repo" can
# carry a `//` that the binary's own `pwd` normalizes away. Compare like for
# like, otherwise the message assertion below fails on punctuation.
NON_REPO_DIR=$(CDPATH= cd -- "$TMP_ROOT/not-a-repo" && pwd)
(
  cd "$NON_REPO_DIR" || exit 2
  "$AG_CLI" scan-staged >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 3 ]; then
  ok "scan-staged exits 3 (cannot scan) outside a git work tree"
else
  not_ok "scan-staged exits 3 (cannot scan) outside a git work tree (expected 3, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

CANNOT_SCAN_ERR="$TESTTMP/cannot-scan-err"
CANNOT_SCAN_ERR_SECOND="$TESTTMP/cannot-scan-err-second"
CANNOT_SCAN_WARN_DIR="$TESTTMP/cannot-scan-warnings"
(
  cd "$NON_REPO_DIR" || exit 2
  jq -nc --arg cwd "$NON_REPO_DIR" \
    '{session_id:"cannot-scan-session",tool_name:"Bash",tool_input:{command:"git commit -m x"},cwd:$cwd}' \
    | AGENT_GUARD_WARNING_DIR="$CANNOT_SCAN_WARN_DIR" \
      "$AG_CLI" hook-pre-tool >"$OUT" 2>"$CANNOT_SCAN_ERR"
)
status=$?
if [ "$status" -eq 0 ]; then
  ok "commit from a non-repo cwd follows the default open infrastructure policy"
else
  not_ok "commit from a non-repo cwd follows the default open infrastructure policy (expected 0, got $status)"
  sed 's/^/  stderr: /' "$CANNOT_SCAN_ERR"
fi

if grep -q 'could not scan' "$CANNOT_SCAN_ERR" \
  && grep -Fq "$NON_REPO_DIR" "$CANNOT_SCAN_ERR"; then
  ok "unscannable commit names the reason and the directory"
else
  not_ok "unscannable commit names the reason and the directory"
  sed 's/^/  stderr: /' "$CANNOT_SCAN_ERR"
fi

# Operators filter stderr on the `agent-guard: ` prefix, so a message that drops
# the colon is invisible to them no matter how well worded it is.
if grep -q '^agent-guard: could not scan' "$CANNOT_SCAN_ERR"; then
  ok "unscannable commit message keeps the agent-guard: prefix"
else
  not_ok "unscannable commit message keeps the agent-guard: prefix"
  sed 's/^/  stderr: /' "$CANNOT_SCAN_ERR"
fi

if grep -q 'scan-staged' "$CANNOT_SCAN_ERR"; then
  not_ok "unscannable commit message does not name an internal subcommand"
  sed 's/^/  stderr: /' "$CANNOT_SCAN_ERR"
else
  ok "unscannable commit message does not name an internal subcommand"
fi

if grep -q 'secret-like' "$CANNOT_SCAN_ERR"; then
  not_ok "unscannable commit is not reported as a secret detection"
  sed 's/^/  stderr: /' "$CANNOT_SCAN_ERR"
else
  ok "unscannable commit is not reported as a secret detection"
fi

if grep -q 'continuing because AGENT_GUARD_INFRA_FAILURE_MODE=open' "$CANNOT_SCAN_ERR"; then
  ok "default open infrastructure policy is explicit in the warning"
else
  not_ok "default open infrastructure policy is explicit in the warning"
  sed 's/^/  stderr: /' "$CANNOT_SCAN_ERR"
fi

(
  cd "$NON_REPO_DIR" || exit 2
  jq -nc --arg cwd "$NON_REPO_DIR" \
    '{session_id:"cannot-scan-session",tool_name:"Bash",tool_input:{command:"git push origin main"},cwd:$cwd}' \
    | AGENT_GUARD_WARNING_DIR="$CANNOT_SCAN_WARN_DIR" \
      "$AG_CLI" hook-pre-tool >"$OUT" 2>"$CANNOT_SCAN_ERR_SECOND"
)
status=$?
if [ "$status" -eq 0 ] \
   && ! grep -q 'continuing because AGENT_GUARD_INFRA_FAILURE_MODE=open' "$CANNOT_SCAN_ERR_SECOND"; then
  ok "infrastructure policy warning is deduplicated once per session"
else
  not_ok "infrastructure policy warning is deduplicated once per session"
  sed 's/^/  stderr: /' "$CANNOT_SCAN_ERR_SECOND"
fi

(
  cd "$NON_REPO_DIR" || exit 2
  jq -nc --arg cwd "$NON_REPO_DIR" \
    '{session_id:"cannot-scan-closed",tool_name:"Bash",tool_input:{command:"git commit -m x"},cwd:$cwd}' \
    | AGENT_GUARD_WARNING_DIR="$CANNOT_SCAN_WARN_DIR" \
      AGENT_GUARD_INFRA_FAILURE_MODE=closed \
      "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 2 ]; then
  ok "closed infrastructure policy blocks an unscannable commit"
else
  not_ok "closed infrastructure policy blocks an unscannable commit (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

DETECTION_REPO="$TMP_ROOT/detection-repo"
DETECTION_ERR="$TESTTMP/detection-err"
mkdir -p "$DETECTION_REPO"
(
  cd "$DETECTION_REPO" || exit 2
  git init -q
  git config user.email t@e
  git config user.name t
  printf '%s\n' "AGENT_GUARD_TEST_SECRET" > leak.txt
  git add leak.txt
  jq -nc --arg cwd "$DETECTION_REPO" \
    '{tool_name:"Bash",tool_input:{command:"git commit -m x"},cwd:$cwd}' \
    | "$AG_CLI" hook-pre-tool >"$OUT" 2>"$DETECTION_ERR"
)
status=$?
if [ "$status" -eq 2 ]; then
  ok "commit with a staged secret is still blocked"
else
  not_ok "commit with a staged secret is still blocked (expected 2, got $status)"
  sed 's/^/  stderr: /' "$DETECTION_ERR"
fi

if grep -q 'secret-like' "$DETECTION_ERR" \
  && ! grep -q 'could not scan' "$DETECTION_ERR"; then
  ok "secret detection is reported as a detection, not as a scan failure"
else
  not_ok "secret detection is reported as a detection, not as a scan failure"
  sed 's/^/  stderr: /' "$DETECTION_ERR"
fi

# --- install.sh git-hooks safety ------------------------------------------

run_expect 0 "native git hook fails closed with remedies after agent-guard is removed" \
  sh "$ROOT/tests/git-hook-missing-cli.sh"

EMPTY_TEMPLATE="$TMP_ROOT/empty-git-template"
mkdir -p "$EMPTY_TEMPLATE"

INSTALL_REPO="$TMP_ROOT/install-repo"
mkdir -p "$INSTALL_REPO"
(
  cd "$INSTALL_REPO" || exit 2
  # Use an empty template so this case validates the no-existing-hook path.
  git init -q --template="$EMPTY_TEMPLATE"
  git config user.email t@e
  git config user.name t
  "$ROOT/install.sh" git-hooks >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 0 ]; then
  ok "install.sh git-hooks succeeds in a clean repo"
else
  not_ok "install.sh git-hooks succeeds in a clean repo (expected 0, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi
configured=$(cd "$INSTALL_REPO" && git config --get core.hooksPath || true)
if [ "$configured" = "githooks" ]; then
  ok "install.sh sets core.hooksPath=githooks"
else
  not_ok "install.sh sets core.hooksPath=githooks (got: $configured)"
fi
if [ -x "$INSTALL_REPO/githooks/pre-commit" ]; then
  ok "install.sh writes an executable githooks/pre-commit"
else
  not_ok "install.sh writes an executable githooks/pre-commit"
fi
(
  cd "$INSTALL_REPO" || exit 2
  printf '%s\n' "AGENT_GUARD_TEST_SECRET" > leak.txt
  git add leak.txt
  git commit -m leak >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -ne 0 ]; then
  ok "installed native git hook blocks a staged secret"
else
  not_ok "installed native git hook blocks a staged secret"
fi

QUOTE_SOURCE="$TMP_ROOT/source-with-quote\"dir"
QUOTE_REPO="$TMP_ROOT/quote-install-repo"
mkdir -p "$QUOTE_SOURCE/plugins/agent-guard/bin" "$QUOTE_REPO"
ln -s "$ROOT/install.sh" "$QUOTE_SOURCE/install.sh"
ln -s "$PLUGIN_ROOT/bin/agent-guard" "$QUOTE_SOURCE/plugins/agent-guard/bin/agent-guard"
(
  cd "$QUOTE_REPO" || exit 2
  git init -q --template="$EMPTY_TEMPLATE"
  git config user.email t@e
  git config user.name t
  "$QUOTE_SOURCE/install.sh" git-hooks >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 0 ] && sh -n "$QUOTE_REPO/githooks/pre-commit"; then
  ok "install.sh quotes generated hook paths safely"
else
  not_ok "install.sh quotes generated hook paths safely (expected install success and shell syntax ok)"
  sed 's/^/  stderr: /' "$ERR"
fi
(
  cd "$QUOTE_REPO" || exit 2
  printf '%s\n' "AGENT_GUARD_TEST_SECRET" > leak.txt
  git add leak.txt
  git commit -m leak >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -ne 0 ]; then
  ok "installed hook works when agent path contains a quote"
else
  not_ok "installed hook works when agent path contains a quote"
fi

CONFLICT_REPO="$TMP_ROOT/conflict-repo"
mkdir -p "$CONFLICT_REPO"
(
  cd "$CONFLICT_REPO" || exit 2
  git init -q --template="$EMPTY_TEMPLATE"
  git config core.hooksPath someone-elses-hooks
  "$ROOT/install.sh" git-hooks >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 2 ]; then
  ok "install.sh refuses to overwrite an existing core.hooksPath"
else
  not_ok "install.sh refuses to overwrite an existing core.hooksPath (expected 2, got $status)"
fi

PRECOMMIT_REPO="$TMP_ROOT/precommit-repo"
PRECOMMIT_CANARY="$TMP_ROOT/precommit-canary"
mkdir -p "$PRECOMMIT_REPO"
(
  cd "$PRECOMMIT_REPO" || exit 2
  git init -q --template="$EMPTY_TEMPLATE"
  git config user.email t@e
  git config user.name t
  mkdir -p .git/hooks
  {
    printf '%s\n' '#!/bin/sh'
    printf 'printf %%s legacy-ran > "%s"\n' "$PRECOMMIT_CANARY"
  } > .git/hooks/pre-commit
  chmod +x .git/hooks/pre-commit
  "$ROOT/install.sh" git-hooks >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 0 ]; then
  ok "install.sh chains an existing .git/hooks/pre-commit"
else
  not_ok "install.sh chains an existing .git/hooks/pre-commit (expected 0, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi
(
  cd "$PRECOMMIT_REPO" || exit 2
  printf '%s\n' ok > README.md
  git add README.md
  git commit -m init >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 0 ] && [ "$(cat "$PRECOMMIT_CANARY" 2>/dev/null)" = "legacy-ran" ]; then
  ok "installed hook runs the pre-existing pre-commit hook"
else
  not_ok "installed hook runs the pre-existing pre-commit hook"
  sed 's/^/  stderr: /' "$ERR"
fi

# Regression: refreshing our own hook must not DROP the legacy chain. The chain
# block is only generated when core.hooksPath was unset, and `git rev-parse
# --git-path hooks/pre-commit` honors core.hooksPath — so a second run cannot
# re-derive the legacy path (it would resolve to THIS hook and chain it to
# itself). The refresh therefore has to preserve the existing block. Ground truth
# is the canary: run install.sh again, commit for real, require the legacy hook
# to still fire.
rm -f "$PRECOMMIT_CANARY"
(
  cd "$PRECOMMIT_REPO" || exit 2
  "$ROOT/install.sh" git-hooks >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 0 ]; then
  ok "install.sh git-hooks re-run succeeds on an already-installed repo"
else
  not_ok "install.sh git-hooks re-run succeeds on an already-installed repo (expected 0, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi
(
  cd "$PRECOMMIT_REPO" || exit 2
  printf '%s\n' ok > SECOND.md
  git add SECOND.md
  git commit -m second >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 0 ] && [ "$(cat "$PRECOMMIT_CANARY" 2>/dev/null)" = "legacy-ran" ]; then
  ok "re-running install.sh keeps the legacy pre-commit chained"
else
  not_ok "re-running install.sh keeps the legacy pre-commit chained (status $status, canary '$(cat "$PRECOMMIT_CANARY" 2>/dev/null)')"
  sed 's/^/  stderr: /' "$ERR"
fi

# --- install.sh refreshes a stale hook and fails closed on a bad config write --
# Regression for #129: a matched-but-stale hook was left byte-identical (no-op
# `:`), and an unchecked `git config core.hooksPath` write printed success even
# when it failed.

# (1) A pre-existing hook that carries our marker but embeds a broken binary
# path must be regenerated in place to point at the freshly-resolved binary.
STALE_HOOK_REPO="$TMP_ROOT/stale-hook-repo"
mkdir -p "$STALE_HOOK_REPO"
(
  cd "$STALE_HOOK_REPO" || exit 2
  git init -q --template="$EMPTY_TEMPLATE"
  git config user.email t@e
  git config user.name t
  mkdir -p githooks
  {
    printf '%s\n' '#!/usr/bin/env sh'
    printf '%s\n' 'set -u'
    printf '%s\n' "exec '/nonexistent/agent-guard' scan-staged"
  } > githooks/pre-commit
  chmod +x githooks/pre-commit
  "$ROOT/install.sh" git-hooks >"$OUT" 2>"$ERR"
)
status=$?
resolved_bin="$ROOT/plugins/agent-guard/bin/agent-guard"
if [ "$status" -eq 0 ] \
   && grep -Fq "$resolved_bin" "$STALE_HOOK_REPO/githooks/pre-commit" \
   && ! grep -Fq '/nonexistent/agent-guard' "$STALE_HOOK_REPO/githooks/pre-commit" \
   && [ -x "$STALE_HOOK_REPO/githooks/pre-commit" ]; then
  ok "install.sh refreshes a stale matched hook to the resolved binary"
else
  not_ok "install.sh refreshes a stale matched hook to the resolved binary (status $status)"
  sed 's/^/  hook: /' "$STALE_HOOK_REPO/githooks/pre-commit" 2>/dev/null
  sed 's/^/  stderr: /' "$ERR"
fi

# Regression: the refreshed hook (rewritten through a mktemp temp file, 0600)
# must end up readable AND executable by group/other, not just the owner. `chmod
# +x` alone would leave it at 711, and a `#!` hook needs read permission to run,
# so in a shared repo other users would hit "Permission denied". The owner-only
# `[ -x ]` check above cannot catch that; assert the full 755 mode here.
hook_mode=$(ls -l "$STALE_HOOK_REPO/githooks/pre-commit" 2>/dev/null | cut -c1-10)
if [ "$hook_mode" = "-rwxr-xr-x" ]; then
  ok "refreshed hook is group/other readable and executable (755, not 711)"
else
  not_ok "refreshed hook is group/other readable and executable (755): got '$hook_mode'"
fi

# (2) A failed `git config core.hooksPath` write must fail closed: non-zero exit
# and no false "configured/installed" success line. The stub forwards every git
# call to the real binary except the one config write, which it fails.
CONFIG_FAIL_REPO="$TMP_ROOT/config-fail-repo"
CONFIG_FAIL_STUB="$TMP_ROOT/config-fail-stub"
mkdir -p "$CONFIG_FAIL_REPO" "$CONFIG_FAIL_STUB"
real_git=$(command -v git)
cat >"$CONFIG_FAIL_STUB/git" <<'STUB'
#!/bin/sh
if [ "$1" = config ] && [ "$2" = core.hooksPath ] && [ "$3" = githooks ]; then
  echo "stub git: simulated config write failure" >&2
  exit 1
fi
exec "$REAL_GIT_BIN" "$@"
STUB
chmod +x "$CONFIG_FAIL_STUB/git"
(
  cd "$CONFIG_FAIL_REPO" || exit 2
  git init -q --template="$EMPTY_TEMPLATE"
  git config user.email t@e
  git config user.name t
  REAL_GIT_BIN="$real_git" PATH="$CONFIG_FAIL_STUB:$PATH" \
    "$ROOT/install.sh" git-hooks >"$OUT" 2>"$ERR"
)
status=$?
config_fail_value=$("$real_git" -C "$CONFIG_FAIL_REPO" config --get core.hooksPath 2>/dev/null || true)
if [ "$status" -ne 0 ] \
   && [ -z "$config_fail_value" ] \
   && ! grep -q 'configured core.hooksPath' "$OUT"; then
  ok "install.sh fails closed when the core.hooksPath write fails"
else
  not_ok "install.sh fails closed when the core.hooksPath write fails (status $status, hooksPath '$config_fail_value')"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi

# (control) A clean fresh install must still succeed and wire core.hooksPath, so
# the two guards above cannot pass by simply rejecting every install.
CONTROL_REPO="$TMP_ROOT/control-install-repo"
mkdir -p "$CONTROL_REPO"
(
  cd "$CONTROL_REPO" || exit 2
  git init -q --template="$EMPTY_TEMPLATE"
  git config user.email t@e
  git config user.name t
  "$ROOT/install.sh" git-hooks >"$OUT" 2>"$ERR"
)
status=$?
control_value=$(cd "$CONTROL_REPO" && git config --get core.hooksPath || true)
if [ "$status" -eq 0 ] && [ "$control_value" = "githooks" ] \
   && [ -x "$CONTROL_REPO/githooks/pre-commit" ]; then
  ok "install.sh clean fresh install still succeeds and wires core.hooksPath"
else
  not_ok "install.sh clean fresh install still succeeds and wires core.hooksPath (status $status, hooksPath '$control_value')"
  sed 's/^/  stderr: /' "$ERR"
fi

run_expect 2 "install.sh unknown subcommand exits 2" "$ROOT/install.sh" not-a-command
run_expect 0 "install.sh check passes" "$ROOT/install.sh" check

RELEASE_TARBALL_DIR="$TMP_ROOT/release-tarball"
mkdir -p "$RELEASE_TARBALL_DIR/out"
run_expect 0 "release tarball builder succeeds" \
  "$ROOT/scripts/build-release-tarball.sh" test "$RELEASE_TARBALL_DIR/agent-guard-test.tar.gz"
tar -xzf "$RELEASE_TARBALL_DIR/agent-guard-test.tar.gz" -C "$RELEASE_TARBALL_DIR/out"
if [ -x "$RELEASE_TARBALL_DIR/out/bin/agent-guard" ] \
   && [ -x "$RELEASE_TARBALL_DIR/out/install.sh" ] \
   && [ -f "$RELEASE_TARBALL_DIR/out/deployment/claude-managed-settings.example.json" ] \
   && cmp -s "$ROOT/README.md" "$RELEASE_TARBALL_DIR/out/README.md" \
   && cmp -s "$ROOT/docs/demo.gif" "$RELEASE_TARBALL_DIR/out/docs/demo.gif" \
   && cmp -s "$ROOT/docs/assets/icon.png" "$RELEASE_TARBALL_DIR/out/docs/assets/icon.png"; then
  ok "release tarball contains the CLI, installer, managed settings, and exact consolidated README with demo and icon"
else
  not_ok "release tarball contains the CLI, installer, managed settings, and exact consolidated README with demo and icon"
fi
run_expect 0 "extracted release installer check resolves the archive layout" \
  sh -c 'cd "$1" && ./install.sh check' _ "$RELEASE_TARBALL_DIR/out"

FORMULA_SHA=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
run_expect 0 "Homebrew formula renderer emits a pinned release" \
  "$ROOT/scripts/render-homebrew-formula.sh" 3.1.0 "$FORMULA_SHA"
formula_output=$(
  "$ROOT/scripts/render-homebrew-formula.sh" 3.1.0 "$FORMULA_SHA"
)
if printf '%s\n' "$formula_output" | grep -q 'libexec.install Dir' \
   && printf '%s\n' "$formula_output" | grep -q 'libexec/".agent-guard-homebrew"' \
   && printf '%s\n' "$formula_output" | grep -q 'agent-guard-3.1.0.tar.gz' \
   && printf '%s\n' "$formula_output" | grep -q 'sha256 "'$FORMULA_SHA'"' \
   && printf '%s\n' "$formula_output" | grep -q 'depends_on "git"' \
   && printf '%s\n' "$formula_output" | grep -q 'depends_on "gitleaks"' \
   && printf '%s\n' "$formula_output" | grep -q 'depends_on "jq"' \
   && printf '%s\n' "$formula_output" | grep -q 'depends_on "perl"' \
   && printf '%s\n' "$formula_output" | grep -q 'system bin/"agent-guard", "check"' \
   && printf '%s\n' "$formula_output" | grep -q 'system bin/"agent-guard", "smoke-test"' \
   && ! printf '%s\n' "$formula_output" | grep -q 'system "#{bin}/agent-guard"'; then
  ok "Homebrew formula pins release, installs CLI dependencies, and checks the guard"
else
  not_ok "Homebrew formula pins release, installs CLI dependencies, and checks the guard"
fi
run_expect 2 "Homebrew formula renderer rejects a malformed checksum" \
  "$ROOT/scripts/render-homebrew-formula.sh" 3.1.0 bad
run_expect 2 "Homebrew formula renderer rejects a malformed version" \
  "$ROOT/scripts/render-homebrew-formula.sh" 3.bad.0 "$FORMULA_SHA"
if grep -q 'render-homebrew-formula.sh.*> agent-guard.rb' "$ROOT/.github/workflows/release.yml" \
   && [ "$(grep -c 'agent-guard.rb' "$ROOT/.github/workflows/release.yml")" -ge 2 ]; then
  ok "release workflow generates and uploads the Homebrew formula"
else
  not_ok "release workflow generates and uploads the Homebrew formula"
fi

# --- githooks/pre-commit invokes scan-staged ------------------------------

HOOK_REPO="$TMP_ROOT/hook-repo"
mkdir -p "$HOOK_REPO"
(
  cd "$HOOK_REPO" || exit 2
  git init -q
  git config user.email t@e
  git config user.name t
  printf '%s\n' "AGENT_GUARD_TEST_SECRET" > leak.txt
  git add leak.txt
  "$ROOT/githooks/pre-commit" >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 1 ]; then
  ok "githooks/pre-commit blocks commits with staged secrets"
else
  not_ok "githooks/pre-commit blocks commits with staged secrets (expected 1, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# --- Codex full-payload routing -------------------------------------------
# Lock the contract against openai/codex's pre-tool-use input schema:
# event keys are PascalCase, payload keys are snake_case, and unknown keys
# (model, permission_mode, session_id, …) must not break routing.
# Bash and apply_patch are the two hook-visible tool_names Codex registers
# in core/src/tools/hook_names.rs; both must route correctly.
expect_json_status 2 "Codex full-payload Bash on .env is blocked" \
  '{"cwd":"/tmp","hook_event_name":"PreToolUse","model":"gpt-5","permission_mode":"default","session_id":"s1","tool_input":{"command":"cat .env"},"tool_name":"Bash","tool_use_id":"u1","transcript_path":null,"turn_id":"t1"}' \
  hook-pre-tool

expect_json_status 2 "Codex full-payload apply_patch with secret is blocked" \
  '{"cwd":"/tmp","hook_event_name":"PreToolUse","model":"gpt-5","permission_mode":"default","session_id":"s1","tool_input":{"patch":"*** Begin Patch\n*** Add File: leak.txt\n+AGENT_GUARD_TEST_SECRET\n*** End Patch"},"tool_name":"apply_patch","tool_use_id":"u2","transcript_path":null,"turn_id":"t1"}' \
  hook-pre-tool

# --- Untracked single-shot scan -------------------------------------------
SHOT_REPO="$TMP_ROOT/shot-repo"
mkdir -p "$SHOT_REPO"
(
  cd "$SHOT_REPO" || exit 2
  git init -q
  git config user.email t@e
  git config user.name t
  printf 'ok\n' > README.md
  git add README.md
  git commit -q -m init
  for i in 1 2 3 4 5; do
    printf 'lorem ipsum %d\n' "$i" > "untracked_$i.txt"
  done
  printf 'AGENT_GUARD_TEST_SECRET\n' >> untracked_3.txt
  "$AG_CLI" scan-working-tree >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 1 ]; then
  ok "scan-working-tree single-shot detects a secret among 5 untracked files"
else
  not_ok "scan-working-tree single-shot detects a secret among 5 untracked files (expected 1, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi
if grep -q 'untracked files' "$ERR"; then
  ok "single-shot scan reports an 'untracked files' label"
else
  not_ok "single-shot scan reports an 'untracked files' label"
  sed 's/^/  stderr: /' "$ERR"
fi

# --- Untracked scan is NUL-safe for non-ASCII filenames (Rank 4) ----------
# git ls-files quotes non-ASCII paths unless core.quotePath=false; a newline
# read loop would also mangle them. The scan must still see this file's secret.
UTF8_REPO="$TMP_ROOT/utf8-repo"
mkdir -p "$UTF8_REPO"
(
  cd "$UTF8_REPO" || exit 2
  git init -q
  git config user.email t@e
  git config user.name t
  printf 'ok\n' > README.md
  git add README.md
  git commit -q -m init
  printf 'AGENT_GUARD_TEST_SECRET\n' > 'café-secret.txt'
  "$AG_CLI" scan-working-tree >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 1 ]; then
  ok "scan-working-tree detects a secret in a non-ASCII untracked filename"
else
  not_ok "scan-working-tree detects a secret in a non-ASCII untracked filename (expected 1, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# --- Untracked scan input limit keeps truncation distinct from failures -----
# `head` closes its input once it captures the sentinel byte. Large producers
# commonly observe that as SIGPIPE, but the bounded byte count — not that
# expected producer status — defines the scan result.
UNTRACKED_LIMIT_REPO="$TMP_ROOT/untracked-limit-repo"
UNTRACKED_LIMIT_MARKER_PART_1=AGENT_GUARD_TEST_
UNTRACKED_LIMIT_MARKER_PART_2=SECRET
UNTRACKED_LIMIT_MARKER=$(printf '%s%s' \
  "$UNTRACKED_LIMIT_MARKER_PART_1" "$UNTRACKED_LIMIT_MARKER_PART_2")
mkdir -p "$UNTRACKED_LIMIT_REPO"
(
  cd "$UNTRACKED_LIMIT_REPO" || exit 2
  git init -q
  git config user.email t@e
  git config user.name t
  printf 'clean\n' >README.md
  git add README.md
  git commit -q -m init
  limit_i=0
  while [ "$limit_i" -lt 100 ]; do
    limit_i=$((limit_i + 1))
    awk 'BEGIN { for (i = 0; i < 40000; i++) printf "x" }' \
      >"oversized-input-$limit_i.txt"
  done
  printf '\n%s\n' "$UNTRACKED_LIMIT_MARKER" >>oversized-input-100.txt
  "$AG_CLI" scan-working-tree >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 3 ] \
   && grep -Eq 'untracked files exceeded the scan input limit of [0-9]+ bytes' "$ERR" \
   && ! grep -Fq 'failed to prepare untracked files for scanning' "$ERR" \
   && ! grep -Eq 'SIGPIPE|signal 13|status 13' "$ERR" \
   && ! grep -Fq 'oversized-input-' "$ERR"; then
  ok "over-limit untracked input reports the intended secret-safe size diagnostic"
else
  not_ok "over-limit untracked input is unavailable without exposing SIGPIPE or paths (expected 3, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# A newline, quote, space, and semicolon in one name lock in the NUL-delimited
# filename transport. A finding proves the producer did not merely skip the
# unusual path; replacing it with clean content then covers the below-limit
# clean result separately.
limit_i=0
while [ "$limit_i" -lt 100 ]; do
  limit_i=$((limit_i + 1))
  rm -f "$UNTRACKED_LIMIT_REPO/oversized-input-$limit_i.txt"
done
UNTRACKED_SPECIAL_NAME=$(printf "line\\nbreak; 'quoted name'.txt")
printf '%s\n' "$UNTRACKED_LIMIT_MARKER" >"$UNTRACKED_LIMIT_REPO/$UNTRACKED_SPECIAL_NAME"
(
  cd "$UNTRACKED_LIMIT_REPO" || exit 2
  "$AG_CLI" scan-working-tree >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 1 ]; then
  ok "untracked scanning preserves a special filename and detects its finding"
else
  not_ok "special-filename untracked input is not skipped (expected 1, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi
printf 'clean special file\n' >"$UNTRACKED_LIMIT_REPO/$UNTRACKED_SPECIAL_NAME"
# Include the per-file separator overhead while staying comfortably below the
# one-third component cap (3,495,253 bytes).
awk 'BEGIN { for (i = 0; i < 3200000; i++) printf "x" }' \
  >"$UNTRACKED_LIMIT_REPO/near-limit-clean.txt"
(
  cd "$UNTRACKED_LIMIT_REPO" || exit 2
  "$AG_CLI" scan-working-tree >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 0 ]; then
  ok "below-limit untracked input scans clean"
else
  not_ok "below-limit untracked input scans clean (expected 0, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# A real file-read failure inside the producer must remain distinguishable from
# the intentional truncation above. Delegate every unrelated cat invocation so
# this fixture exercises only the designated untracked path.
UNTRACKED_FAIL_BIN="$TMP_ROOT/untracked-fail-bin"
mkdir -p "$UNTRACKED_FAIL_BIN"
cat >"$UNTRACKED_FAIL_BIN/cat" <<'STUB'
#!/bin/sh
if [ "${1:-}" = -- ] && [ "${2:-}" = producer-failure.txt ]; then
  printf '%s\n' 'synthetic untracked cat failure' >&2
  exit 71
fi
exec "${AGENT_GUARD_TEST_REAL_CAT:?}" "$@"
STUB
chmod +x "$UNTRACKED_FAIL_BIN/cat"
printf 'clean producer fixture\n' >"$UNTRACKED_LIMIT_REPO/producer-failure.txt"
(
  cd "$UNTRACKED_LIMIT_REPO" || exit 2
  PATH="$UNTRACKED_FAIL_BIN:$PATH" AGENT_GUARD_TEST_REAL_CAT="$REAL_CAT" \
    "$AG_CLI" scan-working-tree >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 3 ] \
   && grep -Fq 'failed to prepare untracked files for scanning' "$ERR" \
   && ! grep -Fq 'synthetic untracked cat failure' "$ERR" \
   && ! grep -Fq 'untracked files exceeded the scan input limit' "$ERR"; then
  ok "genuine untracked file-read failure uses a bounded generic preparation diagnostic"
else
  not_ok "genuine untracked file-read failure stays generic and distinct from the size limit (expected 3, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# Hook policy still decides what an unavailable scan means. The corrected
# classification must not change the established open/closed behavior.
rm -f "$UNTRACKED_LIMIT_REPO/$UNTRACKED_SPECIAL_NAME" \
  "$UNTRACKED_LIMIT_REPO/near-limit-clean.txt" \
  "$UNTRACKED_LIMIT_REPO/producer-failure.txt"
limit_i=0
while [ "$limit_i" -lt 100 ]; do
  limit_i=$((limit_i + 1))
  awk 'BEGIN { for (i = 0; i < 40000; i++) printf "x" }' \
    >"$UNTRACKED_LIMIT_REPO/oversized-policy-input-$limit_i.txt"
done
(
  cd "$UNTRACKED_LIMIT_REPO" || exit 2
  printf '%s' '{"session_id":"untracked-limit-open","stop_hook_active":false}' \
    | AGENT_GUARD_INFRA_FAILURE_MODE=open \
        AGENT_GUARD_WARNING_DIR="$TESTTMP/untracked-limit-open-warn" \
        "$AG_CLI" hook-stop >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 0 ] \
   && grep -Fq 'untracked files exceeded the scan input limit' "$ERR" \
   && grep -Fq 'AGENT_GUARD_INFRA_FAILURE_MODE=open' "$ERR"; then
  ok "over-limit untracked input preserves open hook policy"
else
  not_ok "over-limit untracked input follows open hook policy (expected 0, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi
(
  cd "$UNTRACKED_LIMIT_REPO" || exit 2
  printf '%s' '{"session_id":"untracked-limit-closed","stop_hook_active":false}' \
    | AGENT_GUARD_INFRA_FAILURE_MODE=closed \
        AGENT_GUARD_WARNING_DIR="$TESTTMP/untracked-limit-closed-warn" \
        "$AG_CLI" hook-stop >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 2 ] \
   && grep -Fq 'untracked files exceeded the scan input limit' "$ERR" \
   && grep -Fq 'AGENT_GUARD_INFRA_FAILURE_MODE=closed' "$ERR"; then
  ok "over-limit untracked input preserves closed hook policy"
else
  not_ok "over-limit untracked input follows closed hook policy (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# The env override is the escape hatch for the closed policy above: raising
# the budget scans the same input in full instead of skipping it.
(
  cd "$UNTRACKED_LIMIT_REPO" || exit 2
  AGENT_GUARD_SCAN_INPUT_MAX_BYTES=33554432 \
    "$AG_CLI" scan-working-tree >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 0 ] && ! grep -Fq 'scan input limit' "$ERR"; then
  ok "AGENT_GUARD_SCAN_INPUT_MAX_BYTES lifts the untracked scan input limit"
else
  not_ok "AGENT_GUARD_SCAN_INPUT_MAX_BYTES lifts the untracked limit (expected 0, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# --- git diff scan input limit keeps truncation distinct from failures -----
# The diff producer is bounded by the same sentinel-byte `head`, so git reports
# SIGPIPE once the budget is reached. The byte count, not that expected producer
# status, defines the scan result, and the diagnostic names the budget so the
# operator can act on it.
DIFF_LIMIT_REPO="$TMP_ROOT/diff-limit-repo"
mkdir -p "$DIFF_LIMIT_REPO"
(
  cd "$DIFF_LIMIT_REPO" || exit 2
  git init -q
  git config user.email t@e
  git config user.name t
  printf 'clean\n' >README.md
  git add README.md
  git commit -q -m init
  awk 'BEGIN { for (i = 0; i < 130000; i++) print "oversized-diff-line-payload" }' \
    >oversized.txt
  git add oversized.txt
  "$AG_CLI" scan-staged >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 3 ] \
   && grep -Eq 'git diff exceeded the scan input limit of [0-9]+ bytes' "$ERR" \
   && ! grep -Fq 'git diff failed' "$ERR" \
   && ! grep -Eq 'SIGPIPE|signal 13|Broken pipe' "$ERR"; then
  ok "over-limit staged diff reports the scan input limit with its byte budget"
else
  not_ok "over-limit staged diff names the size limit instead of a git failure (expected 3, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi
(
  cd "$DIFF_LIMIT_REPO" || exit 2
  "$AG_CLI" scan-working-tree >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 3 ] \
   && grep -Fq 'git diff exceeded the scan input limit' "$ERR" \
   && ! grep -Fq 'git diff failed' "$ERR"; then
  ok "over-limit working-tree diff reports the scan input limit"
else
  not_ok "over-limit working-tree diff names the size limit instead of a git failure (expected 3, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# A git diff that genuinely fails leaves at most the budget in the stream, so
# the reordered byte check falls through to the failure diagnostic rather than
# absorbing it. A failure that arrives only after the budget is already exceeded
# is reported as a size limit instead; the status is 3 either way, so what the
# ordering trades is the diagnostic wording, not the outcome.
(
  cd "$DIFF_LIMIT_REPO" || exit 2
  PATH="$DIFF_FAIL_BIN:$PATH" AGENT_GUARD_TEST_REAL_GIT="$REAL_GIT" \
    "$AG_CLI" scan-staged >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 3 ] \
   && grep -Fq 'git diff failed' "$ERR" \
   && ! grep -Fq 'exceeded the scan input limit' "$ERR"; then
  ok "genuine git diff failure stays distinct from the scan input limit"
else
  not_ok "genuine git diff failure keeps its own diagnostic (expected 3, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# git's own stderr is the only detail that separates `fatal: bad revision`
# from a missing binary, so the failure path relays its first line — bounded,
# control characters stripped — and nothing else.
DIFF_NOISY_BIN="$TESTTMP/diff-noisy-bin"
mkdir -p "$DIFF_NOISY_BIN"
DIFF_NOISY_LINE_1=$(awk 'BEGIN { printf "fatal: \r\tbad "; for (i = 0; i < 260; i++) printf "e" }')
cat >"$DIFF_NOISY_BIN/git" <<EOSH
#!/usr/bin/env sh
if [ "\${1:-}" = diff ] || [ "\${3:-}" = diff ]; then
  printf '%s\\n' "$DIFF_NOISY_LINE_1" >&2
  printf 'second-line-must-not-leak\\n' >&2
  exit 42
fi
exec "\$AGENT_GUARD_TEST_REAL_GIT" "\$@"
EOSH
chmod +x "$DIFF_NOISY_BIN/git"
(
  cd "$DIFF_LIMIT_REPO" || exit 2
  PATH="$DIFF_NOISY_BIN:$PATH" AGENT_GUARD_TEST_REAL_GIT="$REAL_GIT" \
    "$AG_CLI" scan-staged >"$OUT" 2>"$ERR"
)
status=$?
git_line=$(grep -F 'agent-guard: git: ' "$ERR")
git_line_bytes=$(printf '%s' "$git_line" | LC_ALL=C wc -c | tr -d '[:space:]')
expected_git_line="agent-guard: git: $(printf '%s' "$DIFF_NOISY_LINE_1" | head -c 200 | tr -d '[:cntrl:]')"
if [ "$status" -eq 3 ] \
   && grep -Fq 'git diff failed' "$ERR" \
   && [ "$git_line" = "$expected_git_line" ] \
   && [ "$git_line_bytes" -le 218 ] \
   && ! grep -Fq 'second-line-must-not-leak' "$ERR" \
   && ! grep -q "$(printf '\r')" "$ERR"; then
  ok "genuine git diff failure relays one bounded, sanitized git stderr line"
else
  not_ok "git diff stderr is bounded to one 200-byte line (expected 3, got $status; line bytes $git_line_bytes)"
  sed 's/^/  stderr: /' "$ERR"
fi
(
  cd "$DIFF_LIMIT_REPO" || exit 2
  PATH="$DIFF_FAIL_BIN:$PATH" AGENT_GUARD_TEST_REAL_GIT="$REAL_GIT" \
    "$AG_CLI" scan-staged >"$OUT" 2>"$ERR"
)
if ! grep -Fq 'agent-guard: git: ' "$ERR"; then
  ok "silent git diff failure emits no empty git stderr line"
else
  not_ok "silent git diff failure emits no empty git stderr line"
  sed 's/^/  stderr: /' "$ERR"
fi
(
  cd "$UNTRACKED_LIMIT_REPO" || exit 2
  "$AG_CLI" scan-staged >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 0 ] && ! grep -Fq 'agent-guard: git: ' "$ERR"; then
  ok "clean scan-staged emits no git stderr line"
else
  not_ok "clean scan-staged emits no git stderr line (expected 0, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# The stderr capture is bounded at the source: a git wrapper that floods stderr
# (~2 MiB here) must not fill TMPDIR or burn the hook timeout before the
# failure path truncates. The side file proves the flood was really produced;
# the marker file proves git's stderr was a bounded reader, not a plain file
# (an unbounded `2>file` capture is what the guard's read-side truncation hid).
DIFF_FLOOD_BIN="$TESTTMP/diff-flood-bin"
DIFF_FLOOD_SIDE="$TESTTMP/diff-flood-side.txt"
DIFF_FLOOD_UNBOUNDED="$TESTTMP/diff-flood-unbounded.marker"
mkdir -p "$DIFF_FLOOD_BIN"
cat >"$DIFF_FLOOD_BIN/git" <<EOSH
#!/usr/bin/env sh
if [ "\${1:-}" = diff ] || [ "\${3:-}" = diff ]; then
  [ -f /dev/fd/2 ] && : >"$DIFF_FLOOD_UNBOUNDED"
  awk 'BEGIN { for (i = 0; i < 100000; i++) print "noise-line-payload-" i }' | tee "$DIFF_FLOOD_SIDE" >&2
  exit 42
fi
exec "\$AGENT_GUARD_TEST_REAL_GIT" "\$@"
EOSH
chmod +x "$DIFF_FLOOD_BIN/git"
rm -f "$DIFF_FLOOD_SIDE" "$DIFF_FLOOD_UNBOUNDED"
flood_start=$(date +%s)
(
  cd "$DIFF_LIMIT_REPO" || exit 2
  PATH="$DIFF_FLOOD_BIN:$PATH" AGENT_GUARD_TEST_REAL_GIT="$REAL_GIT" \
    "$AG_CLI" scan-staged >"$OUT" 2>"$ERR"
)
status=$?
flood_seconds=$(( $(date +%s) - flood_start ))
flood_side_bytes=$(LC_ALL=C wc -c <"$DIFF_FLOOD_SIDE" 2>/dev/null | tr -d '[:space:]')
git_line_count=$(grep -c 'agent-guard: git: ' "$ERR")
if [ "$status" -eq 3 ] \
   && grep -Fq 'git diff failed' "$ERR" \
   && [ "$git_line_count" -eq 1 ] \
   && grep -Fq 'agent-guard: git: noise-line-payload-0' "$ERR" \
   && [ "${flood_side_bytes:-0}" -gt 2000000 ] \
   && [ ! -e "$DIFF_FLOOD_UNBOUNDED" ] \
   && [ "$flood_seconds" -lt 20 ]; then
  ok "flooded git diff stderr is bounded at capture and still relays one line"
else
  not_ok "flooded git diff stderr is bounded at capture (expected 3, got $status; git lines $git_line_count; side bytes ${flood_side_bytes:-0}; unbounded marker $([ -e "$DIFF_FLOOD_UNBOUNDED" ] && echo present || echo absent); ${flood_seconds}s)"
  sed 's/^/  stderr: /' "$ERR"
fi

# Must-pass control: the bounded reader drains rather than closes git's stderr,
# so a git that warns past the capture cap and then succeeds is not killed by
# SIGPIPE and its clean diff still yields a clean scan.
DIFF_WARN_BIN="$TESTTMP/diff-warn-bin"
mkdir -p "$DIFF_WARN_BIN"
cat >"$DIFF_WARN_BIN/git" <<'EOSH'
#!/usr/bin/env sh
if [ "${1:-}" = diff ] || [ "${3:-}" = diff ]; then
  awk 'BEGIN { for (i = 0; i < 2000; i++) print "warning: noisy-but-successful-line " i }' >&2
  exit 0
fi
exec "$AGENT_GUARD_TEST_REAL_GIT" "$@"
EOSH
chmod +x "$DIFF_WARN_BIN/git"
(
  cd "$DIFF_LIMIT_REPO" || exit 2
  PATH="$DIFF_WARN_BIN:$PATH" AGENT_GUARD_TEST_REAL_GIT="$REAL_GIT" \
    "$AG_CLI" scan-staged >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 0 ] && ! grep -Fq 'agent-guard: git: ' "$ERR"; then
  ok "noisy-but-successful git diff is not killed by SIGPIPE on stderr"
else
  not_ok "noisy-but-successful git diff scans clean (expected 0, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# Hook policy still decides what an unavailable scan means; the corrected
# classification must not change the established open/closed behavior.
(
  cd "$DIFF_LIMIT_REPO" || exit 2
  printf '%s' '{"session_id":"diff-limit-open","stop_hook_active":false}' \
    | AGENT_GUARD_INFRA_FAILURE_MODE=open \
        AGENT_GUARD_WARNING_DIR="$TESTTMP/diff-limit-open-warn" \
        "$AG_CLI" hook-stop >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 0 ] \
   && grep -Fq 'git diff exceeded the scan input limit' "$ERR" \
   && grep -Fq 'AGENT_GUARD_INFRA_FAILURE_MODE=open' "$ERR"; then
  ok "over-limit diff preserves open hook policy"
else
  not_ok "over-limit diff follows open hook policy (expected 0, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi
(
  cd "$DIFF_LIMIT_REPO" || exit 2
  printf '%s' '{"session_id":"diff-limit-closed","stop_hook_active":false}' \
    | AGENT_GUARD_INFRA_FAILURE_MODE=closed \
        AGENT_GUARD_WARNING_DIR="$TESTTMP/diff-limit-closed-warn" \
        "$AG_CLI" hook-stop >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 2 ] \
   && grep -Fq 'git diff exceeded the scan input limit' "$ERR" \
   && grep -Fq 'AGENT_GUARD_INFRA_FAILURE_MODE=closed' "$ERR"; then
  ok "over-limit diff preserves closed hook policy"
else
  not_ok "over-limit diff follows closed hook policy (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# --- AGENT_GUARD_SCAN_INPUT_MAX_BYTES raises the budget, never lowers it ---
# The diagnostic names the override so a closed-policy block is actionable;
# invalid values keep the default rather than silently changing the budget.
(
  cd "$DIFF_LIMIT_REPO" || exit 2
  "$AG_CLI" scan-staged >"$OUT" 2>"$ERR"
)
if grep -Fq 'or raise AGENT_GUARD_SCAN_INPUT_MAX_BYTES' "$ERR"; then
  ok "over-limit diff diagnostic names AGENT_GUARD_SCAN_INPUT_MAX_BYTES"
else
  not_ok "over-limit diff diagnostic names AGENT_GUARD_SCAN_INPUT_MAX_BYTES"
  sed 's/^/  stderr: /' "$ERR"
fi
(
  cd "$DIFF_LIMIT_REPO" || exit 2
  AGENT_GUARD_SCAN_INPUT_MAX_BYTES=33554432 \
    "$AG_CLI" scan-staged >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 0 ] && ! grep -Fq 'scan input limit' "$ERR"; then
  ok "AGENT_GUARD_SCAN_INPUT_MAX_BYTES lifts the staged diff scan input limit"
else
  not_ok "AGENT_GUARD_SCAN_INPUT_MAX_BYTES lifts the staged diff limit (expected 0, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi
# Raise-only: a value below the default would shrink the budget until every
# diff is unavailable and the open policy waves unscanned input through. A
# 19+ digit value would abort dash arithmetic, so it is rejected before use.
for bad_limit in abc 0 000 -1 '' 1 10485759 9223372036854775808 1000000000000000000000; do
  (
    cd "$DIFF_LIMIT_REPO" || exit 2
    AGENT_GUARD_SCAN_INPUT_MAX_BYTES="$bad_limit" \
      "$AG_CLI" scan-staged >"$OUT" 2>"$ERR"
  )
  status=$?
  if [ "$status" -eq 3 ] \
     && grep -Fq 'git diff exceeded the scan input limit of 3495253 bytes' "$ERR"; then
    ok "AGENT_GUARD_SCAN_INPUT_MAX_BYTES='$bad_limit' keeps the default budget"
  else
    not_ok "AGENT_GUARD_SCAN_INPUT_MAX_BYTES='$bad_limit' keeps the default budget (expected 3, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi
done
(
  cd "$DIFF_LIMIT_REPO" || exit 2
  AGENT_GUARD_SCAN_INPUT_MAX_BYTES=0033554432 \
    "$AG_CLI" scan-staged >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 0 ] && ! grep -Fq 'scan input limit' "$ERR"; then
  ok "AGENT_GUARD_SCAN_INPUT_MAX_BYTES accepts a leading-zero positive value"
else
  not_ok "AGENT_GUARD_SCAN_INPUT_MAX_BYTES accepts a leading-zero positive value (expected 0, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi
# Exactly the default is accepted (the boundary of raise-only) and leaves the
# budget unchanged, so the 3.6 MB fixture is still over the per-producer third.
(
  cd "$DIFF_LIMIT_REPO" || exit 2
  AGENT_GUARD_SCAN_INPUT_MAX_BYTES=10485760 \
    "$AG_CLI" scan-staged >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 3 ] \
   && grep -Fq 'git diff exceeded the scan input limit of 3495253 bytes' "$ERR"; then
  ok "AGENT_GUARD_SCAN_INPUT_MAX_BYTES equal to the default keeps the default budget"
else
  not_ok "AGENT_GUARD_SCAN_INPUT_MAX_BYTES equal to the default keeps the default budget (expected 3, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi
# A below-default value must not turn a small clean diff into "unavailable",
# which is the open-policy bypass the raise-only rule exists to prevent.
(
  cd "$UNTRACKED_LIMIT_REPO" || exit 2
  printf 'small clean staged edit\n' >>README.md
  git add README.md
  AGENT_GUARD_SCAN_INPUT_MAX_BYTES=1 \
    "$AG_CLI" scan-staged >"$OUT" 2>"$ERR"
  status=$?
  git reset -q --hard
  exit "$status"
)
status=$?
if [ "$status" -eq 0 ] && ! grep -Fq 'scan input limit' "$ERR"; then
  ok "AGENT_GUARD_SCAN_INPUT_MAX_BYTES=1 cannot shrink the budget below a small clean diff"
else
  not_ok "AGENT_GUARD_SCAN_INPUT_MAX_BYTES=1 cannot shrink the budget (expected 0, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi
(
  cd "$DIFF_LIMIT_REPO" || exit 2
  printf '%s' '{"session_id":"diff-limit-closed-raised","stop_hook_active":false}' \
    | AGENT_GUARD_INFRA_FAILURE_MODE=closed \
        AGENT_GUARD_SCAN_INPUT_MAX_BYTES=33554432 \
        AGENT_GUARD_WARNING_DIR="$TESTTMP/diff-limit-closed-raised-warn" \
        "$AG_CLI" hook-stop >"$OUT" 2>"$ERR"
)
status=$?
if [ "$status" -eq 0 ] && ! grep -Fq 'scan input limit' "$ERR"; then
  ok "raised budget unblocks the closed-policy stop hook end to end"
else
  not_ok "raised budget unblocks the closed-policy stop hook (expected 0, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# --- agent-guard check announces gitleaks version ------------------------
"$AG_CLI" check >"$OUT" 2>"$ERR"
if grep -q 'gitleaks' "$ERR"; then
  ok "check prints a gitleaks version line"
else
  not_ok "check prints a gitleaks version line"
  sed 's/^/  stderr: /' "$ERR"
fi

# Context-free mutation/diff fragments cannot safely inherit structural
# lockfile checksum filtering. This scanner stub models a supported custom rule
# that treats nested 64-hex and h1-shaped values after api_token as findings;
# the bundled default rules do not independently flag these exact samples.
LOCK_FRAGMENT_HEX=$(printf '%s%s' \
  'b112c9dc389ca44de72cc0d3a732746a' \
  '423354b9fffedbc467449a8601ea3269')
LOCK_FRAGMENT_H1_BODY=$(awk 'BEGIN { for (i = 0; i < 43; i++) printf "A" }')
LOCK_FRAGMENT_H1="h1:$LOCK_FRAGMENT_H1_BODY="
LOCK_FRAGMENT_SHA512="${LOCK_FRAGMENT_H1_BODY}${LOCK_FRAGMENT_H1_BODY}=="
LOCK_FRAGMENT_BIN="$TMP_ROOT/lockfile-fragment-bin"
mkdir -p "$LOCK_FRAGMENT_BIN"
cat >"$LOCK_FRAGMENT_BIN/gitleaks" <<'STUB'
#!/bin/sh
case "${1:-}" in
  stdin)
    input=$(cat)
    if printf '%s\n' "$input" \
      | grep -Eq 'api_token.*(checksum[[:space:]]*=[[:space:]]*"[0-9a-f]{64}"|hash[[:space:]]*=[[:space:]]*"sha256:[0-9a-f]{64}"|h1:[A-Za-z0-9+/]{43}=)|integrity"[[:space:]]*:[[:space:]]*"sha512-[A-Za-z0-9+/]{86}=="' \
      || printf '%s\n' "$input" | awk '
        $0 == "[credentials]" {
          inside_credentials = 1
          next
        }
        /^[[:space:]]*\[/ {
          inside_credentials = 0
        }
        inside_credentials \
            && /^checksum[[:space:]]*=[[:space:]]*"[0-9a-f]+"/ {
          value = $0
          sub(/^checksum[[:space:]]*=[[:space:]]*"/, "", value)
          sub(/".*$/, "", value)
          if (length(value) == 64 && value !~ /[^0-9a-f]/)
            found = 1
        }
        inside_credentials \
            && /hash[[:space:]]*=[[:space:]]*"sha256:[0-9a-f]+"/ {
          value = $0
          sub(/^.*hash[[:space:]]*=[[:space:]]*"sha256:/, "", value)
          sub(/".*$/, "", value)
          if (length(value) == 64 && value !~ /[^0-9a-f]/)
            found = 1
        }
        END { exit found ? 0 : 1 }
      '; then
      printf '%s\n' 'Finding: REDACTED'
      exit 1
    fi
    exit 0
    ;;
  version) printf '%s\n' '8.30.1-lock-fragment-test' ;;
  *) exit 0 ;;
esac
STUB
chmod +x "$LOCK_FRAGMENT_BIN/gitleaks"

LOCK_FRAGMENT_REPO="$TMP_ROOT/lockfile-fragment-git-dir"
mkdir -p "$LOCK_FRAGMENT_REPO"
(
  cd "$LOCK_FRAGMENT_REPO"
  git init -q
  git config user.email test@example.com
  git config user.name "Agent Guard Tests"
  printf '%s\n%s\n%s\n' 'note = """' baseline '"""' >Cargo.lock
  git add Cargo.lock
  git commit -q -m init
  printf '%s\n%s\n%s\n%s\n' 'note = """' baseline \
    "api_token = { checksum = \"$LOCK_FRAGMENT_HEX\" }" '"""' >Cargo.lock
  git add Cargo.lock
)
(
  cd "$LOCK_FRAGMENT_REPO"
  AGENT_GUARD_GITLEAKS_BIN="$LOCK_FRAGMENT_BIN/gitleaks" \
    "$AG_CLI" scan-staged
) >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 1 ]; then
  ok "scan-staged scans TOML fragments without guessing multiline-string context"
else
  not_ok "scan-staged blocks a checksum-shaped credential in an unchanged multiline string (expected 1, got $status)"
fi

lock_fragment="api_token = { checksum = \"$LOCK_FRAGMENT_HEX\" }"
lock_full_cargo=$(printf '%s\n%s\n%s' '[credentials]' \
  'api_token = "marker"' "checksum = \"$LOCK_FRAGMENT_HEX\"")
lock_full_uv=$(printf '%s\n%s\n%s' '[credentials]' \
  'api_token = "marker"' \
  "sdist = { url = \"https://example.invalid/a\", hash = \"sha256:$LOCK_FRAGMENT_HEX\" }")
lock_full_package=$(printf '%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s' '{' \
  '  "packages": {' \
  '    "node_modules/example": {' \
  '      "api_token": {' \
  "        \"integrity\": \"sha512-$LOCK_FRAGMENT_SHA512\"" \
  '      }' \
  '    }' \
  '  }' '}')
lock_structural_package=$(printf '%s\n%s\n%s\n%s\n%s\n%s\n%s' '{' \
  '  "packages": {' \
  '    "node_modules/example": {' \
  "      \"integrity\": \"sha512-$LOCK_FRAGMENT_SHA512\"" \
  '    }' \
  '  }' '}')
lock_truncated_package=$(printf '%s\n%s\n%s\n%s' '{' \
  '  "packages": {' \
  '    "node_modules/example": {' \
  "      \"integrity\": \"sha512-$LOCK_FRAGMENT_SHA512\"")
lock_package_fragment=$(printf '%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s' '{' \
  '  "api_token": {' \
  '    "packages": {' \
  '      "node_modules/example": {' \
  "        \"integrity\": \"sha512-$LOCK_FRAGMENT_SHA512\"" \
  '      }' \
  '    }' \
  '  }' '}')
lock_edit_input=$(jq -nc --arg content "$lock_fragment" \
  '{tool_name:"Edit",tool_input:{file_path:"Cargo.lock",new_string:$content}}')
printf '%s' "$lock_edit_input" \
  | AGENT_GUARD_GITLEAKS_BIN="$LOCK_FRAGMENT_BIN/gitleaks" \
      "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "Edit scans a structural TOML-looking fragment conservatively"
else
  not_ok "Edit blocks a checksum-shaped credential without surrounding TOML context (expected 2, got $status)"
fi

lock_uv_fragment="api_token = { hash = \"sha256:$LOCK_FRAGMENT_HEX\" }"
lock_uv_edit_input=$(jq -nc --arg content "$lock_uv_fragment" \
  '{tool_name:"Edit",tool_input:{file_path:"uv.lock",new_string:$content}}')
printf '%s' "$lock_uv_edit_input" \
  | AGENT_GUARD_GITLEAKS_BIN="$LOCK_FRAGMENT_BIN/gitleaks" \
      "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "Edit scans a structural uv.lock fragment conservatively"
else
  not_ok "Edit blocks a hash-shaped credential without surrounding uv.lock context (expected 2, got $status)"
fi

lock_go_fragment="api_token v1.2.3 $LOCK_FRAGMENT_H1"
lock_go_edit_input=$(jq -nc --arg content "$lock_go_fragment" \
  '{tool_name:"Edit",tool_input:{file_path:"go.sum",new_string:$content}}')
printf '%s' "$lock_go_edit_input" \
  | AGENT_GUARD_GITLEAKS_BIN="$LOCK_FRAGMENT_BIN/gitleaks" \
      "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "Edit does not infer a complete go.sum record from a replacement fragment"
else
  not_ok "Edit preserves a checksum-shaped custom finding without earlier go.sum context (expected 2, got $status)"
fi

lock_multi_edit_input=$(jq -nc --arg content "$lock_fragment" \
  '{tool_name:"MultiEdit",tool_input:{file_path:"Cargo.lock",edits:[{new_string:$content}]}}')
printf '%s' "$lock_multi_edit_input" \
  | AGENT_GUARD_GITLEAKS_BIN="$LOCK_FRAGMENT_BIN/gitleaks" \
      "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "MultiEdit scans structural TOML-looking fragments conservatively"
else
  not_ok "MultiEdit blocks a checksum-shaped credential without surrounding TOML context (expected 2, got $status)"
fi

lock_fragment_patch=$(printf '%s\n%s\n%s\n%s\n%s\n' \
  '*** Begin Patch' '*** Update File: Cargo.lock' '@@' \
  "+$lock_fragment" '*** End Patch')
lock_fragment_patch_input=$(jq -nc --arg patch "$lock_fragment_patch" \
  '{tool_name:"apply_patch",tool_input:{patch:$patch}}')
printf '%s' "$lock_fragment_patch_input" \
  | AGENT_GUARD_GITLEAKS_BIN="$LOCK_FRAGMENT_BIN/gitleaks" \
      "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "apply_patch scans structural TOML-looking fragments conservatively"
else
  not_ok "apply_patch blocks a checksum-shaped credential without surrounding TOML context (expected 2, got $status)"
fi

lock_package_fragment_patch=$(printf '%s\n' \
  '*** Begin Patch' '*** Update File: package-lock.json' '@@' \
  '+{' '+  "api_token": {' '+    "packages": {' \
  '+      "node_modules/example": {' \
  "+        \"integrity\": \"sha512-$LOCK_FRAGMENT_SHA512\"" \
  '+      }' '+    }' '+  }' '+}' '*** End Patch')
lock_package_fragment_patch_input=$(jq -nc \
  --arg patch "$lock_package_fragment_patch" \
  '{tool_name:"apply_patch",tool_input:{patch:$patch}}')
printf '%s' "$lock_package_fragment_patch_input" \
  | AGENT_GUARD_GITLEAKS_BIN="$LOCK_FRAGMENT_BIN/gitleaks" \
      "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "apply_patch scans package-lock fragments without guessing JSON depth"
else
  not_ok "apply_patch keeps fragmentary package-lock integrity scannable (expected 2, got $status)"
fi

# Complete lockfiles have parser context, but checksum/hash neutralization must
# still be limited to fields that the actual Cargo and uv schemas generate.
lock_write_input=$(jq -nc --arg content "$lock_full_cargo" \
  '{tool_name:"Write",tool_input:{file_path:"Cargo.lock",content:$content}}')
printf '%s' "$lock_write_input" \
  | AGENT_GUARD_GITLEAKS_BIN="$LOCK_FRAGMENT_BIN/gitleaks" \
      "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "Write preserves Cargo checksum values outside dependency tables"
else
  not_ok "Write keeps non-schema Cargo checksum fields scannable (expected 2, got $status)"
fi

LOCK_FULL_CONTEXT_DIR="$TMP_ROOT/lockfile-full-context-dir"
mkdir -p "$LOCK_FULL_CONTEXT_DIR"
printf '%s\n' "$lock_full_cargo" >"$LOCK_FULL_CONTEXT_DIR/Cargo.lock"
AGENT_GUARD_GITLEAKS_BIN="$LOCK_FRAGMENT_BIN/gitleaks" \
  "$AG_CLI" scan-path "$LOCK_FULL_CONTEXT_DIR" \
  >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 1 ]; then
  ok "scan-path preserves Cargo checksum values outside dependency tables"
else
  not_ok "scan-path keeps non-schema Cargo checksum fields scannable (expected 1, got $status)"
fi

lock_uv_write_input=$(jq -nc --arg content "$lock_full_uv" \
  '{tool_name:"Write",tool_input:{file_path:"uv.lock",content:$content}}')
printf '%s' "$lock_uv_write_input" \
  | AGENT_GUARD_GITLEAKS_BIN="$LOCK_FRAGMENT_BIN/gitleaks" \
      "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "Write preserves uv hash values outside artifact records"
else
  not_ok "Write keeps non-schema uv hash fields scannable (expected 2, got $status)"
fi

printf '%s\n' "$lock_full_uv" >"$LOCK_FULL_CONTEXT_DIR/uv.lock"
AGENT_GUARD_GITLEAKS_BIN="$LOCK_FRAGMENT_BIN/gitleaks" \
  "$AG_CLI" scan-path "$LOCK_FULL_CONTEXT_DIR/uv.lock" \
  >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 1 ]; then
  ok "scan-path preserves uv hash values outside artifact records"
else
  not_ok "scan-path keeps non-schema uv hash fields scannable (expected 1, got $status)"
fi

lock_package_write_input=$(jq -nc --arg content "$lock_full_package" \
  '{tool_name:"Write",tool_input:{file_path:"package-lock.json",content:$content}}')
printf '%s' "$lock_package_write_input" \
  | AGENT_GUARD_GITLEAKS_BIN="$LOCK_FRAGMENT_BIN/gitleaks" \
      "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "Write preserves package-lock integrity values outside package maps"
else
  not_ok "Write keeps non-schema package-lock integrity fields scannable (expected 2, got $status)"
fi

printf '%s\n' "$lock_full_package" >"$LOCK_FULL_CONTEXT_DIR/package-lock.json"
AGENT_GUARD_GITLEAKS_BIN="$LOCK_FRAGMENT_BIN/gitleaks" \
  "$AG_CLI" scan-path \
    "$LOCK_FULL_CONTEXT_DIR/package-lock.json" >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 1 ]; then
  ok "scan-path preserves package-lock integrity values outside package maps"
else
  not_ok "scan-path keeps non-schema package-lock integrity fields scannable (expected 1, got $status)"
fi

lock_truncated_write_input=$(jq -nc --arg content "$lock_truncated_package" \
  '{tool_name:"Write",tool_input:{file_path:"package-lock.json",content:$content}}')
printf '%s' "$lock_truncated_write_input" \
  | AGENT_GUARD_GITLEAKS_BIN="$LOCK_FRAGMENT_BIN/gitleaks" \
      "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "Write scans malformed package-lock content without early neutralization"
else
  not_ok "Write keeps malformed package-lock integrity scannable (expected 2, got $status)"
fi

LOCK_SNAPSHOT_FAIL_BIN="$TMP_ROOT/package-lock-snapshot-fail-bin"
LOCK_SNAPSHOT_FAIL_MARKER="$TMP_ROOT/package-lock-snapshot-fail-marker"
mkdir -p "$LOCK_SNAPSHOT_FAIL_BIN"
cat >"$LOCK_SNAPSHOT_FAIL_BIN/cat" <<'STUB'
#!/bin/sh
if [ "${1:-}" = "--" ] && [ ! -e "$AG_TEST_CAT_FAIL_MARKER" ]; then
  : >"$AG_TEST_CAT_FAIL_MARKER"
  exit 1
fi
exec "$AG_TEST_REAL_CAT" "$@"
STUB
chmod +x "$LOCK_SNAPSHOT_FAIL_BIN/cat"
lock_snapshot_fail_write_input=$(jq -nc --arg content "$lock_structural_package" \
  '{tool_name:"Write",tool_input:{file_path:"package-lock.json",content:$content}}')
printf '%s' "$lock_snapshot_fail_write_input" \
  | AGENT_GUARD_INFRA_FAILURE_MODE=closed \
      AGENT_GUARD_GITLEAKS_BIN="$LOCK_FRAGMENT_BIN/gitleaks" \
      AG_TEST_CAT_FAIL_MARKER="$LOCK_SNAPSHOT_FAIL_MARKER" \
      AG_TEST_REAL_CAT="$REAL_CAT" \
      PATH="$LOCK_SNAPSHOT_FAIL_BIN:$PATH" \
      "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ] && [ -e "$LOCK_SNAPSHOT_FAIL_MARKER" ]; then
  ok "Write scans raw package-lock content when snapshot copying fails"
else
  not_ok "Write does not treat package-lock snapshot failure as clean (expected 2, got $status)"
fi

printf '%s\n' "$lock_truncated_package" \
  >"$LOCK_FULL_CONTEXT_DIR/package-lock.json"
AGENT_GUARD_GITLEAKS_BIN="$LOCK_FRAGMENT_BIN/gitleaks" \
  "$AG_CLI" scan-path \
    "$LOCK_FULL_CONTEXT_DIR/package-lock.json" >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 1 ]; then
  ok "scan-path preserves malformed package-lock integrity values"
else
  not_ok "scan-path keeps malformed package-lock integrity scannable (expected 1, got $status)"
fi

LOCK_PACKAGE_FRAGMENT_REPO="$TMP_ROOT/package-lock-fragment-git-dir"
mkdir -p "$LOCK_PACKAGE_FRAGMENT_REPO"
(
  cd "$LOCK_PACKAGE_FRAGMENT_REPO"
  git init -q
  git config user.email test@example.com
  git config user.name "Agent Guard Tests"
  printf '%s\n' '{"api_token":null}' >package-lock.json
  git add package-lock.json
  git commit -q -m init
  printf '%s\n' "$lock_package_fragment" >package-lock.json
  git add package-lock.json
  AGENT_GUARD_GITLEAKS_BIN="$LOCK_FRAGMENT_BIN/gitleaks" \
    "$AG_CLI" scan-staged
) >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 1 ]; then
  ok "scan-staged scans package-lock fragments without guessing JSON depth"
else
  not_ok "scan-staged keeps fragmentary package-lock integrity scannable (expected 1, got $status)"
fi

LOCK_FULL_CONTEXT_REPO="$TMP_ROOT/lockfile-full-context-repo"
mkdir -p "$LOCK_FULL_CONTEXT_REPO"
(
  cd "$LOCK_FULL_CONTEXT_REPO"
  git init -q
  git config user.email test@example.com
  git config user.name "Agent Guard Tests"
  printf '%s\n' clean >README.md
  git add README.md
  git commit -q -m init
  printf '%s\n' "$lock_full_cargo" >Cargo.lock
  AGENT_GUARD_GITLEAKS_BIN="$LOCK_FRAGMENT_BIN/gitleaks" \
    "$AG_CLI" scan-working-tree
) >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 1 ]; then
  ok "untracked scanning preserves Cargo checksum values outside dependency tables"
else
  not_ok "untracked Cargo content keeps non-schema checksum fields scannable (expected 1, got $status)"
fi

LOCK_INVALID_PACKAGE_REPO="$TMP_ROOT/package-lock-invalid-git-dir"
mkdir -p "$LOCK_INVALID_PACKAGE_REPO"
(
  cd "$LOCK_INVALID_PACKAGE_REPO"
  git init -q
  git config user.email test@example.com
  git config user.name "Agent Guard Tests"
  printf '%s\n' clean >README.md
  git add README.md
  git commit -q -m init
  printf '%s\n' "$lock_truncated_package" >package-lock.json
  AGENT_GUARD_GITLEAKS_BIN="$LOCK_FRAGMENT_BIN/gitleaks" \
    "$AG_CLI" scan-working-tree
) >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 1 ]; then
  ok "untracked scanning preserves malformed package-lock integrity values"
else
  not_ok "untracked malformed package-lock integrity remains scannable (expected 1, got $status)"
fi

LOCK_INCOMPLETE_TOML_DIR="$TMP_ROOT/lockfile-incomplete-toml-dir"
mkdir -p "$LOCK_INCOMPLETE_TOML_DIR"
{
  printf '%s\n' '[[package]]'
  printf 'checksum = "%s"\n' "$LOCK_FRAGMENT_HEX"
  printf '%s\n' 'note = """'
  printf '%s\n' 'unterminated'
} >"$LOCK_INCOMPLETE_TOML_DIR/Cargo.lock"
{
  printf '%s\n' '[[package]]'
  printf 'sdist = { url = "https://example.invalid/pkg", hash = "sha256:%s" }\n' \
    "$LOCK_FRAGMENT_HEX"
  printf "%s\n" "note = '''"
  printf '%s\n' 'unterminated'
} >"$LOCK_INCOMPLETE_TOML_DIR/uv.lock"

LOCK_INCOMPLETE_QUOTE_DIR="$TMP_ROOT/lockfile-incomplete-quote-dir"
LOCK_INCOMPLETE_INLINE_DIR="$TMP_ROOT/lockfile-incomplete-inline-dir"
LOCK_INCOMPLETE_ARRAY_DIR="$TMP_ROOT/lockfile-incomplete-array-dir"
mkdir -p "$LOCK_INCOMPLETE_QUOTE_DIR" "$LOCK_INCOMPLETE_INLINE_DIR" \
  "$LOCK_INCOMPLETE_ARRAY_DIR"
for incomplete_toml_dir in "$LOCK_INCOMPLETE_QUOTE_DIR" \
    "$LOCK_INCOMPLETE_INLINE_DIR" "$LOCK_INCOMPLETE_ARRAY_DIR"; do
  case "$incomplete_toml_dir" in
    "$LOCK_INCOMPLETE_QUOTE_DIR") incomplete_toml_tail='note = "unterminated' ;;
    "$LOCK_INCOMPLETE_INLINE_DIR") incomplete_toml_tail='note = { key = "value"' ;;
    "$LOCK_INCOMPLETE_ARRAY_DIR") incomplete_toml_tail='note = [1, 2' ;;
  esac
  {
    printf '%s\n' '[[package]]'
    printf 'checksum = "%s"\n' "$LOCK_FRAGMENT_HEX"
    printf '%s\n' "$incomplete_toml_tail"
  } >"$incomplete_toml_dir/Cargo.lock"
  {
    printf '%s\n' '[[package]]'
    printf 'sdist = { url = "https://example.invalid/pkg", hash = "sha256:%s" }\n' \
      "$LOCK_FRAGMENT_HEX"
    printf '%s\n' "$incomplete_toml_tail"
  } >"$incomplete_toml_dir/uv.lock"
done

for incomplete_toml_dir in "$LOCK_INCOMPLETE_TOML_DIR" \
    "$LOCK_INCOMPLETE_QUOTE_DIR" "$LOCK_INCOMPLETE_INLINE_DIR" \
    "$LOCK_INCOMPLETE_ARRAY_DIR"; do
  incomplete_toml_case=${incomplete_toml_dir##*lockfile-incomplete-}
  incomplete_toml_case=${incomplete_toml_case%-dir}
  for incomplete_toml_name in Cargo.lock uv.lock; do
    incomplete_toml_path="$incomplete_toml_dir/$incomplete_toml_name"
    incomplete_toml_filtered="$incomplete_toml_dir/$incomplete_toml_name.filtered"
    "$AG_CLI" filter-lockfile-hashes \
      "$incomplete_toml_path" "$incomplete_toml_path" >"$incomplete_toml_filtered"
    status=$?
    if [ "$status" -eq 0 ] \
        && cmp -s "$incomplete_toml_path" "$incomplete_toml_filtered"; then
      ok "$incomplete_toml_name filtering falls back for incomplete $incomplete_toml_case TOML"
    else
      not_ok "$incomplete_toml_name filtering must preserve incomplete $incomplete_toml_case TOML"
    fi
  done
done

LOCK_INVALID_ESCAPE_DIR="$TMP_ROOT/lockfile-invalid-escape-dir"
mkdir -p "$LOCK_INVALID_ESCAPE_DIR"
{
  printf '%s\n' '[[package]]'
  printf 'checksum = "%s"\n' "$LOCK_FRAGMENT_HEX"
  printf '%s\n' 'note = "bad\q"'
} >"$LOCK_INVALID_ESCAPE_DIR/Cargo.lock"
{
  printf '%s\n' '[[package]]'
  printf 'sdist = { url = "https://example.invalid/pkg", hash = "sha256:%s" }\n' \
    "$LOCK_FRAGMENT_HEX"
  printf '%s\n' 'note = "bad\q"'
} >"$LOCK_INVALID_ESCAPE_DIR/uv.lock"
for invalid_escape_name in Cargo.lock uv.lock; do
  invalid_escape_path="$LOCK_INVALID_ESCAPE_DIR/$invalid_escape_name"
  invalid_escape_filtered="$LOCK_INVALID_ESCAPE_DIR/$invalid_escape_name.filtered"
  "$AG_CLI" filter-lockfile-hashes \
    "$invalid_escape_path" "$invalid_escape_path" >"$invalid_escape_filtered"
  status=$?
  if [ "$status" -eq 0 ] \
      && cmp -s "$invalid_escape_path" "$invalid_escape_filtered"; then
    ok "$invalid_escape_name filtering falls back for an invalid TOML basic-string escape"
  else
    not_ok "$invalid_escape_name filtering must preserve invalid TOML escape bytes"
  fi
done

LOCK_INCOMPLETE_UNICODE_DIR="$TMP_ROOT/lockfile-incomplete-unicode-dir"
mkdir -p "$LOCK_INCOMPLETE_UNICODE_DIR"
for incomplete_unicode_escape in u u12 U0001F60; do
  incomplete_unicode_dir="$LOCK_INCOMPLETE_UNICODE_DIR/$incomplete_unicode_escape"
  mkdir -p "$incomplete_unicode_dir"
  {
    printf '%s\n' '[[package]]'
    printf 'checksum = "%s"\n' "$LOCK_FRAGMENT_HEX"
    printf 'note = """bad\\%s\n' "$incomplete_unicode_escape"
    printf '%s\n' '"""'
  } >"$incomplete_unicode_dir/Cargo.lock"
  {
    printf '%s\n' '[[package]]'
    printf 'sdist = { url = "https://example.invalid/pkg", hash = "sha256:%s" }\n' \
      "$LOCK_FRAGMENT_HEX"
    printf 'note = """bad\\%s\n' "$incomplete_unicode_escape"
    printf '%s\n' '"""'
  } >"$incomplete_unicode_dir/uv.lock"
  for incomplete_unicode_name in Cargo.lock uv.lock; do
    incomplete_unicode_path="$incomplete_unicode_dir/$incomplete_unicode_name"
    incomplete_unicode_filtered="$incomplete_unicode_path.filtered"
    "$AG_CLI" filter-lockfile-hashes \
      "$incomplete_unicode_path" "$incomplete_unicode_path" \
      >"$incomplete_unicode_filtered"
    status=$?
    if [ "$status" -eq 0 ] \
        && cmp -s "$incomplete_unicode_path" "$incomplete_unicode_filtered"; then
      ok "$incomplete_unicode_name filtering falls back for incomplete \\$incomplete_unicode_escape"
    else
      not_ok "$incomplete_unicode_name filtering must preserve incomplete \\$incomplete_unicode_escape bytes"
    fi
  done
done

LOCK_CRLF_FOLD_DIR="$TMP_ROOT/lockfile-crlf-fold-dir"
mkdir -p "$LOCK_CRLF_FOLD_DIR"
{
  printf '%s\r\n' '[[package]]'
  printf 'checksum = "%s"\r\n' "$LOCK_FRAGMENT_HEX"
  printf '%s\r\n' 'note = """abc\'
  printf '%s\r\n' '  def"""'
} >"$LOCK_CRLF_FOLD_DIR/Cargo.lock"
{
  printf '%s\r\n' '[[package]]'
  printf 'sdist = { url = "https://example.invalid/pkg", hash = "sha256:%s" }\r\n' \
    "$LOCK_FRAGMENT_HEX"
  printf '%s\r\n' 'note = """abc\'
  printf '%s\r\n' '  def"""'
} >"$LOCK_CRLF_FOLD_DIR/uv.lock"
{
  printf '%s\r\n' '[[package]]'
  printf '%s\r\n' 'checksum = "CHECKSUM"'
  printf '%s\r\n' 'note = """abc\'
  printf '%s\r\n' '  def"""'
} >"$LOCK_CRLF_FOLD_DIR/Cargo.lock.expected"
{
  printf '%s\r\n' '[[package]]'
  printf '%s\r\n' \
    'sdist = { url = "https://example.invalid/pkg", hash = "sha256:CHECKSUM" }'
  printf '%s\r\n' 'note = """abc\'
  printf '%s\r\n' '  def"""'
} >"$LOCK_CRLF_FOLD_DIR/uv.lock.expected"
for crlf_fold_name in Cargo.lock uv.lock; do
  crlf_fold_path="$LOCK_CRLF_FOLD_DIR/$crlf_fold_name"
  crlf_fold_filtered="$LOCK_CRLF_FOLD_DIR/$crlf_fold_name.filtered"
  "$AG_CLI" filter-lockfile-hashes \
    "$crlf_fold_path" "$crlf_fold_path" >"$crlf_fold_filtered"
  status=$?
  if [ "$status" -eq 0 ] \
      && cmp -s "$crlf_fold_path.expected" "$crlf_fold_filtered"; then
    ok "$crlf_fold_name filtering neutralizes the checksum and preserves CRLF bytes"
  else
    not_ok "$crlf_fold_name filtering must neutralize checksums across a valid CRLF multiline fold"
  fi
done

LOCK_INCOMPLETE_TOML_BIN="$TMP_ROOT/lockfile-incomplete-toml-bin"
mkdir -p "$LOCK_INCOMPLETE_TOML_BIN"
cat >"$LOCK_INCOMPLETE_TOML_BIN/gitleaks" <<'STUB'
#!/bin/sh
case "${1:-}" in
  stdin)
    if grep -Eq '[0-9a-f]{64}|h1:[A-Za-z0-9+/]{43}=|sha512-[A-Za-z0-9+/]{86}=='; then
      printf '%s\n' 'Finding: REDACTED'
      exit 1
    fi
    exit 0
    ;;
  version) printf '%s\n' '8.30.1-incomplete-toml-test' ;;
  *) exit 0 ;;
esac
STUB
chmod +x "$LOCK_INCOMPLETE_TOML_BIN/gitleaks"
for incomplete_toml_dir in "$LOCK_INCOMPLETE_TOML_DIR" \
    "$LOCK_INCOMPLETE_QUOTE_DIR" "$LOCK_INCOMPLETE_INLINE_DIR" \
    "$LOCK_INCOMPLETE_ARRAY_DIR"; do
  incomplete_toml_case=${incomplete_toml_dir##*lockfile-incomplete-}
  incomplete_toml_case=${incomplete_toml_case%-dir}
  for incomplete_toml_name in Cargo.lock uv.lock; do
    AGENT_GUARD_GITLEAKS_BIN="$LOCK_INCOMPLETE_TOML_BIN/gitleaks" \
      "$AG_CLI" scan-path \
        "$incomplete_toml_dir/$incomplete_toml_name" >"$OUT" 2>"$ERR"
    status=$?
    if [ "$status" -eq 1 ]; then
      ok "scan-path keeps incomplete $incomplete_toml_case $incomplete_toml_name scannable"
    else
      not_ok "scan-path must detect bytes in incomplete $incomplete_toml_case $incomplete_toml_name (expected 1, got $status)"
    fi
  done
done

for invalid_escape_name in Cargo.lock uv.lock; do
  AGENT_GUARD_GITLEAKS_BIN="$LOCK_INCOMPLETE_TOML_BIN/gitleaks" \
    "$AG_CLI" scan-path \
      "$LOCK_INVALID_ESCAPE_DIR/$invalid_escape_name" >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 1 ]; then
    ok "scan-path keeps invalid-escape $invalid_escape_name bytes scannable"
  else
    not_ok "scan-path must detect checksum bytes after invalid TOML in $invalid_escape_name (expected 1, got $status)"
  fi
done

for incomplete_unicode_escape in u u12 U0001F60; do
  incomplete_unicode_dir="$LOCK_INCOMPLETE_UNICODE_DIR/$incomplete_unicode_escape"
  for incomplete_unicode_name in Cargo.lock uv.lock; do
    AGENT_GUARD_GITLEAKS_BIN="$LOCK_INCOMPLETE_TOML_BIN/gitleaks" \
      "$AG_CLI" scan-path \
        "$incomplete_unicode_dir/$incomplete_unicode_name" >"$OUT" 2>"$ERR"
    status=$?
    if [ "$status" -eq 1 ]; then
      ok "scan-path keeps incomplete \\$incomplete_unicode_escape $incomplete_unicode_name bytes scannable"
    else
      not_ok "scan-path must detect checksum bytes after incomplete \\$incomplete_unicode_escape in $incomplete_unicode_name (expected 1, got $status)"
    fi
  done
done

for crlf_fold_name in Cargo.lock uv.lock; do
  AGENT_GUARD_GITLEAKS_BIN="$LOCK_INCOMPLETE_TOML_BIN/gitleaks" \
    "$AG_CLI" scan-path \
      "$LOCK_CRLF_FOLD_DIR/$crlf_fold_name" >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 0 ]; then
    ok "scan-path neutralizes eligible checksums in CRLF-folded $crlf_fold_name"
  else
    not_ok "scan-path must not report a false positive for valid CRLF-folded $crlf_fold_name (expected 0, got $status)"
  fi
done

LOCK_MALFORMED_TAIL_DIR="$TMP_ROOT/lockfile-malformed-tail-dir"
mkdir -p "$LOCK_MALFORMED_TAIL_DIR"
printf 'example.com/module v1.0.0 %s trailing-junk\n' \
  "$LOCK_FRAGMENT_H1" >"$LOCK_MALFORMED_TAIL_DIR/go.sum"
printf '  integrity sha512-%s trailing-junk\n' \
  "$LOCK_FRAGMENT_SHA512" >"$LOCK_MALFORMED_TAIL_DIR/yarn.lock"
{
  printf '%s\n' '[[package]]'
  printf 'checksum = "%s", trailing-junk\n' "$LOCK_FRAGMENT_HEX"
} >"$LOCK_MALFORMED_TAIL_DIR/Cargo.lock"
for malformed_tail_name in go.sum yarn.lock Cargo.lock; do
  malformed_tail_path="$LOCK_MALFORMED_TAIL_DIR/$malformed_tail_name"
  malformed_tail_filtered="$LOCK_MALFORMED_TAIL_DIR/$malformed_tail_name.filtered"
  "$AG_CLI" filter-lockfile-hashes \
    "$malformed_tail_path" "$malformed_tail_path" >"$malformed_tail_filtered"
  status=$?
  if [ "$status" -eq 0 ] \
      && cmp -s "$malformed_tail_path" "$malformed_tail_filtered"; then
    ok "$malformed_tail_name filtering preserves malformed trailing data"
  else
    not_ok "$malformed_tail_name filtering must not neutralize before trailing data"
  fi
  AGENT_GUARD_GITLEAKS_BIN="$LOCK_INCOMPLETE_TOML_BIN/gitleaks" \
    "$AG_CLI" scan-path "$malformed_tail_path" \
      >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 1 ]; then
    ok "scan-path keeps malformed $malformed_tail_name checksum bytes scannable"
  else
    not_ok "scan-path must detect checksum bytes before trailing data in $malformed_tail_name (expected 1, got $status)"
  fi
done

LOCK_SCHEMA_DIR="$TMP_ROOT/lockfile-schema-dir"
mkdir -p "$LOCK_SCHEMA_DIR"
{
  printf '%s\n' '[[package]]'
  printf 'checksum = "%s"\n' "$LOCK_FRAGMENT_HEX"
  printf '%s\n' '[root]'
  printf 'checksum = "%s"\n' "$LOCK_FRAGMENT_HEX"
  printf '%s\n' '[[patch.unused]]'
  printf 'checksum = "%s"\n' "$LOCK_FRAGMENT_HEX"
  printf '%s\n' '[credentials]'
  printf '%s\n' 'api_token = "marker"'
  printf 'checksum = "%s"\n' "$LOCK_FRAGMENT_HEX"
} >"$LOCK_SCHEMA_DIR/Cargo.lock"
cargo_schema_filtered=$("$AG_CLI" filter-lockfile-hashes \
  "$LOCK_SCHEMA_DIR/Cargo.lock" "$LOCK_SCHEMA_DIR/Cargo.lock")
cargo_schema_expected=$(printf '[[package]]\nchecksum = "CHECKSUM"\n[root]\nchecksum = "CHECKSUM"\n[[patch.unused]]\nchecksum = "CHECKSUM"\n[credentials]\napi_token = "marker"\nchecksum = "%s"' \
  "$LOCK_FRAGMENT_HEX")
if [ "$cargo_schema_filtered" = "$cargo_schema_expected" ]; then
  ok "Cargo.lock filtering is limited to dependency checksum tables"
else
  not_ok "Cargo.lock filtering preserves checksum fields outside its generated schema"
fi

{
  printf '%s\n' '[[package]]'
  printf 'sdist = { url = "https://example.invalid/sdist", hash = "sha256:%s" }\n' \
    "$LOCK_FRAGMENT_HEX"
  printf '%s\n' 'wheels = ['
  printf '    { url = "https://example.invalid/a", hash = "sha256:%s" },\n' \
    "$LOCK_FRAGMENT_HEX"
  printf '    { url = "https://example.invalid/b", hash = "sha256:%s" },\n' \
    "$LOCK_FRAGMENT_HEX"
  printf '%s\n' ']'
  printf '%s\n' '[[distribution]]'
  printf 'sdist = { url = "https://example.invalid/legacy", hash = "sha256:%s" }\n' \
    "$LOCK_FRAGMENT_HEX"
  printf '%s\n' '[credentials]'
  printf '%s\n' 'api_token = "marker"'
  printf 'sdist = { url = "https://example.invalid/forged", hash = "sha256:%s" }\n' \
    "$LOCK_FRAGMENT_HEX"
} >"$LOCK_SCHEMA_DIR/uv.lock"
uv_schema_filtered=$("$AG_CLI" filter-lockfile-hashes \
  "$LOCK_SCHEMA_DIR/uv.lock" "$LOCK_SCHEMA_DIR/uv.lock")
uv_schema_expected=$(printf '[[package]]\nsdist = { url = "https://example.invalid/sdist", hash = "sha256:CHECKSUM" }\nwheels = [\n    { url = "https://example.invalid/a", hash = "sha256:CHECKSUM" },\n    { url = "https://example.invalid/b", hash = "sha256:CHECKSUM" },\n]\n[[distribution]]\nsdist = { url = "https://example.invalid/legacy", hash = "sha256:CHECKSUM" }\n[credentials]\napi_token = "marker"\nsdist = { url = "https://example.invalid/forged", hash = "sha256:%s" }' \
  "$LOCK_FRAGMENT_HEX")
if [ "$uv_schema_filtered" = "$uv_schema_expected" ]; then
  ok "uv.lock filtering is limited to URL-bearing artifact records"
else
  not_ok "uv.lock filtering preserves hash fields outside generated artifact records"
fi

LOCK_NUL_UV="$LOCK_SCHEMA_DIR/uv-nul.lock"
LOCK_NUL_FILTERED="$LOCK_SCHEMA_DIR/uv-nul.filtered"
{
  printf '%s\n' '[[package]]'
  printf 'sdist = { url = "https://example.invalid/nul", hash = "sha256:%s" }' \
    "$LOCK_FRAGMENT_HEX"
  printf '\000api_token = "%s"\n' "$LOCK_FRAGMENT_HEX"
} >"$LOCK_NUL_UV"
"$AG_CLI" filter-lockfile-hashes \
  uv.lock "$LOCK_NUL_UV" >"$LOCK_NUL_FILTERED"
if cmp -s "$LOCK_NUL_UV" "$LOCK_NUL_FILTERED"; then
  ok "lockfile filtering preserves NUL-bearing input byte-for-byte"
else
  not_ok "lockfile filtering must not let awk discard bytes after NUL"
fi

LOCK_INVALID_UTF8_UV="$LOCK_SCHEMA_DIR/uv-invalid-utf8.lock"
LOCK_INVALID_UTF8_FILTERED="$LOCK_SCHEMA_DIR/uv-invalid-utf8.filtered"
LOCK_INVALID_UTF8_EXPECTED="$LOCK_SCHEMA_DIR/uv-invalid-utf8.expected"
{
  printf '%s\n' '[[package]]'
  printf 'sdist = { url = "https://example.invalid/invalid", hash = "sha256:%s" }' \
    "$LOCK_FRAGMENT_HEX"
  printf '\377api_token = "%s"\n' "$LOCK_FRAGMENT_HEX"
} >"$LOCK_INVALID_UTF8_UV"
{
  printf '%s\n' '[[package]]'
  printf '%s' \
    'sdist = { url = "https://example.invalid/invalid", hash = "sha256:CHECKSUM" }'
  printf '\377api_token = "%s"\n' "$LOCK_FRAGMENT_HEX"
} >"$LOCK_INVALID_UTF8_EXPECTED"
"$AG_CLI" filter-lockfile-hashes \
  uv.lock "$LOCK_INVALID_UTF8_UV" >"$LOCK_INVALID_UTF8_FILTERED"
status=$?
if [ "$status" -eq 0 ] \
    && cmp -s "$LOCK_INVALID_UTF8_EXPECTED" "$LOCK_INVALID_UTF8_FILTERED"; then
  ok "lockfile filtering preserves invalid UTF-8 bytes and their credential suffix"
else
  not_ok "lockfile filtering must parse invalid UTF-8 in the byte locale"
fi

{
  printf '%s\n' '{'
  printf '%s\n' '  "packages": {'
  printf '%s\n' '    "node_modules/example": {'
  printf '      "integrity": "sha512-%s",\n' "$LOCK_FRAGMENT_SHA512"
  printf '%s\n' '      "api_token": {'
  printf '        "integrity": "sha512-%s"\n' "$LOCK_FRAGMENT_SHA512"
  printf '%s\n' '      }'
  printf '%s\n' '    }'
  printf '%s\n' '  },'
  printf '%s\n' '  "dependencies": {'
  printf '%s\n' '    "example": {'
  printf '      "integrity": "sha512-%s",\n' "$LOCK_FRAGMENT_SHA512"
  printf '%s\n' '      "dependencies": {'
  printf '%s\n' '        "nested": {'
  printf '          "integrity": "sha512-%s"\n' "$LOCK_FRAGMENT_SHA512"
  printf '%s\n' '        }'
  printf '%s\n' '      }'
  printf '%s\n' '    }'
  printf '%s\n' '  },'
  printf '%s\n' '  "api_token": {'
  printf '    "integrity": "sha512-%s"\n' "$LOCK_FRAGMENT_SHA512"
  printf '%s\n' '  }'
  printf '%s\n' '}'
} >"$LOCK_SCHEMA_DIR/package-lock.json"
package_schema_filtered=$("$AG_CLI" filter-lockfile-hashes \
  "$LOCK_SCHEMA_DIR/package-lock.json" "$LOCK_SCHEMA_DIR/package-lock.json")
package_schema_expected=$(printf '{\n  "packages": {\n    "node_modules/example": {\n      "integrity": "CHECKSUM",\n      "api_token": {\n        "integrity": "sha512-%s"\n      }\n    }\n  },\n  "dependencies": {\n    "example": {\n      "integrity": "CHECKSUM",\n      "dependencies": {\n        "nested": {\n          "integrity": "CHECKSUM"\n        }\n      }\n    }\n  },\n  "api_token": {\n    "integrity": "sha512-%s"\n  }\n}' \
  "$LOCK_FRAGMENT_SHA512" "$LOCK_FRAGMENT_SHA512")
if [ "$package_schema_filtered" = "$package_schema_expected" ]; then
  ok "package-lock filtering is limited to package dependency maps"
else
  not_ok "package-lock filtering preserves integrity fields outside its generated schema"
fi

LOCK_JSON_TRUNCATED="$LOCK_SCHEMA_DIR/package-lock-truncated.json"
{
  printf '%s\n' '{'
  printf '%s\n' '  "packages": {'
  printf '%s\n' '    "node_modules/example": {'
  printf '      "integrity": "sha512-%s"\n' "$LOCK_FRAGMENT_SHA512"
} >"$LOCK_JSON_TRUNCATED"
truncated_json_filtered=$("$AG_CLI" filter-lockfile-hashes \
  package-lock.json "$LOCK_JSON_TRUNCATED")
truncated_json_expected=$(cat "$LOCK_JSON_TRUNCATED")
if [ "$truncated_json_filtered" = "$truncated_json_expected" ]; then
  ok "package-lock filtering preserves malformed JSON for conservative scanning"
else
  not_ok "package-lock filtering does not neutralize integrity before full JSON validation"
fi

LOCK_JSON_SWAP_BIN="$LOCK_SCHEMA_DIR/package-lock-swap-bin"
LOCK_JSON_SWAP_SOURCE="$LOCK_SCHEMA_DIR/package-lock-swap.json"
LOCK_JSON_SWAP_REPLACEMENT="$LOCK_SCHEMA_DIR/package-lock-swap-replacement.json"
mkdir -p "$LOCK_JSON_SWAP_BIN"
cat >"$LOCK_JSON_SWAP_BIN/jq" <<'STUB'
#!/bin/sh
"$AG_TEST_REAL_JQ" "$@"
status=$?
if [ "$status" -eq 0 ]; then
  mv "$AG_TEST_SWAP_REPLACEMENT" "$AG_TEST_SWAP_SOURCE"
fi
exit "$status"
STUB
chmod +x "$LOCK_JSON_SWAP_BIN/jq"
cp "$LOCK_SCHEMA_DIR/package-lock.json" "$LOCK_JSON_SWAP_SOURCE"
cp "$LOCK_JSON_TRUNCATED" "$LOCK_JSON_SWAP_REPLACEMENT"
swap_json_filtered=$(AG_TEST_REAL_JQ="$REAL_JQ" \
  AG_TEST_SWAP_SOURCE="$LOCK_JSON_SWAP_SOURCE" \
  AG_TEST_SWAP_REPLACEMENT="$LOCK_JSON_SWAP_REPLACEMENT" \
  PATH="$LOCK_JSON_SWAP_BIN:$PATH" \
  "$AG_CLI" filter-lockfile-hashes \
    package-lock.json "$LOCK_JSON_SWAP_SOURCE")
swap_json_source=$(cat "$LOCK_JSON_SWAP_SOURCE")
if [ "$swap_json_filtered" = "$package_schema_expected" ] \
    && [ "$swap_json_source" = "$truncated_json_expected" ]; then
  ok "package-lock validation and filtering use one immutable snapshot"
else
  not_ok "package-lock path replacement cannot swap bytes after validation"
fi

LOCK_JSON_DEEP="$LOCK_SCHEMA_DIR/package-lock-deep.json"
{
  json_depth_i=0
  while [ "$json_depth_i" -lt 260 ]; do
    printf '%s\n' '{'
    json_depth_i=$((json_depth_i + 1))
  done
  printf '"integrity": "sha512-%s"\n' "$LOCK_FRAGMENT_SHA512"
} >"$LOCK_JSON_DEEP"
deep_json_filtered=$("$AG_CLI" filter-lockfile-hashes \
  package-lock.json "$LOCK_JSON_DEEP")
deep_json_lines=$(wc -l <"$LOCK_JSON_DEEP" | tr -d ' ')
deep_json_filtered_lines=$(printf '%s\n' "$deep_json_filtered" | wc -l | tr -d ' ')
if printf '%s' "$deep_json_filtered" \
     | grep -Fq "sha512-$LOCK_FRAGMENT_SHA512" \
   && [ "$deep_json_filtered_lines" -eq "$deep_json_lines" ]; then
  ok "package-lock filtering fails conservative beyond bounded JSON depth"
else
  not_ok "package-lock filtering bounds nested parser state without dropping content"
fi

if [ -n "$REAL_GITLEAKS" ]; then
  # Synthetic PEM fixtures: gitleaks default rules match on the BEGIN/END
  # headers, so the body content is irrelevant for detection. We split the
  # header literal across two printf arguments so this script itself never
  # contains "BEGIN <KIND> PRIVATE KEY-----" on a single line — that keeps
  # the test source clean to upstream secret scanners. The body is an
  # obvious placeholder string ("...AGENT-GUARD-FIXTURE-NEVER-A-REAL-KEY...")
  # so a casual reader cannot mistake it for a leaked key.
  PEM_BODY='AGENT-GUARD-FIXTURE-NEVER-A-REAL-KEY'
  PEM_BODY="${PEM_BODY}-${PEM_BODY}-${PEM_BODY}-${PEM_BODY}"

  RSA_FIXTURE_DIR="$TMP_ROOT/rsa-fixture-dir"
  mkdir -p "$RSA_FIXTURE_DIR"
  {
    printf '%s%s\n' '-----BEGIN RSA ' 'PRIVATE KEY-----'
    printf '%s\n' "$PEM_BODY"
    printf '%s%s\n' '-----END RSA ' 'PRIVATE KEY-----'
  } > "$RSA_FIXTURE_DIR/rsa-private-key-fixture.txt"
  PATH="$(dirname "$REAL_GITLEAKS"):$ORIGINAL_PATH" "$AG_CLI" scan-path "$RSA_FIXTURE_DIR" >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 1 ]; then
    ok "real gitleaks detects an RSA private key through scan-path"
  else
    not_ok "real gitleaks detects an RSA private key through scan-path (expected 1, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi

  OPENSSH_FIXTURE_DIR="$TMP_ROOT/openssh-fixture-dir"
  mkdir -p "$OPENSSH_FIXTURE_DIR"
  {
    printf '%s%s\n' '-----BEGIN OPENSSH ' 'PRIVATE KEY-----'
    printf '%s\n' "$PEM_BODY"
    printf '%s%s\n' '-----END OPENSSH ' 'PRIVATE KEY-----'
  } > "$OPENSSH_FIXTURE_DIR/openssh-private-key-fixture.txt"
  PATH="$(dirname "$REAL_GITLEAKS"):$ORIGINAL_PATH" "$AG_CLI" scan-path "$OPENSSH_FIXTURE_DIR" >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 1 ]; then
    ok "real gitleaks detects an OpenSSH private key through scan-path"
  else
    not_ok "real gitleaks detects an OpenSSH private key through scan-path (expected 1, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi

  # Rank 5: the anchored allowlist no longer suppresses a real secret that
  # merely contains a long run of x's. The PAT is assembled at runtime so this
  # script never holds a contiguous `ghp_`-shaped literal that upstream scanners
  # would flag; the 36-char body carries a 12-x run the old `x{8,}` regex masked.
  PAT_HEAD='ghp_'
  PAT_BODY='0123456789'
  PAT_XRUN='xxxxxxxxxxxx'
  PAT_TAIL='0123456789ABCD'
  XRUN_FIXTURE_DIR="$TMP_ROOT/xrun-fixture-dir"
  mkdir -p "$XRUN_FIXTURE_DIR"
  printf 'token = %s%s%s%s\n' "$PAT_HEAD" "$PAT_BODY" "$PAT_XRUN" "$PAT_TAIL" \
    > "$XRUN_FIXTURE_DIR/conf.txt"
  PATH="$(dirname "$REAL_GITLEAKS"):$ORIGINAL_PATH" "$AG_CLI" scan-path "$XRUN_FIXTURE_DIR" >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 1 ]; then
    ok "real gitleaks still flags a PAT containing a 12-x run (anchored allowlist)"
  else
    not_ok "real gitleaks still flags a PAT containing a 12-x run (expected 1, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi

  # The word-placeholder allowlist is anchored to the whole secret too: a real
  # vendor token that merely embeds `example_token` / `dummy_secret` keeps its
  # finding, while a bare placeholder stays exempt. Assembled at runtime so this
  # file never holds a contiguous vendor-shaped literal.
  EMBED_HEAD='sk-proj-'
  EMBED_TOKEN=$(printf '%sAAAAAAA%sBBBBBBBBCCCCCC' "$EMBED_HEAD" 'example_token')
  EMBED_FIXTURE_DIR="$TMP_ROOT/embed-placeholder-dir"
  mkdir -p "$EMBED_FIXTURE_DIR"
  printf 'value = %s\n' "$EMBED_TOKEN" > "$EMBED_FIXTURE_DIR/conf.txt"
  PATH="$(dirname "$REAL_GITLEAKS"):$ORIGINAL_PATH" "$AG_CLI" scan-path "$EMBED_FIXTURE_DIR" >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 1 ]; then
    ok "real gitleaks flags a real token that merely embeds an example_token substring"
  else
    not_ok "real gitleaks flags a token embedding example_token (expected 1, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi

  PLACEHOLDER_WORD_DIR="$TMP_ROOT/placeholder-word-dir"
  mkdir -p "$PLACEHOLDER_WORD_DIR"
  {
    printf 'a = %s\n' 'example_token'
    printf 'b = %s\n' 'dummy_secret'
    printf 'c = %s\n' 'not-a-real-token'
  } > "$PLACEHOLDER_WORD_DIR/conf.txt"
  PATH="$(dirname "$REAL_GITLEAKS"):$ORIGINAL_PATH" "$AG_CLI" scan-path "$PLACEHOLDER_WORD_DIR" >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 0 ]; then
    ok "bare word placeholders stay exempt (example_token, dummy_secret, not-a-real-token)"
  else
    not_ok "bare word placeholders stay exempt (expected 0, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi

  # Issue #98: the vendor-token shape rule catches a LOW-entropy token under a
  # generic variable name. Every alternation branch gets a fixture (a typo in
  # one branch must not ship green), and the bodies are low-entropy on purpose
  # so the default entropy-gated rules stay silent — each CAUGHT verdict is
  # attributable to the shape rule alone. Assembled at runtime so this file
  # never holds a contiguous token-shaped literal.
  LOWPAT_HEAD='ghp_'
  LOWPAT_BODY='1212121212121212121212121212121212ab'
  SHAPE_B35='121212121212121212121212121212121ab'
  SHAPE_B20='121212121212121212ab'
  SHAPE_B16='ABABABABABABAB12'
  SHAPE_B82="${LOWPAT_BODY}_${LOWPAT_BODY}12121212a"
  SHAPE_B64="12121212121212121212121212121212121212121212121212121212121212ab"
  SHAPE_FIXTURE_DIR="$TMP_ROOT/shape-fixture-dir"
  mkdir -p "$SHAPE_FIXTURE_DIR"
  for shape_case in \
    "github-classic ${LOWPAT_HEAD} ${LOWPAT_BODY}" \
    "github-embedded-x-run ${LOWPAT_HEAD} 121212121212xxxxxxxxxxxx121212121212" \
    "github-oauth gho_ ${LOWPAT_BODY}" \
    "github-user ghu_ ${LOWPAT_BODY}" \
    "github-app ghs_ ${LOWPAT_BODY}" \
    "github-refresh ghr_ ${LOWPAT_BODY}" \
    "github-fine-grained github_pat_ ${SHAPE_B82}" \
    "aws-a3t A3TA ${SHAPE_B16}" \
    "aws-akia AKIA ${SHAPE_B16}" \
    "aws-asia ASIA ${SHAPE_B16}" \
    "aws-abia ABIA ${SHAPE_B16}" \
    "aws-acca ACCA ${SHAPE_B16}" \
    "anthropic sk-ant- ${SHAPE_B20}" \
    "openai-project sk-proj- ${SHAPE_B20}" \
    "openai-service-account sk-svcacct- ${SHAPE_B20}" \
    "openai-admin sk-admin- ${SHAPE_B20}" \
    "npm npm_ ${LOWPAT_BODY}" \
    "gcp-api-key AIza ${SHAPE_B35}" \
    "slack-bot xoxb- 1212121212-1212121212121-abababababababababababab" \
    "slack-refresh xoxe- 1-1212121212-abababababababababababab" \
    "gitlab glpat- ${SHAPE_B20}" \
    "digitalocean dop_v1_ ${SHAPE_B64}"; do
    shape_label=${shape_case%% *}
    shape_rest=${shape_case#* }
    shape_head=${shape_rest%% *}
    shape_body=${shape_rest#* }
    printf 'AGDEMO_VAR=%s%s\n' "$shape_head" "$shape_body" > "$SHAPE_FIXTURE_DIR/conf.txt"
    PATH="$(dirname "$REAL_GITLEAKS"):$ORIGINAL_PATH" "$AG_CLI" scan-path "$SHAPE_FIXTURE_DIR" >"$OUT" 2>"$ERR"
    status=$?
    if [ "$status" -eq 1 ]; then
      ok "shape rule flags a low-entropy $shape_label token under a generic key"
    else
      not_ok "shape rule flags a low-entropy $shape_label token under a generic key (expected 1, got $status)"
      sed 's/^/  stderr: /' "$ERR"
    fi
  done

  # ...and `exec` masks the same value end-to-end (the shell-escape path the
  # issue was reported against).
  exec_shape=$(PATH="$(dirname "$REAL_GITLEAKS"):$ORIGINAL_PATH" "$AG_CLI" exec -- printf 'AGDEMO_VAR=%s%s\n' "$LOWPAT_HEAD" "$LOWPAT_BODY" 2>/dev/null)
  if printf '%s' "$exec_shape" | grep -q '\[REDACTED\]' \
     && ! printf '%s' "$exec_shape" | grep -q "$LOWPAT_BODY"; then
    ok "exec masks a low-entropy vendor-prefixed token under a generic key"
  else
    not_ok "exec masks a low-entropy vendor-prefixed token under a generic key"
    printf '%s\n' "  out: $exec_shape"
  fi

  # Docs placeholders stay exempt from the shape rule: a body that is one
  # x-run through the end of the token (the anchored rule-scoped allowlist —
  # an x-run merely EMBEDDED in a token does not exempt it, covered by the
  # github-embedded-x-run fixture above) and the AWS documentation key ending
  # in EXAMPLE.
  PLACEHOLDER_FIXTURE_DIR="$TMP_ROOT/shape-placeholder-dir"
  mkdir -p "$PLACEHOLDER_FIXTURE_DIR"
  {
    printf 'AGDEMO_VAR=%sxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\n' "$LOWPAT_HEAD"
    printf 'AGDEMO_AWS=%s%s\n' 'AKIA' 'IOSFODNN7EXAMPLE'
  } > "$PLACEHOLDER_FIXTURE_DIR/conf.txt"
  PATH="$(dirname "$REAL_GITLEAKS"):$ORIGINAL_PATH" "$AG_CLI" scan-path "$PLACEHOLDER_FIXTURE_DIR" >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 0 ]; then
    ok "shape rule leaves x-run and AWS-docs EXAMPLE placeholders alone"
  else
    not_ok "shape rule leaves x-run and AWS-docs EXAMPLE placeholders alone (expected 0, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi

  # Lockfile checksum allowlists are path + field combinations. A go.sum line
  # whose module name ends in `api` reproduces the default generic-api-key false
  # positive, while the identical line outside go.sum and a credential mixed
  # into go.sum must remain findings.
  LOCK_SUM=$(printf '%s%s%s' 'h1:QmvMAjj2aEICy' 'tGiWzmxoE0x2KZvE' '0fvmqMOfy2tjT8=')
  LOCK_B64=${LOCK_SUM#h1:}
  LOCK_B64_BODY=${LOCK_B64%=}
  LOCK_SHA512="${LOCK_B64_BODY}${LOCK_B64_BODY}=="
  LOCK_SECRET=$(printf '%s%s' 'A1b2C3d4E5f6G7h8' 'I9j0K1l2M3n4O5p6')
  LOCK_PATH_VALUE=$(printf '%s%s' "$LOWPAT_HEAD" "$LOWPAT_BODY")
  LOCK_HEX=$(printf '%s%s' '0123456789abcdef0123456789abcdef' 'fedcba9876543210fedcba9876543210')
  LOCKFILE_FIXTURE_DIR="$TMP_ROOT/lockfile-hash-dir"
  mkdir -p "$LOCKFILE_FIXTURE_DIR"
  printf 'example.com/clientapi v1.2.3 %s\n' "$LOCK_SUM" >"$LOCKFILE_FIXTURE_DIR/go.sum"
  {
    printf '%s\n' '{'
    printf '%s\n' '  "packages": {'
    printf '%s\n' '    "node_modules/example": {'
    printf '      "integrity": "sha512-%s"\n' "$LOCK_SHA512"
    printf '%s\n' '    }'
    printf '%s\n' '  }'
    printf '%s\n' '}'
  } >"$LOCKFILE_FIXTURE_DIR/package-lock.json"
  printf '  integrity sha512-%s\n' "$LOCK_SHA512" >"$LOCKFILE_FIXTURE_DIR/yarn.lock"
  printf '[[package]]\nchecksum = "%s"\n' \
    "$LOCK_HEX" >"$LOCKFILE_FIXTURE_DIR/Cargo.lock"
  printf '[[package]]\nsdist = { url = "https://example.invalid/pkg", hash = "sha256:%s" }\n' \
    "$LOCK_HEX" >"$LOCKFILE_FIXTURE_DIR/uv.lock"
  PATH="$(dirname "$REAL_GITLEAKS"):$ORIGINAL_PATH" "$AG_CLI" \
    scan-path "$LOCKFILE_FIXTURE_DIR" >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 0 ]; then
    ok "lockfile checksum fields are exempt only in recognized lockfile paths"
  else
    not_ok "recognized lockfile checksum fields stay clean (expected 0, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi

  {
    printf '%s\n' '[[package]]'
    printf 'sdist = { url = "https://example.invalid/nul", hash = "sha256:%s" }' \
      "$LOCK_HEX"
    printf '\000AGDEMO_VAR=%s\n' "$LOCK_PATH_VALUE"
  } >"$LOCKFILE_FIXTURE_DIR/uv.lock"
  PATH="$(dirname "$REAL_GITLEAKS"):$ORIGINAL_PATH" "$AG_CLI" \
    scan-path "$LOCKFILE_FIXTURE_DIR/uv.lock" >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 1 ]; then
    ok "scan-path detects a credential after NUL in a recognized lockfile"
  else
    not_ok "NUL-bearing lockfile input remains fully scannable (expected 1, got $status)"
  fi

  {
    printf '%s\n' '[[package]]'
    printf 'sdist = { url = "https://example.invalid/invalid", hash = "sha256:%s" }' \
      "$LOCK_HEX"
    printf '\377AGDEMO_VAR=%s\n' "$LOCK_PATH_VALUE"
  } >"$LOCKFILE_FIXTURE_DIR/uv.lock"
  PATH="$(dirname "$REAL_GITLEAKS"):$ORIGINAL_PATH" "$AG_CLI" \
    scan-path "$LOCKFILE_FIXTURE_DIR/uv.lock" >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 1 ]; then
    ok "scan-path detects a credential after invalid UTF-8 in a recognized lockfile"
  else
    not_ok "invalid-UTF-8 lockfile input remains fully scannable (expected 1, got $status)"
  fi

  LOCK_BINARY_UNTRACKED_REPO="$TMP_ROOT/lockfile-binary-untracked-git-dir"
  mkdir -p "$LOCK_BINARY_UNTRACKED_REPO"
  (
    cd "$LOCK_BINARY_UNTRACKED_REPO"
    git init -q
    git config user.email test@example.com
    git config user.name "Agent Guard Tests"
    printf '%s\n' clean >README.md
    git add README.md
    git commit -q -m init
    {
      printf '%s\n' '[[package]]'
      printf 'sdist = { url = "https://example.invalid/untracked", hash = "sha256:%s" }' \
        "$LOCK_HEX"
      printf '\377AGDEMO_VAR=%s\n' "$LOCK_PATH_VALUE"
    } >uv.lock
    PATH="$(dirname "$REAL_GITLEAKS"):$ORIGINAL_PATH" \
      "$AG_CLI" scan-working-tree
  ) >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 1 ]; then
    ok "untracked scanning detects a credential after invalid UTF-8 in a lockfile"
  else
    not_ok "binary-safe untracked lockfile preparation preserves findings (expected 1, got $status)"
  fi

  # go.sum checksums are the third field. An h1-shaped secret in the module
  # token must not be mistaken for that checksum and erased.
  LOCK_HARMLESS_BODY=$(awk 'BEGIN { for (i = 0; i < 43; i++) printf "A" }')
  printf 'clientapi-h1:%s= v1.2.3 h1:%s=\n' \
    "$LOCK_B64_BODY" "$LOCK_HARMLESS_BODY" >"$LOCKFILE_FIXTURE_DIR/go.sum"
  go_field_filtered=$("$AG_CLI" filter-lockfile-hashes \
    "$LOCKFILE_FIXTURE_DIR/go.sum" "$LOCKFILE_FIXTURE_DIR/go.sum")
  if printf '%s' "$go_field_filtered" | grep -Fq "clientapi-h1:$LOCK_B64_BODY=" \
     && printf '%s' "$go_field_filtered" | grep -Fq 'v1.2.3 h1:CHECKSUM'; then
    ok "go.sum filter neutralizes only the third checksum field"
  else
    not_ok "go.sum filter preserves h1-shaped module text"
  fi
  PATH="$(dirname "$REAL_GITLEAKS"):$ORIGINAL_PATH" "$AG_CLI" \
    scan-path "$LOCKFILE_FIXTURE_DIR/go.sum" >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 1 ]; then
    ok "scan-path detects an h1-shaped credential in the go.sum module field"
  else
    not_ok "go.sum checksum filtering keeps earlier fields scannable (expected 1, got $status)"
  fi
  printf 'example.com/clientapi v1.2.3 %s\n' "$LOCK_SUM" >"$LOCKFILE_FIXTURE_DIR/go.sum"

  # Field names must be exact. Preserve prefixed user fields byte-for-byte even
  # when their suffix resembles an allowlisted checksum field.
  {
    printf 'api_integrity sha512-%s\n' "$LOCK_SHA512"
    printf 'api checksum: %s\n' "$LOCK_HEX"
  } >"$LOCKFILE_FIXTURE_DIR/yarn.lock"
  printf 'api_checksum = "%s"\n' "$LOCK_HEX" >"$LOCKFILE_FIXTURE_DIR/Cargo.lock"
  printf '[[package]]\napi_hash = "sha256:%s"\n' \
    "$LOCK_HEX" >"$LOCKFILE_FIXTURE_DIR/uv.lock"
  prefixed_yarn=$("$AG_CLI" filter-lockfile-hashes \
    "$LOCKFILE_FIXTURE_DIR/yarn.lock" "$LOCKFILE_FIXTURE_DIR/yarn.lock")
  prefixed_cargo=$("$AG_CLI" filter-lockfile-hashes \
    "$LOCKFILE_FIXTURE_DIR/Cargo.lock" "$LOCKFILE_FIXTURE_DIR/Cargo.lock")
  prefixed_uv=$("$AG_CLI" filter-lockfile-hashes \
    "$LOCKFILE_FIXTURE_DIR/uv.lock" "$LOCKFILE_FIXTURE_DIR/uv.lock")
  prefixed_yarn_expected=$(printf 'api_integrity sha512-%s\napi checksum: %s' \
    "$LOCK_SHA512" "$LOCK_HEX")
  if [ "$prefixed_yarn" = "$prefixed_yarn_expected" ] \
     && [ "$prefixed_cargo" = "api_checksum = \"$LOCK_HEX\"" ] \
     && [ "$prefixed_uv" = "$(printf '[[package]]\napi_hash = "sha256:%s"' "$LOCK_HEX")" ]; then
    ok "lockfile filter does not neutralize prefixed checksum-like fields"
  else
    not_ok "lockfile filter preserves prefixed checksum-like fields byte-for-byte"
  fi

  # Checksum-shaped text inside a quoted note or comment is not a structural
  # lockfile field. It can itself be the value of a credential assignment, so
  # neutralizing it would erase a real finding before gitleaks sees the record.
  printf "note = 'api_token = { checksum = \"%s\" }'\n" \
    "$LOCK_HEX" >"$LOCKFILE_FIXTURE_DIR/Cargo.lock"
  printf "[[package]]\nnote = 'api_token = { hash = \"sha256:%s\" }'\n" \
    "$LOCK_HEX" >"$LOCKFILE_FIXTURE_DIR/uv.lock"
  printf 'note "api_token = { integrity sha512-%s }"\n' \
    "$LOCK_SHA512" >"$LOCKFILE_FIXTURE_DIR/yarn.lock"
  quoted_cargo_expected=$(cat "$LOCKFILE_FIXTURE_DIR/Cargo.lock")
  quoted_uv_expected=$(cat "$LOCKFILE_FIXTURE_DIR/uv.lock")
  quoted_yarn_expected=$(cat "$LOCKFILE_FIXTURE_DIR/yarn.lock")
  quoted_cargo=$("$AG_CLI" filter-lockfile-hashes \
    "$LOCKFILE_FIXTURE_DIR/Cargo.lock" "$LOCKFILE_FIXTURE_DIR/Cargo.lock")
  quoted_uv=$("$AG_CLI" filter-lockfile-hashes \
    "$LOCKFILE_FIXTURE_DIR/uv.lock" "$LOCKFILE_FIXTURE_DIR/uv.lock")
  quoted_yarn=$("$AG_CLI" filter-lockfile-hashes \
    "$LOCKFILE_FIXTURE_DIR/yarn.lock" "$LOCKFILE_FIXTURE_DIR/yarn.lock")
  if [ "$quoted_cargo" = "$quoted_cargo_expected" ] \
     && [ "$quoted_uv" = "$quoted_uv_expected" ] \
     && [ "$quoted_yarn" = "$quoted_yarn_expected" ]; then
    ok "lockfile filter preserves checksum-shaped text inside quoted values"
  else
    not_ok "lockfile filter does not treat quoted checksum text as structural fields"
  fi

  LOCK_CONTEXT_DIR="$TMP_ROOT/lockfile-context-dir"
  mkdir -p "$LOCK_CONTEXT_DIR"
  {
    printf '%s\n' '[[package]]'
    printf 'sdist = { url = "https://example.invalid/pkg?api_token=%s", hash = "sha256:%s" }\n' \
      "$LOCK_SECRET" "$LOCK_HEX"
    printf 'sdist = { url = "quoted%s", hash = "sha256:%s" }\n' "\\\\" "$LOCK_HEX"
  } >"$LOCK_CONTEXT_DIR/uv.lock"
  context_filtered=$("$AG_CLI" filter-lockfile-hashes \
    "$LOCK_CONTEXT_DIR/uv.lock" "$LOCK_CONTEXT_DIR/uv.lock")
  context_expected=$(printf "[[package]]\nsdist = { url = \"https://example.invalid/pkg?api_token=%s\", hash = \"sha256:CHECKSUM\" }\nsdist = { url = \"quoted%s\", hash = \"sha256:CHECKSUM\" }" \
    "$LOCK_SECRET" "\\\\")
  if [ "$context_filtered" = "$context_expected" ]; then
    ok "uv.lock filter continues after quoted text and honors even backslash parity"
  else
    not_ok "uv.lock quote context finds real hash fields after valid escaped text"
  fi

  LOCK_MULTILINE_DIR="$TMP_ROOT/lockfile-multiline-dir"
  mkdir -p "$LOCK_MULTILINE_DIR"
  {
    printf '%s\n' '[[package]]'
    printf '%s\n' 'note = """'
    printf 'api_token = { checksum = "%s" }\n' "$LOCK_HEX"
    printf '%s\n' '"""'
    printf 'checksum = "%s"\n' "$LOCK_HEX"
  } >"$LOCK_MULTILINE_DIR/Cargo.lock"
  {
    printf '%s\n' '[[package]]'
    printf "%s\n" "note = '''"
    printf 'api_token = { hash = "sha256:%s" }\n' "$LOCK_HEX"
    printf "%s\n" "'''"
    printf 'sdist = { url = "https://example.invalid/pkg", hash = "sha256:%s" }\n' \
      "$LOCK_HEX"
  } >"$LOCK_MULTILINE_DIR/uv.lock"
  multiline_cargo=$("$AG_CLI" filter-lockfile-hashes \
    "$LOCK_MULTILINE_DIR/Cargo.lock" "$LOCK_MULTILINE_DIR/Cargo.lock")
  multiline_uv=$("$AG_CLI" filter-lockfile-hashes \
    "$LOCK_MULTILINE_DIR/uv.lock" "$LOCK_MULTILINE_DIR/uv.lock")
  multiline_cargo_expected=$(printf '[[package]]\nnote = """\napi_token = { checksum = "%s" }\n"""\nchecksum = "CHECKSUM"' \
    "$LOCK_HEX")
  multiline_uv_expected=$(printf "[[package]]\nnote = '''\napi_token = { hash = \"sha256:%s\" }\n'''\nsdist = { url = \"https://example.invalid/pkg\", hash = \"sha256:CHECKSUM\" }" \
    "$LOCK_HEX")
  if [ "$multiline_cargo" = "$multiline_cargo_expected" ] \
     && [ "$multiline_uv" = "$multiline_uv_expected" ]; then
    ok "lockfile filter preserves TOML multiline strings across physical records"
  else
    not_ok "lockfile filter keeps multiline basic and literal string content scannable"
  fi

  # Use shapes that gitleaks actually recognizes to prove the exact-boundary
  # guard does not create a bypass in an allowlisted path.
  for lock_negative in yarn-checksum yarn-spaced-checksum cargo-checksum; do
    case "$lock_negative" in
      yarn-checksum)
        lock_negative_path="$LOCKFILE_FIXTURE_DIR/yarn.lock"
        printf 'api_checksum: %s\n' "$LOCK_HEX" >"$lock_negative_path"
        ;;
      yarn-spaced-checksum)
        lock_negative_path="$LOCKFILE_FIXTURE_DIR/yarn.lock"
        printf 'api checksum: %s\n' "$LOCK_HEX" >"$lock_negative_path"
        ;;
      cargo-checksum)
        lock_negative_path="$LOCKFILE_FIXTURE_DIR/Cargo.lock"
        printf 'api_checksum = "%s"\n' "$LOCK_HEX" >"$lock_negative_path"
        ;;
    esac
    PATH="$(dirname "$REAL_GITLEAKS"):$ORIGINAL_PATH" "$AG_CLI" \
      scan-path "$lock_negative_path" >"$OUT" 2>"$ERR"
    status=$?
    if [ "$status" -eq 1 ]; then
      ok "lockfile filter keeps prefixed field $lock_negative scannable"
    else
      not_ok "lockfile filter does not allowlist prefixed field $lock_negative (expected 1, got $status)"
    fi
  done

  # A valid-length checksum prefix followed by another value byte is not a
  # complete checksum field and must remain unchanged.
  {
    printf 'checksum: %sa\n' "$LOCK_HEX"
    printf 'integrity sha512-%sA\n' "$LOCK_SHA512"
  } >"$LOCKFILE_FIXTURE_DIR/yarn.lock"
  trailing_yarn=$("$AG_CLI" filter-lockfile-hashes \
    "$LOCKFILE_FIXTURE_DIR/yarn.lock" "$LOCKFILE_FIXTURE_DIR/yarn.lock")
  trailing_yarn_expected=$(printf 'checksum: %sa\nintegrity sha512-%sA' \
    "$LOCK_HEX" "$LOCK_SHA512")
  if [ "$trailing_yarn" = "$trailing_yarn_expected" ]; then
    ok "lockfile filter requires a delimiter after a checksum value"
  else
    not_ok "lockfile filter does not neutralize a checksum-length prefix"
  fi
  printf '  integrity sha512-%s\n' "$LOCK_SHA512" >"$LOCKFILE_FIXTURE_DIR/yarn.lock"
  printf '[[package]]\nchecksum = "%s"\n' \
    "$LOCK_HEX" >"$LOCKFILE_FIXTURE_DIR/Cargo.lock"
  printf '[[package]]\nsdist = { url = "https://example.invalid/pkg", hash = "sha256:%s" }\n' \
    "$LOCK_HEX" >"$LOCKFILE_FIXTURE_DIR/uv.lock"

  # Compact lockfile records can contain more than one recognized hash field.
  # Neutralize every field, not only the first, while preserving both URLs.
  printf '[[package]]\nwheels = [{ url = "https://example.invalid/a", hash = "sha256:%s" }, { url = "https://example.invalid/b", hash = "sha256:%s" }]\n' \
    "$LOCK_HEX" "$LOCK_HEX" >"$LOCKFILE_FIXTURE_DIR/uv.lock"
  multi_hash_filtered=$("$AG_CLI" filter-lockfile-hashes \
    "$LOCKFILE_FIXTURE_DIR/uv.lock" "$LOCKFILE_FIXTURE_DIR/uv.lock")
  multi_hash_count=$(printf '%s' "$multi_hash_filtered" \
    | awk -F 'sha256:CHECKSUM' '{ total += NF - 1 } END { print total + 0 }')
  if [ "$multi_hash_count" -eq 2 ] \
     && printf '%s' "$multi_hash_filtered" | grep -Fq 'https://example.invalid/a' \
     && printf '%s' "$multi_hash_filtered" | grep -Fq 'https://example.invalid/b' \
     && ! printf '%s' "$multi_hash_filtered" | grep -Fq "$LOCK_HEX"; then
    ok "lockfile filter neutralizes every checksum field on a compact record"
  else
    not_ok "lockfile filter neutralizes all compact-record checksums without dropping other text"
  fi
  printf 'hash = "sha256:%s"\n' "$LOCK_HEX" >"$LOCKFILE_FIXTURE_DIR/uv.lock"

  printf '[[package]]\nsdist = { url = "https://example.invalid/pkg?api_token=%s", hash = "sha256:%s", size = 1 }\n' \
    "$LOCK_SECRET" "$LOCK_HEX" >"$LOCKFILE_FIXTURE_DIR/uv.lock"
  PATH="$(dirname "$REAL_GITLEAKS"):$ORIGINAL_PATH" "$AG_CLI" \
    scan-path "$LOCKFILE_FIXTURE_DIR/uv.lock" >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 1 ]; then
    ok "scan-path rescans a credential beside an inline uv.lock checksum"
  else
    not_ok "scan-path preserves non-checksum text on an inline uv.lock record (expected 1, got $status)"
  fi
  printf 'hash = "sha256:%s"\n' "$LOCK_HEX" >"$LOCKFILE_FIXTURE_DIR/uv.lock"

  cp "$LOCKFILE_FIXTURE_DIR/go.sum" "$TMP_ROOT/safe-go-sum"
  printf 'api_token = "%s"\n' "$LOCK_SECRET" >>"$LOCKFILE_FIXTURE_DIR/go.sum"
  PATH="$(dirname "$REAL_GITLEAKS"):$ORIGINAL_PATH" "$AG_CLI" \
    scan-path "$LOCKFILE_FIXTURE_DIR/go.sum" >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 1 ]; then
    ok "scan-path still detects a credential mixed into a recognized lockfile"
  else
    not_ok "scan-path keeps non-checksum lockfile content scannable (expected 1, got $status)"
  fi
  cp "$TMP_ROOT/safe-go-sum" "$LOCKFILE_FIXTURE_DIR/go.sum"

  cp "$LOCKFILE_FIXTURE_DIR/go.sum" "$LOCKFILE_FIXTURE_DIR/not-a-lockfile.txt"
  PATH="$(dirname "$REAL_GITLEAKS"):$ORIGINAL_PATH" "$AG_CLI" \
    scan-path "$LOCKFILE_FIXTURE_DIR/not-a-lockfile.txt" >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 1 ]; then
    ok "go.sum-shaped checksum outside go.sum remains a generic-api-key finding"
  else
    not_ok "lockfile checksum allowlist remains path-scoped (expected 1, got $status)"
  fi

  LOCK_GIT_DIR="$TMP_ROOT/lockfile-git-dir"
  mkdir -p "$LOCK_GIT_DIR"
  (
    cd "$LOCK_GIT_DIR"
    git init -q
    git config user.email test@example.com
    git config user.name "Agent Guard Tests"
    cp "$LOCKFILE_FIXTURE_DIR/go.sum" go.sum
    git add go.sum
  )
  (
    cd "$LOCK_GIT_DIR"
    PATH="$(dirname "$REAL_GITLEAKS"):$ORIGINAL_PATH" \
      "$AG_CLI" scan-staged
  ) >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 0 ]; then
    ok "scan-staged preserves go.sum path context for checksum allowlisting"
  else
    not_ok "scan-staged allows a go.sum checksum (expected 0, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi

  printf 'example.com/%s/client v1.2.3 %s\n' "$LOCK_PATH_VALUE" "$LOCK_SUM" \
    >"$LOCK_GIT_DIR/go.sum"
  (cd "$LOCK_GIT_DIR" && git add go.sum)
  (
    cd "$LOCK_GIT_DIR"
    PATH="$(dirname "$REAL_GITLEAKS"):$ORIGINAL_PATH" \
      "$AG_CLI" scan-staged
  ) >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 1 ]; then
    ok "scan-staged rescans a credential beside a go.sum checksum"
  else
    not_ok "scan-staged preserves non-checksum text on a go.sum line (expected 1, got $status)"
  fi
  cp "$TMP_ROOT/safe-go-sum" "$LOCK_GIT_DIR/go.sum"
  (cd "$LOCK_GIT_DIR" && git add go.sum)

  printf 'api_token = "%s"\n' "$LOCK_SECRET" >>"$LOCK_GIT_DIR/go.sum"
  (cd "$LOCK_GIT_DIR" && git add go.sum)
  (
    cd "$LOCK_GIT_DIR"
    PATH="$(dirname "$REAL_GITLEAKS"):$ORIGINAL_PATH" \
      "$AG_CLI" scan-staged
  ) >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 1 ]; then
    ok "scan-staged still detects a credential mixed into go.sum"
  else
    not_ok "credential in go.sum remains detectable (expected 1, got $status)"
  fi

  LOCK_SUM_LINE="example.com/clientapi v1.2.3 $LOCK_SUM"
  lock_write=$(jq -nc --arg content "$LOCK_SUM_LINE" \
    '{tool_name:"Write",tool_input:{file_path:"go.sum",content:$content}}')
  printf '%s' "$lock_write" \
    | AGENT_GUARD_GITLEAKS_BIN="$REAL_GITLEAKS" PATH="$(dirname "$REAL_GITLEAKS"):$ORIGINAL_PATH" \
        "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 0 ]; then
    ok "Write scanning preserves go.sum path context for checksum allowlisting"
  else
    not_ok "Write allows a go.sum checksum (expected 0, got $status)"
  fi

  lock_write=$(jq -nc --arg content "example.com/$LOCK_PATH_VALUE/client v1.2.3 $LOCK_SUM" \
    '{tool_name:"Write",tool_input:{file_path:"go.sum",content:$content}}')
  printf '%s' "$lock_write" \
    | AGENT_GUARD_GITLEAKS_BIN="$REAL_GITLEAKS" PATH="$(dirname "$REAL_GITLEAKS"):$ORIGINAL_PATH" \
        "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 2 ]; then
    ok "Write rescans a credential beside a go.sum checksum"
  else
    not_ok "Write preserves non-checksum text on a go.sum line (expected 2, got $status)"
  fi

  lock_patch=$(printf '%s\n%s\n%s\n%s\n%s\n' \
    '*** Begin Patch' '*** Update File: go.sum' '@@' "+$LOCK_SUM_LINE" '*** End Patch')
  lock_patch_input=$(jq -nc --arg patch "$lock_patch" \
    '{tool_name:"apply_patch",tool_input:{patch:$patch}}')
  printf '%s' "$lock_patch_input" \
    | AGENT_GUARD_GITLEAKS_BIN="$REAL_GITLEAKS" PATH="$(dirname "$REAL_GITLEAKS"):$ORIGINAL_PATH" \
        "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 0 ]; then
    ok "apply_patch scanning preserves go.sum path context for checksum allowlisting"
  else
    not_ok "apply_patch allows a go.sum checksum (expected 0, got $status)"
  fi

  # --- #227: a JSON-string tool_input must not bypass the direct path scan ---
  # A host may serialize tool_input as a JSON-encoded string. PreToolUse decodes
  # it back into an object; PostToolUse did not, so `post_tool_write_target`
  # found no path, the direct scan was skipped, and a gitignored or out-of-repo
  # write went unscanned by both backstops. Tokens are generated at runtime.
  STR227_REPO="$TMP_ROOT/string-input-227"
  # Vendor prefix split so this file holds no literal token-shaped string:
  # plugin scanners flag `<prefix>$(...)` as a hardcoded secret even though the
  # value is generated at runtime. Same reason the card fixtures are split.
  STR227_TOKEN="gh""p_$(od -An -N18 -tx1 /dev/urandom | LC_ALL=C tr -d ' \n')"
  mkdir -p "$STR227_REPO"
  (
    cd "$STR227_REPO" || exit 2
    git init -q . && git config user.email t@t && git config user.name t
    printf 'ignored/\n' >.gitignore
    mkdir -p ignored
    git add .gitignore && git commit -q -m init
  ) >/dev/null 2>&1

  str227_post() { # $1 = tool_input as object|string
    printf 'token %s\n' "$STR227_TOKEN" >"$STR227_REPO/ignored/leak.txt"
    if [ "$1" = object ]; then
      payload=$(jq -nc --arg p "$STR227_REPO/ignored/leak.txt" --arg d "$STR227_REPO" \
        '{tool_name:"Write",tool_input:{file_path:$p},cwd:$d}')
    else
      payload=$(jq -nc --arg p "$STR227_REPO/ignored/leak.txt" --arg d "$STR227_REPO" \
        '{tool_name:"Write",tool_input:({file_path:$p}|tostring),cwd:$d}')
    fi
    printf '%s' "$payload" \
      | PATH="$(dirname "$REAL_GITLEAKS"):$ORIGINAL_PATH" AGENT_GUARD_HOOK_HOST=claude \
        "$AG_CLI" hook-post-tool
  }

  # MUST-FAIL: the string form must reach the same verdict as the object form.
  str227_post string >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 2 ]; then
    ok "#227 a JSON-string tool_input still reaches the direct path scan"
  else
    not_ok "#227 JSON-string tool_input reaches the direct scan (expected 2, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi

  # MUST-FAIL control: the object form, which already worked.
  str227_post object >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 2 ]; then
    ok "#227 control: an object tool_input keeps its verdict"
  else
    not_ok "#227 control: object tool_input keeps its verdict (expected 2, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi

  # MUST-PASS: clean content through the string form stays clean, so the fix
  # cannot be "block every string-encoded event".
  printf 'nothing here\n' >"$STR227_REPO/ignored/leak.txt"
  (
    payload=$(jq -nc --arg p "$STR227_REPO/ignored/leak.txt" --arg d "$STR227_REPO" \
      '{tool_name:"Write",tool_input:({file_path:$p}|tostring),cwd:$d}')
    printf '%s' "$payload" \
      | PATH="$(dirname "$REAL_GITLEAKS"):$ORIGINAL_PATH" AGENT_GUARD_HOOK_HOST=claude \
        "$AG_CLI" hook-post-tool
  ) >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 0 ]; then
    ok "#227 control: clean content through a JSON-string tool_input passes"
  else
    not_ok "#227 control: clean string-encoded write passes (expected 0, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi

  # --- #224: scan-working-tree must cover the index, not just the worktree ---
  # Tracked input used to come from `git diff HEAD` alone, so content that lived
  # only in the index was never scanned: stage a secret, restore the file on
  # disk to its HEAD contents, and the scan reported clean while the next commit
  # still carried the secret. Tokens are generated at runtime, so this file
  # never holds a credential; the bundled vendor-token-shape rule matches on
  # shape alone, which keeps the verdicts deterministic.
  INDEX224_REPO="$TMP_ROOT/index-224-repo"
  # Vendor prefix split so this file holds no literal token-shaped string:
  # plugin scanners flag `<prefix>$(...)` as a hardcoded secret even though the
  # value is generated at runtime. Same reason the card fixtures are split.
  INDEX224_TOKEN="gh""p_$(od -An -N18 -tx1 /dev/urandom | LC_ALL=C tr -d ' \n')"
  mkdir -p "$INDEX224_REPO"
  (
    cd "$INDEX224_REPO" || exit 2
    git init -q
    git config user.email test@example.com
    git config user.name "Agent Guard Tests"
    printf '%s\n' clean >app.txt
    git add app.txt
    git commit -q -m init
  ) >/dev/null 2>&1

  # MUST-FAIL: index-only secret, worktree restored to its HEAD contents.
  (
    cd "$INDEX224_REPO" || exit 2
    printf 'AGDEMO_VAR=%s\n' "$INDEX224_TOKEN" >app.txt
    git add app.txt
    printf '%s\n' clean >app.txt
    PATH="$(dirname "$REAL_GITLEAKS"):$ORIGINAL_PATH" \
      "$AG_CLI" scan-working-tree
  ) >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 1 ]; then
    ok "#224 scan-working-tree detects a secret that exists only in the index"
  else
    not_ok "#224 scan-working-tree detects an index-only secret (expected 1, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi

  # MUST-PASS control: a committed secret whose removal is staged and then undone
  # on disk. Nothing differs from HEAD, so nothing may be reported — that is what
  # "added lines only" means. Diffing the worktree against the INDEX instead of
  # against HEAD reads the restored line as an addition and re-reports a secret
  # that is already committed, so this pins the diff bases, not just the verdict.
  (
    cd "$INDEX224_REPO" || exit 2
    git reset -q --hard
    printf 'AGDEMO_VAR=%s\nkeep\n' "$INDEX224_TOKEN" >app.txt
    git add app.txt
    git commit -q -m "commit the secret"
    printf 'keep\n' >app.txt
    git add app.txt
    printf 'AGDEMO_VAR=%s\nkeep\n' "$INDEX224_TOKEN" >app.txt
    PATH="$(dirname "$REAL_GITLEAKS"):$ORIGINAL_PATH" \
      "$AG_CLI" scan-working-tree
  ) >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 0 ]; then
    ok "#224 control: a staged removal undone on disk re-reports nothing"
  else
    not_ok "#224 control: staged removal undone on disk stays clean (expected 0, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi
  ( cd "$INDEX224_REPO" && git reset -q --hard HEAD~1 ) >/dev/null 2>&1

  # MUST-PASS control: the same repo with nothing staged and nothing on disk.
  (
    cd "$INDEX224_REPO" || exit 2
    git reset -q --hard
    PATH="$(dirname "$REAL_GITLEAKS"):$ORIGINAL_PATH" \
      "$AG_CLI" scan-working-tree
  ) >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 0 ]; then
    ok "#224 control: scan-working-tree allows a repo with a clean index and tree"
  else
    not_ok "#224 control: clean index and tree stay clean (expected 0, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi

  # MUST-FAIL control: the pre-existing worktree-only path keeps its verdict.
  (
    cd "$INDEX224_REPO" || exit 2
    printf 'AGDEMO_VAR=%s\n' "$INDEX224_TOKEN" >app.txt
    PATH="$(dirname "$REAL_GITLEAKS"):$ORIGINAL_PATH" \
      "$AG_CLI" scan-working-tree
  ) >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 1 ]; then
    ok "#224 control: scan-working-tree still detects an unstaged worktree secret"
  else
    not_ok "#224 control: unstaged worktree secret stays detected (expected 1, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi

  # A repository-controlled textconv driver must not replace the bytes being
  # scanned. --no-ext-diff does not disable textconv, so exercise both shared
  # extractor callers and prove the configured helper is never executed.
  TEXTCONV224_REPO="$TMP_ROOT/textconv-224-repo"
  TEXTCONV224_CALLED="$TMP_ROOT/textconv-224-called"
  TEXTCONV224_HELPER="$TMP_ROOT/textconv-224-helper"
  cat >"$TEXTCONV224_HELPER" <<EOSH
#!/usr/bin/env sh
: >"$TEXTCONV224_CALLED"
printf '%s\n' clean
EOSH
  chmod +x "$TEXTCONV224_HELPER"
  mkdir -p "$TEXTCONV224_REPO"
  (
    cd "$TEXTCONV224_REPO" || exit 2
    git init -q
    git config user.email test@example.com
    git config user.name "Agent Guard Tests"
    git config diff.fixture.textconv "$TEXTCONV224_HELPER"
    printf '%s\n' 'payload.txt diff=fixture' >.gitattributes
    printf '%s\n' clean >payload.txt
    git add .gitattributes payload.txt
    git commit -q -m init
  )
  TEXTCONV224_TOKEN_PART_1="AGENT_GUARD_TEST_"
  TEXTCONV224_TOKEN_PART_2="SECRET"
  TEXTCONV224_TOKEN=$(printf '%s%s' "$TEXTCONV224_TOKEN_PART_1" "$TEXTCONV224_TOKEN_PART_2")

  printf '%s\n' "$TEXTCONV224_TOKEN" >"$TEXTCONV224_REPO/payload.txt"
  (
    cd "$TEXTCONV224_REPO" || exit 2
    "$AG_CLI" scan-working-tree
  ) >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 1 ] && [ ! -e "$TEXTCONV224_CALLED" ]; then
    ok "scan-working-tree ignores repository textconv and scans raw additions"
  else
    not_ok "scan-working-tree disables textconv (expected finding 1 and no helper call, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi

  rm -f "$TEXTCONV224_CALLED"
  (
    cd "$TEXTCONV224_REPO" || exit 2
    git add payload.txt
    "$AG_CLI" scan-staged
  ) >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 1 ] && [ ! -e "$TEXTCONV224_CALLED" ]; then
    ok "scan-staged ignores repository textconv and scans raw additions"
  else
    not_ok "scan-staged disables textconv (expected finding 1 and no helper call, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi

  # Presentation configuration is another repository-controlled override of
  # the diff protocol. ANSI prefixes prevent the header/hunk parser from seeing
  # its anchors, so force color off for both shared extractor callers.
  (
    cd "$TEXTCONV224_REPO" || exit 2
    git reset -q --hard HEAD
    git config --unset diff.fixture.textconv
    git config color.ui always
    printf '%s\n' "$TEXTCONV224_TOKEN" >payload.txt
    "$AG_CLI" scan-working-tree
  ) >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 1 ]; then
    ok "scan-working-tree ignores color.ui=always and parses raw diff protocol"
  else
    not_ok "scan-working-tree disables configured diff color (expected finding 1, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi

  (
    cd "$TEXTCONV224_REPO" || exit 2
    git add payload.txt
    "$AG_CLI" scan-staged
  ) >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 1 ]; then
    ok "scan-staged ignores color.ui=always and parses raw diff protocol"
  else
    not_ok "scan-staged disables configured diff color (expected finding 1, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi

  # A repo before its first commit has no HEAD to diff against. That branch
  # already combined the index and the worktree; its verdicts must not move.
  NOHEAD224_REPO="$TMP_ROOT/nohead-224-repo"
  mkdir -p "$NOHEAD224_REPO"
  (
    cd "$NOHEAD224_REPO" || exit 2
    git init -q
    git config user.email test@example.com
    git config user.name "Agent Guard Tests"
    printf '%s\n' clean >app.txt
    git add app.txt
    PATH="$(dirname "$REAL_GITLEAKS"):$ORIGINAL_PATH" \
      "$AG_CLI" scan-working-tree
  ) >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 0 ]; then
    ok "#224 control: pre-first-commit repo with clean staged content stays clean"
  else
    not_ok "#224 control: pre-first-commit clean repo (expected 0, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi

  (
    cd "$NOHEAD224_REPO" || exit 2
    printf 'AGDEMO_VAR=%s\n' "$INDEX224_TOKEN" >app.txt
    git add app.txt
    printf '%s\n' clean >app.txt
    PATH="$(dirname "$REAL_GITLEAKS"):$ORIGINAL_PATH" \
      "$AG_CLI" scan-working-tree
  ) >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 1 ]; then
    ok "#224 control: pre-first-commit repo still detects an index-only secret"
  else
    not_ok "#224 control: pre-first-commit index-only secret (expected 1, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi

  (
    cd "$NOHEAD224_REPO" || exit 2
    git rm -q --cached app.txt
    printf '%s\n' clean >app.txt
    git add app.txt
    printf 'AGDEMO_VAR=%s\n' "$INDEX224_TOKEN" >app.txt
    PATH="$(dirname "$REAL_GITLEAKS"):$ORIGINAL_PATH" \
      "$AG_CLI" scan-working-tree
  ) >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 1 ]; then
    ok "#224 control: pre-first-commit repo still detects an unstaged secret"
  else
    not_ok "#224 control: pre-first-commit unstaged secret (expected 1, got $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi

  # The real scanner must pass [MASKED] under secret-named keys in every
  # format, and still catch a token someone left in a comment.
  MASK_REAL_DIR="$TMP_ROOT/mask-real"
  mkdir -p "$MASK_REAL_DIR"
  # Match the CLI's physical paths (macOS /var alias and trailing TMPDIR slash).
  MASK_REAL_DIR=$(CDPATH= cd -- "$MASK_REAL_DIR" && pwd -P)
  mask_real_value() { od -An -N12 -tx1 /dev/urandom | tr -d ' \n'; }
  printf 'AWS_ACCESS_KEY_ID=%s\nAWS_SECRET_ACCESS_KEY=%s\nGITHUB_TOKEN=%s\nexport API_KEY="%s"\npassword=%s\nDATABASE_URL=%s\n' \
    "$(mask_real_value)" "$(mask_real_value)" "$(mask_real_value)" \
    "$(mask_real_value)" "$(mask_real_value)" "$(mask_real_value)" >"$MASK_REAL_DIR/.env"
  printf '{"api_key":"%s","client_secret":"%s","private_key":"%s","nested":{"token":"%s"}}\n' \
    "$(mask_real_value)" "$(mask_real_value)" "$(mask_real_value)" "$(mask_real_value)" \
    >"$MASK_REAL_DIR/secrets.json"
  printf 'db:\n  password: %s\n  api_token: "%s"\n' "$(mask_real_value)" "$(mask_real_value)" \
    >"$MASK_REAL_DIR/secrets.yaml"
  printf '//registry.npmjs.org/:_authToken=%s\n' "$(mask_real_value)" >"$MASK_REAL_DIR/.npmrc"
  for mask_real_name in .env secrets.json secrets.yaml .npmrc; do
    jq -nc --arg p "$MASK_REAL_DIR/$mask_real_name" '{tool_name:"Read",tool_input:{file_path:$p}}' \
      | AGENT_GUARD_DENY_READ_MODE=mask AGENT_GUARD_GITLEAKS_BIN="$REAL_GITLEAKS" \
        "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
    status=$?
    if [ "$status" -eq 2 ] && grep -Fq 'agent-guard: masked view follows' "$ERR"; then
      ok "real gitleaks passes the masked view of $mask_real_name"
    else
      not_ok "real gitleaks passes the masked view of $mask_real_name (status $status)"
      sed 's/^/  stderr: /' "$ERR"
    fi
  done
  mkdir -p "$MASK_REAL_DIR/comment"
  printf '# old: ghp_%s%s\nK=%s\n' "$(mask_real_value)" "$(mask_real_value | cut -c1-12)" \
    "$(mask_real_value)" >"$MASK_REAL_DIR/comment/.env"
  jq -nc --arg p "$MASK_REAL_DIR/comment/.env" '{tool_name:"Read",tool_input:{file_path:$p}}' \
    | AGENT_GUARD_DENY_READ_MODE=mask AGENT_GUARD_GITLEAKS_BIN="$REAL_GITLEAKS" \
      "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 2 ] && grep -Fqx 'agent-guard: no masked view: the masked view still contains secret-like text' "$ERR" \
     && ! grep -Fq 'ghp_' "$ERR"; then
    ok "real gitleaks refuses a masked view with a token left in a comment"
  else
    not_ok "real gitleaks refuses a masked view with a token left in a comment (status $status)"
    sed 's/^/  stderr: /' "$ERR"
  fi

  # A value the allow list shows is rescanned: the real scanner flags a token
  # under an allowed key, and the view falls back to every value masked.
  MASK_ALLOW_HOME="$MASK_REAL_DIR/allow-home"
  mkdir -p "$MASK_ALLOW_HOME/.config/agent-guard" "$MASK_REAL_DIR/allow"
  chmod 700 "$MASK_ALLOW_HOME" "$MASK_ALLOW_HOME/.config" "$MASK_ALLOW_HOME/.config/agent-guard"
  printf '%s\n' '^GITHUB_TOKEN$' '^PORT$' >"$MASK_ALLOW_HOME/.config/agent-guard/mask-allow-keys.txt"
  chmod 600 "$MASK_ALLOW_HOME/.config/agent-guard/mask-allow-keys.txt"
  mask_allow_prefix=gh
  mask_allow_prefix="${mask_allow_prefix}p_"
  mask_allow_value="$mask_allow_prefix$(mask_real_value)$(mask_real_value | cut -c1-12)"
  printf 'GITHUB_TOKEN=%s\nPORT=8080\n' "$mask_allow_value" >"$MASK_REAL_DIR/allow/.env"
  printf 'PORT=8080\n' >"$MASK_REAL_DIR/allow/plain.env"
  for mask_allow_case in token plain; do
    case $mask_allow_case in
      token) mask_allow_file="$MASK_REAL_DIR/allow/.env"
        mask_allow_want=$(printf '%s\n' \
          "agent-guard: blocked sensitive file access: $mask_allow_file" \
          'agent-guard: the view showing the mask-allow-keys.txt values contains secret-like text or could not be scanned; every value stays masked' \
          'agent-guard: masked view follows (values replaced with [MASKED]; the file itself was not read by the tool)' \
          'GITHUB_TOKEN=[MASKED]' 'PORT=[MASKED]') ;;
      plain) mask_allow_file="$MASK_REAL_DIR/allow/plain.env"
        mask_allow_want=$(printf '%s\n' \
          "agent-guard: blocked sensitive file access: $mask_allow_file" \
          'agent-guard: masked view follows (values replaced with [MASKED]; the file itself was not read by the tool)' \
          'PORT=8080') ;;
    esac
    jq -nc --arg p "$mask_allow_file" --arg d "$MASK_REAL_DIR/allow" \
      '{tool_name:"Read",tool_input:{file_path:$p},cwd:$d}' \
      | HOME="$MASK_ALLOW_HOME" AGENT_GUARD_DENY_READ_MODE=mask AGENT_GUARD_GITLEAKS_BIN="$REAL_GITLEAKS" \
        AGENT_GUARD_HOOK_HOST=codex "$AG_CLI" hook-pre-tool >"$OUT" 2>"$ERR"
    status=$?
    if [ "$status" -eq 2 ] && printf '%s\n' "$mask_allow_want" | cmp -s - "$ERR" \
       && ! grep -Fq "$mask_allow_value" "$OUT" "$ERR"; then
      ok "real gitleaks rescans the allow-list view ($mask_allow_case)"
    else
      not_ok "real gitleaks rescans the allow-list view ($mask_allow_case) (status $status)"
      sed 's/^/  stderr: /' "$ERR"
    fi
  done

else
  say "real gitleaks not available; skipped real-gitleaks integration tests"
fi

checksum_help_out=$("$AG_CLI" checksum --help 2>&1)
if printf '%s\n' "$checksum_help_out" | grep -q 'Usage: gitleaks-checksum.sh'; then
  ok "checksum --help prints usage from the helper script"
else
  not_ok "checksum --help did not surface helper script usage"
  printf '%s\n' "$checksum_help_out" | sed 's/^/  /'
fi

mock_checksums_url="file://$ROOT/tests/fixtures/gitleaks-checksums-mock.txt"
# With agent-guard on PATH (a standalone install) the snippet keeps the short
# name; tests/cli-guidance.sh covers the plugin-only path form.
CHECKSUM_PATH_BIN="$TMP_ROOT/checksum-path-bin"
mkdir -p "$CHECKSUM_PATH_BIN"
ln -sf "$PLUGIN_ROOT/bin/agent-guard" "$CHECKSUM_PATH_BIN/agent-guard"
checksum_out=$(PATH="$CHECKSUM_PATH_BIN:$PATH" AG_PLUGIN_TEST_MODE=1 AGENT_GUARD_GITLEAKS_CHECKSUMS_URL="$mock_checksums_url" "$AG_CLI" checksum 8.30.1 2>&1)
checksum_status=$?
if [ "$checksum_status" -eq 0 ] \
   && printf '%s\n' "$checksum_out" | grep -q 'darwin/arm64:' \
   && printf '%s\n' "$checksum_out" | grep -q 'darwin/x64:' \
   && printf '%s\n' "$checksum_out" | grep -q 'linux/arm64:' \
   && printf '%s\n' "$checksum_out" | grep -q 'linux/x64:' \
   && printf '%s\n' "$checksum_out" | grep -q 'gitleaks-checksum:' \
   && printf '%s\n' "$checksum_out" | grep -q 'agent-guard setup --install'; then
  ok "checksum subcommand prints all four platforms with paste-ready snippets"
else
  not_ok "checksum subcommand mock fetch failed (exit $checksum_status)"
  printf '%s\n' "$checksum_out" | sed 's/^/  /'
fi

missing_url="file://$ROOT/tests/fixtures/does-not-exist-checksums.txt"
AG_PLUGIN_TEST_MODE=1 AGENT_GUARD_GITLEAKS_CHECKSUMS_URL="$missing_url" "$AG_CLI" checksum 8.30.1 \
  >"$OUT" 2>"$ERR"
checksum_missing_status=$?
if [ "$checksum_missing_status" -eq 2 ] && grep -q 'failed to fetch' "$ERR"; then
  ok "checksum subcommand exits 2 when the source URL is unreachable"
else
  not_ok "checksum subcommand fetch-failure path returned status $checksum_missing_status"
  sed 's/^/  /' "$ERR"
fi

run_expect 0 "checksum URL and installer repository overrides are test seams, deprecated outside tests" \
  sh "$ROOT/tests/test-only-sources.sh"
run_expect 0 "framed leaf fast path preserves detector records and errors" sh "$ROOT/tests/framed-leaves.sh"
run_expect 0 "redaction plan preserves ordering, context and output budgets" sh "$ROOT/tests/redaction-plan.sh"
# --- Tool-output secret redaction (PostToolUse updatedToolOutput) ----------
# Masks secret-like values in a tool's RESULT before the model sees it. Run from
# a non-git dir so the mutation-tool working-tree backstop stays inert and these
# assertions isolate the redaction path. The harness mock gitleaks flags
# AGENT_GUARD_TEST_SECRET; the env-assignment heuristic catches KEY=value dumps.
post_tool_out() {
  printf '%s' "$1" | (cd "$TMP_ROOT" && "$AG_CLI" hook-post-tool) \
    >"$OUT" 2>"$ERR"
}

# Execute the generated Claude command with synthetic events to prove the
# manifest-command/handler contract. This does not prove Claude runtime
# dispatch; the matcher checks above are a structural approximation of that
# host-owned boundary.
claude_generated_post_command=$(jq -r \
  '.hooks.PostToolUse[0].hooks[0].command' "$PLUGIN_ROOT/hooks/hooks.json")
for generated_post_tool in PowerShell Skill Monitor LSP ListMcpResourcesTool; do
  jq -nc --arg tool "$generated_post_tool" \
    '{tool_name:$tool,tool_input:{},
      tool_response:{stdout:"AGENT_GUARD_TEST_SECRET",stderr:""}}' \
    | (cd "$TMP_ROOT" && CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT" \
        sh -c "$claude_generated_post_command") >"$OUT" 2>"$ERR"
  generated_post_status=$?
  if [ "$generated_post_status" -eq 0 ] \
     && grep -Fq '[REDACTED]' "$OUT" \
     && ! grep -Fq 'AGENT_GUARD_TEST_SECRET' "$OUT"; then
    ok "generated Claude PostToolUse command routes $generated_post_tool to the redaction handler contract"
  else
    not_ok "generated Claude PostToolUse command/handler contract failed for $generated_post_tool (status $generated_post_status)"
    sed 's/^/  stdout: /' "$OUT"
    sed 's/^/  stderr: /' "$ERR"
  fi
done

# A disk finding and a result finding compete for the hook's single stdout JSON
# slot. Keep the host-valid masking response on stdout, surface the disk finding
# on stderr, and record the combined event as blocked in the metadata-only log.
COMBINED_REPO="$TMP_ROOT/post-tool-combined"
mkdir -p "$COMBINED_REPO"
(
  cd "$COMBINED_REPO" || exit 2
  git init -q
  git config user.email t@e
  git config user.name t
  printf '%s\n' clean > README.md
  git add README.md
  git commit -q -m init
)
combined_value=$(printf '%s%s%s%s%s%s' 'AGENT_' 'GUARD_' 'TEST_' 'SE' 'CRET=' 'K7mQ2vN9xR4cT8pL6sW3')
printf '%s\n' "$combined_value" >"$COMBINED_REPO/staged.txt"
git -C "$COMBINED_REPO" add staged.txt

for combined_host in claude codex; do
  combined_state="$TESTTMP/combined-state-$combined_host"
  mkdir -p "$combined_state"
  chmod 700 "$combined_state"
  combined_state=$(CDPATH= cd -- "$combined_state" && pwd -P)
  jq -nc --arg wd "$COMBINED_REPO" --arg stdout "$combined_value" \
    '{tool_name:"Bash",tool_input:{command:"printf",workdir:$wd},
      tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}' \
    | AGENT_GUARD_HOOK_HOST="$combined_host" \
      AGENT_GUARD_LOG_MODE=on XDG_STATE_HOME="$combined_state" \
      "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
  combined_status=$?
  combined_docs=$(jq -s 'length' <"$OUT" 2>/dev/null)
  if [ "$combined_host" = claude ]; then
    combined_shape=$(jq -e '
      .hookSpecificOutput.updatedToolOutput
      | type == "object" and has("stdout") and has("stderr")
        and has("interrupted") and has("isImage")
    ' "$OUT" >/dev/null 2>&1; printf '%s' "$?")
  else
    combined_shape=$(jq -e '
      .decision == "block"
      and (.hookSpecificOutput.hookEventName == "PostToolUse")
      and (.hookSpecificOutput.additionalContext | type == "string")
    ' "$OUT" >/dev/null 2>&1; printf '%s' "$?")
  fi
  combined_audit=$(jq -s -e '
    any(.[]; .phase == "finished" and .command == "hook-post-tool"
            and .outcome == "blocked" and .exit_code == 0)
  ' "$combined_state"/agent-guard/event-* >/dev/null 2>&1; printf '%s' "$?")
  if [ "$combined_status" -eq 0 ] && [ "$combined_docs" -eq 1 ] \
     && [ "$combined_shape" -eq 0 ] && [ "$combined_audit" -eq 0 ] \
     && grep -q 'changed files contain secret-like values' "$ERR" \
     && ! grep -Fq "$combined_value" "$OUT"; then
    ok "post-tool preserves disk and output findings in one $combined_host response"
  else
    not_ok "post-tool preserves disk and output findings in one $combined_host response (status $combined_status, docs $combined_docs)"
    sed 's/^/  stdout: /' "$OUT"
    sed 's/^/  stderr: /' "$ERR"
  fi
done

# Exercise the second mutation backstop too: an ignored target is absent from
# git's candidate set, so the direct named-path scan owns the disk finding.
printf '%s\n' ignored.txt >"$COMBINED_REPO/.gitignore"
git -C "$COMBINED_REPO" add .gitignore
git -C "$COMBINED_REPO" commit -q -m ignore
printf '%s\n' "$combined_value" >"$COMBINED_REPO/ignored.txt"
direct_combined_state="$TESTTMP/direct-combined-state"
mkdir -p "$direct_combined_state"
chmod 700 "$direct_combined_state"
direct_combined_state=$(CDPATH= cd -- "$direct_combined_state" && pwd -P)
jq -nc --arg wd "$COMBINED_REPO" --arg stdout "$combined_value" \
  '{tool_name:"Write",tool_input:{file_path:"ignored.txt",workdir:$wd},
    tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}' \
  | AGENT_GUARD_LOG_MODE=on XDG_STATE_HOME="$direct_combined_state" \
    "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
direct_combined_status=$?
direct_combined_audit=$(jq -s -e '
  any(.[]; .phase == "finished" and .command == "hook-post-tool"
          and .outcome == "blocked" and .exit_code == 0)
' "$direct_combined_state"/agent-guard/event-* >/dev/null 2>&1; printf '%s' "$?")
if [ "$direct_combined_status" -eq 0 ] \
   && [ "$(jq -s 'length' <"$OUT" 2>/dev/null)" -eq 1 ] \
   && [ "$direct_combined_audit" -eq 0 ] \
   && jq -e '.hookSpecificOutput.updatedToolOutput | type == "object"' "$OUT" >/dev/null 2>&1 \
   && grep -q 'file this tool call wrote contains secret-like values' "$ERR" \
   && ! grep -Fq "$combined_value" "$OUT"; then
  ok "post-tool direct target finding does not skip output masking"
else
  not_ok "post-tool direct target finding does not skip output masking (status $direct_combined_status)"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi

post_tool_out '{"tool_name":"Bash","tool_input":{"command":"loadsecrets"},"tool_response":{"stdout":"token AGENT_GUARD_TEST_SECRET here\n","stderr":"","interrupted":false,"isImage":false}}'
post_status=$?
post_out=$(cat "$OUT")
if [ "$post_status" -eq 0 ] \
   && printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
   && ! printf '%s' "$post_out" | grep -q 'AGENT_GUARD_TEST_SECRET' \
   && printf '%s' "$post_out" | jq -e '.hookSpecificOutput.updatedToolOutput | has("stdout") and has("stderr") and has("interrupted") and has("isImage")' >/dev/null 2>&1; then
  ok "post-tool masks a gitleaks-detected secret in Bash stdout (shape preserved)"
else
  not_ok "post-tool masks a gitleaks-detected secret in Bash stdout (status $post_status)"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

post_tool_out '{"tool_name":"Agent","tool_input":{"subagent_type":"Explore","prompt":"audit"},"tool_response":{"stdout":"found AGENT_GUARD_TEST_SECRET\n","stderr":"","interrupted":false,"isImage":false}}'
post_out=$(cat "$OUT")
if printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
   && ! printf '%s' "$post_out" | grep -q 'AGENT_GUARD_TEST_SECRET'; then
  ok "post-tool masks a secret returned by an Agent subagent"
else
  not_ok "post-tool masks a secret returned by an Agent subagent"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

post_tool_out '{"tool_name":"Bash","tool_input":{"command":"printf sentinel"},"tool_response":{"stdout":"AGENT_GUARD_LIVE_POST_TOOL_PROBE\n","stderr":"","interrupted":false,"isImage":false}}'
post_out=$(cat "$OUT")
if printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
   && ! printf '%s' "$post_out" | grep -q 'AGENT_GUARD_LIVE_POST_TOOL_PROBE'; then
  ok "live PostToolUse sentinel is rewritten before reaching the model"
else
  not_ok "live PostToolUse sentinel is rewritten before reaching the model"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

printf '%s' '{"tool_name":"Bash","tool_input":{"command":"loadsecrets"},"tool_response":{"stdout":"token AGENT_GUARD_TEST_SECRET here\n","stderr":"","interrupted":false,"isImage":false}}' \
  | (cd "$TMP_ROOT" && AGENT_GUARD_HOOK_HOST=codex "$AG_CLI" hook-post-tool) \
    >"$OUT" 2>"$ERR"
codex_post_status=$?
codex_post_out=$(cat "$OUT")
if [ "$codex_post_status" -eq 0 ] \
   && printf '%s' "$codex_post_out" | jq -e '.decision == "block" and (.reason | type == "string") and (.hookSpecificOutput.additionalContext | contains("[REDACTED]"))' >/dev/null 2>&1 \
   && ! printf '%s' "$codex_post_out" | grep -q 'AGENT_GUARD_TEST_SECRET'; then
  ok "Codex post-tool uses decision block plus sanitized additionalContext"
else
  not_ok "Codex post-tool emits the supported sanitized-output contract (status $codex_post_status)"
  printf '%s\n' "$codex_post_out" | sed 's/^/  out: /'
fi

post_tool_out '{"tool_name":"Bash","tool_input":{"command":"printenv-like"},"tool_response":{"stdout":"DATABASE_PASSWORD=hunter2-long-value\n","stderr":"","interrupted":false,"isImage":false}}'
post_out=$(cat "$OUT")
if printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
   && ! printf '%s' "$post_out" | grep -q 'hunter2-long-value'; then
  ok "post-tool env-assignment heuristic masks KEY=value gitleaks misses"
else
  not_ok "post-tool env-assignment heuristic masks KEY=value gitleaks misses"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# Exact documentation placeholders are not credentials. Keep the exception at
# the complete assignment value: quoted/case/separator forms pass, while values
# that merely contain a placeholder word retain the independent env heuristic.
placeholder_output=$(printf '%s\n%s\n%s\n%s' \
  'API_KEY=example_token' 'TOKEN="Example-Key"' \
  'CLIENT_SECRET=DUMMY_SECRET' 'PASSWORD=not-a-real-password')
placeholder_input=$(jq -nc --arg output "$placeholder_output" \
  '{tool_name:"Read",tool_response:$output}')
post_tool_out "$placeholder_input"
placeholder_status=$?
if [ "$placeholder_status" -eq 0 ] && [ ! -s "$OUT" ]; then
  ok "post-tool leaves exact documentation placeholders visible (Claude)"
else
  not_ok "post-tool leaves exact documentation placeholders visible (Claude)"
  sed 's/^/  out: /' "$OUT"
fi

printf '%s' "$placeholder_input" \
  | (cd "$TMP_ROOT" && AGENT_GUARD_HOOK_HOST=codex \
      "$AG_CLI" hook-post-tool) >"$OUT" 2>"$ERR"
placeholder_status=$?
if [ "$placeholder_status" -eq 0 ] && [ ! -s "$OUT" ]; then
  ok "post-tool leaves exact documentation placeholders visible (Codex)"
else
  not_ok "post-tool leaves exact documentation placeholders visible (Codex)"
  sed 's/^/  out: /' "$OUT"
fi

for placeholder_lookalike in \
  example_token_value_long prefixexampletokensuffix xxxxxxxxxxxx 000000000000; do
  placeholder_lookalike_input=$(jq -nc --arg output \
    "API_KEY=$placeholder_lookalike" '{tool_name:"Read",tool_response:$output}')
  post_tool_out "$placeholder_lookalike_input"
  post_out=$(cat "$OUT")
  if printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
     && ! printf '%s' "$post_out" | grep -Fq "$placeholder_lookalike"; then
    ok "post-tool still masks non-exact placeholder lookalike ($placeholder_lookalike)"
  else
    not_ok "post-tool still masks non-exact placeholder lookalike ($placeholder_lookalike)"
    printf '%s\n' "$post_out" | sed 's/^/  out: /'
  fi
done

placeholder_vendor=$(printf '%s%s%s' 'sk-proj-' \
  'AAAAAAAexample_token' 'BBBBBBBBCCCCCC')
placeholder_vendor_input=$(jq -nc --arg output "API_KEY=$placeholder_vendor" \
  '{tool_name:"Read",tool_response:$output}')
post_tool_out "$placeholder_vendor_input"
post_out=$(cat "$OUT")
if printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
   && ! printf '%s' "$post_out" | grep -Fq "$placeholder_vendor"; then
  ok "post-tool masks a vendor-shaped value embedding a placeholder word"
else
  not_ok "post-tool masks a vendor-shaped value embedding a placeholder word"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# #303: an MCP page read returns `"snapshotToken": "v:<version>"` for
# optimistic concurrency, and masking it from version 10 on made every update
# fail as stale. That exact shape under a token key stays visible on both
# hosts; the same key with any other shape, and the same shape under other
# secret keys, still masks. Keys are assembled at runtime so the repository's
# own scan does not read these fixtures as assignments.
VREF_SECRET=$(od -An -N12 -tx1 /dev/urandom | tr -d ' \n')
VREF_PW=$(printf '%s%s' pass word)
VREF_AK=$(printf '%s%s' api _key)
VREF_ST=$(printf '%s%s' snapshot Token)
for vref_shown in 'v:10' 'v:123' 'v:999999999'; do
  vref_input=$(jq -nc --arg t "{\"id\":\"1\",\"$VREF_ST\":\"$vref_shown\"}" \
    '{tool_name:"mcp__example__readPage",tool_input:{},tool_response:{content:[{type:"text",text:$t}]}}')
  for vref_host in claude codex; do
    printf '%s' "$vref_input" \
      | (cd "$TMP_ROOT" && AGENT_GUARD_HOOK_HOST=$vref_host \
          "$AG_CLI" hook-post-tool) >"$OUT" 2>"$ERR"
    vref_status=$?
    if [ "$vref_status" -eq 0 ] && [ ! -s "$OUT" ]; then
      ok "#303 post-tool leaves a $vref_shown version handle visible ($vref_host)"
    else
      not_ok "#303 post-tool leaves a $vref_shown version handle visible ($vref_host)"
      sed 's/^/  out: /' "$OUT"
    fi
  done
done

vref_input=$(jq -nc --arg t "SNAPSHOT_TOKEN=v:10" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$t,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$vref_input"
if [ "$?" -eq 0 ] && [ ! -s "$OUT" ]; then
  ok "#303 post-tool leaves an unquoted token-key version handle visible"
else
  not_ok "#303 post-tool leaves an unquoted token-key version handle visible"
  sed 's/^/  out: /' "$OUT"
fi

vref_case=0
for vref_text in \
  "{\"$VREF_ST\":\"$VREF_SECRET\"}" \
  "{\"$VREF_ST\":\"v:$VREF_SECRET\"}" \
  "{\"$VREF_ST\":\"v:123456789012\"}" \
  "{\"$VREF_ST\":\"v:10x\"}" \
  "{\"${VREF_ST}_id\":\"v:10\"}" \
  "{\"$VREF_PW\":\"v:10\"}" \
  "$VREF_AK=v:123" \
  "GH_TOKEN=$VREF_SECRET"; do
  vref_case=$((vref_case + 1))
  vref_input=$(jq -nc --arg t "$vref_text" \
    '{tool_name:"mcp__example__readPage",tool_input:{},tool_response:{content:[{type:"text",text:$t}]}}')
  post_tool_out "$vref_input"
  if grep -q '\[REDACTED\]' "$OUT" && ! grep -Fq "$VREF_SECRET" "$OUT"; then
    ok "#303 post-tool still masks a non-handle token or other secret key (case $vref_case)"
  else
    not_ok "#303 post-tool still masks a non-handle token or other secret key (case $vref_case)"
    sed 's/^/  out: /' "$OUT"
  fi
done

vref_input=$(jq -nc \
  --arg t "{\"$VREF_ST\":\"v:10\",\"$VREF_PW\":\"$VREF_SECRET\"}" \
  '{tool_name:"mcp__example__readPage",tool_input:{},tool_response:{content:[{type:"text",text:$t}]}}')
vref_expected=$(printf '{"%s":"v:10","%s":"[%s]"}' "$VREF_ST" "$VREF_PW" REDACTED)
post_tool_out "$vref_input"
if jq -e --arg expected "$vref_expected" \
     '.hookSpecificOutput.updatedToolOutput.content[0].text == $expected' \
     "$OUT" >/dev/null 2>&1; then
  ok "#303 post-tool keeps the version handle and masks a secret in the same response"
else
  not_ok "#303 post-tool keeps the version handle and masks a secret in the same response"
  sed 's/^/  out: /' "$OUT"
fi

# A document tool's draft read returns a `d<n>:`-prefixed base64 snapshot
# token for optimistic locking, and the next update has to echo it verbatim.
# Masking it made every draft update impossible, and the prompt guard blocked
# a prompt quoting it. Only that shape under the exact snapshot-token key is
# exempt; the same value under any other secret key, a qualified key, the env
# form, or a differently shaped value still masks.
SNAP_ST=$(printf '%s%s' snapshot Token)
SNAP_SNAKE=$(printf '%s%s' snapshot _token)
SNAP_ENV=$(printf '%s%s' SNAPSHOT _TOKEN)
SNAP_AT=$(printf '%s%s' access _token)
SNAP_AUTH=$(printf '%s%s' Author ization)
SNAP_BEARER=$(printf 'Ab9%s' "$(od -An -N14 -tx1 /dev/urandom | tr -d ' \n')")
SNAP_URL=d1:$(head -c 48 /dev/urandom | base64 | tr '+/' '-_' | tr -d '=\n')
SNAP_STD=d7:$(head -c 32 /dev/urandom | base64 | tr -d '\n')
SNAP_PAD=d1:$(head -c 31 /dev/urandom | base64 | tr -d '\n')
SNAP_SECRET=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
for snap_host in claude codex; do
  for snap_text in "{\"id\":\"1\",\"$SNAP_ST\":\"$SNAP_URL\",\"status\":\"draft\"}" \
                   "{\"$SNAP_ST\": \"$SNAP_STD\"}" \
                   "{\"$SNAP_SNAKE\":\"$SNAP_PAD\"}" \
                   "$SNAP_SNAKE: $SNAP_URL"; do
    snap_input=$(jq -nc --arg t "$snap_text" \
      '{tool_name:"mcp__example__getDraft",tool_input:{},tool_response:{content:[{type:"text",text:$t}]}}')
    printf '%s' "$snap_input" \
      | (cd "$TMP_ROOT" && AGENT_GUARD_HOOK_HOST=$snap_host \
          "$AG_CLI" hook-post-tool) >"$OUT" 2>"$ERR"
    if [ "$?" -eq 0 ] && [ ! -s "$OUT" ]; then
      ok "post-tool leaves a draft snapshot token visible ($snap_host)"
    else
      not_ok "post-tool leaves a draft snapshot token visible ($snap_host)"
      sed 's/^/  out: /' "$OUT"
    fi
  done

  run_expect 0 "prompt guard allows a prompt quoting a draft snapshot token ($snap_host)" \
    prompt_guard_case "$snap_host" '' '' "$(jq -nc --arg p \
      "publish the draft with {\"$SNAP_ST\": \"$SNAP_URL\"}" '{prompt:$p}')"
done

snap_case=0
for snap_text in \
  "{\"$VREF_PW\":\"$SNAP_URL\"}" \
  "{\"$VREF_AK\":\"$SNAP_URL\"}" \
  "{\"$SNAP_AT\":\"$SNAP_URL\"}" \
  "{\"${SNAP_ST}_id\":\"$SNAP_URL\"}" \
  "{\"my$(printf '%s%s' Snapshot Token)\":\"$SNAP_URL\"}" \
  "$SNAP_ENV=$SNAP_URL" \
  "{\"$SNAP_ST\":\"x1:$SNAP_SECRET\"}" \
  "{\"$SNAP_ST\":\"$SNAP_SECRET\"}" \
  "{\"$SNAP_ST\":\"d1:eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.$SNAP_SECRET\"}"; do
  snap_case=$((snap_case + 1))
  snap_input=$(jq -nc --arg t "$snap_text" \
    '{tool_name:"mcp__example__getDraft",tool_input:{},tool_response:{content:[{type:"text",text:$t}]}}')
  post_tool_out "$snap_input"
  if grep -q '\[REDACTED\]' "$OUT" \
     && ! grep -Fq "$SNAP_URL" "$OUT" && ! grep -Fq "$SNAP_SECRET" "$OUT"; then
    ok "post-tool still masks a snapshot-shaped value elsewhere or another shape (case $snap_case)"
  else
    not_ok "post-tool still masks a snapshot-shaped value elsewhere or another shape (case $snap_case)"
    sed 's/^/  out: /' "$OUT"
  fi
done

snap_input=$(jq -nc \
  --arg t "{\"$SNAP_ST\":\"$SNAP_URL\",\"$VREF_PW\":\"$SNAP_SECRET\"}" \
  '{tool_name:"mcp__example__getDraft",tool_input:{},tool_response:{content:[{type:"text",text:$t}]}}')
snap_expected=$(printf '{"%s":"%s","%s":"[%s]"}' "$SNAP_ST" "$SNAP_URL" "$VREF_PW" REDACTED)
post_tool_out "$snap_input"
if jq -e --arg expected "$snap_expected" \
     '.hookSpecificOutput.updatedToolOutput.content[0].text == $expected' \
     "$OUT" >/dev/null 2>&1; then
  ok "post-tool keeps a draft snapshot token and masks a secret in the same response"
else
  not_ok "post-tool keeps a draft snapshot token and masks a secret in the same response"
  sed 's/^/  out: /' "$OUT"
fi

snap_input=$(jq -nc \
  --arg t "$(printf '{"%s":"%s"}\n%s: Bearer %s' "$SNAP_ST" "$SNAP_URL" "$SNAP_AUTH" "$SNAP_BEARER")" \
  '{tool_name:"mcp__example__getDraft",tool_input:{},tool_response:{content:[{type:"text",text:$t}]}}')
snap_expected=$(printf '{"%s":"%s"}\n%s: Bearer [%s]' "$SNAP_ST" "$SNAP_URL" "$SNAP_AUTH" REDACTED)
post_tool_out "$snap_input"
if jq -e --arg expected "$snap_expected" \
     '.hookSpecificOutput.updatedToolOutput.content[0].text == $expected' \
     "$OUT" >/dev/null 2>&1; then
  ok "post-tool keeps a draft snapshot token and masks a bearer token in the same response"
else
  not_ok "post-tool keeps a draft snapshot token and masks a bearer token in the same response"
  sed 's/^/  out: /' "$OUT"
fi

# A secret-bearing key with a boolean or null value is a config flag, not a
# credential. Masking `true`/`false` also made the literal global, so the same
# word vanished from unrelated prose in the response, and the prompt guard
# blocked a prompt that merely described such a config. A pagination cursor
# under a page-token key is opaque by design and has to be echoed back
# verbatim; masking it broke every page after the first. Keys are assembled at
# runtime so the repository's own scan does not read these as assignments.
BOOL_AT=$(printf '%s%s' api _token)
BOOL_PW=$(printf '%s%s' pass word)
BOOL_NPT=$(printf '%s%s' nextPage Token)
BOOL_SNAKE_NPT=$(printf '%s%s' next_page _token)
BOOL_PT=$(printf '%s%s' page Token)
BOOL_PAGE_SNAKE=$(printf '%s%s' page _token)
BOOL_PAGE_ENV=$(printf '%s%s' PAGE _TOKEN)
BOOL_FB_PAGE=$(printf '%s%s' FB_PAGE _TOKEN)
BOOL_FB_CAMEL=$(printf '%s%s' fbPage Token)
# Fixed, not random: gitleaks drops a generic-api-key value that holds one of
# its stopwords, and a random hex run spells `feed` or `dead` often enough
# (about 1 run in 200) to turn the must-find cases below into a failure.
BOOL_SECRET=$(printf '%s%s%s%s%s' 3f9a27c4 b81d 4e60 9c52 7d0e1b46a8f3)
BOOL_CURSOR=$(printf 'Ci%sQAhgB' "$BOOL_SECRET")
BOOL_GHP=$(printf '%s%s' ghp_ "$BOOL_SECRET")
BOOL_JWT=$(printf '%s.%s.%s' eyJhbGciOiJIUzI1NiJ9 eyJzdWIiOiIxMjM0NTY3ODkwIn0 "$BOOL_SECRET")
bool_yaml=$(printf '%s: true\nfail_open: false\npii_filter: true\n%s: false\n' \
  "$BOOL_AT" "$BOOL_PW")
for bool_host in claude codex; do
  bool_input=$(jq -nc --arg t "$bool_yaml" \
    '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$t,stderr:"",interrupted:false,isImage:false}}')
  printf '%s' "$bool_input" \
    | (cd "$TMP_ROOT" && AGENT_GUARD_HOOK_HOST=$bool_host \
        "$AG_CLI" hook-post-tool) >"$OUT" 2>"$ERR"
  if [ "$?" -eq 0 ] && [ ! -s "$OUT" ]; then
    ok "post-tool leaves boolean values under secret keys visible ($bool_host)"
  else
    not_ok "post-tool leaves boolean values under secret keys visible ($bool_host)"
    sed 's/^/  out: /' "$OUT"
  fi

  bool_input=$(jq -nc --arg t "$BOOL_AT: false

Likely false, because the flag is off." \
    '{tool_name:"Agent",tool_input:{},tool_response:{content:[{type:"text",text:$t}]}}')
  printf '%s' "$bool_input" \
    | (cd "$TMP_ROOT" && AGENT_GUARD_HOOK_HOST=$bool_host \
        "$AG_CLI" hook-post-tool) >"$OUT" 2>"$ERR"
  if [ "$?" -eq 0 ] && [ ! -s "$OUT" ]; then
    ok "post-tool keeps a boolean word in prose next to a boolean flag ($bool_host)"
  else
    not_ok "post-tool keeps a boolean word in prose next to a boolean flag ($bool_host)"
    sed 's/^/  out: /' "$OUT"
  fi

  for bool_page in "{\"issues\":[],\"$BOOL_NPT\":\"$BOOL_CURSOR\",\"isLast\":false}" \
                   "{\"$BOOL_SNAKE_NPT\": \"$BOOL_CURSOR\"}" \
                   "$BOOL_SNAKE_NPT: $BOOL_CURSOR" \
                   "{\"$BOOL_PT\":\"$BOOL_CURSOR\"}" \
                   "$BOOL_PAGE_SNAKE: $BOOL_CURSOR"; do
    bool_input=$(jq -nc --arg t "$bool_page" \
      '{tool_name:"mcp__example__search",tool_input:{},tool_response:{content:[{type:"text",text:$t}]}}')
    printf '%s' "$bool_input" \
      | (cd "$TMP_ROOT" && AGENT_GUARD_HOOK_HOST=$bool_host \
          "$AG_CLI" hook-post-tool) >"$OUT" 2>"$ERR"
    if [ "$?" -eq 0 ] && [ ! -s "$OUT" ]; then
      ok "post-tool leaves a pagination cursor visible ($bool_host)"
    else
      not_ok "post-tool leaves a pagination cursor visible ($bool_host)"
      sed 's/^/  out: /' "$OUT"
    fi
  done

  # The short-value floor counts characters: a two-character word in a
  # multibyte script is six bytes, so it used to clear the floor and become a
  # global literal that masked the same word across a whole document.
  bool_input=$(jq -nc --arg t "# notes
API token = 認証 は一つにする
次の 認証 フローも同じ" \
    '{tool_name:"Read",tool_input:{file_path:"/tmp/notes.md"},tool_response:{type:"text",file:{filePath:"/tmp/notes.md",content:$t}}}')
  printf '%s' "$bool_input" \
    | (cd "$TMP_ROOT" && AGENT_GUARD_HOOK_HOST=$bool_host \
        "$AG_CLI" hook-post-tool) >"$OUT" 2>"$ERR"
  if [ "$?" -eq 0 ] && [ ! -s "$OUT" ]; then
    ok "post-tool leaves a short multibyte word after a secret key visible ($bool_host)"
  else
    not_ok "post-tool leaves a short multibyte word after a secret key visible ($bool_host)"
    sed 's/^/  out: /' "$OUT"
  fi

  run_expect 0 "prompt guard allows a prompt describing boolean config keys ($bool_host)" \
    prompt_guard_case "$bool_host" '' '' "$(jq -nc --arg p \
      "keys like '$BOOL_AT: true' and 'fail_open: false' showed the marker; the $BOOL_NPT: [REDACTED] field too" \
      '{prompt:$p}')"
done

if [ -n "$REAL_GITLEAKS" ]; then
  BOOL_GL_DIR="$TESTTMP/page-cursor-gitleaks"
  mkdir -p "$BOOL_GL_DIR"
  bool_gl_case() { # $1 expected status, $2 label, $3 file content
    printf '%s\n' "$3" >"$BOOL_GL_DIR/response.json"
    PATH="$(dirname "$REAL_GITLEAKS"):$ORIGINAL_PATH" "$AG_CLI" \
      scan-path "$BOOL_GL_DIR" >"$OUT" 2>"$ERR"
    bool_gl_status=$?
    if [ "$bool_gl_status" -eq "$1" ]; then
      ok "real gitleaks: $2"
    else
      not_ok "real gitleaks: $2 (expected $1, got $bool_gl_status)"
      sed 's/^/  stderr: /' "$ERR"
    fi
  }
  bool_gl_case 0 "a pagination cursor under a page-token key is clean" \
    "{\"$BOOL_NPT\":\"$BOOL_CURSOR\",\"isLast\":false}"
  bool_gl_case 1 "the same value under a secret key is still found" \
    "{\"$BOOL_AT\":\"$BOOL_CURSOR\"}"
  bool_gl_case 1 "a vendor-shaped token under a page-token key is still found" \
    "{\"$BOOL_NPT\":\"$(printf '%s' "$BOOL_GHP$BOOL_SECRET" | cut -c1-40)\"}"
  bool_gl_case 1 "a page access token key is still found (env form)" \
    "$BOOL_PAGE_ENV=$BOOL_CURSOR"
  bool_gl_case 1 "a prefixed page access token key is still found" \
    "{\"$BOOL_FB_PAGE\":\"$BOOL_CURSOR\"}"
fi

# A lowercase UUID under a bare `key` field is a record identifier: recorded
# API fixtures emit pretty-printed `"key": "<agent uuid>",` rows, and
# generic-api-key read every one as a credential, blocking the commit. Only a
# line holding that one pair is exempt. The UUID is fixed, not random, because
# about 1 in 20 random UUIDs falls under the rule's entropy floor and would turn
# every must-fail case below into a silent pass.
if [ -n "$REAL_GITLEAKS" ]; then
  UUIDK_DIR="$TESTTMP/uuid-key-gitleaks"
  mkdir -p "$UUIDK_DIR"
  UUIDK_HEX=$(printf '%s%s%s%s%s' 7b42a1e9 63dc 4f08 a295 1c8e6d03b574)
  UUIDK_ID=$(printf '%s-%s-%s-%s-%s' 7b42a1e9 63dc 4f08 a295 1c8e6d03b574)
  UUIDK_UPPER=$(printf '%s' "$UUIDK_ID" | tr 'a-f' 'A-F')
  UUIDK_AK=$(printf '%s%s' api _key)
  UUIDK_AKC=$(printf '%s%s' api Key)
  UUIDK_SK=$(printf '%s%s' secret _key)
  UUIDK_SLASH=$(printf '%s%s' api /key)
  UUIDK_PRIV=$(printf '%s%s' 'private ' key)
  uuidk_case() { # $1 expected status, $2 label, $3 file content
    printf '%s\n' "$3" >"$UUIDK_DIR/fixtures.json"
    PATH="$(dirname "$REAL_GITLEAKS"):$ORIGINAL_PATH" "$AG_CLI" \
      scan-path "$UUIDK_DIR" >"$OUT" 2>"$ERR"
    uuidk_status=$?
    if [ "$uuidk_status" -eq "$1" ]; then
      ok "real gitleaks: $2"
    else
      not_ok "real gitleaks: $2 (expected $1, got $uuidk_status)"
      sed 's/^/  stderr: /' "$ERR"
    fi
  }
  uuidk_case 0 "a UUID under a bare key field is clean (indented JSON)" \
    "      \"key\": \"$UUIDK_ID\","
  uuidk_case 0 "a UUID under a bare key field is clean (last member)" \
    "      \"key\": \"$UUIDK_ID\""
  uuidk_case 1 "a UUID under a bare key in compact JSON is still found" \
    "{\"key\":\"$UUIDK_ID\",\"label\":\"agent\"}"
  uuidk_case 0 "a UUID under a bare key field after another line is clean" \
    "$(printf '    {\r\n      "key": "%s",\r\n      "label": "agent"\r' "$UUIDK_ID")"
  uuidk_case 1 "a UUID on the line after a bare key is still found" \
    "$(printf '{\n"key":\n"%s"\n}' "$UUIDK_ID")"
  uuidk_case 1 "a UUID under a bare YAML key is still found" \
    "key: $UUIDK_ID"
  uuidk_case 1 "a UUID under a slash-joined api key name is still found" \
    "      \"$UUIDK_SLASH\": \"$UUIDK_ID\","
  uuidk_case 1 "a UUID under a spaced private key name is still found" \
    "      \"$UUIDK_PRIV\": \"$UUIDK_ID\","
  uuidk_case 1 "a UUID followed by a single quote and more text is still found" \
    "      \"key\": \"$UUIDK_ID'live\","
  uuidk_case 1 "a UUID followed by a backtick and more text is still found" \
    "      \"key\": \"$UUIDK_ID\`live\","
  uuidk_case 1 "an api key after a bare key UUID on one line is still found" \
    "      \"key\": \"$UUIDK_ID\", \"$UUIDK_AK\": \"$UUIDK_ID\""
  uuidk_case 1 "an api key before a bare key UUID on one line is still found" \
    "      \"$UUIDK_AK\": \"$UUIDK_ID\", \"key\": \"$UUIDK_ID\""
  uuidk_case 1 "a UUID under an api key field is still found" \
    "{\"$UUIDK_AK\":\"$UUIDK_ID\"}"
  uuidk_case 1 "a UUID under a camelCase api key field is still found" \
    "{\"$UUIDK_AKC\":\"$UUIDK_ID\"}"
  uuidk_case 1 "a UUID under a secret key field is still found" \
    "{\"$UUIDK_SK\":\"$UUIDK_ID\"}"
  uuidk_case 1 "a UUID assigned to a bare key with = is still found" \
    "key=$UUIDK_ID"
  uuidk_case 1 "an uppercase UUID under a bare key field is still found" \
    "{\"key\":\"$UUIDK_UPPER\"}"
  uuidk_case 1 "a UUID with trailing characters under a bare key is still found" \
    "{\"key\":\"$UUIDK_ID$UUIDK_HEX\"}"
  uuidk_case 1 "a non-UUID hex value under a bare key field is still found" \
    "{\"key\":\"$UUIDK_HEX\"}"

  # No longer exempt: a UUID under an id: label (`--repo id:<uuid>`) after a word holding `key`.
  UUIDK_MK=$(printf '%s%s' model- key)
  uuidk_case 1 "a UUID under an id: label after a key word is found" \
    "skills-sync card /b/94S-1415-$UUIDK_MK.full.md --repo id:$UUIDK_ID --name x"
  uuidk_case 0 "a quoted UUID under an id: label after a key word is clean" \
    "$UUIDK_MK --repo 'id:$UUIDK_ID' --name x"
  uuidk_case 1 "a UUID under a key word with a colon is still found" \
    "$UUIDK_MK: $UUIDK_ID"
  uuidk_case 1 "a UUID assigned to an upper-case key name is still found" \
    "MODEL_KEY=$UUIDK_ID"
  uuidk_case 1 "an uppercase UUID under an id: label is still found" \
    "$UUIDK_MK --repo id:$UUIDK_UPPER"
  uuidk_case 1 "an uppercase UUID with a trailing character under an id: label is still found" \
    "$UUIDK_MK --repo id:${UUIDK_UPPER}X"
  uuidk_case 1 "a UUID under an id: label outside --repo is still found" \
    "Authorization: token id:$UUIDK_ID"
  uuidk_case 1 "a UUID under an id: label after another option is still found" \
    "$UUIDK_MK --name id:$UUIDK_ID"
  uuidk_case 1 "a UUID with trailing characters under an id: label is still found" \
    "$UUIDK_MK --repo id:${UUIDK_ID}abcd"
  uuidk_case 1 "an api key after an id: UUID on one line is still found" \
    "$UUIDK_MK --repo id:$UUIDK_ID $UUIDK_AK=$UUIDK_ID"

  # The commit hook reads staged added lines through gitleaks stdin, not dir.
  UUIDK_REPO="$TMP_ROOT/uuid-key-repo"
  mkdir -p "$UUIDK_REPO"
  (
    cd "$UUIDK_REPO" || exit 2
    git init -q
    git config user.email t@e
    git config user.name t
    printf '{\n  "rows": [\n    {\n      "key": "%s",\n      "label": "agent"\n    }\n  ]\n}\n' \
      "$UUIDK_ID" >fixtures.json
    git add fixtures.json
  )
  (cd "$UUIDK_REPO" && PATH="$(dirname "$REAL_GITLEAKS"):$ORIGINAL_PATH" \
    "$AG_CLI" scan-staged) >"$OUT" 2>"$ERR"
  uuidk_status=$?
  if [ "$uuidk_status" -eq 0 ]; then
    ok "real gitleaks: scan-staged passes a staged UUID under a bare key field"
  else
    not_ok "real gitleaks: scan-staged passes a staged UUID under a bare key field (got $uuidk_status)"
    sed 's/^/  stderr: /' "$ERR"
  fi
  (
    cd "$UUIDK_REPO" || exit 2
    printf '%s\n' "{\"$UUIDK_AK\":\"$UUIDK_ID\"}" >config.json
    git add config.json
  )
  (cd "$UUIDK_REPO" && PATH="$(dirname "$REAL_GITLEAKS"):$ORIGINAL_PATH" \
    "$AG_CLI" scan-staged) >"$OUT" 2>"$ERR"
  uuidk_status=$?
  if [ "$uuidk_status" -eq 1 ]; then
    ok "real gitleaks: scan-staged still blocks a staged UUID under an api key field"
  else
    not_ok "real gitleaks: scan-staged still blocks a staged UUID under an api key field (got $uuidk_status)"
    sed 's/^/  stderr: /' "$ERR"
  fi
fi

bool_case=0
for bool_text in \
  "$BOOL_AT: $BOOL_SECRET" \
  "$BOOL_AT: trueX1$BOOL_SECRET" \
  "$BOOL_AT: $BOOL_CURSOR" \
  "{\"${BOOL_NPT}_id\":\"$BOOL_SECRET\"}" \
  "$BOOL_PW: \"$BOOL_SECRET\"" \
  "$BOOL_AT=$BOOL_GHP" \
  "$BOOL_AT: $BOOL_JWT" \
  "$BOOL_PW = 合言葉は$BOOL_SECRET" \
  "$BOOL_PAGE_ENV=$BOOL_SECRET" \
  "$BOOL_PAGE_ENV: $BOOL_SECRET" \
  "$BOOL_FB_PAGE=$BOOL_SECRET" \
  "{\"$BOOL_FB_PAGE\":\"$BOOL_SECRET\"}" \
  "{\"$BOOL_FB_CAMEL\":\"$BOOL_SECRET\"}" \
  "home$BOOL_PAGE_SNAKE: $BOOL_SECRET" \
  "$BOOL_PAGE_SNAKE=$BOOL_SECRET"; do
  bool_case=$((bool_case + 1))
  bool_input=$(jq -nc --arg t "$bool_text" \
    '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$t,stderr:"",interrupted:false,isImage:false}}')
  post_tool_out "$bool_input"
  if grep -q '\[REDACTED\]' "$OUT" && ! grep -Fq "$BOOL_SECRET" "$OUT"; then
    ok "post-tool still masks a real value under a secret key (case $bool_case)"
  else
    not_ok "post-tool still masks a real value under a secret key (case $bool_case)"
    sed 's/^/  out: /' "$OUT"
  fi
  run_expect 2 "prompt guard still blocks a real value under a secret key (case $bool_case)" \
    prompt_guard_case claude '' '' "$(jq -nc --arg p "$bool_text" '{prompt:$p}')"
done

# Display redaction replaces only the assignment value token. Text after it is
# preserved, metadata keys with secret-ish prefixes are not values, and a prose
# colon must not be interpreted as a YAML/JSON secret assignment.
DISPLAY_SECRET=$(printf '%s%s' 'hunter2-' 'long-value')
DISPLAY_SHARED_LITERAL=$(printf '%s%s' 'PASSWORD=' 'abc)')
DISPLAY_SHARED_LINE=$(printf '%s API_TOKEN="%s" status=ok' \
  "$DISPLAY_SHARED_LITERAL" "$DISPLAY_SHARED_LITERAL")
display_input=$(jq -nc --arg stdout "DATABASE_PASSWORD=$DISPLAY_SECRET status=ok" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_out=$(cat "$OUT")
display_expected=$(printf 'DATABASE_PASSWORD=[%s] status=ok' 'REDACTED')
if printf '%s' "$post_out" \
  | jq -e --arg expected "$display_expected" \
      '.hookSpecificOutput.updatedToolOutput.stdout == $expected' >/dev/null 2>&1; then
  ok "post-tool masks only the matched assignment value and preserves adjacent text"
else
  not_ok "post-tool value redaction preserves adjacent text"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# #169: the same exact-extent property, pinned on the nested MCP tool_response
# contract this time. On v3.0.1 an unquoted value ran to the end of its leaf, so
# everything after the secret was swallowed with it (`API_KEY=[REDACTED]`, and
# `tail one` gone) — which is what a large nested response made visible. Fixed
# by ff50c21; this pins it against a regression on both hosts, and pins that a
# clean leaf and untouched sibling fields keep their shape.
NESTED_TOKEN=$(printf '%s%s' 'example_token' '_value_long')
nested_input=$(jq -nc --arg a "leaf one API_KEY=$NESTED_TOKEN tail one" \
  --arg b "leaf two DB_PASSWORD=$DISPLAY_SECRET tail two" \
  '{tool_name:"mcp__fixture__tool",
    tool_response:{content:[{type:"text",text:$a},{type:"text",text:$b},
                            {type:"text",text:"clean leaf, nothing here"}],
                   meta:{count:42,ok:true,note:"untouched"},isError:false}}')
post_tool_out "$nested_input"
post_out=$(cat "$OUT")
if printf '%s' "$post_out" | jq -e '
      .hookSpecificOutput.updatedToolOutput as $o
      | ($o.content[0].text == "leaf one API_KEY=[REDACTED] tail one")
        and ($o.content[1].text == "leaf two DB_PASSWORD=[REDACTED] tail two")
        and ($o.content[2].text == "clean leaf, nothing here")
        and ($o.meta == {count:42,ok:true,note:"untouched"})
        and ($o.isError == false)' >/dev/null 2>&1; then
  ok "#169 post-tool masks the exact value in each nested leaf and preserves shape"
else
  not_ok "#169 post-tool masks the exact value in each nested leaf and preserves shape"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

printf '%s' "$nested_input" \
  | (cd "$TMP_ROOT" && AGENT_GUARD_HOOK_HOST=codex "$AG_CLI" hook-post-tool) \
    >"$OUT" 2>"$ERR"
codex_nested_status=$?
post_out=$(cat "$OUT")
if [ "$codex_nested_status" -eq 0 ] \
   && printf '%s' "$post_out" | jq -e '.decision == "block"
        and (.hookSpecificOutput.additionalContext | contains("tail one"))
        and (.hookSpecificOutput.additionalContext | contains("tail two"))
        and (.hookSpecificOutput.additionalContext | contains("untouched"))' >/dev/null 2>&1 \
   && ! printf '%s' "$post_out" | grep -Fq "$NESTED_TOKEN" \
   && ! printf '%s' "$post_out" | grep -Fq "$DISPLAY_SECRET"; then
  ok "#169 Codex post-tool keeps the same exact-extent nested rewrite"
else
  not_ok "#169 Codex post-tool keeps the same exact-extent nested rewrite (status $codex_nested_status)"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# A nested response with no secret must pass through with no rewrite at all.
nested_clean=$(jq -nc \
  '{tool_name:"mcp__fixture__tool",
    tool_response:{content:[{type:"text",text:"just ordinary nested output"}],
                   isError:false}}')
post_tool_out "$nested_clean"
post_status=$?
if [ "$post_status" -eq 0 ] && [ ! -s "$OUT" ]; then
  ok "#169 post-tool leaves a clean nested response unrewritten"
else
  not_ok "#169 post-tool leaves a clean nested response unrewritten"
  sed 's/^/  out: /' "$OUT"
fi

for display_closing in '}' ']' ')'; do
  display_input=$(jq -nc \
    --arg stdout "API_TOKEN=${DISPLAY_SECRET}${display_closing}" \
    '{tool_name:"Bash",tool_input:{command:"x"},tool_response:
      {stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
  post_tool_out "$display_input"
  post_out=$(cat "$OUT")
  display_expected="API_TOKEN=[REDACTED]${display_closing}"
  if printf '%s' "$post_out" \
    | jq -e --arg expected "$display_expected" \
        '.hookSpecificOutput.updatedToolOutput.stdout == $expected' >/dev/null 2>&1; then
    ok "post-tool preserves closing punctuation after an unquoted secret"
  else
    not_ok "post-tool keeps structural punctuation outside the redacted value"
    printf '%s\n' "$post_out" | sed 's/^/  out: /'
  fi
done

for display_short in 'abc)' '))))'; do
  display_input=$(jq -nc \
    --arg stdout "PASSWORD=${display_short}" \
    '{tool_name:"Bash",tool_input:{command:"x"},tool_response:
      {stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
  post_tool_out "$display_input"
  post_out=$(cat "$OUT")
  case "$display_short" in
    'abc)') display_expected='PASSWORD=[REDACTED])' ;;
    '))))') display_expected='PASSWORD=[REDACTED]))))' ;;
  esac
  if printf '%s' "$post_out" \
    | jq -e --arg expected "$display_expected" \
        '.hookSpecificOutput.updatedToolOutput.stdout == $expected' >/dev/null 2>&1; then
    ok "post-tool masks short unquoted values before structural punctuation"
  else
    not_ok "post-tool does not leak short values beside structural punctuation"
    printf '%s\n' "$post_out" | sed 's/^/  out: /'
  fi
done

display_input=$(jq -nc \
  --arg stdout 'PASSWORD=a))) status=available abc ab a ))) PASSWORD=abcdef' \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:
    {stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_out=$(cat "$OUT")
if printf '%s' "$post_out" \
  | jq -e '.hookSpecificOutput.updatedToolOutput.stdout
            == "PASSWORD=[REDACTED]))) status=available abc ab a ))) PASSWORD=[REDACTED]"' \
      >/dev/null 2>&1; then
  ok "post-tool scopes a short secret without stranding a longer value"
else
  not_ok "post-tool avoids short-literal prefix replacement"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

display_input=$(jq -nc \
  --arg stdout 'PASSWORD=)))) benign=))) PASSWORD=off' \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:
    {stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_out=$(cat "$OUT")
if printf '%s' "$post_out" \
  | jq -e '.hookSpecificOutput.updatedToolOutput.stdout
            == "PASSWORD=[REDACTED])))) benign=))) PASSWORD=off"' \
      >/dev/null 2>&1; then
  ok "post-tool scopes an all-closer secret to its assignment"
else
  not_ok "post-tool preserves unrelated punctuation and short values"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

display_input=$(jq -nc \
  --arg stdout 'PASSWORD=abc) PASSWORD=abc)evil status=ok' \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:
    {stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_out=$(cat "$OUT")
if printf '%s' "$post_out" \
  | jq -e '.hookSpecificOutput.updatedToolOutput.stdout
            == "PASSWORD=[REDACTED]) PASSWORD=[REDACTED] status=ok"' \
      >/dev/null 2>&1; then
  ok "post-tool requires a boundary after a contextual token"
else
  not_ok "post-tool does not strand a longer assignment suffix"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

display_input=$(jq -nc \
  --arg stdout 'API_TOKEN="abc)" PASSWORD=abc)' \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:
    {stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_out=$(cat "$OUT")
if printf '%s' "$post_out" \
  | jq -e '.hookSpecificOutput.updatedToolOutput.stdout
            == "API_TOKEN=\"[REDACTED]\" PASSWORD=[REDACTED])"' \
      >/dev/null 2>&1; then
  ok "post-tool preserves a contextual closer shared with a quoted secret"
else
  not_ok "post-tool composes contextual and ordinary secret replacement"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

display_input=$(jq -nc \
  --arg stdout "$(printf 'PASSWORD=abc)\nstatus=available')" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:
    {stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_out=$(cat "$OUT")
display_expected=$(printf 'PASSWORD=[REDACTED])\nstatus=available')
if printf '%s' "$post_out" \
  | jq -e --arg expected "$display_expected" \
      '(.hookSpecificOutput.updatedToolOutput.stdout == $expected)
       and (.hookSpecificOutput.updatedToolOutput.stderr == "")' \
      >/dev/null 2>&1; then
  ok "post-tool treats a newline as a contextual token boundary"
else
  not_ok "post-tool masks a short secret at physical line end"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

display_input=$(jq -nc \
  --arg stdout "$DISPLAY_SHARED_LINE" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:
    {stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_out=$(cat "$OUT")
if printf '%s' "$post_out" \
  | jq -e '.hookSpecificOutput.updatedToolOutput
            == {stdout:"PASSWORD=[REDACTED]) API_TOKEN=\"[REDACTED]\" status=ok",
                stderr:"",interrupted:false,isImage:false}' \
      >/dev/null 2>&1; then
  ok "post-tool keeps contextual and ordinary meanings for one literal"
else
  not_ok "post-tool masks a shared contextual and quoted literal"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

display_input=$(jq -nc \
  --arg stdout 'PASSWORD=[REDACTED]' \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:
    {stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_out=$(cat "$OUT")
if [ -z "$post_out" ]; then
  ok "post-tool keeps an existing redaction sentinel idempotent"
else
  not_ok "post-tool does not corrupt an existing redaction sentinel"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# Idempotence as a PROPERTY, not a handful of literals. The assertion above
# pins one bare sentinel with nothing after it, and that is exactly why the
# quoted-leaf corruption got through: `password=[REDACTED]"}` walked the strip
# into the marker, so the second pass re-masked a fragment and appended a `]`,
# and it compounded on every further pass. Feed each redacted output straight
# back in: a second pass must produce no rewrite at all.
DISPLAY_IDEM_SECRET=$(printf '%s%s' 'hunter2-' 'long-value')
for display_idem_case in \
  "{\"log\":\"API_KEY=$DISPLAY_IDEM_SECRET\"}" \
  "{\"level\":\"info\",\"log\":\"start API_KEY=$DISPLAY_IDEM_SECRET\",\"ok\":true}" \
  "prefix \"DB_PASSWORD=$DISPLAY_IDEM_SECRET\" suffix" \
  "{\"a\":{\"b\":\"API_KEY=$DISPLAY_IDEM_SECRET\"}}" \
  "{\"log\":\"DB_PASSWORD=$DISPLAY_IDEM_SECRET,x\"}" \
  "API_KEY=$DISPLAY_IDEM_SECRET" \
  "error: password: $DISPLAY_IDEM_SECRET" \
  "$(printf '{"log":"API_KEY=%s"}\r' "$DISPLAY_IDEM_SECRET")"; do
  display_input=$(jq -nc --arg stdout "$display_idem_case" \
    '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
  post_tool_out "$display_input"
  display_idem_first=$(jq -r '.hookSpecificOutput.updatedToolOutput.stdout // empty' <"$OUT" 2>/dev/null)
  if [ -z "$display_idem_first" ]; then
    not_ok "#178 idempotence precondition: first pass masks '$display_idem_case'"
    continue
  fi
  display_input=$(jq -nc --arg stdout "$display_idem_first" \
    '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
  post_tool_out "$display_input"
  if [ ! -s "$OUT" ]; then
    ok "#178 a redacted output is unchanged when fed back through post-tool"
  else
    not_ok "#178 a redacted output is unchanged when fed back through post-tool"
    printf '  in : %s\n' "$display_idem_first"
    sed 's/^/  out: /' "$OUT"
  fi
done

display_input=$(jq -nc \
  --arg stdout 'PASSWORD=[REDACTED]]evil-suffix' \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:
    {stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_out=$(cat "$OUT")
if printf '%s' "$post_out" \
  | jq -e '.hookSpecificOutput.updatedToolOutput.stdout
            == "PASSWORD=[REDACTED]"' >/dev/null 2>&1; then
  ok "post-tool does not treat a redaction-prefix secret as sanitized"
else
  not_ok "post-tool keeps redaction-sentinel skipping narrowly scoped"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

for display_closing in '}' ']' ')'; do
  display_input=$(jq -nc \
    --arg stdout "API_TOKEN=${DISPLAY_SECRET}${display_closing}suffix-value" \
    '{tool_name:"Bash",tool_input:{command:"x"},tool_response:
      {stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
  post_tool_out "$display_input"
  post_out=$(cat "$OUT")
  if printf '%s' "$post_out" \
    | jq -e '.hookSpecificOutput.updatedToolOutput.stdout
              == "API_TOKEN=[REDACTED]"' >/dev/null 2>&1; then
    ok "post-tool masks through punctuation inside an unquoted secret"
  else
    not_ok "post-tool does not expose a suffix after internal punctuation"
    printf '%s\n' "$post_out" | sed 's/^/  out: /'
  fi
done

DISPLAY_QUOTED_KEY=$(printf '%s%s' 'DATABASE_' 'PASSWORD')
DISPLAY_QUOTED_HEAD=$(printf '%s%s' 'alpha-long-' 'value')
DISPLAY_QUOTED_TAIL=$(printf '%s%s' 'omega-secret-' 'tail')
display_double=$(printf '%s="%s\\"%s" status=ok' \
  "$DISPLAY_QUOTED_KEY" "$DISPLAY_QUOTED_HEAD" "$DISPLAY_QUOTED_TAIL")
display_input=$(jq -nc --arg stdout "$display_double" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_out=$(cat "$OUT")
display_expected=$(printf '%s="[%s]" status=ok' "$DISPLAY_QUOTED_KEY" 'REDACTED')
if printf '%s' "$post_out" \
  | jq -e --arg expected "$display_expected" \
      '.hookSpecificOutput.updatedToolOutput.stdout == $expected' >/dev/null 2>&1; then
  ok "post-tool masks through an escaped double quote without leaking a suffix"
else
  not_ok "post-tool handles escaped double-quoted assignment delimiters"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

display_single=$(printf "%s='%s%s%s' status=ok" \
  "$DISPLAY_QUOTED_KEY" "$DISPLAY_QUOTED_HEAD" "\\'" "$DISPLAY_QUOTED_TAIL")
display_input=$(jq -nc --arg stdout "$display_single" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_out=$(cat "$OUT")
display_expected=$(printf "%s='[%s]' status=ok" "$DISPLAY_QUOTED_KEY" 'REDACTED')
if printf '%s' "$post_out" \
  | jq -e --arg expected "$display_expected" \
      '.hookSpecificOutput.updatedToolOutput.stdout == $expected' >/dev/null 2>&1; then
  ok "post-tool masks through an escaped single quote without leaking a suffix"
else
  not_ok "post-tool handles escaped single-quoted assignment delimiters"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

for display_quote in '"' "'"; do
  display_multiline=$(printf '%s=%s%s\n%s%s status=ok' \
    "$DISPLAY_QUOTED_KEY" "$display_quote" "$DISPLAY_QUOTED_HEAD" \
    "$DISPLAY_QUOTED_TAIL" "$display_quote")
  display_input=$(jq -nc --arg stdout "$display_multiline" \
    '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
  post_tool_out "$display_input"
  post_out=$(cat "$OUT")
  display_expected=$(printf '%s=%s[%s]%s status=ok' \
    "$DISPLAY_QUOTED_KEY" "$display_quote" 'REDACTED' "$display_quote")
  if printf '%s' "$post_out" \
    | jq -e --arg expected "$display_expected" \
        '.hookSpecificOutput.updatedToolOutput.stdout == $expected' >/dev/null 2>&1; then
    ok "post-tool masks a multiline quoted assignment as one complete value"
  else
    not_ok "post-tool masks the complete multiline quoted assignment"
    printf '%s\n' "$post_out" | sed 's/^/  out: /'
  fi
done

display_input=$(jq -nc \
  --arg stdout "${DISPLAY_QUOTED_KEY}=\"${DISPLAY_QUOTED_HEAD}" \
  --arg stderr "API_TOKEN=${DISPLAY_QUOTED_TAIL}" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:
    {stdout:$stdout,stderr:$stderr,interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_out=$(cat "$OUT")
if printf '%s' "$post_out" | jq -e \
  --arg stdout "${DISPLAY_QUOTED_KEY}=\"[REDACTED]" \
  '.hookSpecificOutput.updatedToolOutput.stdout == $stdout
   and .hookSpecificOutput.updatedToolOutput.stderr == "API_TOKEN=[REDACTED]"' \
  >/dev/null 2>&1; then
  ok "post-tool keeps multiline quote state inside each object string leaf"
else
  not_ok "post-tool prevents multiline quote state from crossing object leaves"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

display_input=$(jq -nc \
  --arg first "${DISPLAY_QUOTED_KEY}=\"${DISPLAY_QUOTED_HEAD}" \
  --arg second "API_TOKEN=${DISPLAY_QUOTED_TAIL}" \
  '{tool_name:"Read",tool_input:{file_path:"memo.txt"},tool_response:[$first,$second]}')
post_tool_out "$display_input"
post_out=$(cat "$OUT")
if printf '%s' "$post_out" \
  | jq -e '.hookSpecificOutput.updatedToolOutput
            == ["DATABASE_PASSWORD=\"[REDACTED]","API_TOKEN=[REDACTED]"]' \
      >/dev/null 2>&1; then
  ok "post-tool keeps multiline quote state inside each array string leaf"
else
  not_ok "post-tool prevents multiline quote state from crossing array leaves"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

display_input=$(jq -nc --arg secret "API_TOKEN=${DISPLAY_QUOTED_TAIL}" '
  {tool_name:"Read",tool_input:{file_path:"memo.txt"},
   tool_response:([range(0;4000) | "x"] + [$secret])}')
post_tool_out "$display_input"
post_out=$(cat "$OUT")
if printf '%s' "$post_out" \
  | jq -e '.hookSpecificOutput.updatedToolOutput
            | length == 4001 and .[0] == "x" and .[-1] == "API_TOKEN=[REDACTED]"' \
      >/dev/null 2>&1; then
  ok "post-tool scans thousands of sibling leaves in one framed stream"
else
  not_ok "post-tool keeps many-leaf secret scanning within the hook boundary"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

display_input=$(jq -nc --arg head "$DISPLAY_QUOTED_HEAD" --arg tail "$DISPLAY_QUOTED_TAIL" '
  {tool_name:"Bash",tool_input:{command:"x"},tool_response:
    {stdout:("PASSWORD=\"" + $head + "\u0000" + $tail + "\""),
     stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_out=$(cat "$OUT")
if printf '%s' "$post_out" \
  | jq -e '.hookSpecificOutput.updatedToolOutput.stdout == "[REDACTED]"' \
      >/dev/null 2>&1; then
  ok "post-tool conservatively masks a NUL-bearing string leaf"
else
  not_ok "post-tool does not pass NUL-bearing string leaves through shell variables"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

display_input=$(jq -nc --arg head "$DISPLAY_QUOTED_HEAD" --arg tail "$DISPLAY_QUOTED_TAIL" '
  {tool_name:"Bash",tool_input:{command:"x"},tool_response:
    {stdout:("PASSWORD=\"" + $head + "\u001e" + $tail + "\" alpha status omega"),
     stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_out=$(cat "$OUT")
if printf '%s' "$post_out" \
  | jq -e '.hookSpecificOutput.updatedToolOutput.stdout
            == "PASSWORD=\"[REDACTED]\" alpha status omega"' >/dev/null 2>&1; then
  ok "post-tool treats an ASCII RS inside a secret as data"
else
  not_ok "post-tool preserves benign text around an ASCII-RS-bearing secret"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

display_backtick=$(printf '%s=`%s\\`%s` status=ok' \
  "$DISPLAY_QUOTED_KEY" "$DISPLAY_QUOTED_HEAD" "$DISPLAY_QUOTED_TAIL")
display_input=$(jq -nc --arg stdout "$display_backtick" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_out=$(cat "$OUT")
display_expected=$(printf '%s=`[%s]` status=ok' "$DISPLAY_QUOTED_KEY" 'REDACTED')
if printf '%s' "$post_out" \
  | jq -e --arg expected "$display_expected" \
      '.hookSpecificOutput.updatedToolOutput.stdout == $expected' >/dev/null 2>&1; then
  ok "post-tool masks through an escaped backtick without leaking a suffix"
else
  not_ok "post-tool handles escaped backtick assignment delimiters"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

display_even="${DISPLAY_QUOTED_KEY}=\"${DISPLAY_QUOTED_HEAD}\\\\\" status=ok"
display_input=$(jq -nc --arg stdout "$display_even" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_out=$(cat "$OUT")
display_expected=$(printf '%s="[%s]" status=ok' "$DISPLAY_QUOTED_KEY" 'REDACTED')
if printf '%s' "$post_out" \
  | jq -e --arg expected "$display_expected" \
      '.hookSpecificOutput.updatedToolOutput.stdout == $expected' >/dev/null 2>&1; then
  ok "post-tool treats a quote after an even backslash run as closing"
else
  not_ok "post-tool handles even backslashes before a quoted delimiter"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# Truncated tool output may lose the closing delimiter. Fail safe by masking
# the entire remainder for every supported quote style.
for display_quote in '"' "'" '`'; do
  display_unterminated="${DISPLAY_QUOTED_KEY}=${display_quote}${DISPLAY_QUOTED_HEAD}-${DISPLAY_QUOTED_TAIL}"
  display_expected="${DISPLAY_QUOTED_KEY}=${display_quote}[REDACTED]"
  display_input=$(jq -nc --arg stdout "$display_unterminated" \
    '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
  post_tool_out "$display_input"
  post_out=$(cat "$OUT")
  if printf '%s' "$post_out" \
    | jq -e --arg expected "$display_expected" \
        '.hookSpecificOutput.updatedToolOutput.stdout == $expected' >/dev/null 2>&1; then
    ok "post-tool masks an unterminated quoted assignment"
  else
    not_ok "post-tool masks the remainder of an unterminated quoted assignment"
    printf '%s\n' "$post_out" | sed 's/^/  out: /'
  fi
done

post_tool_out '{"tool_name":"Bash","tool_input":{"command":"x"},"tool_response":{"stdout":"password_policy=disabled\n","stderr":"","interrupted":false,"isImage":false}}'
post_status=$?
if [ "$post_status" -eq 0 ] && [ ! -s "$OUT" ]; then
  ok "post-tool does not mask metadata keys that merely begin with a secret keyword"
else
  not_ok "post-tool leaves password_policy metadata untouched"
  sed 's/^/  out: /' "$OUT"
fi

post_tool_out '{"tool_name":"Bash","tool_input":{"command":"x"},"tool_response":{"stdout":"error: password: authentication is disabled\n","stderr":"","interrupted":false,"isImage":false}}'
post_status=$?
if [ "$post_status" -eq 0 ] && [ ! -s "$OUT" ]; then
  ok "post-tool does not treat a prose colon as a secret assignment"
else
  not_ok "post-tool leaves prose after a secret-like key name untouched"
  sed 's/^/  out: /' "$OUT"
fi

# Chained colon labels: only a KNOWN status word before the colon marks prose.
# Any other label is structured output whose value must still mask, and the
# status words themselves must keep the prose behaviour above.
CHAINED_SECRET=$(printf '%s%s' 'A1b2C3d4' 'E5f6G7h8')
for display_case in \
  "response: api_key: $CHAINED_SECRET" \
  "Response: client_secret: sk-live-$CHAINED_SECRET" \
  "result: db_password: $CHAINED_SECRET" \
  "response.error: api_key: $CHAINED_SECRET" \
  "response/error: api_key: $CHAINED_SECRET"; do
  display_input=$(jq -nc --arg stdout "$display_case" \
    '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
  post_tool_out "$display_input"
  post_out=$(cat "$OUT")
  if printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
     && ! printf '%s' "$post_out" | grep -Fq "$CHAINED_SECRET"; then
    ok "post-tool masks a secret behind a non-status colon label (${display_case%%:*})"
  else
    not_ok "post-tool masks a secret behind a non-status colon label (${display_case%%:*})"
    printf '%s\n' "$post_out" | sed 's/^/  out: /'
  fi
done

# A JWT behind a status label still masks: the status-word skip only silences the
# key-assignment heuristic, and the JWT matcher covers the value independently.
CHAINED_JWT=$(printf '%s.%s.%s' 'eyJhbGciOiJIUzI1NiJ9' 'eyJzdWIiOiJhZ2VudC1ndWFyZCJ9' 'c2lnbmF0dXJlLXZhbHVl')
display_input=$(jq -nc --arg stdout "Error: token: $CHAINED_JWT" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_out=$(cat "$OUT")
if printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
   && ! printf '%s' "$post_out" | grep -Fq "$CHAINED_JWT"; then
  ok "post-tool masks a JWT behind a status colon label"
else
  not_ok "post-tool masks a JWT behind a status colon label"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# Must-not-mask controls for the other status words in the allowlist: the prose
# chain stays untouched regardless of label case.
for display_case in \
  'WARNING: secret: not configured for this environment' \
  'Info: token: expired and must be renewed manually' \
  'fatal: passphrase: prompting is disabled in batch mode' \
  '2026-08-02 10:00:00 ERROR: password: authentication is disabled'; do
  display_input=$(jq -nc --arg stdout "$display_case" \
    '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
  post_tool_out "$display_input"
  post_status=$?
  if [ "$post_status" -eq 0 ] && [ ! -s "$OUT" ]; then
    ok "post-tool leaves a status-word prose chain untouched (${display_case%%:*})"
  else
    not_ok "post-tool leaves a status-word prose chain untouched (${display_case%%:*})"
    sed 's/^/  out: /' "$OUT"
  fi
done

# Pure classification variants are table-driven in unit-status-label.sh.
# Keep five CLI representatives here.
# #156: a status label alone must not buy a pass. The label is identical in
# `error: password: authentication is disabled` (prose, covered above) and in
# `error: password: <credential>`, so the VALUE decides. These values are the
# gitleaks-invisible shape `tests/run.sh` already uses elsewhere, which is
# exactly the gap the allowlist left open: anything gitleaks recognises was
# already masked regardless of the label.
LABEL_SECRET=$(printf '%s%s' 'hunter2-' 'long-value')
display_case="error: password: $LABEL_SECRET"
display_input=$(jq -nc --arg stdout "$display_case" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_out=$(cat "$OUT")
if printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
   && ! printf '%s' "$post_out" | grep -Fq "$LABEL_SECRET"; then
  ok "#156 post-tool masks a gitleaks-invisible secret behind a status label (${display_case%%:*})"
else
  not_ok "#156 post-tool masks a gitleaks-invisible secret behind a status label (${display_case%%:*})"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# #156 must-not-mask companions: the value-side gate decides on SHAPE, so an
# ordinary word, a path, a number and a timestamp after a status label all stay
# visible. Without these the gate could be made to pass by masking everything.
display_case='error: secret: not-found'
display_input=$(jq -nc --arg stdout "$display_case" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_status=$?
if [ "$post_status" -eq 0 ] && [ ! -s "$OUT" ]; then
  ok "#156 post-tool leaves a non-credential value after a status label untouched (${display_case##*: })"
else
  not_ok "#156 post-tool leaves a non-credential value after a status label untouched (${display_case##*: })"
  sed 's/^/  out: /' "$OUT"
fi

# A QUOTED value is the whole message, so the class tests have to ask whether a
# letter and a digit belong to the same token rather than whether both occur
# somewhere in the string. Without that, an ordinary validation message behind a
# status label was rewritten to `"[REDACTED]"`.
display_case='error: password: "must be at least 8 characters"'
display_input=$(jq -nc --arg stdout "$display_case" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_status=$?
if [ "$post_status" -eq 0 ] && [ ! -s "$OUT" ]; then
  ok "#156 post-tool leaves a quoted multi-word message after a status label untouched (${display_case%%:*})"
else
  not_ok "#156 post-tool leaves a quoted multi-word message after a status label untouched (${display_case%%:*})"
  sed 's/^/  out: /' "$OUT"
fi

# The date/clock exclusions must be anchored at BOTH ends. Unanchored, any value
# merely STARTING with an ISO date escaped the gate entirely — a date-prefixed
# credential name is a common rotation convention, so that was a one-line bypass.
DATED_SECRET=$(printf '2026-01-01-sk-live-%s' 'abc123XYZ')
display_input=$(jq -nc --arg stdout "error: api_key: $DATED_SECRET" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_out=$(cat "$OUT")
if printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
   && ! printf '%s' "$post_out" | grep -Fq "$DATED_SECRET"; then
  ok "#156 post-tool masks a date-prefixed credential behind a status label"
else
  not_ok "#156 post-tool masks a date-prefixed credential behind a status label"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

display_case='error: token: 2026-08-30T10:00:00Z'
display_input=$(jq -nc --arg stdout "$display_case" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_status=$?
if [ "$post_status" -eq 0 ] && [ ! -s "$OUT" ]; then
  ok "#156 post-tool leaves a complete date/clock value untouched (${display_case##*: })"
else
  not_ok "#156 post-tool leaves a complete date/clock value untouched (${display_case##*: })"
  sed 's/^/  out: /' "$OUT"
fi

# A value that passes the shape gate is masked GLOBALLY, like one found behind
# any other label — scoping it to the labelled line left a recurrence visible.
# The false positives that scoping would contain are not specific to this path:
# `response: token: v1.2.3` already scrubs every v1.2.3 in the response on main.
recur_input=$(jq -nc --arg stdout "error: password: $LABEL_SECRET
retrying with $LABEL_SECRET" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$recur_input"
post_out=$(cat "$OUT")
if printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
   && ! printf '%s' "$post_out" | grep -Fq "$LABEL_SECRET"; then
  ok "#156 a status-label secret is masked where it recurs later in the output"
else
  not_ok "#156 a status-label secret is masked where it recurs later in the output"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# Truncated output after an opening quote must not buy a pass. There is no
# complete value to classify, so the fragment decides: credential-shaped opens
# multiline capture like any other path, prose still falls through.
display_input=$(jq -nc --arg stdout "error: password: \"$LABEL_SECRET" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_out=$(cat "$OUT")
if printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
   && ! printf '%s' "$post_out" | grep -Fq "$LABEL_SECRET"; then
  ok "#156 an unterminated quoted credential behind a status label still masks"
else
  not_ok "#156 an unterminated quoted credential behind a status label still masks"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# Composed, not literal: the plugin scanner's HARDCODED_SECRET rule reads this
# file and flags a `password: "` sequence regardless of what follows it, so even
# this prose fixture fails the build if written out.
unterminated_prose=$(printf 'error: %s: "authentication is disabled' password)
display_input=$(jq -nc --arg stdout "$unterminated_prose" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_status=$?
if [ "$post_status" -eq 0 ] && [ ! -s "$OUT" ]; then
  ok "#156 an unterminated quoted prose chain behind a status label stays visible"
else
  not_ok "#156 an unterminated quoted prose chain behind a status label stays visible"
  sed 's/^/  out: /' "$OUT"
fi

# Edge padding on a single-line quoted value must not defeat the shape test
# either — the trim was applied to the multiline capture paths first and these
# two direct classification sites were missed, so a padded credential leaked on
# both the display and the block path.
for display_pad in ' %s' '%s ' '  %s  '; do
  # shellcheck disable=SC2059
  padded_secret=$(printf "$display_pad" "$LABEL_SECRET")
  display_input=$(jq -nc --arg stdout "error: password: \"$padded_secret\"" \
    '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
  post_tool_out "$display_input"
  post_out=$(cat "$OUT")
  if printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
     && ! printf '%s' "$post_out" | grep -Fq "$LABEL_SECRET"; then
    ok "#156 a padded quoted status-label credential still masks"
  else
    not_ok "#156 a padded quoted status-label credential still masks"
    printf '%s\n' "$post_out" | sed 's/^/  out: /'
  fi
done

expect_json_status 2 "#156 a padded quoted status-label credential still blocks at the prompt guard" \
  "$(jq -nc --arg prompt "error: password: \" $LABEL_SECRET\"" \
    '{session_id:"t",hook_event_name:"UserPromptSubmit",prompt:$prompt}')" \
  hook-user-prompt

# Padding must not turn prose into a credential either.
display_input=$(jq -nc --arg stdout 'error: password: " authentication is disabled "' \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_status=$?
if [ "$post_status" -eq 0 ] && [ ! -s "$OUT" ]; then
  ok "#156 a padded quoted prose message stays visible"
else
  not_ok "#156 a padded quoted prose message stays visible"
  sed 's/^/  out: /' "$OUT"
fi

# The value may not start on the label's own line. Classifying the fragment
# available there missed this entirely: the fragment is empty, so it failed the
# shape test, the capture never opened, and the continuation line carries no
# assignment key of its own. Classification is deferred to the close instead.
multiline_secret=$(printf 'error: password: "\n%s"' "$LABEL_SECRET")
display_input=$(jq -nc --arg stdout "$multiline_secret" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_out=$(cat "$OUT")
if printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
   && ! printf '%s' "$post_out" | grep -Fq "$LABEL_SECRET"; then
  ok "#156 a status-label credential beginning on the next line still masks"
else
  not_ok "#156 a status-label credential beginning on the next line still masks"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# ...and the same shape carrying prose must still come through untouched, or the
# deferral would just be masking every multiline quoted value.
multiline_prose=$(printf 'error: %s: "\nauthentication is disabled"' password)
display_input=$(jq -nc --arg stdout "$multiline_prose" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_status=$?
if [ "$post_status" -eq 0 ] && [ ! -s "$OUT" ]; then
  ok "#156 a status-label prose chain beginning on the next line stays visible"
else
  not_ok "#156 a status-label prose chain beginning on the next line stays visible"
  sed 's/^/  out: /' "$OUT"
fi

# The captured value keeps the newline that separated the label from it, so the
# global literal is `<newline><secret>` and a BARE recurrence later in the output
# does not match it. The trimmed token is emitted as a second record for that.
multiline_recur=$(printf 'error: password: "\n%s"\nretrying with %s' \
  "$LABEL_SECRET" "$LABEL_SECRET")
display_input=$(jq -nc --arg stdout "$multiline_recur" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_out=$(cat "$OUT")
if printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
   && ! printf '%s' "$post_out" | grep -Fq "$LABEL_SECRET"; then
  ok "#156 a multiline status-label capture also masks the bare recurrence"
else
  not_ok "#156 a multiline status-label capture also masks the bare recurrence"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# The same asymmetry on the SINGLE-line quoted path: a padded value is
# classified on its trimmed copy, so recording only the padded literal left a
# bare recurrence of the same credential visible further down.
for display_pad_spec in ' ' '  ' '\t' '\r'; do
  display_pad=$(printf "$display_pad_spec")
  padded_recur=$(printf 'error: password: "%s%s%s"\nretrying with %s' \
    "$display_pad" "$LABEL_SECRET" "$display_pad" "$LABEL_SECRET")
  display_input=$(jq -nc --arg stdout "$padded_recur" \
    '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
  post_tool_out "$display_input"
  post_out=$(cat "$OUT")
  if printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
     && ! printf '%s' "$post_out" | grep -Fq "$LABEL_SECRET"; then
    ok "#156 a padded single-line credential also masks the bare recurrence"
  else
    not_ok "#156 a padded single-line credential also masks the bare recurrence"
    printf '%s\n' "$post_out" | sed 's/^/  out: /'
  fi
done

# An indented continuation carries leading whitespace into the capture, and the
# whitespace test would reject the credential before the trim could reach it.
# Classification runs on the edge-trimmed capture; internal whitespace still
# marks prose, so the indented prose chain below stays visible.
for display_indent in '  ' '\t'; do
  multiline_indented=$(printf 'error: password: "\n%s%s"' "$display_indent" "$LABEL_SECRET")
  display_input=$(jq -nc --arg stdout "$multiline_indented" \
    '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
  post_tool_out "$display_input"
  post_out=$(cat "$OUT")
  if printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
     && ! printf '%s' "$post_out" | grep -Fq "$LABEL_SECRET"; then
    ok "#156 an indented multiline status-label credential still masks"
  else
    not_ok "#156 an indented multiline status-label credential still masks"
    printf '%s\n' "$post_out" | sed 's/^/  out: /'
  fi
done

multiline_indented_prose=$(printf 'error: %s: "\n  authentication is disabled"' password)
display_input=$(jq -nc --arg stdout "$multiline_indented_prose" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_status=$?
if [ "$post_status" -eq 0 ] && [ ! -s "$OUT" ]; then
  ok "#156 an indented multiline prose chain stays visible"
else
  not_ok "#156 an indented multiline prose chain stays visible"
  sed 's/^/  out: /' "$OUT"
fi

# The capture scans forward for ANY matching quote, so it can close on one that
# belongs to something else — typically the OPENING quote of a credential
# further down. Re-scanning only what was absorbed left that credential on the
# far side of the eaten quote with its key consumed, so nothing masked it, on
# the block path as well as display. The re-scan gets the rest of the line too.
quoteeat_secret=$(printf '%s%s' 'sk-live-A1b2C3d4' 'e5F6g7H8secret')
for quoteeat_shape in \
  'error: %s: "\napi_key: "%s"' \
  'warning: %s: " prose\nexport api_key="%s"' \
  'hint: %s: "\nfiller\nfiller\ntoken = "%s"'; do
  # shellcheck disable=SC2059
  quoteeat_input=$(printf "$quoteeat_shape" password "$quoteeat_secret")
  display_input=$(jq -nc --arg stdout "$quoteeat_input" \
    '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
  post_tool_out "$display_input"
  post_out=$(cat "$OUT")
  if printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
     && ! printf '%s' "$post_out" | grep -Fq "$quoteeat_secret"; then
    ok "#156 a capture closing on a later credential's opening quote still masks it"
  else
    not_ok "#156 a capture closing on a later credential's opening quote still masks it"
    printf '%s\n' "$post_out" | sed 's/^/  out: /'
  fi
done

expect_json_status 2 "#156 the same shape still blocks at the prompt guard" \
  "$(jq -nc --arg prompt "$(printf 'error: %s: "\napi_key: "%s"' password "$quoteeat_secret")" \
    '{session_id:"t",hook_event_name:"UserPromptSubmit",prompt:$prompt}')" \
  hook-user-prompt

# The single-quote spelling behaves the same way.
quoteeat_squote=$(printf "fatal: %s: '\npassword='%s'" secret "$quoteeat_secret")
display_input=$(jq -nc --arg stdout "$quoteeat_squote" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_out=$(cat "$OUT")
if printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
   && ! printf '%s' "$post_out" | grep -Fq "$quoteeat_secret"; then
  ok "#156 the single-quote spelling of the eaten-quote shape still masks"
else
  not_ok "#156 the single-quote spelling of the eaten-quote shape still masks"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# A guarded capture that fails the shape test must not swallow the rest of the
# leaf. The capture absorbs every following line, so discarding it dropped the
# assignments inside — an unterminated quote after a status label made real
# `KEY=value` lines below it stop masking entirely, and stopped the prompt guard
# blocking the same text. What was absorbed is re-scanned as ordinary input.
swallow_secret_a=$(printf '%s%s' 'pr0d-db-' 'passw0rd-2026')
swallow_secret_b=$(printf '%s%s' 'Zk9xQvL2' 'mNpRt4Ys')
swallow_input=$(printf 'error: %s: "connection refused\n# production config\nDB_PASSWORD=%s\nSESSION_SECRET=%s' \
  password "$swallow_secret_a" "$swallow_secret_b")
display_input=$(jq -nc --arg stdout "$swallow_input" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_out=$(cat "$OUT")
if ! printf '%s' "$post_out" | grep -Fq "$swallow_secret_a" \
   && ! printf '%s' "$post_out" | grep -Fq "$swallow_secret_b" \
   && printf '%s' "$post_out" | grep -q 'connection refused'; then
  ok "#156 an unterminated status-label quote does not swallow later assignments"
else
  not_ok "#156 an unterminated status-label quote does not swallow later assignments"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# The same input on the BLOCK path: this was a prompt-guard bypass, not just a
# display leak, so it is pinned on the hook that refuses rather than rewrites.
expect_json_status 2 "#156 an unterminated status-label quote still blocks at the prompt guard" \
  "$(jq -nc --arg prompt "$swallow_input" \
    '{session_id:"t",hook_event_name:"UserPromptSubmit",prompt:$prompt}')" \
  hook-user-prompt

# A single quote is enough to open the capture, and an apostrophe in ordinary
# prose is common, so the same property is pinned for that spelling.
swallow_squote=$(printf "error: %s: 'twas malformed\nDATABASE_PASSWORD=%s here" \
  secret "$LABEL_SECRET")
display_input=$(jq -nc --arg stdout "$swallow_squote" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_out=$(cat "$OUT")
if printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
   && ! printf '%s' "$post_out" | grep -Fq "$LABEL_SECRET"; then
  ok "#156 an apostrophe in status-label prose does not swallow later assignments"
else
  not_ok "#156 an apostrophe in status-label prose does not swallow later assignments"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# A delimiter-separated passphrase is far less prose-like than a bare word, so
# the compound-length fallback accepts `.`/`-`/`_` joins rather than requiring a
# purely alphabetic value.
# Composed at runtime, not written as literals: the plugin scanner's
# "No hardcoded secrets" check reads this file too, and a password-shaped
# literal here fails the build the same way a real one would. Same trick the
# fixtures above use.
PASSPHRASE_HYPHEN=$(printf '%s-%s-%s-%s' correct horse battery staple)
PASSPHRASE_DOT=$(printf '%s.%s.%s.%s' correct horse battery staple)
PASSPHRASE_UNDER=$(printf '%s_%s_%s_%s' correct horse battery staple)
for display_case in \
  "$PASSPHRASE_HYPHEN" \
  "$PASSPHRASE_DOT" \
  "$PASSPHRASE_UNDER"; do
  display_input=$(jq -nc --arg stdout "error: password: $display_case" \
    '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
  post_tool_out "$display_input"
  post_out=$(cat "$OUT")
  if printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
     && ! printf '%s' "$post_out" | grep -Fq "$display_case"; then
    ok "#156 post-tool masks a delimiter-separated passphrase ($display_case)"
  else
    not_ok "#156 post-tool masks a delimiter-separated passphrase ($display_case)"
    printf '%s\n' "$post_out" | sed 's/^/  out: /'
  fi
done

# #178: a KEY=value assignment INSIDE a quoted JSON string leaf — the ordinary
# shape of a tool that returns a serialized log — was skipped entirely. Two
# causes, both needed: the string's own closing quote rode along on the value
# token and looks_like_reference() read it as a nested string, and `:` was not
# accepted as the delimiter before a quoted key, so the JSON form never matched
# at all. gitleaks-detectable content was masked in the same shape throughout,
# which is what pins this to the heuristic path.
JSONLEAF_SECRET=$(printf '%s%s' 'hunter2-' 'long-value')
for display_case in \
  "{\"log\":\"DB_PASSWORD=$JSONLEAF_SECRET\"}" \
  "{\"level\":\"info\",\"log\":\"starting with API_KEY=$JSONLEAF_SECRET\",\"ok\":true}" \
  "prefix \"DB_PASSWORD=$JSONLEAF_SECRET\" suffix" \
  "{\"a\":{\"b\":\"API_KEY=$JSONLEAF_SECRET\"}}" \
  "{\"log\":\"DB_PASSWORD=$JSONLEAF_SECRET,x\"}"; do
  display_input=$(jq -nc --arg stdout "$display_case" \
    '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
  post_tool_out "$display_input"
  post_out=$(cat "$OUT")
  if printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
     && ! printf '%s' "$post_out" | grep -Fq "$JSONLEAF_SECRET"; then
    ok "#178 post-tool masks an assignment inside a quoted JSON string leaf"
  else
    not_ok "#178 post-tool masks an assignment inside a quoted JSON string leaf"
    printf '%s\n' "$post_out" | sed 's/^/  out: /'
  fi
done

# #180: when the assignment itself begins a line inside quotes, the trailing
# quote belongs to the enclosing string rather than to the credential. The old
# duplicate-mapping guard kept that quote attached and the heuristic treated
# the value as a source-code reference, leaking it in full.
quoted_assignment_multiline=$(printf 'line0\n"API_KEY=%s"' "$JSONLEAF_SECRET")
for display_case in \
  "\"API_KEY=$JSONLEAF_SECRET\"" \
  "$quoted_assignment_multiline"; do
  display_input=$(jq -nc --arg stdout "$display_case" \
    '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
  post_tool_out "$display_input"
  post_out=$(cat "$OUT")
  if printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
     && ! printf '%s' "$post_out" | grep -Fq "$JSONLEAF_SECRET"; then
    ok "#180 post-tool masks a quoted assignment that begins a line"
  else
    not_ok "#180 post-tool masks a quoted assignment that begins a line"
    printf '%s\n' "$post_out" | sed 's/^/  out: /'
  fi
done

# Re-scanning inside an outer quoted value is still load-bearing, but it can
# rediscover a short inner assignment after the wider value was already
# recorded. The narrower contextual mapping must not beat that wider literal
# and strand the inner key prefix on display.
quoted_duplicate=$(printf '%s%s' 'PASSWORD=abc) API_TOKEN="' \
  'PASSWORD=abc)" status=ok')
display_input=$(jq -nc --arg stdout "$quoted_duplicate" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_out=$(jq -r '.hookSpecificOutput.updatedToolOutput.stdout // empty' "$OUT" 2>/dev/null)
if [ "$post_out" = 'PASSWORD=[REDACTED]) API_TOKEN="[REDACTED]" status=ok' ]; then
  ok "#180 a duplicate inner mapping does not strand its key prefix"
else
  not_ok "#180 a duplicate inner mapping does not strand its key prefix"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# Coverage is span-specific, not a substring shortcut. A separate short value
# must still get its own contextual mapping even when its text occurs inside a
# previously emitted longer credential.
quoted_distinct_short=$(printf '%s%s' 'API_TOKEN="' \
  'abc-long-value" PASSWORD=abc)')
display_input=$(jq -nc --arg stdout "$quoted_distinct_short" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_out=$(jq -r '.hookSpecificOutput.updatedToolOutput.stdout // empty' "$OUT" 2>/dev/null)
if [ "$post_out" = 'API_TOKEN="[REDACTED]" PASSWORD=[REDACTED])' ]; then
  ok "#180 a separate short credential is not suppressed by substring overlap"
else
  not_ok "#180 a separate short credential is not suppressed by substring overlap"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# The mixed-quote shapes that invalidated the earlier position/span attempts
# still depend on the inner re-scan. Keep representative credential-shaped
# values pinned so closing the line-start leak cannot reopen those leaks. Build
# the fixture at runtime so repository-wide secret scanners do not mistake the
# inert test value for a committed credential.
mixed_quote_secret=$(printf '%s%s' 'Ab3xQ9zP' 'Lm4Kd7')
mixed_quote_case_a="error: api_key\`: \"ab; end password=$mixed_quote_secret\"}]"
mixed_quote_case_b="x \"API_KEY'=\`none'' API_KEY=\`$mixed_quote_secret]"
for display_case in \
  "$mixed_quote_case_a" \
  "$mixed_quote_case_b"; do
  display_input=$(jq -nc --arg stdout "$display_case" \
    '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
  post_tool_out "$display_input"
  post_out=$(cat "$OUT")
  if printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
     && ! printf '%s' "$post_out" | grep -Fq "$mixed_quote_secret"; then
    ok "#180 mixed quotes keep nested credential masking"
  else
    not_ok "#180 mixed quotes keep nested credential masking"
    printf '%s\n' "$post_out" | sed 's/^/  out: /'
  fi
done

# The same shape on the BLOCK path, since a serialized log is exactly what an
# agent pastes back into a prompt.
jsonleaf_prompt="{\"log\":\"DB_PASSWORD=$JSONLEAF_SECRET\"}"
expect_json_status 2 "#178 an assignment inside a quoted JSON string leaf still blocks at the prompt guard" \
  "$(jq -nc --arg prompt "$jsonleaf_prompt" \
    '{session_id:"t",hook_event_name:"UserPromptSubmit",prompt:$prompt}')" \
  hook-user-prompt

quoted_assignment_prompt="\"API_KEY=$JSONLEAF_SECRET\""
expect_json_status 2 "#180 a quoted line-start assignment blocks at the prompt guard" \
  "$(jq -nc --arg prompt "$quoted_assignment_prompt" \
    '{session_id:"t",hook_event_name:"UserPromptSubmit",prompt:$prompt}')" \
  hook-user-prompt

# The colon delimiter added for a serialized string leaf must require the quote
# that opens that leaf. Otherwise valid compact source such as a JavaScript
# labelled statement becomes newly reachable and its reference is mistaken for
# a credential literal. The quoted JSON controls above must remain masked.
label_reference='label:API_KEY=config.apiKey;'
display_input=$(jq -nc --arg stdout "$label_reference" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
label_reference_status=$?
if [ "$label_reference_status" -eq 0 ] && [ ! -s "$OUT" ]; then
  ok "#178 colon widening preserves a compact JavaScript labelled reference"
else
  not_ok "#178 colon widening preserves labelled source (status $label_reference_status)"
  sed 's/^/  out: /' "$OUT"
fi

expect_json_status 0 "#178 prompt guard allows a compact JavaScript labelled reference" \
  "$(jq -nc --arg prompt "$label_reference" \
    '{session_id:"t",hook_event_name:"UserPromptSubmit",prompt:$prompt}')" \
  hook-user-prompt

# The trailing-quote strip must NOT fire on the line-start rescan of a value an
# outer quoted assignment already claimed, or it emits a second, narrower
# mapping that beats the outer one and strands the key prefix on display.
JSONLEAF_SHARED=$(printf '%s%s' 'PASSWORD=' 'abc)')
display_input=$(jq -nc --arg stdout "$JSONLEAF_SHARED API_TOKEN=\"$JSONLEAF_SHARED\" status=ok" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_out=$(cat "$OUT")
if printf '%s' "$post_out" \
  | jq -e '.hookSpecificOutput.updatedToolOutput.stdout
      | contains("API_TOKEN=\"[REDACTED]\"")' >/dev/null 2>&1; then
  ok "#178 the outer quoted assignment still wins over its own rescan"
else
  not_ok "#178 the outer quoted assignment still wins over its own rescan"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# The trailing-quote strip must not walk INTO the redaction sentinel. With a
# quote after it (`password=[REDACTED]"}` — exactly the leaf shape #178 adds)
# the loop took `}`, then the quote, then the `]` that belongs to the marker,
# so already_redacted() stopped matching, `[REDACTED` was re-emitted as a
# secret and a stray `]` appended. It compounded on every pass and made the
# prompt guard BLOCK text agent-guard itself had redacted. The pre-existing
# idempotence assertion only covers the bare form, so it did not catch this.
for jsonleaf_sentinel in \
  '{"log":"password=[REDACTED]"}' \
  '{"a":{"b":"tok=[REDACTED]"}}' \
  '{"log":"api_key=[REDACTED]"} see also [REDACTED] and [REDACTEDX]' \
  'prefix "DB_PASSWORD=[REDACTED]" suffix'; do
  display_input=$(jq -nc --arg stdout "$jsonleaf_sentinel" \
    '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
  post_tool_out "$display_input"
  post_status=$?
  if [ "$post_status" -eq 0 ] && [ ! -s "$OUT" ]; then
    ok "#178 a redaction sentinel inside a quoted leaf stays idempotent"
  else
    not_ok "#178 a redaction sentinel inside a quoted leaf stays idempotent"
    sed 's/^/  out: /' "$OUT"
  fi
done

expect_json_status 0 "#178 the prompt guard does not block its own sentinel in a quoted leaf" \
  "$(jq -nc --arg prompt '{"log":"password=[REDACTED]"}' \
    '{session_id:"t",hook_event_name:"UserPromptSubmit",prompt:$prompt}')" \
  hook-user-prompt

# CRLF output (Windows tools, PowerShell, Docker and CI logs) kept a carriage
# return glued to the value token, and the strip loop stopped on it before it
# could reach the quote or the closers — leaving the exact shape #178 is about
# unmasked. `\r` is edge whitespace here, as it already is in edge_trim(); the
# replacement extent stays the value, so the CR survives in the output.
JSONLEAF_CR_SECRET=$(printf '%s%s' 'hunter2-' 'long-value')
for jsonleaf_cr_spec in \
  '{"log":"API_KEY=%s"}\r' \
  'API_KEY=%s\r' \
  'a\r\n{"log":"API_KEY=%s"}\r\nb'; do
  # shellcheck disable=SC2059
  jsonleaf_cr=$(printf "$jsonleaf_cr_spec" "$JSONLEAF_CR_SECRET")
  display_input=$(jq -nc --arg stdout "$jsonleaf_cr" \
    '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
  post_tool_out "$display_input"
  post_out=$(cat "$OUT")
  if printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
     && ! printf '%s' "$post_out" | grep -Fq "$JSONLEAF_CR_SECRET"; then
    ok "#178 a CRLF quoted leaf still masks"
  else
    not_ok "#178 a CRLF quoted leaf still masks"
    printf '%s\n' "$post_out" | sed 's/^/  out: /'
  fi
done

# `\r` is a leading DELIMITER for the same reason it is edge whitespace on the
# value side. Without it a carriage return before the key hid the assignment
# entirely, on display and at the prompt guard — and a CR before a field is
# what curl and pip progress meters, spinners and classic-Mac line endings all
# produce, so `<meter>\rAPI_KEY=<secret>` leaked in full.
JSONLEAF_CRKEY_SECRET=$(printf '%s%s' 'hunter2-' 'long-value')
crkey_meter=$(printf '  0 12.3M    0 16384    0     0  50000      0\rAPI_KEY=%s\r\n' \
  "$JSONLEAF_CRKEY_SECRET")
for crkey_case in \
  "$(printf 'x\rAPI_KEY=%s' "$JSONLEAF_CRKEY_SECRET")" \
  "$(printf 'x\rpassword: %s' "$JSONLEAF_CRKEY_SECRET")" \
  "$(printf 'x\rerror: password: %s' "$JSONLEAF_CRKEY_SECRET")" \
  "$crkey_meter"; do
  display_input=$(jq -nc --arg stdout "$crkey_case" \
    '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
  post_tool_out "$display_input"
  post_out=$(cat "$OUT")
  if printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
     && ! printf '%s' "$post_out" | grep -Fq "$JSONLEAF_CRKEY_SECRET"; then
    ok "#178 an assignment after a carriage return still masks"
  else
    not_ok "#178 an assignment after a carriage return still masks"
    printf '%s\n' "$post_out" | sed 's/^/  out: /'
  fi
done

expect_json_status 2 "#178 an assignment after a carriage return still blocks at the prompt guard" \
  "$(jq -nc --arg prompt "$crkey_meter" \
    '{session_id:"t",hook_event_name:"UserPromptSubmit",prompt:$prompt}')" \
  hook-user-prompt

# The status guard in scan_line tests the delimiter character imperatively, and
# it has to agree with the regexes: with a carriage return BETWEEN the label and
# the key (`error:\rpassword: <prose>`) the colon assignment now matches at the
# CR, and while that check accepted only space and tab the label went
# unrecognised and the prose chain was masked. Every status word, both ways
# round: prose stays visible, a credential-shaped value still masks.
CRGUARD_SECRET=$(printf '%s%s' 'hunter2-' 'long-value')
for crguard_label in error warning info note debug fatal hint; do
  display_input=$(jq -nc --arg stdout "$(printf '%s:\rpassword: authentication is disabled' "$crguard_label")" \
    '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
  post_tool_out "$display_input"
  post_status=$?
  if [ "$post_status" -eq 0 ] && [ ! -s "$OUT" ]; then
    ok "#156 a status-label prose chain split by a carriage return stays visible"
  else
    not_ok "#156 a status-label prose chain split by a carriage return stays visible"
    sed 's/^/  out: /' "$OUT"
  fi

  display_input=$(jq -nc --arg stdout "$(printf '%s:\rpassword: %s' "$crguard_label" "$CRGUARD_SECRET")" \
    '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
  post_tool_out "$display_input"
  post_out=$(cat "$OUT")
  if printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
     && ! printf '%s' "$post_out" | grep -Fq "$CRGUARD_SECRET"; then
    ok "#156 a credential behind a carriage-return-split status label still masks"
  else
    not_ok "#156 a credential behind a carriage-return-split status label still masks"
    printf '%s\n' "$post_out" | sed 's/^/  out: /'
  fi
done

# The status-label value gate still decides after a carriage return: the prose
# chain the allowlist exists to protect stays visible.
display_input=$(jq -nc --arg stdout "$(printf 'x\rerror: password: authentication is disabled')" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_status=$?
if [ "$post_status" -eq 0 ] && [ ! -s "$OUT" ]; then
  ok "#156 a status-label prose chain after a carriage return stays visible"
else
  not_ok "#156 a status-label prose chain after a carriage return stays visible"
  sed 's/^/  out: /' "$OUT"
fi

# The carriage return is edge whitespace, not part of the value: it must stay
# in the rewritten text, or the extent guarantee #169 pins is broken.
display_input=$(jq -nc --arg stdout "$(printf '{"log":"API_KEY=%s"}\r' "$JSONLEAF_CR_SECRET")" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
if cat "$OUT" \
  | jq -e '.hookSpecificOutput.updatedToolOutput.stdout
      == "{\"log\":\"API_KEY=[REDACTED]\"}\r"' >/dev/null 2>&1; then
  ok "#178 the carriage return survives the CRLF rewrite"
else
  not_ok "#178 the carriage return survives the CRLF rewrite"
  sed 's/^/  out: /' "$OUT"
fi

# Display redaction must not mangle credential-handling SOURCE CODE. A
# credential-shaped key on the left says nothing about the right-hand side: a
# reference (`process.env.API_KEY`, `os.environ["DB_PASSWORD"]`, `config.apiKey`,
# `${API_KEY:?required}`) is not a credential literal, so it must pass through
# untouched instead of becoming a sentinel that also swallowed the closing
# bracket (`[REDACTED]]`, `[REDACTED])`, `[REDACTED]}`). Refs #169.
for display_case in \
  'const apiKey = process.env.API_KEY;' \
  'password = os.environ["DB_PASSWORD"]' \
  'password = os.environ.get("DB_PASSWORD")' \
  'export const API_KEY = config.apiKey;' \
  'secret = ENV.fetch("SESSION_KEY")' \
  'String token = config.getToken();' \
  'API_KEY=${API_KEY:?required}' \
  'API_KEY=${API_KEY:-fallback}' \
  'const k = process.env.API_KEY' \
  'token := os.Getenv("GITHUB_TOKEN")' \
  'if (!process.env.API_KEY) throw new Error("missing")' \
  'make(api_key=DEFAULT_API_KEY)' \
  'def connect(password=DEFAULT_PASSWORD):' \
  'def connect(password=None):' \
  'fn(password=user_password)' \
  'password = cfg.Token' \
  'password = settings.API_KEY' \
  'password = app.config.apiKey'; do
  display_input=$(jq -nc --arg stdout "$display_case" \
    '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
  post_tool_out "$display_input"
  post_status=$?
  if [ "$post_status" -eq 0 ] && [ ! -s "$OUT" ]; then
    ok "post-tool leaves a credential reference untouched ($display_case)"
  else
    not_ok "post-tool leaves a credential reference untouched ($display_case)"
    sed 's/^/  out: /' "$OUT"
  fi
done

run_expect 0 "post-tool keeps type annotations, member references and fixture words in source text" \
  sh "$ROOT/tests/source-text-redaction.sh"

# Must-mask controls for the same gate. Narrowing the value side must not open a
# hole: a bare literal still masks, a literal nested in an argument or subscript
# list still masks (it is now reached on its own instead of by swallowing the
# whole call), `${NAME: value}` without a shell default operator is a map entry
# and still masks, and a `$`-bearing bcrypt-shaped value still masks. A dotted
# value is a reference only in a code-shaped, whitespace-padded `=` assignment
# whose chain has a lowercase head, no digits, and an uppercase character:
# dot-separated passphrases, dotted env/YAML/INI values, and version- or
# token-shaped dotted values all keep masking (review follow-up on #171).
# Those four conditions still admitted a CAPITALIZED passphrase, so where the
# uppercase sits decides as well: every non-leaf segment must be lowercase, and
# past two segments the leaf must be SCREAMING_SNAKE, camelCase, or
# underscore-bearing rather than a plain Capitalized word. `cfg.Token` (the
# Go/C# exported-field access) stays a reference while `my.Secret.phrase` and
# `my.secret.Phrase` mask again. A two-segment `head.Word` stays a documented
# residual: it is the same shape as the field access it mimics.
DOTTED_SECRET=$(printf '%s.%s.%s.%s' correct horse battery staple)
for display_case in \
  "DATABASE_PASSWORD=$DISPLAY_SECRET" \
  "password = wrap(secret_key=$DISPLAY_SECRET)" \
  "config[api_key=$DISPLAY_SECRET]" \
  "x=\${password: $DISPLAY_SECRET}" \
  "PASSWORD=\$2b\$12\$$DISPLAY_SECRET" \
  "API_TOKEN=$DISPLAY_SECRET)" \
  "PASSWORD=$DOTTED_SECRET" \
  "password: $DOTTED_SECRET" \
  "password = $DOTTED_SECRET" \
  'password = My.Secret.Phrase' \
  'password: xxx.yyy.zzz' \
  'api_key=v1.0.secretpart' \
  'API_KEY=config.apiKey' \
  'password = my.Secret.phrase' \
  'password = correct.Horse.battery' \
  'password = my.secret.Phrase' \
  'password = correct.horse.Battery' \
  'token = my.Secret.value.phrase'; do
  display_input=$(jq -nc --arg stdout "$display_case" \
    '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
  post_tool_out "$display_input"
  post_out=$(cat "$OUT")
  if printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
     && ! printf '%s' "$post_out" | grep -Fq "$DISPLAY_SECRET"; then
    ok "post-tool still masks a credential literal ($display_case)"
  else
    not_ok "post-tool still masks a credential literal ($display_case)"
    printf '%s\n' "$post_out" | sed 's/^/  out: /'
  fi
done

# #169: a nested tool response keeps its JSON shape and every non-detected field
# byte-identical; only the detected leaf changes, and the reference expression
# sharing that leaf survives.
nested_input=$(jq -nc --arg secret "$DISPLAY_SECRET" \
  '{tool_name:"mcp__fixture__tool",tool_input:{query:"x"},
    tool_response:{content:[{type:"text",
      text:("const apiKey = process.env.API_KEY;\ndb_password=" + $secret)}],
      isError:false,
      meta:{requestId:"req-1",durationMs:12,tags:["a","b"]}}}')
post_tool_out "$nested_input"
post_out=$(cat "$OUT")
nested_expected=$(printf 'const apiKey = process.env.API_KEY;\ndb_password=[%s]' 'REDACTED')
if printf '%s' "$post_out" | jq -e --arg expected "$nested_expected" \
     '.hookSpecificOutput.updatedToolOutput
      == {content:[{type:"text",text:$expected}],
          isError:false,
          meta:{requestId:"req-1",durationMs:12,tags:["a","b"]}}' >/dev/null 2>&1; then
  ok "post-tool preserves nested response shape and masks only the detected leaf"
else
  not_ok "post-tool preserves nested response shape and masks only the detected leaf"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# The same boundary on the Codex contract: a reference expression produces no
# block at all, a nested literal produces a block whose additionalContext is
# sanitized.
codex_ref_input=$(jq -nc \
  --arg stdout 'password = os.environ["DB_PASSWORD"]' \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
printf '%s' "$codex_ref_input" \
  | (cd "$TMP_ROOT" && AGENT_GUARD_HOOK_HOST=codex "$AG_CLI" hook-post-tool) \
    >"$OUT" 2>"$ERR"
codex_ref_status=$?
if [ "$codex_ref_status" -eq 0 ] && [ ! -s "$OUT" ]; then
  ok "Codex post-tool leaves a credential reference untouched"
else
  not_ok "Codex post-tool leaves a credential reference untouched (status $codex_ref_status)"
  sed 's/^/  out: /' "$OUT"
fi

codex_nested_input=$(jq -nc --arg secret "$DISPLAY_SECRET" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:("password = wrap(secret_key=" + $secret + ")"),stderr:"",interrupted:false,isImage:false}}')
printf '%s' "$codex_nested_input" \
  | (cd "$TMP_ROOT" && AGENT_GUARD_HOOK_HOST=codex "$AG_CLI" hook-post-tool) \
    >"$OUT" 2>"$ERR"
codex_nested_status=$?
codex_nested_out=$(cat "$OUT")
if [ "$codex_nested_status" -eq 0 ] \
   && printf '%s' "$codex_nested_out" \
     | jq -e '.decision == "block" and (.hookSpecificOutput.additionalContext | contains("[REDACTED]"))' >/dev/null 2>&1 \
   && ! printf '%s' "$codex_nested_out" | grep -Fq "$DISPLAY_SECRET"; then
  ok "Codex post-tool still masks a literal nested in an argument list"
else
  not_ok "Codex post-tool still masks a literal nested in an argument list (status $codex_nested_status)"
  printf '%s\n' "$codex_nested_out" | sed 's/^/  out: /'
fi

# The comma branch keeps winning the leftmost match, so a status-prefixed log
# line with a real comma-delimited assignment still masks.
COMMA_SECRET=$(printf '%s%s' 'hunter2-' 'comma-value')
display_input=$(jq -nc --arg stdout "ERROR: connect failed, password: $COMMA_SECRET" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_out=$(cat "$OUT")
if printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
   && printf '%s' "$post_out" | grep -q 'connect failed' \
   && ! printf '%s' "$post_out" | grep -Fq "$COMMA_SECRET"; then
  ok "post-tool masks a comma-delimited assignment after a status label"
else
  not_ok "post-tool masks a comma-delimited assignment after a status label"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# Preserve the YAML sequence mapping coverage added on main while resolving the
# PR branch: the leading dash is structural punctuation, not a prose label.
display_input=$(jq -nc --arg stdout "- password: $DISPLAY_SECRET" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_out=$(cat "$OUT")
if printf '%s' "$post_out" \
  | jq -e '.hookSpecificOutput.updatedToolOutput.stdout == "- password: [REDACTED]"' >/dev/null 2>&1; then
  ok "post-tool keeps YAML sequence mapping redaction covered"
else
  not_ok "post-tool masks a secret value in a YAML sequence mapping"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# Suffix-qualified real credential keys must still mask: requiring the secret
# term to be terminal dropped AWS_*_KEY_ID / *_VALUE / *_HASH names entirely.
for display_case in \
  'AWS_SECRET_ACCESS_KEY_ID=wJalrX-fake-example-key-id' \
  'API_KEY_VALUE=supersecret-value-9876' \
  'DB_PASSWORD_HASH=deadbeefdeadbeefcafe' \
  'PRIVATE_KEY_PEM=fake-pem-body-1234' \
  'CLIENT_SECRET_CERT=fake-cert-body-5678' \
  'SERVICE_ACCOUNT_CREDENTIAL_JSON=fake-json-blob-9876'; do
  display_key=${display_case%%=*}
  display_val=${display_case#*=}
  display_input=$(jq -nc --arg stdout "$display_case" \
    '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
  post_tool_out "$display_input"
  post_out=$(cat "$OUT")
  if printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
     && ! printf '%s' "$post_out" | grep -Fq "$display_val"; then
    ok "post-tool masks suffix-qualified credential key $display_key"
  else
    not_ok "post-tool masks suffix-qualified credential key $display_key"
    printf '%s\n' "$post_out" | sed 's/^/  out: /'
  fi
done

# A colon assignment after plain whitespace (a timestamped log line) is a real
# leak, not prose: only the value token is masked, the timestamp survives.
display_input=$(jq -nc --arg stdout '2026-07-26 10:00:00 password: hunter2-timestamped-value' \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:$stdout,stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$display_input"
post_out=$(cat "$OUT")
if printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
   && printf '%s' "$post_out" | grep -q '2026-07-26 10:00:00' \
   && ! printf '%s' "$post_out" | grep -q 'hunter2-timestamped-value'; then
  ok "post-tool masks a whitespace-prefixed colon assignment in a log line"
else
  not_ok "post-tool masks a whitespace-prefixed colon assignment in a log line"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# Control: a word merely containing a secret term with a non-qualifier tail
# (tokenizer) is not an assignment key.
post_tool_out '{"tool_name":"Bash","tool_input":{"command":"x"},"tool_response":{"stdout":"tokenizer=whitespace-mode\n","stderr":"","interrupted":false,"isImage":false}}'
post_status=$?
if [ "$post_status" -eq 0 ] && [ ! -s "$OUT" ]; then
  ok "post-tool does not mask non-credential words that merely contain a secret term"
else
  not_ok "post-tool leaves tokenizer=... untouched"
  sed 's/^/  out: /' "$OUT"
fi

post_tool_out '{"tool_name":"Read","tool_input":{"file_path":"memo.txt"},"tool_response":"API_KEY=supersecretvalue123\n"}'
post_out=$(cat "$OUT")
if printf '%s' "$post_out" | jq -e '.hookSpecificOutput.updatedToolOutput | type == "string"' >/dev/null 2>&1 \
   && ! printf '%s' "$post_out" | grep -q 'supersecretvalue123'; then
  ok "post-tool masks secrets in Read string output (shape stays string)"
else
  not_ok "post-tool masks secrets in Read string output"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

post_tool_out '{"tool_name":"Bash","tool_input":{"command":"echo hi"},"tool_response":{"stdout":"hello world\n","stderr":"","interrupted":false,"isImage":false}}'
post_status=$?
post_out=$(cat "$OUT")
if [ "$post_status" -eq 0 ] && [ -z "$post_out" ]; then
  ok "post-tool leaves clean output untouched (no rewrite emitted)"
else
  not_ok "post-tool leaves clean output untouched (status $post_status)"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

printf '%s' '{"tool_name":"Read","tool_input":{"file_path":"memo.txt"},"tool_response":"API_KEY=supersecretvalue123\n"}' \
  | (cd "$TMP_ROOT" && AGENT_GUARD_OUTPUT_REDACT=off "$AG_CLI" hook-post-tool) \
  >"$OUT" 2>"$ERR"
post_status=$?
if [ "$post_status" -eq 0 ] && [ ! -s "$OUT" ]; then
  ok "post-tool redaction disabled via AGENT_GUARD_OUTPUT_REDACT=off"
else
  not_ok "post-tool redaction disabled via AGENT_GUARD_OUTPUT_REDACT=off (status $post_status)"
  sed 's/^/  out: /' "$OUT"
fi

# Overlapping secrets: when one detected value is a prefix of another, redaction
# must scrub both. Lexicographic order would replace the prefix first and strand
# the longer secret's suffix (UNIQUESUFFIX) — longest-first ordering prevents it.
post_tool_out '{"tool_name":"Bash","tool_input":{"command":"x"},"tool_response":{"stdout":"AWS_SECRET=abcdwxyzcommonpart\nAWS_SECRET_KEY=abcdwxyzcommonpartUNIQUESUFFIX\n","stderr":"","interrupted":false,"isImage":false}}'
post_out=$(cat "$OUT")
if printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
   && ! printf '%s' "$post_out" | grep -q 'abcdwxyzcommonpart' \
   && ! printf '%s' "$post_out" | grep -q 'UNIQUESUFFIX'; then
  ok "post-tool redacts overlapping secrets without leaking the longer suffix"
else
  not_ok "post-tool redacts overlapping secrets without leaking the longer suffix"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# Bound adversarial high-cardinality output below the 20-second PostToolUse
# manifest timeout. Per-literal tree walks are quadratic here; once the work cap
# is exceeded, every nonempty string leaf is conservatively masked in one walk.
high_cardinality_input=$(jq -nc '
  [range(0; 2500) | "PASSWORD=value-unique-\(.)-abcdefgh"] as $stdout
  | {tool_name:"Bash",tool_input:{command:"x"},tool_response:
      {stdout:$stdout,stderr:"",interrupted:false,isImage:false}}
')
high_cardinality_started=$(date +%s)
post_tool_out "$high_cardinality_input"
high_cardinality_status=$?
high_cardinality_elapsed=$(($(date +%s) - high_cardinality_started))
post_out=$(cat "$OUT")
if [ "$high_cardinality_status" -eq 0 ] \
   && [ "$high_cardinality_elapsed" -lt 15 ] \
   && printf '%s' "$post_out" \
        | jq -e '
            .hookSpecificOutput.updatedToolOutput as $out
            | ($out.stdout | length) == 2500
            and ($out.stdout | all(. == "[REDACTED]"))
            and $out.stderr == ""
            and $out.interrupted == false
            and $out.isImage == false
          ' >/dev/null 2>&1 \
   && ! printf '%s' "$post_out" | grep -q 'value-unique-'; then
  ok "post-tool bounds high-cardinality redaction below the hook timeout"
else
  not_ok "post-tool fail-closes high-cardinality output in bounded time (${high_cardinality_elapsed}s)"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# Empty leaves still incur per-spec traversal unless they are counted in the
# work estimate and skipped in the precise path. This sparse shape previously
# stayed below a character-only cap and exhausted the same 20-second timeout.
sparse_cardinality_input=$(jq -nc '
  ([range(0; 256) | "PASSWORD=value-sparse-\(.)-abcdefgh"]
   + [range(0; 50000) | ""]) as $stdout
  | {tool_name:"Bash",tool_input:{command:"x"},tool_response:
      {stdout:$stdout,stderr:"",interrupted:false,isImage:false}}
')
sparse_cardinality_started=$(date +%s)
post_tool_out "$sparse_cardinality_input"
sparse_cardinality_status=$?
sparse_cardinality_elapsed=$(($(date +%s) - sparse_cardinality_started))
post_out=$(cat "$OUT")
if [ "$sparse_cardinality_status" -eq 0 ] \
   && [ "$sparse_cardinality_elapsed" -lt 15 ] \
   && printf '%s' "$post_out" \
        | jq -e '
            .hookSpecificOutput.updatedToolOutput as $out
            | ($out.stdout | length) == 50256
            and ($out.stdout[0:256] | all(. == "[REDACTED]"))
            and ($out.stdout[256:] | all(. == ""))
            and $out.stderr == ""
          ' >/dev/null 2>&1 \
   && ! printf '%s' "$post_out" | grep -q 'value-sparse-'; then
  ok "post-tool counts empty-leaf traversal in the redaction work cap"
else
  not_ok "post-tool bounds sparse high-cardinality output (${sparse_cardinality_elapsed}s)"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# Detection itself must also stay below the hook deadline for very large
# assignment dumps. A streaming preflight confirms the secret-bearing shape
# before skipping unique-literal collection and masking nonempty leaves once.
large_detection_input=$(jq -nc '
  [range(0; 30000) | "PASSWORD=value-detection-\(.)-abcdefgh"] as $stdout
  | {tool_name:"Read",tool_input:{file_path:"dump.json"},
     tool_response:$stdout}
')
large_detection_started=$(date +%s)
post_tool_out "$large_detection_input"
large_detection_status=$?
large_detection_elapsed=$(($(date +%s) - large_detection_started))
post_out=$(cat "$OUT")
if [ "$large_detection_status" -eq 0 ] \
   && [ "$large_detection_elapsed" -lt 15 ] \
   && printf '%s' "$post_out" \
        | jq -e '
            .hookSpecificOutput.updatedToolOutput as $out
            | ($out | length) == 30000
            and ($out | all(. == "[REDACTED]"))
          ' >/dev/null 2>&1 \
   && ! printf '%s' "$post_out" | grep -q 'value-detection-'; then
  ok "post-tool bounds large high-cardinality secret detection"
else
  not_ok "post-tool bounds large secret detection (${large_detection_elapsed}s)"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# Assignment-shaped output has a dedicated streaming preflight, but every
# detector source must be bounded before its records are aggregated. Unique
# Bearer tokens exercise the non-assignment path and would otherwise build a
# secrets argv beyond Linux's per-argument limit before the whole-leaf fallback.
large_bearer_input=$(jq -nc '
  [range(0; 10000)
   | "Authorization: Bearer token-unique-\(.)-abcdefgh"] as $stdout
  | {tool_name:"Read",tool_input:{file_path:"bearer-dump.txt"},
     tool_response:$stdout}
')
large_bearer_started=$(date +%s)
post_tool_out "$large_bearer_input"
large_bearer_status=$?
large_bearer_elapsed=$(($(date +%s) - large_bearer_started))
post_out=$(cat "$OUT")
if [ "$large_bearer_status" -eq 0 ] \
   && [ "$large_bearer_elapsed" -lt 15 ] \
   && printf '%s' "$post_out" \
        | jq -e '
            .hookSpecificOutput.updatedToolOutput as $out
            | ($out | length) == 10000
            and ($out | all(. == "[REDACTED]"))
          ' >/dev/null 2>&1 \
   && ! printf '%s' "$post_out" | grep -q 'token-unique-'; then
  ok "post-tool bounds non-assignment secret aggregation"
else
  not_ok "post-tool bounds non-assignment secret aggregation (${large_bearer_elapsed}s)"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

large_clean_input=$(jq -nc '
  {tool_name:"Read",tool_input:{file_path:"clean.txt"},
   tool_response:("a" * 300000)}
')
large_clean_started=$(date +%s)
post_tool_out "$large_clean_input"
large_clean_status=$?
large_clean_elapsed=$(($(date +%s) - large_clean_started))
if [ "$large_clean_status" -eq 0 ] \
   && [ "$large_clean_elapsed" -lt 15 ] \
   && [ ! -s "$OUT" ]; then
  ok "post-tool leaves large clean output unchanged"
else
  not_ok "post-tool preserves large clean output (${large_clean_elapsed}s)"
  sed 's/^/  out: /' "$OUT"
fi

# Image and PDF payloads are exempt from the size cap and the rewrite: a text
# scanner cannot read pixels, and a screenshot alone crosses the cap.
oversize_image_input=$(jq -nc '
  {tool_name:"Read",tool_input:{file_path:"logo.png"},
   tool_response:{type:"image",
                  file:{base64:("A" * 400000),type:"image/png",
                        originalSize:400000}}}
')
post_tool_out "$oversize_image_input"
oversize_image_status=$?
if [ "$oversize_image_status" -eq 0 ] && [ ! -s "$OUT" ]; then
  ok "post-tool passes an over-cap Read image block through untouched"
else
  not_ok "post-tool passes an over-cap Read image block through untouched"
  cut -c1-200 "$OUT" | sed 's/^/  out: /'
fi

oversize_block_input=$(jq -nc '
  {tool_name:"mcp__example__screenshot",tool_input:{},
   tool_response:[{type:"text",text:"captured"},
                  {type:"image",
                   source:{type:"base64",media_type:"image/png",
                           data:("A" * 400000)}}]}
')
post_tool_out "$oversize_block_input"
oversize_block_status=$?
if [ "$oversize_block_status" -eq 0 ] && [ ! -s "$OUT" ]; then
  ok "post-tool passes an over-cap MCP image block through untouched"
else
  not_ok "post-tool passes an over-cap MCP image block through untouched"
  cut -c1-200 "$OUT" | sed 's/^/  out: /'
fi

oversize_pdf_input=$(jq -nc '
  {tool_name:"mcp__example__export",tool_input:{},
   tool_response:[{type:"document",
                   source:{type:"base64",media_type:"application/pdf",
                           data:("A" * 400000)}}]}
')
post_tool_out "$oversize_pdf_input"
oversize_pdf_status=$?
if [ "$oversize_pdf_status" -eq 0 ] && [ ! -s "$OUT" ]; then
  ok "post-tool passes an over-cap PDF document block through untouched"
else
  not_ok "post-tool passes an over-cap PDF document block through untouched"
  cut -c1-200 "$OUT" | sed 's/^/  out: /'
fi

# MCP's own image block carries the payload at the top level as `data` and
# spells the media type `mimeType`.
oversize_mcp_native_input=$(jq -nc '
  {tool_name:"mcp__example__screenshot",tool_input:{},
   tool_response:[{type:"text",text:"captured"},
                  {type:"image",data:("A" * 400000),mimeType:"image/png"}]}
')
post_tool_out "$oversize_mcp_native_input"
oversize_mcp_native_status=$?
if [ "$oversize_mcp_native_status" -eq 0 ] && [ ! -s "$OUT" ]; then
  ok "post-tool passes an over-cap MCP-native image block through untouched"
else
  not_ok "post-tool passes an over-cap MCP-native image block through untouched"
  cut -c1-200 "$OUT" | sed 's/^/  out: /'
fi

# Claude Code's Read tags a PDF `{"type":"pdf","file":{...}}` with no media
# type anywhere.
oversize_read_pdf_input=$(jq -nc '
  {tool_name:"Read",tool_input:{file_path:"spec.pdf"},
   tool_response:{type:"pdf",
                  file:{filePath:"spec.pdf",base64:("A" * 400000),
                        originalSize:300000}}}
')
post_tool_out "$oversize_read_pdf_input"
oversize_read_pdf_status=$?
if [ "$oversize_read_pdf_status" -eq 0 ] && [ ! -s "$OUT" ]; then
  ok "post-tool passes an over-cap Read PDF block through untouched"
else
  not_ok "post-tool passes an over-cap Read PDF block through untouched"
  cut -c1-200 "$OUT" | sed 's/^/  out: /'
fi

# Only the payload is exempt: a text sibling is scanned at its own size.
mixed_block_input=$(jq -nc '
  {tool_name:"mcp__example__screenshot",tool_input:{},
   tool_response:[{type:"text",text:"token AGENT_GUARD_TEST_SECRET here"},
                  {type:"image",
                   source:{type:"base64",media_type:"image/png",
                           data:("A" * 400000)}}]}
')
post_tool_out "$mixed_block_input"
mixed_block_status=$?
post_out=$(cat "$OUT")
if [ "$mixed_block_status" -eq 0 ] \
   && ! printf '%s' "$post_out" | grep -q 'AGENT_GUARD_TEST_SECRET' \
   && printf '%s' "$post_out" \
        | jq -e '
            .hookSpecificOutput.updatedToolOutput as $out
            | $out[0].type == "text"
            and ($out[0].text | contains("[REDACTED]"))
            and $out[1].type == "image"
            and $out[1].source.type == "base64"
            and $out[1].source.media_type == "image/png"
            and $out[1].source.data == ("A" * 400000)
          ' >/dev/null 2>&1; then
  ok "post-tool masks the text sibling and restores the image payload intact"
else
  not_ok "post-tool masks the text sibling and restores the image payload intact"
  printf '%s\n' "$post_out" | cut -c1-200 | sed 's/^/  out: /'
fi

# The payload is opaque by design: the host forwards it as bytes of the
# declared media type, never as text the model reads.
payload_secret_input=$(jq -nc '
  {tool_name:"mcp__example__screenshot",tool_input:{},
   tool_response:[{type:"image",
                   source:{type:"base64",media_type:"image/png",
                           data:"token AGENT_GUARD_TEST_SECRET here"}}]}
')
post_tool_out "$payload_secret_input"
payload_secret_status=$?
if [ "$payload_secret_status" -eq 0 ] && [ ! -s "$OUT" ]; then
  ok "post-tool does not inspect the payload of a binary content block"
else
  not_ok "post-tool does not inspect the payload of a binary content block"
  cut -c1-200 "$OUT" | sed 's/^/  out: /'
fi

# base64 of a text media type (text/plain, SVG) is still text and takes the
# fail-closed path over the cap. Anthropic content blocks are a discriminated
# union, so `type`, `source.type` and `media_type` must survive that rewrite:
# a block tagged `[REDACTED]` is rejected by every later request, permanently,
# because the host persists it in the session transcript.
oversize_text_document_input=$(jq -nc '
  {tool_name:"mcp__example__export",tool_input:{},
   tool_response:[{type:"text",text:"exported"},
                  {type:"document",
                   source:{type:"base64",media_type:"text/plain",
                           data:("A" * 400000)}}]}
')
post_tool_out "$oversize_text_document_input"
oversize_text_document_status=$?
post_out=$(cat "$OUT")
if [ "$oversize_text_document_status" -eq 0 ] \
   && printf '%s' "$post_out" \
        | jq -e '
            .hookSpecificOutput.updatedToolOutput as $out
            | ($out | type) == "array"
            and $out[0].type == "text"
            and $out[0].text == "[REDACTED]"
            and $out[1].type == "document"
            and $out[1].source.type == "base64"
            and $out[1].source.media_type == "text/plain"
            and $out[1].source.data == "[REDACTED]"
          ' >/dev/null 2>&1; then
  ok "post-tool keeps content-block discriminators in the over-cap whole-leaf mask"
else
  not_ok "post-tool keeps content-block discriminators in the over-cap whole-leaf mask"
  printf '%s\n' "$post_out" | cut -c1-200 | sed 's/^/  out: /'
fi

oversize_svg_input=$(jq -nc '
  {tool_name:"Read",tool_input:{file_path:"logo.svg"},
   tool_response:{type:"image",
                  file:{base64:("A" * 400000),type:"image/svg+xml",
                        originalSize:400000}}}
')
post_tool_out "$oversize_svg_input"
oversize_svg_status=$?
post_out=$(cat "$OUT")
if [ "$oversize_svg_status" -eq 0 ] \
   && printf '%s' "$post_out" \
        | jq -e '
            .hookSpecificOutput.updatedToolOutput as $out
            | $out.type == "image"
            and $out.file.type == "[REDACTED]"
            and $out.file.base64 == "[REDACTED]"
          ' >/dev/null 2>&1; then
  ok "post-tool still masks an over-cap image block of a text media type"
else
  not_ok "post-tool still masks an over-cap image block of a text media type"
  printf '%s\n' "$post_out" | cut -c1-200 | sed 's/^/  out: /'
fi

# The exemption is an allowlist of VALUES, not of key names. A `type` holding
# anything other than a known protocol token is still masked, so a secret
# parked under that key cannot ride the shape exemption out to the model.
oversize_foreign_type_input=$(jq -nc '
  {tool_name:"Read",tool_input:{file_path:"dump.json"},
   tool_response:{type:"not-a-protocol-token",
                  media_type:"application/x-made-up",
                  payload:("A" * 400000)}}
')
post_tool_out "$oversize_foreign_type_input"
oversize_foreign_type_status=$?
post_out=$(cat "$OUT")
if [ "$oversize_foreign_type_status" -eq 0 ] \
   && printf '%s' "$post_out" \
        | jq -e '
            .hookSpecificOutput.updatedToolOutput as $out
            | $out.type == "[REDACTED]"
            and $out.media_type == "[REDACTED]"
            and $out.payload == "[REDACTED]"
          ' >/dev/null 2>&1; then
  ok "post-tool masks a non-protocol type value in the whole-leaf path"
else
  not_ok "post-tool masks a non-protocol type value in the whole-leaf path"
  printf '%s\n' "$post_out" | cut -c1-200 | sed 's/^/  out: /'
fi

# Gitleaks work must be bounded before it scans or writes a high-cardinality
# report. The stub records stdin-mode invocation and can emit a report above the
# 64 KiB cap without using assignment, JWT, or Bearer-shaped fixture content.
BOUNDED_GL_DIR="$TMP_ROOT/bounded-gitleaks"
BOUNDED_GL="$BOUNDED_GL_DIR/gitleaks"
BOUNDED_GL_MARKER="$TMP_ROOT/bounded-gitleaks.stdin"
mkdir -p "$BOUNDED_GL_DIR"
{
  printf '%s\n' '#!/bin/sh'
  printf '%s\n' 'mode=${1:-}'
  printf '%s\n' 'case "$mode" in'
  printf '%s\n' '  version) printf "%s\n" "8.30.1-bounded-test"; exit 0 ;;'
  printf '%s\n' '  stdin)'
  printf '%s\n' '    shift; report='
  printf '%s\n' '    while [ "$#" -gt 0 ]; do'
  printf '%s\n' '      case "$1" in'
  printf '%s\n' '        --report-path) shift; report=${1:-} ;;'
  printf '%s\n' '        --report-path=*) report=${1#--report-path=} ;;'
  printf '%s\n' '      esac'
  printf '%s\n' '      shift'
  printf '%s\n' '    done'
  printf '%s\n' '    cat >/dev/null'
  printf '%s\n' '    : >"${AGENT_GUARD_TEST_GITLEAKS_MARKER:?}"'
  printf '%s\n' '    if [ "${AGENT_GUARD_TEST_GITLEAKS_MODE:-empty}" = huge-report ]; then'
  printf '%s\n' '      awk '\''BEGIN {'
  printf '%s\n' '        printf "["'
  printf '%s\n' '        for (i = 0; i < 5000; i++) {'
  printf '%s\n' '          if (i) printf ","'
  printf '%s\n' '          printf "{\"Secret\":\"opaque-%06d-abcdefgh\"}", i'
  printf '%s\n' '        }'
  printf '%s\n' '        print "]"'
  printf '%s\n' '      }'\'' >"$report"'
  printf '%s\n' '    else'
  printf '%s\n' '      printf "%s\n" "[]" >"$report"'
  printf '%s\n' '    fi'
  printf '%s\n' '    exit 0'
  printf '%s\n' '    ;;'
  printf '%s\n' 'esac'
  printf '%s\n' 'exit 2'
} >"$BOUNDED_GL"
chmod +x "$BOUNDED_GL"

rm -f "$BOUNDED_GL_MARKER"
large_gitleaks_input=$(jq -nc '
  {tool_name:"Read",tool_input:{file_path:"opaque-dump.txt"},
   tool_response:("opaque-material-" + ("a" * 340000))}
')
large_gitleaks_started=$(date +%s)
printf '%s' "$large_gitleaks_input" \
  | (cd "$TMP_ROOT" \
      && AGENT_GUARD_GITLEAKS_BIN="$BOUNDED_GL" \
         AGENT_GUARD_TEST_GITLEAKS_MARKER="$BOUNDED_GL_MARKER" \
         "$AG_CLI" hook-post-tool) >"$OUT" 2>"$ERR"
large_gitleaks_status=$?
large_gitleaks_elapsed=$(($(date +%s) - large_gitleaks_started))
post_out=$(cat "$OUT")
if [ "$large_gitleaks_status" -eq 0 ] \
   && [ "$large_gitleaks_elapsed" -lt 15 ] \
   && [ ! -e "$BOUNDED_GL_MARKER" ] \
   && printf '%s' "$post_out" \
        | jq -e '.hookSpecificOutput.updatedToolOutput == "[REDACTED]"' \
          >/dev/null 2>&1; then
  ok "post-tool bounds oversized output before invoking gitleaks"
else
  not_ok "post-tool lets oversized output reach gitleaks (${large_gitleaks_elapsed}s)"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

rm -f "$BOUNDED_GL_MARKER"
small_gitleaks_input=$(jq -nc '
  {tool_name:"Read",tool_input:{file_path:"opaque-small.txt"},
   tool_response:"opaque material with no heuristic token shape"}
')
printf '%s' "$small_gitleaks_input" \
  | (cd "$TMP_ROOT" \
      && AGENT_GUARD_GITLEAKS_BIN="$BOUNDED_GL" \
         AGENT_GUARD_TEST_GITLEAKS_MARKER="$BOUNDED_GL_MARKER" \
         AGENT_GUARD_TEST_GITLEAKS_MODE=huge-report \
         "$AG_CLI" hook-post-tool) >"$OUT" 2>"$ERR"
small_gitleaks_status=$?
post_out=$(cat "$OUT")
if [ "$small_gitleaks_status" -eq 0 ] \
   && [ -e "$BOUNDED_GL_MARKER" ] \
   && printf '%s' "$post_out" \
        | jq -e '.hookSpecificOutput.updatedToolOutput == "[REDACTED]"' \
          >/dev/null 2>&1; then
  ok "post-tool fails closed when the gitleaks report exceeds its cap"
else
  not_ok "post-tool trusts an oversized or truncated gitleaks report"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# A newline-heavy leaf previously missed the escape-free single-record fast
# path and repeatedly copied the accumulated leaf before its final boundary.
# The shared cap must fire before that probe, including when the credential is
# only at the very end of the response.
newline_heavy_input=$(jq -nc '
  {tool_name:"Read",tool_input:{file_path:"newline-dump.txt"},
   tool_response:(([range(0; 50000) | "clean"] +
                   ["PASSWORD=abcdefghijklmnop"]) | join("\n"))}
')
newline_heavy_started=$(date +%s)
post_tool_out "$newline_heavy_input"
newline_heavy_status=$?
newline_heavy_elapsed=$(($(date +%s) - newline_heavy_started))
post_out=$(cat "$OUT")
if [ "$newline_heavy_status" -eq 0 ] \
   && [ "$newline_heavy_elapsed" -lt 15 ] \
   && printf '%s' "$post_out" \
        | jq -e '.hookSpecificOutput.updatedToolOutput == "[REDACTED]"' \
          >/dev/null 2>&1 \
   && ! printf '%s' "$post_out" | grep -q 'abcdefghijklmnop'; then
  ok "post-tool preflights newline-heavy leaves before assignment probing"
else
  not_ok "post-tool scans newline-heavy over-cap leaves quadratically (${newline_heavy_elapsed}s)"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# If the primary shape-preserving jq transform fails, the portable lexer must
# still emit one replacement with the native tool-response shape. PostToolUse
# exit status cannot retract the result Claude already produced.
FAIL_WHOLE_JQ_DIR="$TMP_ROOT/fail-whole-jq"
FAIL_WHOLE_JQ="$FAIL_WHOLE_JQ_DIR/jq"
mkdir -p "$FAIL_WHOLE_JQ_DIR"
{
  printf '%s\n' '#!/bin/sh'
  printf '%s\n' 'case "$*" in'
  printf '%s\n' '  *".tool_response // empty"*)'
  printf '%s\n' '    if [ -n "${AGENT_GUARD_TEST_RESPONSE_FILE:-}" ]; then cat "$AGENT_GUARD_TEST_RESPONSE_FILE"; exit 0; fi'
  printf '%s\n' '    ;;'
  printf '%s\n' 'esac'
  printf '%s\n' 'if [ "${AGENT_GUARD_TEST_PARTIAL_ENVELOPE:-0}" = 1 ]; then'
  printf '%s\n' '  case "$*" in *"additionalContext:"*) printf "{\"partial\":"; exit 2 ;; esac'
  printf '%s\n' 'fi'
  printf '%s\n' 'if [ "${AGENT_GUARD_TEST_FAIL_RESTORE:-0}" = 1 ]; then'
  printf '%s\n' '  case "$*" in *'\''.[0] as $orig'\''*) printf "{\"partial\":"; exit 2 ;; esac'
  printf '%s\n' 'fi'
  printf '%s\n' 'case "$*" in *'\''(index("\u0000") != null)'\''*) exit 2 ;; esac'
  printf '%s\n' 'case " $* " in'
  printf '%s\n' '  *"length > 0"*)'
  printf '%s\n' '    if [ "${AGENT_GUARD_TEST_PARTIAL_PRIMARY:-0}" = 1 ]; then printf "{\"partial\":"; fi'
  printf '%s\n' '    exit 2'
  printf '%s\n' '    ;;'
  printf '%s\n' 'esac'
  printf '%s\n' 'exec "${AGENT_GUARD_TEST_REAL_JQ:?}" "$@"'
} >"$FAIL_WHOLE_JQ"
chmod +x "$FAIL_WHOLE_JQ"

FAIL_STAGE_JQ_DIR="$TMP_ROOT/fail-stage-jq"
FAIL_STAGE_JQ="$FAIL_STAGE_JQ_DIR/jq"
mkdir -p "$FAIL_STAGE_JQ_DIR"
{
  printf '%s\n' '#!/bin/sh'
  printf '%s\n' 'partial_fail() { printf "{\"partial\":"; exit 2; }'
  printf '%s\n' 'case "${AGENT_GUARD_TEST_PARTIAL_STAGE:-}:$*" in'
  printf '%s\n' '  extract:*".tool_response // empty"*) partial_fail ;;'
  printf '%s\n' '  precise:*"def context_replace"*) partial_fail ;;'
  printf '%s\n' '  strip:*"strip_binary_payloads") partial_fail ;;'
  printf '%s\n' '  nul:*'\''(index("\u0000") != null)'\''*) partial_fail ;;'
  printf '%s\n' '  restore:*'\''.[0] as $orig'\''*) partial_fail ;;'
  printf '%s\n' '  detector_leaf:*"join(\"\\n\") end"*) partial_fail ;;'
  printf '%s\n' '  detector_frame:*"\"\\u001e\\n\""*) partial_fail ;;'
  printf '%s\n' '  detector_report:*".Secret // empty"*) partial_fail ;;'
  printf '%s\n' '  detector_bundle:*"secrets: settle_extents"*) partial_fail ;;'
  printf '%s\n' '  bundle_classify_true:*"invalid secret bundle"*) printf "true"; exit 2 ;;'
  printf '%s\n' '  bundle_extract_secrets:*"invalid secret bundle"*) printf "[]"; exit 2 ;;'
  printf '%s\n' 'esac'
  printf '%s\n' 'exec "${AGENT_GUARD_TEST_REAL_JQ:?}" "$@"'
} >"$FAIL_STAGE_JQ"
chmod +x "$FAIL_STAGE_JQ"

partial_stage_input=$(jq -nc '
  {tool_name:"Read",tool_input:{},
   tool_response:{stdout:("PASS" + "WORD=" + "R7qM3vN9xK2pT8cL"),clean:"visible"}}
')
partial_stage_expected="$TESTTMP/partial-stage-expected"
jq -nc '
  {hookSpecificOutput:{hookEventName:"PostToolUse",
    updatedToolOutput:{stdout:"[REDACTED]",clean:"[REDACTED]"}}}
' >"$partial_stage_expected"
for partial_stage in extract precise nul; do
  printf '%s' "$partial_stage_input" \
    | PATH="$FAIL_STAGE_JQ_DIR:$PATH" \
      AGENT_GUARD_TEST_REAL_JQ="$REAL_JQ" \
      AGENT_GUARD_TEST_PARTIAL_STAGE="$partial_stage" \
      "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
  partial_stage_status=$?
  if [ "$partial_stage_status" -eq 0 ] \
     && cmp -s "$partial_stage_expected" "$OUT" \
     && ! grep -q 'R7qM3vN9xK2pT8cL' "$OUT"; then
    ok "post-tool discards partial $partial_stage transform output before conservative replacement"
  else
    not_ok "post-tool accepts partial $partial_stage transform output (status $partial_stage_status)"
    cut -c1-400 "$OUT" | sed 's/^/  stdout: /'
    sed 's/^/  stderr: /' "$ERR"
  fi
done

detector_partial_expected="$TESTTMP/detector-partial-expected"
jq -nc '
  {hookSpecificOutput:{hookEventName:"PostToolUse",
    updatedToolOutput:{stdout:"[REDACTED]",clean:"[REDACTED]"}}}
' >"$detector_partial_expected"
detector_pat=$(printf '%s%s' 'github_pat_11AA22BB33CC' '44DD55EE66FF77GG88HH')
detector_jwt=$(printf '%s%s' 'eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0' 'NTY3ODkwIn0.S4fN8qK2vM7xT3pL')
detector_bearer=$(printf '%s%s' 'Authorization: Bearer R7qM3vN9xK2p' 'T8cL5sW4')
for detector_value in "$detector_pat" "$detector_jwt" "$detector_bearer"; do
  detector_partial_input=$(jq -nc --arg value "$detector_value" '
    {tool_name:"Read",tool_input:{},tool_response:{stdout:$value,clean:"visible"}}
  ')
  printf '%s' "$detector_partial_input" \
    | PATH="$FAIL_STAGE_JQ_DIR:$PATH" \
      AGENT_GUARD_TEST_REAL_JQ="$REAL_JQ" \
      AGENT_GUARD_TEST_PARTIAL_STAGE=detector_leaf \
      "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
  detector_partial_status=$?
  if [ "$detector_partial_status" -eq 0 ] \
     && cmp -s "$detector_partial_expected" "$OUT" \
     && ! grep -Fq "$detector_value" "$OUT"; then
    ok "post-tool discards partial detector leaf extraction for a compact token"
  else
    not_ok "post-tool accepts partial detector leaf extraction (status $detector_partial_status)"
    cut -c1-400 "$OUT" | sed 's/^/  stdout: /'
    sed 's/^/  stderr: /' "$ERR"
  fi
done

detector_pat_input=$(jq -nc --arg value "$detector_pat" '
  {tool_name:"Read",tool_input:{},tool_response:{stdout:$value,clean:"visible"}}
')
for detector_stage in detector_report detector_bundle; do
  printf '%s' "$detector_pat_input" \
    | PATH="$FAIL_STAGE_JQ_DIR:$PATH" \
      AGENT_GUARD_TEST_REAL_JQ="$REAL_JQ" \
      AGENT_GUARD_TEST_PARTIAL_STAGE="$detector_stage" \
      "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
  detector_stage_status=$?
  if [ "$detector_stage_status" -eq 0 ] \
     && cmp -s "$detector_partial_expected" "$OUT" \
     && ! grep -Fq "$detector_pat" "$OUT"; then
    ok "post-tool discards partial $detector_stage output before conservative replacement"
  else
    not_ok "post-tool accepts partial $detector_stage output (status $detector_stage_status)"
    cut -c1-400 "$OUT" | sed 's/^/  stdout: /'
    sed 's/^/  stderr: /' "$ERR"
  fi
done

detector_env_value=$(printf '%s%s' 'PASS' 'WORD=smallopaquevalue')
detector_env_input=$(jq -nc --arg value "$detector_env_value" '
  {tool_name:"Read",tool_input:{},tool_response:{stdout:$value,clean:"visible"}}
')
printf '%s' "$detector_env_input" \
  | PATH="$FAIL_STAGE_JQ_DIR:$PATH" \
    AGENT_GUARD_TEST_REAL_JQ="$REAL_JQ" \
    AGENT_GUARD_TEST_PARTIAL_STAGE=detector_frame \
    "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
detector_env_status=$?
if [ "$detector_env_status" -eq 0 ] \
   && cmp -s "$detector_partial_expected" "$OUT" \
   && ! grep -Fq 'smallopaquevalue' "$OUT"; then
  ok "post-tool discards partial env framing before conservative replacement"
else
  not_ok "post-tool accepts partial env framing (status $detector_env_status)"
  cut -c1-400 "$OUT" | sed 's/^/  stdout: /'
  sed 's/^/  stderr: /' "$ERR"
fi

bundle_whole_input=$(jq -nc '
  {tool_name:"Read",tool_input:{},
   tool_response:[range(0; 300) | "Bearer compact-token-\(.)-abcdefgh"]}
')
bundle_whole_expected="$TESTTMP/bundle-whole-expected"
jq -nc '
  {hookSpecificOutput:{hookEventName:"PostToolUse",
    updatedToolOutput:[range(0; 300) | "[REDACTED]"]}}
' >"$bundle_whole_expected"
printf '%s' "$bundle_whole_input" \
  | "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
bundle_whole_control_status=$?
if [ "$bundle_whole_control_status" -eq 0 ] \
   && cmp -s "$bundle_whole_expected" "$OUT"; then
  ok "post-tool classifies a complete whole-leaf bundle"
else
  not_ok "post-tool misclassifies a complete whole-leaf bundle (status $bundle_whole_control_status)"
  cut -c1-400 "$OUT" | sed 's/^/  stdout: /'
  sed 's/^/  stderr: /' "$ERR"
fi

printf '%s' "$bundle_whole_input" \
  | PATH="$FAIL_STAGE_JQ_DIR:$PATH" \
    AGENT_GUARD_TEST_REAL_JQ="$REAL_JQ" \
    AGENT_GUARD_TEST_PARTIAL_STAGE=bundle_classify_true \
    "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
bundle_whole_partial_status=$?
if [ "$bundle_whole_partial_status" -eq 0 ] \
   && cmp -s "$bundle_whole_expected" "$OUT" \
   && [ "$(jq -s 'length' "$OUT" 2>/dev/null)" = 1 ] \
   && ! grep -Fq 'compact-token-' "$OUT"; then
  ok "post-tool discards partial whole-leaf bundle classification"
else
  not_ok "post-tool accepts partial whole-leaf bundle classification (status $bundle_whole_partial_status)"
  cut -c1-400 "$OUT" | sed 's/^/  stdout: /'
  sed 's/^/  stderr: /' "$ERR"
fi

bundle_secrets_value=$(printf '%s%s' 'PASS' 'WORD=smallopaquevalue')
bundle_secrets_input=$(jq -nc --arg value "prefix $bundle_secrets_value suffix" '
  {tool_name:"Read",tool_input:{},tool_response:{stdout:$value,clean:"visible"}}
')
bundle_secrets_expected="$TESTTMP/bundle-secrets-expected"
jq -nc '
  {hookSpecificOutput:{hookEventName:"PostToolUse",
    updatedToolOutput:{stdout:"prefix PASSWORD=[REDACTED] suffix",clean:"visible"}}}
' >"$bundle_secrets_expected"
printf '%s' "$bundle_secrets_input" \
  | "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
bundle_secrets_status=$?
if [ "$bundle_secrets_status" -eq 0 ] \
   && cmp -s "$bundle_secrets_expected" "$OUT"; then
  ok "post-tool classifies and applies a complete secrets bundle"
else
  not_ok "post-tool misclassifies a complete secrets bundle (status $bundle_secrets_status)"
  cut -c1-400 "$OUT" | sed 's/^/  stdout: /'
  sed 's/^/  stderr: /' "$ERR"
fi

exec_bundle_value=$(printf '%s%s' 'PASS' 'WORD=smallopaquevalue')
PATH="$FAIL_STAGE_JQ_DIR:$PATH" \
  AGENT_GUARD_TEST_REAL_JQ="$REAL_JQ" \
  AGENT_GUARD_TEST_PARTIAL_STAGE=bundle_extract_secrets \
  "$AG_CLI" exec -- \
    sh -c 'printf "%s\n" "$1"' sh "$exec_bundle_value" >"$OUT" 2>"$ERR"
exec_bundle_partial_status=$?
if [ "$exec_bundle_partial_status" -eq 0 ] \
   && [ "$(cat "$OUT")" = '[REDACTED]' ] \
   && ! grep -Fq 'smallopaquevalue' "$OUT"; then
  ok "exec discards partial secrets extraction and masks the complete output"
else
  not_ok "exec accepts partial secrets extraction (status $exec_bundle_partial_status)"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi

"$AG_CLI" exec -- \
  sh -c 'printf "%s\n" "$1"' sh "$exec_bundle_value" >"$OUT" 2>"$ERR"
exec_bundle_control_status=$?
if [ "$exec_bundle_control_status" -eq 0 ] \
   && [ "$(cat "$OUT")" = 'PASSWORD=[REDACTED]' ]; then
  ok "exec classifies and applies a complete secrets bundle"
else
  not_ok "exec misclassifies a complete secrets bundle (status $exec_bundle_control_status)"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi

partial_strip_binary=$(printf '%s%s' 'R7qM3vN9xK2p' 'T8cL5sW4')
partial_strip_input=$(jq -nc --arg binary "$partial_strip_binary" '
  {tool_name:"Read",tool_input:{file_path:"image.png"},
   tool_response:{content:[
     {type:"image",source:{type:"base64",media_type:"image/png",data:$binary}},
     {type:"text",text:("PASS" + "WORD=" + "S4fN8qK2vM7xT3pL")}]}}
')
partial_strip_expected="$TESTTMP/partial-strip-expected"
jq -nc '
  {hookSpecificOutput:{hookEventName:"PostToolUse",
    updatedToolOutput:{content:[
      {type:"image",source:{type:"base64",media_type:"image/png",data:"[REDACTED]"}},
      {type:"text",text:"[REDACTED]"}]}}}
' >"$partial_strip_expected"
printf '%s' "$partial_strip_input" \
  | PATH="$FAIL_STAGE_JQ_DIR:$PATH" \
    AGENT_GUARD_TEST_REAL_JQ="$REAL_JQ" \
    AGENT_GUARD_TEST_PARTIAL_STAGE=strip \
    "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
partial_strip_status=$?
if [ "$partial_strip_status" -eq 0 ] \
   && cmp -s "$partial_strip_expected" "$OUT" \
   && ! grep -Fq "$partial_strip_binary" "$OUT"; then
  ok "post-tool discards partial binary-strip output and masks the original native shape"
else
  not_ok "post-tool accepts partial binary-strip output (status $partial_strip_status)"
  cut -c1-400 "$OUT" | sed 's/^/  stdout: /'
  sed 's/^/  stderr: /' "$ERR"
fi

printf '%s' "$large_gitleaks_input" \
  | (cd "$TMP_ROOT" \
      && PATH="$FAIL_WHOLE_JQ_DIR:$PATH" \
         AGENT_GUARD_TEST_REAL_JQ="$REAL_JQ" \
         "$AG_CLI" hook-post-tool) >"$OUT" 2>"$ERR"
failed_whole_claude_status=$?
failed_whole_claude_out=$(cat "$OUT")
if [ "$failed_whole_claude_status" -eq 0 ] \
   && [ "$(printf '%s' "$failed_whole_claude_out" | jq -s 'length' 2>/dev/null)" = 1 ] \
   && printf '%s' "$failed_whole_claude_out" \
        | jq -e '.hookSpecificOutput.updatedToolOutput == "[REDACTED]"' >/dev/null 2>&1; then
  ok "post-tool uses the portable whole-leaf fallback for Claude"
else
  not_ok "post-tool emits an invalid Claude fallback when the primary whole-leaf rewrite fails"
  printf '%s\n' "$failed_whole_claude_out" | sed 's/^/  out: /'
  sed 's/^/  err: /' "$ERR"
fi

# The awk fallback rewrites this string response in place; only the fixed
# response, used when that fallback fails too, takes the tool's own shape.
partial_primary_expected="$TESTTMP/partial-primary-expected"
printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PostToolUse","updatedToolOutput":"[REDACTED]"}}' \
  >"$partial_primary_expected"
partial_fallback_expected="$TESTTMP/partial-fallback-expected"
printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PostToolUse","updatedToolOutput":{"type":"text","file":{"filePath":"[REDACTED]","content":"[REDACTED]","numLines":1,"startLine":1,"totalLines":1}}}}' \
  >"$partial_fallback_expected"
printf '%s' "$large_gitleaks_input" \
  | (cd "$TMP_ROOT" \
      && PATH="$FAIL_WHOLE_JQ_DIR:$PATH" \
         AGENT_GUARD_TEST_REAL_JQ="$REAL_JQ" \
         AGENT_GUARD_TEST_PARTIAL_PRIMARY=1 \
         "$AG_CLI" hook-post-tool) >"$OUT" 2>"$ERR"
partial_primary_status=$?
if [ "$partial_primary_status" -eq 0 ] \
   && cmp -s "$partial_primary_expected" "$OUT"; then
  ok "whole-leaf rewrite discards partial primary jq output before the awk fallback"
else
  not_ok "whole-leaf rewrite accepts partial primary jq output (status $partial_primary_status)"
  cut -c1-400 "$OUT" | sed 's/^/  stdout: /'
  sed 's/^/  stderr: /' "$ERR"
fi

FAIL_FALLBACK_CAT_DIR="$TMP_ROOT/fail-fallback-cat"
FAIL_FALLBACK_CAT="$FAIL_FALLBACK_CAT_DIR/cat"
mkdir -p "$FAIL_FALLBACK_CAT_DIR"
{
  printf '%s\n' '#!/bin/sh'
  printf '%s\n' 'if [ "$#" -eq 1 ]; then'
  printf '%s\n' '  case "$1" in */agent-guard.*) printf "{\"partial\":"; exit 2 ;; esac'
  printf '%s\n' 'fi'
  printf '%s\n' 'exec "${AGENT_GUARD_TEST_REAL_CAT:?}" "$@"'
} >"$FAIL_FALLBACK_CAT"
chmod +x "$FAIL_FALLBACK_CAT"
printf '%s' "$large_gitleaks_input" \
  | (cd "$TMP_ROOT" \
      && PATH="$FAIL_FALLBACK_CAT_DIR:$FAIL_WHOLE_JQ_DIR:$PATH" \
         AGENT_GUARD_TEST_REAL_CAT="$REAL_CAT" \
         AGENT_GUARD_TEST_REAL_JQ="$REAL_JQ" \
         AGENT_GUARD_TEST_PARTIAL_PRIMARY=1 \
         "$AG_CLI" hook-post-tool) >"$OUT" 2>"$ERR"
partial_fallback_status=$?
if [ "$partial_fallback_status" -eq 0 ] \
   && cmp -s "$partial_fallback_expected" "$OUT"; then
  ok "whole-leaf rewrite discards a partial nonzero fallback and emits one fixed response"
else
  not_ok "whole-leaf rewrite exposes partial nonzero fallback output (status $partial_fallback_status)"
  cut -c1-400 "$OUT" | sed 's/^/  stdout: /'
  sed 's/^/  stderr: /' "$ERR"
fi

partial_codex_expected="$TESTTMP/partial-codex-expected"
printf '%s\n' '{"decision":"block","reason":"Agent Guard blocked the original tool output because a sanitized replacement could not be serialized.","hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":"Agent Guard blocked a sensitive tool output; the sanitized replacement could not be serialized safely."}}' \
  >"$partial_codex_expected"
printf '%s' "$large_gitleaks_input" \
  | (cd "$TMP_ROOT" \
      && PATH="$FAIL_WHOLE_JQ_DIR:$PATH" \
         AGENT_GUARD_TEST_REAL_JQ="$REAL_JQ" \
         AGENT_GUARD_TEST_PARTIAL_ENVELOPE=1 \
         AGENT_GUARD_HOOK_HOST=codex \
         "$AG_CLI" hook-post-tool) >"$OUT" 2>"$ERR"
partial_codex_status=$?
if [ "$partial_codex_status" -eq 0 ] \
   && cmp -s "$partial_codex_expected" "$OUT"; then
  ok "Codex envelope serialization discards partial jq output before its fixed response"
else
  not_ok "Codex envelope serialization concatenates partial and fixed responses (status $partial_codex_status)"
  cut -c1-400 "$OUT" | sed 's/^/  stdout: /'
  sed 's/^/  stderr: /' "$ERR"
fi

printf '%s' "$large_gitleaks_input" \
  | (cd "$TMP_ROOT" \
      && PATH="$FAIL_WHOLE_JQ_DIR:$PATH" \
         AGENT_GUARD_TEST_REAL_JQ="$REAL_JQ" \
         AGENT_GUARD_HOOK_HOST=codex \
         "$AG_CLI" hook-post-tool) >"$OUT" 2>"$ERR"
failed_whole_codex_status=$?
failed_whole_codex_out=$(cat "$OUT")
if [ "$failed_whole_codex_status" -eq 0 ] \
   && [ "$(printf '%s' "$failed_whole_codex_out" | jq -s 'length' 2>/dev/null)" = 1 ] \
   && printf '%s' "$failed_whole_codex_out" \
        | jq -e '.decision == "block"
                 and (.hookSpecificOutput.additionalContext | contains("\"[REDACTED]\""))' >/dev/null 2>&1; then
  ok "post-tool uses the portable whole-leaf fallback for Codex"
else
  not_ok "post-tool emits an invalid Codex fallback when the primary whole-leaf rewrite fails"
  printf '%s\n' "$failed_whole_codex_out" | sed 's/^/  out: /'
  sed 's/^/  err: /' "$ERR"
fi

fallback_native_input=$(jq -nc '
  {tool_name:"Bash",tool_input:{command:"fixture"},
   tool_response:{type:"text",foreign_type:"image",arbitrary_type:"opaque",
                  stdout:("PASSWORD=" + "S7vQ2mN9xK4pT8cL" + ("z" * 270000)),
                  stderr:"",interrupted:false,isImage:false,count:7,nothing:null,
                  nested:[{media_type:"text/plain",value:"visible"},true,3.5]}}
')
printf '%s' "$fallback_native_input" \
  | (cd "$TMP_ROOT" \
      && PATH="$FAIL_WHOLE_JQ_DIR:$PATH" \
         AGENT_GUARD_TEST_REAL_JQ="$REAL_JQ" \
         "$AG_CLI" hook-post-tool) >"$OUT" 2>"$ERR"
fallback_native_status=$?
if [ "$fallback_native_status" -eq 0 ] \
   && [ "$(jq -s 'length' <"$OUT" 2>/dev/null)" = 1 ] \
   && jq -e '
        .hookSpecificOutput.updatedToolOutput as $out
        | $out.type == "text"
          and $out.foreign_type == "[REDACTED]"
          and $out.arbitrary_type == "[REDACTED]"
          and $out.stdout == "[REDACTED]"
          and $out.stderr == ""
          and $out.interrupted == false
          and $out.isImage == false
          and $out.count == 0
          and $out.nothing == null
          and $out.nested == [{media_type:"text/plain",value:"[REDACTED]"},false,0]
      ' "$OUT" >/dev/null 2>&1 \
   && ! grep -q 'S7vQ2mN9xK4pT8cL' "$OUT"; then
  ok "portable whole-leaf fallback preserves native nested shape and only allowlisted discriminators"
else
  not_ok "portable whole-leaf fallback changes native nested shape or leaks a value (status $fallback_native_status)"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi

fallback_escaped_response="$TESTTMP/fallback-escaped-response.json"
{
  printf '%s%s%s' '{"t\u0079pe":"im\u0061ge","media\u005ftype":"text\/plain","nested":{"type":"opaque","value":"' 'PASS' 'WORD=S3cQ8vN2mK7pL5xT'
  awk 'BEGIN { for (i = 0; i < 270000; i++) printf "z" }'
  printf '%s' '"}}'
} >"$fallback_escaped_response"
printf '%s' '{"tool_name":"Read","tool_input":{},"tool_response":[]}' \
  | (cd "$TMP_ROOT" \
      && PATH="$FAIL_WHOLE_JQ_DIR:$PATH" \
         AGENT_GUARD_TEST_REAL_JQ="$REAL_JQ" \
         AGENT_GUARD_TEST_RESPONSE_FILE="$fallback_escaped_response" \
         "$AG_CLI" hook-post-tool) >"$OUT" 2>"$ERR"
fallback_escaped_status=$?
if [ "$fallback_escaped_status" -eq 0 ] \
   && [ "$(jq -s 'length' <"$OUT" 2>/dev/null)" = 1 ] \
   && grep -Fq '"t\u0079pe":"im\u0061ge"' "$OUT" \
   && grep -Fq '"media\u005ftype":"text\/plain"' "$OUT" \
   && jq -e '
        .hookSpecificOutput.updatedToolOutput
        == {type:"image",media_type:"text/plain",
            nested:{type:"[REDACTED]",value:"[REDACTED]"}}
      ' "$OUT" >/dev/null 2>&1 \
   && ! grep -q 'S3cQ8vN2mK7pL5xT' "$OUT"; then
  ok "portable whole-leaf fallback decodes escaped discriminator semantics while preserving key lexemes"
else
  not_ok "portable whole-leaf fallback mishandles escaped discriminator semantics (status $fallback_escaped_status)"
  cut -c1-400 "$OUT" | sed 's/^/  stdout: /'
  sed 's/^/  stderr: /' "$ERR"
fi

fallback_binary_value=$(printf '%s%s' 'R7qM3vN9xK2p' 'T8cL5sW4')
fallback_binary_input=$(jq -nc --arg binary "$fallback_binary_value" '
  {tool_name:"Read",tool_input:{file_path:"image.png"},
   tool_response:{content:[
     {type:"image",source:{type:"base64",media_type:"image/png",data:$binary}},
     {type:"text",text:("PASS" + "WORD=" + "S4fN8qK2vM7xT3pL" + ("z" * 270000))}]}}
')
printf '%s' "$fallback_binary_input" \
  | (cd "$TMP_ROOT" \
      && PATH="$FAIL_WHOLE_JQ_DIR:$PATH" \
         AGENT_GUARD_TEST_REAL_JQ="$REAL_JQ" \
         "$AG_CLI" hook-post-tool) >"$OUT" 2>"$ERR"
fallback_binary_status=$?
if [ "$fallback_binary_status" -eq 0 ] \
   && jq -e --arg binary "$fallback_binary_value" '
        .hookSpecificOutput.updatedToolOutput.content
        == [{type:"image",source:{type:"base64",media_type:"image/png",data:$binary}},
            {type:"text",text:"[REDACTED]"}]
      ' "$OUT" >/dev/null 2>&1; then
  ok "portable whole-leaf fallback restores a stripped binary payload exactly"
else
  not_ok "portable whole-leaf fallback fails to restore a stripped binary payload (status $fallback_binary_status)"
  cut -c1-400 "$OUT" | sed 's/^/  stdout: /'
  sed 's/^/  stderr: /' "$ERR"
fi

printf '%s' "$fallback_binary_input" \
  | (cd "$TMP_ROOT" \
      && PATH="$FAIL_WHOLE_JQ_DIR:$PATH" \
         AGENT_GUARD_TEST_REAL_JQ="$REAL_JQ" \
         AGENT_GUARD_TEST_FAIL_RESTORE=1 \
         "$AG_CLI" hook-post-tool) >"$OUT" 2>"$ERR"
fallback_restore_failure_status=$?
if [ "$fallback_restore_failure_status" -eq 0 ] \
   && jq -e '
        .hookSpecificOutput.updatedToolOutput.content
        == [{type:"image",source:{type:"base64",media_type:"image/png",data:""}},
            {type:"text",text:"[REDACTED]"}]
      ' "$OUT" >/dev/null 2>&1 \
   && ! grep -Fq "$fallback_binary_value" "$OUT"; then
  ok "binary restore failure keeps the stripped payload instead of guessing raw bytes"
else
  not_ok "binary restore failure reintroduces or corrupts the stripped payload (status $fallback_restore_failure_status)"
  cut -c1-400 "$OUT" | sed 's/^/  stdout: /'
  sed 's/^/  stderr: /' "$ERR"
fi

fallback_numeric_response="$TESTTMP/fallback-numeric-response.json"
awk 'BEGIN {
  printf "["
  for (i = 0; i < 480000; i++) {
    if (i) printf ","
    printf "9876543210123456,true"
  }
  printf "]"
}' >"$fallback_numeric_response"
fallback_numeric_started=$(date +%s)
printf '%s' '{"tool_name":"Read","tool_input":{},"tool_response":[]}' \
  | (cd "$TMP_ROOT" \
      && PATH="$FAIL_WHOLE_JQ_DIR:$PATH" \
         AGENT_GUARD_TEST_REAL_JQ="$REAL_JQ" \
         AGENT_GUARD_TEST_RESPONSE_FILE="$fallback_numeric_response" \
         "$AG_CLI" hook-post-tool) >"$OUT" 2>"$ERR"
fallback_numeric_status=$?
fallback_numeric_elapsed=$(( $(date +%s) - fallback_numeric_started ))
if [ "$fallback_numeric_status" -eq 0 ] \
   && [ "$fallback_numeric_elapsed" -lt 20 ] \
   && [ "$(jq -s 'length' <"$OUT" 2>/dev/null)" = 1 ] \
   && jq -e '
        .hookSpecificOutput.updatedToolOutput as $out
        | ($out | length) == 960000
          and $out[0] == 0 and $out[1] == false
          and $out[959998] == 0 and $out[959999] == false
      ' "$OUT" >/dev/null 2>&1 \
   && ! grep -Fq '9876543210123456' "$OUT"; then
  ok "portable whole-leaf fallback neutralizes an over-cap numeric/boolean response within the hook timeout"
else
  not_ok "portable whole-leaf fallback mishandles an over-cap numeric/boolean response (status $fallback_numeric_status, ${fallback_numeric_elapsed}s)"
  cut -c1-400 "$OUT" | sed 's/^/  stdout: /'
  sed 's/^/  stderr: /' "$ERR"
fi

# Keep numeric fallback values and nested shapes independent of the optimized
# scalar-record path. Quoted values still follow the original string transform.
while IFS='|' read -r numeric_response numeric_expected; do
  printf '%s' "$numeric_response" >"$fallback_numeric_response"
  for numeric_host in claude codex; do
    printf '%s' '{"tool_name":"Read","tool_input":{},"tool_response":[]}' \
      | (cd "$TMP_ROOT" \
          && PATH="$FAIL_WHOLE_JQ_DIR:$PATH" \
             AGENT_GUARD_HOOK_HOST="$numeric_host" \
             AGENT_GUARD_TEST_REAL_JQ="$REAL_JQ" \
             AGENT_GUARD_TEST_RESPONSE_FILE="$fallback_numeric_response" \
             "$AG_CLI" hook-post-tool) >"$OUT" 2>"$ERR"
    numeric_status=$?
    if [ "$numeric_status" -eq 0 ] \
       && jq -e --arg host "$numeric_host" --argjson expected "$numeric_expected" '
            if $host == "codex" then
              .decision == "block" and
              ((.hookSpecificOutput.additionalContext
                | ltrimstr("Agent Guard sanitized tool output:\n") | fromjson) == $expected)
            else .hookSpecificOutput.updatedToolOutput == $expected end
          ' "$OUT" >/dev/null 2>&1; then
      ok "portable fallback preserves independent numeric/shape expectation for $numeric_host: $numeric_response"
    else
      not_ok "portable fallback changes numeric/shape expectation for $numeric_host: $numeric_response"
      cut -c1-400 "$OUT" | sed 's/^/  stdout: /'
      sed 's/^/  stderr: /' "$ERR"
    fi
  done
done <<'NUMERIC_FALLBACK_CASES'
[12,-3,0,1.25,1e+50,true,false,null]|[0,0,0,0,0,false,false,null]
[[1],[],{},[[true,null],-2.5e-6],3]|[[0],[],{},[[false,null],0],0]
[true,{},[false],null,4]|[false,{},[false],null,0]
12|0
true|false
{"items":[12,true,null],"type":"text","keep":""}|{"items":[0,false,null],"type":"text","keep":""}
NUMERIC_FALLBACK_CASES

# The large-response assignment probe consumes framed leaves. A sanitized value
# must be checked after removing the transport boundary or `[REDACTED]` plus RS
# is mistaken for a new secret and unrelated clean leaves are over-masked.
large_sanitized_input=$(jq -nc '
  {tool_name:"Read",tool_input:{file_path:"sanitized-dump.txt"},
   tool_response:["PASSWORD=[REDACTED]", ("a" * 300000)]}
')
post_tool_out "$large_sanitized_input"
if [ ! -s "$OUT" ]; then
  ok "post-tool large probe preserves already-sanitized assignments"
else
  not_ok "post-tool large probe over-masks an already-sanitized assignment"
  sed 's/^/  out: /' "$OUT"
fi

# Probe mode must use the same minimum-value eligibility as ordinary redaction.
# A short assignment in a large response is not enough to mask unrelated leaves.
large_short_assignment_input=$(jq -nc '
  {tool_name:"Read",tool_input:{file_path:"short-assignment-dump.txt"},
   tool_response:["TOKEN=1", ("b" * 300000)]}
')
post_tool_out "$large_short_assignment_input"
if [ ! -s "$OUT" ]; then
  ok "post-tool large probe ignores ineligible short assignments"
else
  not_ok "post-tool large probe over-masks an ineligible short assignment"
  sed 's/^/  out: /' "$OUT"
fi

# Structural closers make the complete token eligible for contextual mapping,
# even when the value itself is short. Probe mode must retain that mapping or
# large responses would leak a token that ordinary redaction masks.
large_short_contextual_input=$(jq -nc '
  {tool_name:"Read",tool_input:{file_path:"short-contextual-dump.txt"},
   tool_response:["TOKEN=123}", ("c" * 300000)]}
')
post_tool_out "$large_short_contextual_input"
if [ -s "$OUT" ] \
   && jq -e '.hookSpecificOutput.updatedToolOutput
              == ["[REDACTED]", "[REDACTED]"]' "$OUT" >/dev/null 2>&1; then
  ok "post-tool large probe retains eligible contextual short mappings"
else
  not_ok "post-tool large probe preserves contextual short-value detection"
  sed 's/^/  out: /' "$OUT"
fi

# Log/timestamp prefix must not hijack the env-heuristic split: the value is
# anchored to the matched key's delimiter, not the first ":" (here inside the
# "12:00:00" timestamp). A clean copy in a SEPARATE leaf (stderr) only gets
# masked if the extracted literal is the real value, so this catches a mis-slice.
post_tool_out '{"tool_name":"Bash","tool_input":{"command":"x"},"tool_response":{"stdout":"2026-06-30T12:00:00Z level=info password=SuperSecretLogValue\n","stderr":"echoed SuperSecretLogValue\n","interrupted":false,"isImage":false}}'
post_out=$(cat "$OUT")
if printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
   && ! printf '%s' "$post_out" | grep -q 'SuperSecretLogValue'; then
  ok "post-tool anchors env value past a log prefix and masks it across leaves"
else
  not_ok "post-tool anchors env value past a log prefix and masks it across leaves"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# JWT (three base64url segments, first two start `eyJ`) is masked whole. The
# token is glued from fragments at runtime so this file holds no contiguous
# JWT-shaped literal an upstream scanner would flag. gitleaks is not relied on
# here (the mock only flags AGENT_GUARD_TEST_SECRET) — the JWT producer detects it.
jwt_h='eyJ''hbGciOiJIUzI1NiJ9'
jwt_p='eyJ''zdWIiOiJhZ2VudCJ9'
jwt_s='sig''NatureVal_ABC-123xyz'
jwt_tok="$jwt_h.$jwt_p.$jwt_s"
jwt_in=$(jq -nc --arg s "cached session token $jwt_tok in memory" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:($s+"\n"),stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$jwt_in"
post_status=$?
post_out=$(cat "$OUT")
if [ "$post_status" -eq 0 ] \
   && printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
   && ! printf '%s' "$post_out" | grep -Fq "$jwt_tok" \
   && printf '%s' "$post_out" | jq -e '.hookSpecificOutput.updatedToolOutput | has("stdout") and has("stderr") and has("interrupted") and has("isImage")' >/dev/null 2>&1; then
  ok "post-tool masks a JWT in tool output (shape preserved)"
else
  not_ok "post-tool masks a JWT in tool output (status $post_status)"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# Bearer credential: only the token is masked, the `Authorization: Bearer ` label
# survives. Token glued from fragments so no contiguous credential sits in-file.
bear_tok='abcDEF123''_bearer-token-value'
bear_in=$(jq -nc --arg s "Authorization: Bearer $bear_tok" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:($s+"\n"),stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$bear_in"
post_status=$?
post_out=$(cat "$OUT")
if [ "$post_status" -eq 0 ] \
   && printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
   && ! printf '%s' "$post_out" | grep -Fq "$bear_tok" \
   && printf '%s' "$post_out" | grep -q 'Authorization: Bearer' \
   && printf '%s' "$post_out" | jq -e '.hookSpecificOutput.updatedToolOutput | has("stdout") and has("stderr")' >/dev/null 2>&1; then
  ok "post-tool masks a Bearer token but keeps the Authorization label"
else
  not_ok "post-tool masks a Bearer token but keeps the Authorization label (status $post_status)"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# A tab between Bearer and the token separates them as a space does, and the
# rewrite keeps the tab.
bear_tab=$(printf '\t')
bear_in=$(jq -nc --arg s "Authorization: Bearer${bear_tab}$bear_tok" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:($s+"\n"),stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$bear_in"
post_status=$?
post_out=$(cat "$OUT")
if [ "$post_status" -eq 0 ] \
   && ! printf '%s' "$post_out" | grep -Fq "$bear_tok" \
   && printf '%s' "$post_out" | jq -e '.hookSpecificOutput.updatedToolOutput.stdout == "Authorization: Bearer\t[REDACTED]\n"' >/dev/null 2>&1; then
  ok "post-tool masks a Bearer token after a tab and keeps the tab"
else
  not_ok "post-tool masks a Bearer token after a tab and keeps the tab (status $post_status)"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# Newly-covered env key: SESSION_KEY= (value glued from fragments).
sk_val='s3ssion''-key-secret-value-xyz'
sk_in=$(jq -nc --arg s "SESSION_KEY=$sk_val" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:($s+"\n"),stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$sk_in"
post_status=$?
post_out=$(cat "$OUT")
if [ "$post_status" -eq 0 ] \
   && printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
   && ! printf '%s' "$post_out" | grep -Fq "$sk_val" \
   && printf '%s' "$post_out" | jq -e '.hookSpecificOutput.updatedToolOutput | has("stdout")' >/dev/null 2>&1; then
  ok "post-tool env heuristic masks a newly-covered SESSION_KEY= value"
else
  not_ok "post-tool env heuristic masks a newly-covered SESSION_KEY= value (status $post_status)"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# Over-masking guard: a benign sentence that merely contains the word "token"
# (no key delimiter, no secret shape) must survive VERBATIM even when a real
# secret on another line forces a rewrite. Catches regex creep that would mask
# ordinary prose. PASSPHRASE= value glued from fragments.
benign_line='The deployment token is rotated every 90 days.'
pp_val='correct''-horse-battery-staple-7'
guard_in=$(jq -nc --arg b "$benign_line" --arg v "PASSPHRASE=$pp_val" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:($b+"\n"+$v+"\n"),stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$guard_in"
post_status=$?
post_out=$(cat "$OUT")
if [ "$post_status" -eq 0 ] \
   && printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
   && ! printf '%s' "$post_out" | grep -Fq "$pp_val" \
   && printf '%s' "$post_out" | grep -Fq "$benign_line"; then
  ok "post-tool does not over-mask benign prose containing the word token"
else
  not_ok "post-tool does not over-mask benign prose containing the word token (status $post_status)"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# Bearer token containing base64/base64url payload chars (+ / = ~) must be masked
# WHOLE, not truncated at the first `+`. Regression for the char-class fix. The
# distinctive tail must not survive (it would if the match stopped early).
b64_tok='abcDEF123''+/tailXYZ=='
b64_in=$(jq -nc --arg s "Authorization: Bearer $b64_tok" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:($s+"\n"),stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$b64_in"
post_status=$?
post_out=$(cat "$OUT")
if [ "$post_status" -eq 0 ] \
   && printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
   && ! printf '%s' "$post_out" | grep -Fq "$b64_tok" \
   && ! printf '%s' "$post_out" | grep -Fq 'tailXYZ' \
   && printf '%s' "$post_out" | grep -q 'Authorization: Bearer'; then
  ok "post-tool masks a Bearer token whole when it holds base64 chars"
else
  not_ok "post-tool masks a Bearer token whole when it holds base64 chars (status $post_status)"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# All-caps BEARER (HTTP auth scheme is case-insensitive) must still be caught.
caps_tok='ZYXwvu987''_caps-bearer-tok'
caps_in=$(jq -nc --arg s "authorization: BEARER $caps_tok" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:($s+"\n"),stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$caps_in"
post_status=$?
post_out=$(cat "$OUT")
if [ "$post_status" -eq 0 ] \
   && printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
   && ! printf '%s' "$post_out" | grep -Fq "$caps_tok"; then
  ok "post-tool masks an all-caps BEARER token"
else
  not_ok "post-tool masks an all-caps BEARER token (status $post_status)"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# Over-masking guard for the pat/pwd suffix rule: benign keys that merely START
# with pat/pwd after an underscore (NODE_PATH=, FILE_PATTERN=) must survive
# verbatim, even when a real secret on another line forces a rewrite. Regression
# for anchoring `_pat`/`_pwd` to the delimiter.
np_line='NODE_PATH=/usr/lib/node_modules'
fp_line='FILE_PATTERN=*.md'
pat_secret='s3ssion''-key-secret-value-xyz'
pat_in=$(jq -nc --arg a "$np_line" --arg b "$fp_line" --arg s "SESSION_KEY=$pat_secret" \
  '{tool_name:"Bash",tool_input:{command:"x"},tool_response:{stdout:($a+"\n"+$b+"\n"+$s+"\n"),stderr:"",interrupted:false,isImage:false}}')
post_tool_out "$pat_in"
post_status=$?
post_out=$(cat "$OUT")
if [ "$post_status" -eq 0 ] \
   && printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
   && ! printf '%s' "$post_out" | grep -Fq "$pat_secret" \
   && printf '%s' "$post_out" | grep -Fq "$np_line" \
   && printf '%s' "$post_out" | grep -Fq "$fp_line"; then
  ok "post-tool does not over-mask NODE_PATH= / FILE_PATTERN= benign keys"
else
  not_ok "post-tool does not over-mask NODE_PATH= / FILE_PATTERN= benign keys (status $post_status)"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# --- PII output masking (PostToolUse, AGENT_GUARD_PII_HOOK_MODE=mask) ---------
# Masks PII in a tool's RESULT (parallel to secret redaction). Run from the
# non-git TMP_ROOT so the mutation backstop stays inert.
post_tool_pii() {
  printf '%s' "$1" | (cd "$TMP_ROOT" && AGENT_GUARD_PII_HOOK_MODE=mask "$AG_CLI" hook-post-tool) \
    >"$OUT" 2>"$ERR"
}

post_tool_pii '{"tool_name":"Bash","tool_input":{"command":"x"},"tool_response":{"stdout":"user jane@example.com ip 10.1.2.3 id 900101-1234567\n","stderr":"","interrupted":false,"isImage":false}}'
post_status=$?
post_out=$(cat "$OUT")
if [ "$post_status" -eq 0 ] \
   && printf '%s' "$post_out" | grep -q '\[PII:EMAIL\]' \
   && printf '%s' "$post_out" | grep -q '\[PII:IP_ADDRESS\]' \
   && printf '%s' "$post_out" | grep -q '\[PII:KR_RRN\]' \
   && ! printf '%s' "$post_out" | grep -q 'jane@example.com' \
   && printf '%s' "$post_out" | jq -e '.hookSpecificOutput.updatedToolOutput | has("stdout") and has("stderr")' >/dev/null 2>&1; then
  ok "post-tool mask mode masks email/IP/KR-RRN in output (shape preserved)"
else
  not_ok "post-tool mask mode masks PII in output"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# Without mask mode, PII in output is left untouched (no rewrite emitted).
post_tool_out '{"tool_name":"Bash","tool_input":{"command":"x"},"tool_response":{"stdout":"user jane@example.com\n","stderr":"","interrupted":false,"isImage":false}}'
post_status=$?
post_out=$(cat "$OUT")
if [ "$post_status" -eq 0 ] && [ -z "$post_out" ]; then
  ok "post-tool leaves PII untouched without mask mode (default)"
else
  not_ok "post-tool leaves PII untouched without mask mode (default)"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# Secret redaction and PII masking compose into one updatedToolOutput across leaves.
post_tool_pii '{"tool_name":"Bash","tool_input":{"command":"x"},"tool_response":{"stdout":"DATABASE_PASSWORD=hunter2longvalue\n","stderr":"notified jane@example.com\n","interrupted":false,"isImage":false}}'
post_out=$(cat "$OUT")
if printf '%s' "$post_out" | grep -q '\[REDACTED\]' \
   && printf '%s' "$post_out" | grep -q '\[PII:EMAIL\]' \
   && ! printf '%s' "$post_out" | grep -q 'jane@example.com'; then
  ok "post-tool composes secret redaction and PII masking in one rewrite"
else
  not_ok "post-tool composes secret redaction and PII masking in one rewrite"
  printf '%s\n' "$post_out" | sed 's/^/  out: /'
fi

# CLI pii-filter (regex adapter) masks Korean PII: resident reg. no. and mobile.
pii_cli=$(printf 'rrn 900101-1234567 mob 010-1234-5678\n' | "$AG_CLI" pii-filter 2>/dev/null)
if printf '%s' "$pii_cli" | grep -q '\[PII:KR_RRN\]' \
   && printf '%s' "$pii_cli" | grep -q '\[PII:PHONE\]' \
   && ! printf '%s' "$pii_cli" | grep -q '900101-1234567'; then
  ok "pii-filter masks Korean resident reg. no. and mobile"
else
  not_ok "pii-filter masks Korean resident reg. no. and mobile"
  printf '%s\n' "$pii_cli" | sed 's/^/  out: /'
fi

# The CLI regex adapter and the hook output masker must mask the SAME sample
# identically — credit card and SSN are included so a drift in either Tier-2 rule
# (pii_regex_adapter_filter vs mask_pii_response_json vs pii_tier2_present) is caught.
# Card assembled at runtime so this test file holds no contiguous PAN.
sync_cc="4111 1111 ""1111 1111"
sync_amex="3782 ""822463 ""10005"
sync_sample="card $sync_cc amex $sync_amex ssn 123-45-6789 ip 8.8.8.8 mail x@y.io rrn 900101-1234567 mob 010-1234-5678"
sync_cli=$(printf '%s\n' "$sync_sample" | "$AG_CLI" pii-filter 2>/dev/null)
sync_hin=$(printf '{"tool_name":"Read","tool_input":{"file_path":"m"},"tool_response":%s}' "$(printf '%s' "$sync_sample" | jq -Rs .)")
sync_hook=$(printf '%s' "$sync_hin" | (cd "$TMP_ROOT" && AGENT_GUARD_PII_HOOK_MODE=mask "$AG_CLI" hook-post-tool 2>/dev/null) | jq -r '.hookSpecificOutput.updatedToolOutput')
if [ -n "$sync_hook" ] && [ "$sync_cli" = "$sync_hook" ] \
   && printf '%s' "$sync_hook" | grep -q '\[PII:CREDIT_CARD\]' \
   && printf '%s' "$sync_hook" | grep -q '\[PII:SSN\]'; then
  ok "CLI pii-filter and hook output masker mask identically (incl. card + SSN)"
else
  not_ok "CLI pii-filter and hook output masker mask identically"
  printf '%s\n' "  cli : $sync_cli" "  hook: $sync_hook"
fi

# --- PII false positives: digit boundaries, Luhn, octet range -----------------
# awk has no \b and its gsub cannot veto a match, so Tier-2 detection anchors on
# non-digit boundaries and validates (Luhn for cards, 0-255 octets for IPv4).
# Every case runs through all three mirrored sites — the CLI masker
# (pii_regex_adapter_filter), the hook output masker (mask_pii_response_json)
# and the mask-mode input gate (pii_tier2_present) — so a drift in one fails.
pii_cli_mask() { printf '%s' "$1" | "$AG_CLI" pii-filter 2>/dev/null; }

pii_hook_mask() { # empty output means the masker left the response unchanged
  printf '{"tool_name":"Read","tool_input":{"file_path":"m"},"tool_response":%s}' \
    "$(printf '%s' "$1" | jq -Rs .)" \
    | (cd "$TMP_ROOT" && AGENT_GUARD_PII_HOOK_MODE=mask "$AG_CLI" hook-post-tool 2>/dev/null) \
    | jq -r '.hookSpecificOutput.updatedToolOutput // empty'
}

pii_gate_status() { # stderr lands in $ERR so a block can be attributed to the gate
  printf '{"tool_name":"Write","tool_input":{"file_path":"a.ts","content":%s}}' \
    "$(printf '%s' "$1" | jq -Rs .)" \
    | AGENT_GUARD_PII_HOOK_MODE=mask "$AG_CLI" hook-pre-tool \
      >/dev/null 2>"$ERR"
}

# must-pass: ordinary code reaches tools untouched and is not masked on the way out.
pii_expect_clean() { # $1 label, $2 text
  fp_cli=$(pii_cli_mask "$2")
  fp_hook=$(pii_hook_mask "$2")
  pii_gate_status "$2"
  fp_gate=$?
  if [ "$fp_cli" = "$2" ] && [ -z "$fp_hook" ] && [ "$fp_gate" -eq 0 ]; then
    ok "PII leaves $1 alone (CLI, output masker, input gate)"
  else
    not_ok "PII leaves $1 alone (expected unchanged, empty rewrite, exit 0)"
    printf '%s\n' "  cli : $fp_cli" "  hook: $fp_hook" "  gate: $fp_gate"
  fi
}

# must-fail: real Tier-2 PII stays masked on both output paths and blocked on input.
pii_expect_tier2() { # $1 label, $2 text, $3 expected marker
  t2_cli=$(pii_cli_mask "$2")
  t2_hook=$(pii_hook_mask "$2")
  pii_gate_status "$2"
  t2_gate=$?
  # The gate's own message is checked, not just exit 2: another guard blocking
  # for an unrelated reason would otherwise let this control pass while the
  # Tier-2 rule is broken.
  if printf '%s' "$t2_cli" | grep -q "$3" \
     && printf '%s' "$t2_hook" | grep -q "$3" \
     && [ "$t2_gate" -eq 2 ] && grep -q 'high-sensitivity PII' "$ERR"; then
    ok "PII still catches $1 (CLI, output masker, input gate)"
  else
    not_ok "PII still catches $1 (expected $3 on both maskers and a Tier-2 gate block)"
    printf '%s\n' "  cli : $t2_cli" "  hook: $t2_hook" "  gate: $t2_gate"
    sed 's/^/  stderr: /' "$ERR"
  fi
}

pii_expect_clean "an epoch-nanosecond timestamp" 'const ts = 1757347200123456789;'
pii_expect_clean "a Snowflake-style 18-digit id" 'user_id 123456789012345678'
pii_expect_clean "a Luhn-invalid 16-digit order number" 'order 1234567812345678 shipped'
pii_expect_clean "out-of-range dotted numbers" 'build 999.888.777.666'
pii_expect_clean "a 5-part dotted version" 'ver 1.2.3.4.5'
pii_expect_clean "an SSN shape inside a longer digit run" 'id 5123-45-67890'
# The generic phone shape is 10-11 digits, so an unseparated numeric id longer
# than that used to be mangled into [PII:PHONE] plus its leftover digits.
pii_expect_clean "a 12-digit numeric id" 'id 123456789012'
pii_expect_clean "an RRN shape inside a longer digit run" 'id 5900101-12345670'

# Card numbers assembled at runtime so this test file holds no contiguous PAN.
t2_pan16="4111""1111""1111""1111"
t2_pan19="4111""1111""1111""1111""003"
t2_amex="3782""822463""10005"
pii_expect_tier2 "an unseparated 16-digit PAN" "pan $t2_pan16 end" '\[PII:CREDIT_CARD\]'
pii_expect_tier2 "a 19-digit PAN" "pan $t2_pan19 end" '\[PII:CREDIT_CARD\]'
pii_expect_tier2 "an unseparated 15-digit Amex" "amex $t2_amex end" '\[PII:CREDIT_CARD\]'
pii_expect_tier2 "a PAN trailed by a 3-digit number" "pan $t2_pan16 123" '\[PII:CREDIT_CARD\]'
pii_expect_tier2 "a US SSN" 'ssn 123-45-6789' '\[PII:SSN\]'
pii_expect_tier2 "a KR resident reg. no." 'rrn 900101-1234567' '\[PII:KR_RRN\]'

# A syntactically valid dotted quad stays masked even when it reads like a build
# version: 1.2.3.4 is a real IPv4, and no context-free rule separates the two.
pii_ip_cli=$(pii_cli_mask 'app version 1.2.3.4')
pii_ip_hook=$(pii_hook_mask 'app version 1.2.3.4')
if [ "$pii_ip_cli" = 'app version [PII:IP_ADDRESS]' ] \
   && printf '%s' "$pii_ip_hook" | grep -q '\[PII:IP_ADDRESS\]'; then
  ok "PII masks a valid dotted quad even in version-like context"
else
  not_ok "PII masks a valid dotted quad even in version-like context"
  printf '%s\n' "  cli : $pii_ip_cli" "  hook: $pii_ip_hook"
fi

# The Tier-2 gate scans one awk record at a time, so a single long line packed
# with card-shaped rejects is the worst case: every candidate re-examines the
# rest of the record. It has to clear the PreToolUse timeout in
# plugins/agent-guard/hooks/hooks.json (10s) — past that the host kills the hook
# and the input is neither cleared nor reported as a detector failure.
PII_BIG="$TMP_ROOT/pii-big-line.txt"
awk 'BEGIN { for (i = 0; i < 14700; i++) printf "1234567812345678 " }' > "$PII_BIG"
printf '{"session_id":"t","tool_name":"Write","tool_input":{"file_path":"a.ts","content":%s}}' \
  "$(jq -Rs . < "$PII_BIG")" > "$TMP_ROOT/pii-big-payload.json"
pii_big_start=$(date +%s)
AGENT_GUARD_PII_HOOK_MODE=mask "$AG_CLI" hook-pre-tool \
  < "$TMP_ROOT/pii-big-payload.json" >/dev/null 2>"$ERR"
status=$?
pii_big_elapsed=$(( $(date +%s) - pii_big_start ))
if [ "$status" -eq 0 ] && [ "$pii_big_elapsed" -lt 10 ]; then
  ok "PII gate clears a 250 KB single-line record within the PreToolUse timeout (${pii_big_elapsed}s)"
else
  not_ok "PII gate clears a 250 KB single-line record within the PreToolUse timeout (exit $status, ${pii_big_elapsed}s)"
  sed 's/^/  stderr: /' "$ERR"
fi

run_expect 0 "PII byte windows preserve UTF-8, caller-locale emails, and failure isolation" \
  sh "$ROOT/tests/pii-utf8.sh"

# --- AGENT_GUARD_PII_SKIP (per-type Tier-1 opt-out) --------------------------
# Tier-1 masking is output-only and never hard-blocks an input, so switching a
# type off cannot weaken the input gate. Tier-2 names are refused outright: that
# gate is fail-closed and must not be turned off from the environment.
pii_skip_cli() { # $1 skip set, $2 text
  printf '%s' "$2" \
    | env AGENT_GUARD_PII_SKIP="$1" "$AG_CLI" pii-filter 2>/dev/null
}

pii_skip_hook() { # $1 skip set, $2 text
  printf '{"tool_name":"Read","tool_input":{"file_path":"m"},"tool_response":%s}' \
    "$(printf '%s' "$2" | jq -Rs .)" \
    | (cd "$TMP_ROOT" && env AGENT_GUARD_PII_SKIP="$1" AGENT_GUARD_PII_HOOK_MODE=mask \
        "$AG_CLI" hook-post-tool 2>/dev/null) \
    | jq -r '.hookSpecificOutput.updatedToolOutput // empty'
}

pii_skip_gate() { # $1 skip set, $2 hook mode, $3 content
  printf '{"tool_name":"Write","tool_input":{"file_path":"a.ts","content":%s}}' \
    "$(printf '%s' "$3" | jq -Rs .)" \
    | env AGENT_GUARD_PII_SKIP="$1" AGENT_GUARD_PII_HOOK_MODE="$2" \
      "$AG_CLI" hook-pre-tool >/dev/null 2>"$ERR"
}

SKIP_SAMPLE='mail x@y.io ip 8.8.8.8 mob 010-1234-5678'

# One type off: that type survives, the other Tier-1 types still mask, and the
# CLI adapter and the hook output masker still agree character for character.
skip_cli=$(pii_skip_cli IP_ADDRESS "$SKIP_SAMPLE")
skip_hook=$(pii_skip_hook IP_ADDRESS "$SKIP_SAMPLE")
if [ "$skip_cli" = 'mail [PII:EMAIL] ip 8.8.8.8 mob [PII:PHONE]' ] \
   && [ "$skip_cli" = "$skip_hook" ]; then
  ok "PII skip IP_ADDRESS keeps IPv4 and both maskers stay in sync"
else
  not_ok "PII skip IP_ADDRESS keeps IPv4 and both maskers stay in sync"
  printf '%s\n' "  cli : $skip_cli" "  hook: $skip_hook"
fi

skip_cli=$(pii_skip_cli 'IP_ADDRESS,PHONE' "$SKIP_SAMPLE")
skip_hook=$(pii_skip_hook 'IP_ADDRESS,PHONE' "$SKIP_SAMPLE")
if [ "$skip_cli" = 'mail [PII:EMAIL] ip 8.8.8.8 mob 010-1234-5678' ] \
   && [ "$skip_cli" = "$skip_hook" ]; then
  ok "PII skip accepts a comma-separated list"
else
  not_ok "PII skip accepts a comma-separated list"
  printf '%s\n' "  cli : $skip_cli" "  hook: $skip_hook"
fi

# Unset and empty are the same thing: mask everything.
skip_cli=$(pii_skip_cli '' "$SKIP_SAMPLE")
if [ "$skip_cli" = 'mail [PII:EMAIL] ip [PII:IP_ADDRESS] mob [PII:PHONE]' ]; then
  ok "PII skip empty masks every type"
else
  not_ok "PII skip empty masks every type"
  printf '%s\n' "  cli : $skip_cli"
fi

# Skipping a Tier-1 type must not touch Tier-2 masking or the input gate.
skip_cli=$(pii_skip_cli 'IP_ADDRESS,PHONE,EMAIL' 'ssn 123-45-6789 rrn 900101-1234567')
if [ "$skip_cli" = 'ssn [PII:SSN] rrn [PII:KR_RRN]' ]; then
  ok "PII skip leaves Tier-2 masking untouched"
else
  not_ok "PII skip leaves Tier-2 masking untouched"
  printf '%s\n' "  cli : $skip_cli"
fi

pii_skip_gate 'IP_ADDRESS,PHONE,EMAIL' mask 'ssn 123-45-6789'
status=$?
if [ "$status" -eq 2 ] && grep -q 'high-sensitivity PII' "$ERR"; then
  ok "PII skip cannot disable the Tier-2 input hard-block"
else
  not_ok "PII skip cannot disable the Tier-2 input hard-block (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# block mode blocks ANY PII, and it derives that from the masker — so a skipped
# type stops blocking there too. That is the documented consequence, not a leak:
# the type is no longer treated as PII at all.
pii_skip_gate IP_ADDRESS block 'ip 8.8.8.8'
status=$?
if [ "$status" -eq 0 ]; then
  ok "PII skip IP_ADDRESS also stops block mode from blocking an IPv4 input"
else
  not_ok "PII skip IP_ADDRESS also stops block mode from blocking an IPv4 input (expected 0, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

pii_skip_gate IP_ADDRESS block 'mail x@y.io'
status=$?
if [ "$status" -eq 2 ]; then
  ok "PII skip IP_ADDRESS leaves block mode blocking other Tier-1 PII"
else
  not_ok "PII skip IP_ADDRESS leaves block mode blocking other Tier-1 PII (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

run_expect 0 "PII settings the guard cannot honor stop every entry point" \
  sh "$ROOT/tests/pii-config.sh"
run_expect 0 "the hook PII request cap is an internal argument; the environment flag is deprecated" \
  sh "$ROOT/tests/pii-hook-request.sh"

# An empty skip set must leave endpoint providers exactly as they were:
# reaching the request (and failing on the unreachable URL) proves the new
# validation did not start rejecting a configuration that used to work.
printf '%s' 'x' \
  | env AGENT_GUARD_PII_PROVIDER=http AGENT_GUARD_PII_REDACT_URL=http://127.0.0.1:1 \
    "$AG_CLI" pii-filter >/dev/null 2>"$ERR"
status=$?
if [ "$status" -eq 2 ] && grep -q 'provider request failed' "$ERR"; then
  ok "an empty PII skip set leaves endpoint providers untouched"
else
  not_ok "an empty PII skip set leaves endpoint providers untouched (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# --- agent-guard exec (shell-escape output masking) --------------------------
run_expect 0 "plaintext framing preserves escaped records, byte boundaries and clean data" \
  "$REAL_SH" "$ROOT/tests/plaintext-framing.sh"
# `agent-guard exec` runs a command and masks secret-like values in its captured
# output before printing. Secret VALUE assembled at runtime from fragments so this
# file never holds a contiguous `token=...`-shaped literal upstream scanners flag.
EXEC_KEY='to''ken='
EXEC_VAL='abcd1234efgh5678ijkl9012mnop3456'
EXEC_LINE="${EXEC_KEY}${EXEC_VAL}"

EXEC_PLACEHOLDERS=$(printf '%s\n%s\n%s\n%s' \
  'API_KEY=example_token' 'TOKEN="Example-Key"' \
  'CLIENT_SECRET=DUMMY_SECRET' 'PASSWORD=not-a-real-password')
exec_out=$("$AG_CLI" exec -- \
  printf '%s' "$EXEC_PLACEHOLDERS" 2>/dev/null)
if [ "$exec_out" = "$EXEC_PLACEHOLDERS" ]; then
  ok "exec leaves exact documentation placeholders visible"
else
  not_ok "exec leaves exact documentation placeholders visible"
  printf '%s\n' "$exec_out" | sed 's/^/  out: /'
fi

EXEC_PLACEHOLDER_LOOKALIKE='API_KEY=example_token_value_long'
exec_out=$("$AG_CLI" exec -- \
  printf '%s' "$EXEC_PLACEHOLDER_LOOKALIKE" 2>/dev/null)
if [ "$exec_out" = 'API_KEY=[REDACTED]' ]; then
  ok "exec still masks a decorated placeholder lookalike"
else
  not_ok "exec still masks a decorated placeholder lookalike"
  printf '%s\n' "$exec_out" | sed 's/^/  out: /'
fi

exec_out=$("$AG_CLI" exec -- printf '%s\n' "$EXEC_LINE" 2>/dev/null)
if printf '%s' "$exec_out" | grep -q '\[REDACTED\]' \
   && ! printf '%s' "$exec_out" | grep -q "$EXEC_VAL"; then
  ok "exec masks a secret in a command's output"
else
  not_ok "exec masks a secret in a command's output"
  printf '%s\n' "  out: $exec_out"
fi

exec_large_started=$(date +%s)
exec_out=$("$AG_CLI" exec -- \
  awk 'BEGIN {
    for (i = 0; i < 10000; i++)
      printf "Authorization: Bearer token-unique-%d-abcdefgh\n", i
  }' 2>/dev/null)
exec_large_status=$?
exec_large_elapsed=$(($(date +%s) - exec_large_started))
if [ "$exec_large_status" -eq 0 ] \
   && [ "$exec_large_elapsed" -lt 15 ] \
   && [ "$exec_out" = "[REDACTED]" ]; then
  ok "exec bounds high-cardinality non-assignment redaction"
else
  not_ok "exec bounds high-cardinality non-assignment redaction (${exec_large_elapsed}s)"
  printf '%s\n' "  out: $exec_out"
fi

EXEC_MULTILINE=$(printf 'PASSWORD="%s\n%s" status=ok' \
  "$DISPLAY_QUOTED_HEAD" "$DISPLAY_QUOTED_TAIL")
exec_out=$("$AG_CLI" exec -- printf '%s\n' "$EXEC_MULTILINE" 2>/dev/null)
exec_expected='PASSWORD="[REDACTED]" status=ok'
if [ "$exec_out" = "$exec_expected" ]; then
  ok "exec masks a multiline quoted assignment as one complete value"
else
  not_ok "exec masks the complete multiline quoted assignment"
  printf '%s\n' "  out: $exec_out"
fi

exec_out=$("$AG_CLI" exec -- \
  printf '%s\n' \
    'PASSWORD=a))) status=available abc ab a ))) PASSWORD=abcdef' 2>/dev/null)
if [ "$exec_out" = \
  'PASSWORD=[REDACTED]))) status=available abc ab a ))) PASSWORD=[REDACTED]' ]; then
  ok "exec scopes a short secret without stranding a longer value"
else
  not_ok "exec avoids short-literal prefix replacement"
  printf '%s\n' "  out: $exec_out"
fi

exec_out=$("$AG_CLI" exec -- \
  printf '%s\n' 'PASSWORD=abc) PASSWORD=abc)evil status=ok' 2>/dev/null)
if [ "$exec_out" = \
  'PASSWORD=[REDACTED]) PASSWORD=[REDACTED] status=ok' ]; then
  ok "exec requires a boundary after a contextual token"
else
  not_ok "exec does not strand a longer assignment suffix"
  printf '%s\n' "  out: $exec_out"
fi

exec_out=$("$AG_CLI" exec -- \
  printf 'PASSWORD=abc)\nstatus=available\n' 2>/dev/null)
exec_expected=$(printf 'PASSWORD=[REDACTED])\nstatus=available')
if [ "$exec_out" = "$exec_expected" ]; then
  ok "exec treats a newline as a contextual token boundary"
else
  not_ok "exec masks a short secret at physical line end"
  printf '%s\n' "  out: $exec_out"
fi

exec_out=$("$AG_CLI" exec -- \
  printf '%s\n' "$DISPLAY_SHARED_LINE" 2>/dev/null)
if [ "$exec_out" = \
  'PASSWORD=[REDACTED]) API_TOKEN="[REDACTED]" status=ok' ]; then
  ok "exec keeps contextual and ordinary meanings for one literal"
else
  not_ok "exec masks a shared contextual and quoted literal"
  printf '%s\n' "  out: $exec_out"
fi

EXEC_FRAMED_SECRET=$(printf 'abcd\036efgh\037tail')
exec_out=$("$AG_CLI" exec -- \
  printf 'PASSWORD=%s\n' "$EXEC_FRAMED_SECRET" 2>/dev/null)
if [ "$exec_out" = 'PASSWORD=[REDACTED]' ]; then
  ok "exec treats framed control bytes as secret data"
else
  not_ok "exec does not lose framed control bytes during masking"
  printf '%s' "$exec_out" | LC_ALL=C od -An -tx1c | sed 's/^/  hex: /'
fi

# Plaintext replacement must not transcode unrelated non-UTF-8 bytes when a
# later credential triggers redaction.
"$AG_CLI" exec -- sh -c \
  'printf "\377\nPASSWORD=%s\n" "$1"' _ "$EXEC_VAL" >"$OUT" 2>/dev/null
exec_first_byte=$(LC_ALL=C od -An -tx1 "$OUT" | awk 'NR == 1 { print $1 }')
if [ "$exec_first_byte" = ff ] \
   && grep -a -q '\[REDACTED\]' "$OUT" \
   && ! grep -a -Fq "$EXEC_VAL" "$OUT"; then
  ok "exec preserves unrelated non-UTF-8 bytes while masking a secret"
else
  not_ok "exec keeps plaintext redaction byte-preserving"
  LC_ALL=C od -An -tx1 "$OUT" | sed 's/^/  hex: /'
fi

# Detection must also stay byte-exact when the invalid byte is part of the
# assignment value rather than unrelated output.
"$AG_CLI" exec -- sh -c \
  'printf "PASSWORD=\"abc\377defghijklmnop\" status=ok\n"' >"$OUT" 2>/dev/null
exec_out=$(LC_ALL=C sed -n '1p' "$OUT")
if [ "$exec_out" = 'PASSWORD="[REDACTED]" status=ok' ]; then
  ok "exec masks a secret containing a non-UTF-8 byte"
else
  not_ok "exec keeps secret detection byte-preserving"
  LC_ALL=C od -An -tx1 "$OUT" | sed 's/^/  hex: /'
fi

# Invalid UTF-8 disables the lossy JSON assignment pass. If the byte-preserving
# path cannot allocate its secret-record file, it must mask the complete output
# instead of silently skipping the only assignment detector that can match it.
NO_MKTEMP_BIN="$TMP_ROOT/no-mktemp-bin"
mkdir -p "$NO_MKTEMP_BIN"
printf '%s\n' '#!/bin/sh' 'exit 1' >"$NO_MKTEMP_BIN/mktemp"
chmod +x "$NO_MKTEMP_BIN/mktemp"
PATH="$NO_MKTEMP_BIN:$PATH" \
  "$AG_CLI" exec -- sh -c \
    'printf "PASSWORD=abcdefgh\377ijklmnop\n"' >"$OUT" 2>/dev/null
exec_out=$(LC_ALL=C sed -n '1p' "$OUT")
if [ "$exec_out" = '[REDACTED]' ]; then
  ok "exec fails closed when raw-byte temp allocation fails"
else
  not_ok "exec leaks invalid-byte assignments when temp allocation fails"
  LC_ALL=C od -An -tx1 "$OUT" | sed 's/^/  hex: /'
fi

"$AG_CLI" exec -- sh -c \
  'printf "\377\nPASSWORD=)))) benign=))) PASSWORD=off\n"' >"$OUT" 2>/dev/null
exec_first_byte=$(LC_ALL=C od -An -tx1 "$OUT" | awk 'NR == 1 { print $1 }')
exec_last_line=$(LC_ALL=C sed -n '2p' "$OUT")
if [ "$exec_first_byte" = ff ] \
   && [ "$exec_last_line" = \
     'PASSWORD=[REDACTED])))) benign=))) PASSWORD=off' ]; then
  ok "exec scopes an all-closer secret on the raw byte path"
else
  not_ok "exec preserves unrelated punctuation and values on the raw byte path"
  LC_ALL=C od -An -tx1 "$OUT" | sed 's/^/  hex: /'
fi

"$AG_CLI" exec -- sh -c \
  'printf "\377\nPASSWORD=abc) PASSWORD=abc)evil status=ok\n"' >"$OUT" 2>/dev/null
exec_first_byte=$(LC_ALL=C od -An -tx1 "$OUT" | awk 'NR == 1 { print $1 }')
exec_last_line=$(LC_ALL=C sed -n '2p' "$OUT")
if [ "$exec_first_byte" = ff ] \
   && [ "$exec_last_line" = \
     'PASSWORD=[REDACTED]) PASSWORD=[REDACTED] status=ok' ]; then
  ok "exec enforces a contextual boundary on the raw byte path"
else
  not_ok "exec raw masking does not strand a longer assignment suffix"
  LC_ALL=C od -An -tx1 "$OUT" | sed 's/^/  hex: /'
fi

# The raw-probe END terminates an unterminated quote for a capture that exceeded
# the byte cap and held invalid UTF-8. It has to honour the status-label gate
# like every other termination, or a large prose tail is replaced wholesale.
exec_raw_prose=$(printf 'error: %s: "authentication is disabled' password)
"$AG_CLI" exec -- sh -c \
  'printf "\377\n"; i=0; while [ $i -lt 2200 ]; do printf "filler line %s of ordinary output text here to pad the capture\n" "$i"; i=$((i+1)); done; printf "error: %s: \"authentication is disabled" password' \
  >"$OUT" 2>/dev/null
exec_raw_tail=$(LC_ALL=C tail -n 1 "$OUT")
if [ "$exec_raw_tail" = "$exec_raw_prose" ]; then
  ok "#156 exec raw-probe termination leaves a status-label prose tail visible"
else
  not_ok "#156 exec raw-probe termination leaves a status-label prose tail visible"
  printf '  tail: %s\n' "$exec_raw_tail"
fi

exec_raw_secret=$(printf '%s%s' 'hunter2-' 'long-value')
"$AG_CLI" exec -- sh -c \
  'printf "\377\n"; i=0; while [ $i -lt 2200 ]; do printf "filler line %s of ordinary output text here to pad the capture\n" "$i"; i=$((i+1)); done; printf "error: %s: \"%s" password "hunter2-long-value"' \
  >"$OUT" 2>/dev/null
if LC_ALL=C grep -q '\[REDACTED\]' "$OUT" \
   && ! LC_ALL=C grep -Fq "$exec_raw_secret" "$OUT"; then
  ok "#156 exec raw-probe termination still masks a credential tail"
else
  not_ok "#156 exec raw-probe termination still masks a credential tail"
  LC_ALL=C tail -n 1 "$OUT" | sed 's/^/  tail: /'
fi

"$AG_CLI" exec -- sh -c \
  'printf "\377\nPASSWORD=abc)\nstatus=available\n"' >"$OUT" 2>/dev/null
exec_first_byte=$(LC_ALL=C od -An -tx1 "$OUT" | awk 'NR == 1 { print $1 }')
exec_second_line=$(LC_ALL=C sed -n '2p' "$OUT")
exec_third_line=$(LC_ALL=C sed -n '3p' "$OUT")
if [ "$exec_first_byte" = ff ] \
   && [ "$exec_second_line" = 'PASSWORD=[REDACTED])' ] \
   && [ "$exec_third_line" = 'status=available' ]; then
  ok "exec accepts a raw newline as a contextual token boundary"
else
  not_ok "exec raw masking catches a short secret at physical line end"
  LC_ALL=C od -An -tx1 "$OUT" | sed 's/^/  hex: /'
fi

"$AG_CLI" exec -- sh -c \
  'printf "\377\n%s\n" "$1"' _ "$DISPLAY_SHARED_LINE" >"$OUT" 2>/dev/null
exec_first_byte=$(LC_ALL=C od -An -tx1 "$OUT" | awk 'NR == 1 { print $1 }')
exec_last_line=$(LC_ALL=C sed -n '2p' "$OUT")
if [ "$exec_first_byte" = ff ] \
   && [ "$exec_last_line" = \
     'PASSWORD=[REDACTED]) API_TOKEN="[REDACTED]" status=ok' ]; then
  ok "exec raw masking keeps contextual and ordinary meanings for one literal"
else
  not_ok "exec raw masking preserves both shared-literal records"
  LC_ALL=C od -An -tx1 "$OUT" | sed 's/^/  hex: /'
fi

"$AG_CLI" exec -- sh -c \
  'printf "\377\nPASSWORD=abcd\036efgh\037tail\n"' >"$OUT" 2>/dev/null
exec_first_byte=$(LC_ALL=C od -An -tx1 "$OUT" | awk 'NR == 1 { print $1 }')
exec_last_line=$(LC_ALL=C sed -n '2p' "$OUT")
if [ "$exec_first_byte" = ff ] \
   && [ "$exec_last_line" = 'PASSWORD=[REDACTED]' ]; then
  ok "exec raw masking treats framed control bytes as secret data"
else
  not_ok "exec raw masking preserves framed control bytes"
  LC_ALL=C od -An -tx1 "$OUT" | sed 's/^/  hex: /'
fi

exec_out=$("$AG_CLI" exec -- \
  printf '%s\n' 'PASSWORD=[REDACTED]' 2>/dev/null)
if [ "$exec_out" = 'PASSWORD=[REDACTED]' ]; then
  ok "exec keeps an existing redaction sentinel idempotent"
else
  not_ok "exec does not corrupt an existing redaction sentinel"
  printf '%s\n' "  out: $exec_out"
fi

"$AG_CLI" exec -- sh -c \
  'printf "\377\nPASSWORD=[REDACTED]\n"' >"$OUT" 2>/dev/null
exec_first_byte=$(LC_ALL=C od -An -tx1 "$OUT" | awk 'NR == 1 { print $1 }')
exec_last_line=$(LC_ALL=C sed -n '2p' "$OUT")
if [ "$exec_first_byte" = ff ] \
   && [ "$exec_last_line" = 'PASSWORD=[REDACTED]' ]; then
  ok "exec keeps a redaction sentinel idempotent on the raw byte path"
else
  not_ok "exec does not corrupt a redaction sentinel on the raw byte path"
  LC_ALL=C od -An -tx1 "$OUT" | sed 's/^/  hex: /'
fi

INVALID_PRINTENV_VAL=$(printf 'abc\377defghijklmnop')
DEMO_TOKEN="${INVALID_PRINTENV_VAL}" \
  "$AG_CLI" exec -- printenv DEMO_TOKEN >"$OUT" 2>/dev/null
if [ "$(cat "$OUT")" = '[REDACTED]' ]; then
  ok "exec masks an invalid-byte printenv value by secret-bearing name"
else
  not_ok "exec does not leak an invalid-byte printenv value"
  LC_ALL=C od -An -tx1 "$OUT" | sed 's/^/  hex: /'
fi

PRINTENV_PUBLIC='public-value' DEMO_TOKEN="${INVALID_PRINTENV_VAL}" \
  "$AG_CLI" exec -- \
    printenv DEMO_TOKEN PRINTENV_PUBLIC >"$OUT" 2>/dev/null
if [ "$(cat "$OUT")" = '[REDACTED]' ]; then
  ok "exec conservatively masks multi-name invalid-byte printenv output"
else
  not_ok "exec does not leak invalid bytes from multi-name printenv"
  LC_ALL=C od -An -tx1 "$OUT" | sed 's/^/  hex: /'
fi

# One invalid byte can force the raw fallback. Bound secret-bearing assignment
# dumps without hiding equally large benign binary-ish output.
run_expect 0 "exec raw probe failures preserve fail-closed output and command status" \
  sh "$ROOT/tests/exec-raw-probe-failure.sh"
run_expect 0 "exec framing boundary failures preserve fail-closed output and command status" \
  sh "$ROOT/tests/exec-framing-boundary.sh"
"$AG_CLI" exec -- sh -c '
  printf "\377\n"
  awk "BEGIN { for (i = 0; i < 5000; i++) print \"PASSWORD=value-1234567890-\" i }"
' >"$OUT" 2>/dev/null
if [ "$(cat "$OUT")" = '[REDACTED]' ]; then
  ok "exec conservatively bounds oversized invalid-byte output"
else
  not_ok "exec bounds the invalid-byte redaction fallback"
  LC_ALL=C wc -c "$OUT" | sed 's/^/  bytes: /'
fi

"$AG_CLI" exec -- sh -c '
  printf "\377\n"
  awk "BEGIN { for (i = 0; i < 70000; i++) printf \"x\" }"
' >"$OUT" 2>/dev/null
exec_first_byte=$(LC_ALL=C od -An -tx1 "$OUT" | awk 'NR == 1 { print $1 }')
if [ "$exec_first_byte" = ff ] \
   && [ "$(LC_ALL=C wc -c <"$OUT" | tr -d ' ')" -gt 65536 ] \
   && ! grep -a -q '\[REDACTED\]' "$OUT"; then
  ok "exec preserves oversized invalid-byte output without secret records"
else
  not_ok "exec does not over-mask oversized benign invalid-byte output"
  LC_ALL=C wc -c "$OUT" | sed 's/^/  bytes: /'
fi

# The raw-byte probe follows the same short-value eligibility rule. Preserve
# the complete invalid-byte capture instead of replacing it with one sentinel.
"$AG_CLI" exec -- sh -c '
  printf "\377\nTOKEN=1\n"
  awk "BEGIN { for (i = 0; i < 70000; i++) printf \"y\" }"
' >"$OUT" 2>/dev/null
exec_first_byte=$(LC_ALL=C od -An -tx1 "$OUT" | awk 'NR == 1 { print $1 }')
if [ "$exec_first_byte" = ff ] \
   && grep -a -q '^TOKEN=1$' "$OUT" \
   && [ "$(LC_ALL=C wc -c <"$OUT" | tr -d ' ')" -gt 65536 ] \
   && ! grep -a -q '\[REDACTED\]' "$OUT"; then
  ok "exec raw probe ignores ineligible short assignments"
else
  not_ok "exec raw probe over-masks an ineligible short assignment"
  LC_ALL=C wc -c "$OUT" | sed 's/^/  bytes: /'
fi

# As above, a structural closer permits an exact assignment-token mapping.
# The raw probe must keep detecting it so invalid-byte fallback cannot leak it.
"$AG_CLI" exec -- sh -c '
  printf "\377\nTOKEN=123}\n"
  awk "BEGIN { for (i = 0; i < 70000; i++) printf \"z\" }"
' >"$OUT" 2>/dev/null
if [ "$(cat "$OUT")" = '[REDACTED]' ]; then
  ok "exec raw probe retains eligible contextual short mappings"
else
  not_ok "exec raw probe preserves contextual short-value detection"
  LC_ALL=C wc -c "$OUT" | sed 's/^/  bytes: /'
fi

# The oversized raw probe must keep one quote state across physical records.
# A sanitized-looking prefix is not proof that a multiline continuation is safe.
"$AG_CLI" exec -- sh -c '
  printf "PASSWORD=\"[REDACTED]\n"
  printf "credential-continuation-should-not-leak"
  awk "BEGIN { for (i = 0; i < 70000; i++) printf \"x\" }"
  printf "\377\n"
' >"$OUT" 2>/dev/null
if [ "$(cat "$OUT")" = '[REDACTED]' ]; then
  ok "exec raw probe retains multiline quote state across records"
else
  not_ok "exec raw probe does not trust a sanitized multiline prefix"
  LC_ALL=C wc -c "$OUT" | sed 's/^/  bytes: /'
fi

"$AG_CLI" exec -- sh -c '
  printf "\377\n"
  awk "BEGIN { for (i = 0; i < 5000; i++) print \"PASSWORD=[REDACTED]\" }"
' >"$OUT" 2>/dev/null
if [ "$(grep -ac '^PASSWORD=\[REDACTED\]$' "$OUT")" -eq 5000 ]; then
  ok "exec keeps oversized invalid-byte redaction sentinels idempotent"
else
  not_ok "exec does not treat sanitized oversized output as a new secret"
  LC_ALL=C wc -c "$OUT" | sed 's/^/  bytes: /'
fi

"$AG_CLI" exec -- sh -c '
  printf "\377\n"
  awk "BEGIN {
    for (i = 0; i < 5000; i++)
      print \"error: password: authentication is disabled\"
  }"
' >"$OUT" 2>/dev/null
if [ "$(grep -ac '^error: password: authentication is disabled$' "$OUT")" -eq 5000 ]; then
  ok "exec preserves oversized invalid-byte prose metadata"
else
  not_ok "exec does not over-mask oversized invalid-byte prose metadata"
  LC_ALL=C wc -c "$OUT" | sed 's/^/  bytes: /'
fi

# `printenv NAME` emits a bare value. Preserve the variable-name context so a
# low-entropy or documented fake value under a secret-bearing key is still
# masked by exec and by the Claude command wrapper.
PRINTENV_KEY='DEMO_TOKEN'
# Keep the value deliberately non-vendor-shaped: this regression proves that
# the variable name supplies the missing secret context for bare printenv output.
PRINTENV_VAL='documented-fake-printenv-value-123456'
exec_printenv=$(DEMO_TOKEN="${PRINTENV_VAL}" "$AG_CLI" exec -- printenv "$PRINTENV_KEY" 2>/dev/null)
if printf '%s' "$exec_printenv" | grep -q '\[REDACTED\]' \
   && ! printf '%s' "$exec_printenv" | grep -q "$PRINTENV_VAL"; then
  ok "exec masks a bare printenv value using its variable-name context"
else
  not_ok "exec masks a bare printenv value using its variable-name context"
  printf '%s\n' "  out: $exec_printenv"
fi

# Keep the captured JSON response out of argv: quote-heavy values can remain
# below the plaintext cap while their JSON encoding exceeds Linux MAX_ARG_STRLEN.
PRINTENV_QUOTE_VAL=$(awk 'BEGIN { for (i = 0; i < 70000; i++) printf "\"" }')
PASSWORD="${PRINTENV_QUOTE_VAL}" \
  "$AG_CLI" exec -- printenv PASSWORD >"$OUT" 2>/dev/null
if [ "$(cat "$OUT")" = '[REDACTED]' ]; then
  ok "exec streams a quote-heavy printenv response into jq"
else
  not_ok "exec does not leak printenv output whose JSON exceeds one argv entry"
  LC_ALL=C wc -c "$OUT" | sed 's/^/  bytes: /'
fi

# The special detector must not replay a large original argv into jq or pass
# its much larger recognized-probe JSON through one argv entry. Both the BSD
# and GNU printenv output models stay below the plaintext cap here.
awk 'BEGIN { for (i = 0; i < 50000; i++) print "PASSWORD" }' \
  | PASSWORD=abcd xargs -s 524288 -n 50000 \
      "$AG_CLI" exec -- printenv >"$OUT" 2>/dev/null
if [ "$(cat "$OUT")" = '[REDACTED]' ]; then
  ok "exec streams high-cardinality printenv metadata off argv"
else
  not_ok "exec leaks when repeated printenv metadata exceeds one argv entry"
  LC_ALL=C wc -c "$OUT" | sed 's/^/  bytes: /'
fi

# Repeated arguments must reference one environment value rather than copying
# it into every metadata entry. A BSD-style printenv emits only the first value;
# the GNU model is much larger than the bounded capture and must not be joined.
BSD_PRINTENV_DIR="$TMP_ROOT/bsd-printenv"
BSD_PRINTENV="$BSD_PRINTENV_DIR/printenv"
mkdir -p "$BSD_PRINTENV_DIR"
cat >"$BSD_PRINTENV" <<'STUB'
#!/bin/sh
[ "$#" -gt 0 ] || exit 1
exec "${REAL_PRINTENV:?}" "$1"
STUB
chmod +x "$BSD_PRINTENV"
PRINTENV_LARGE_REPEAT_VAL=$(awk '
  BEGIN { for (i = 0; i < 100000; i++) printf "a" }
')
printenv_repeat_started=$(date +%s)
awk 'BEGIN { for (i = 0; i < 10000; i++) print "PASSWORD" }' \
  | REAL_PRINTENV=$(command -v printenv) \
      PASSWORD="${PRINTENV_LARGE_REPEAT_VAL}" \
      xargs -s 262144 -n 10000 \
        "$AG_CLI" exec -- "$BSD_PRINTENV" \
        >"$OUT" 2>/dev/null
printenv_repeat_status=$?
printenv_repeat_elapsed=$(($(date +%s) - printenv_repeat_started))
if [ "$printenv_repeat_status" -eq 0 ] \
   && [ "$printenv_repeat_elapsed" -lt 15 ] \
   && [ "$(cat "$OUT")" = '[REDACTED]' ]; then
  ok "exec bounds repeated large printenv values under BSD semantics"
else
  not_ok "exec amplifies repeated printenv values (${printenv_repeat_elapsed}s)"
  LC_ALL=C wc -c "$OUT" | sed 's/^/  bytes: /'
fi

# GNU shell capture ignores trailing empty and newline-only values. Do not
# materialize them merely because the BSD capture has the same bounded length.
PRINTENV_SHORT_SECRET='abcd'
PRINTENV_NEWLINE_ONLY_VAL=$(awk '
  BEGIN {
    for (i = 0; i < 100000; i++) printf "\n"
    printf "x"
  }
')
PRINTENV_NEWLINE_ONLY_VAL=${PRINTENV_NEWLINE_ONLY_VAL%x}
printenv_newline_repeat_started=$(date +%s)
{
  printf '%s\n' PASSWORD
  awk 'BEGIN { for (i = 0; i < 4000; i++) print "BLANK_LINES" }'
} \
  | REAL_PRINTENV=$(command -v printenv) \
      PASSWORD="${PRINTENV_SHORT_SECRET}" \
      BLANK_LINES="${PRINTENV_NEWLINE_ONLY_VAL}" \
      xargs -s 196608 -n 4001 \
        "$AG_CLI" exec -- "$BSD_PRINTENV" \
        >"$OUT" 2>/dev/null
printenv_newline_repeat_status=$?
printenv_newline_repeat_elapsed=$(($(date +%s) - printenv_newline_repeat_started))
if [ "$printenv_newline_repeat_status" -eq 0 ] \
   && [ "$printenv_newline_repeat_elapsed" -lt 15 ] \
   && [ "$(cat "$OUT")" = '[REDACTED]' ]; then
  ok "exec bounds trailing newline-only GNU model values"
else
  not_ok "exec amplifies trailing newline-only GNU values (${printenv_newline_repeat_elapsed}s)"
  LC_ALL=C wc -c "$OUT" | sed 's/^/  bytes: /'
fi

# A special-detector failure occurs inside a producer group piped into the
# record bundler. Preserve that failure as a whole-leaf sentinel rather than
# allowing the successful bundler to convert an empty stream into no findings.
FAIL_PRINTENV_JQ_DIR="$TMP_ROOT/fail-printenv-jq"
FAIL_PRINTENV_JQ="$FAIL_PRINTENV_JQ_DIR/jq"
mkdir -p "$FAIL_PRINTENV_JQ_DIR"
{
  printf '%s\n' '#!/bin/sh'
  printf '%s\n' 'case " $* " in'
  printf '%s\n' '  *"unterminated printenv argument stream"*) exit 2 ;;'
  printf '%s\n' 'esac'
  printf '%s\n' 'exec "${AGENT_GUARD_TEST_REAL_JQ:?}" "$@"'
} >"$FAIL_PRINTENV_JQ"
chmod +x "$FAIL_PRINTENV_JQ"
PASSWORD=abcd PATH="$FAIL_PRINTENV_JQ_DIR:$PATH" \
  AGENT_GUARD_TEST_REAL_JQ="$REAL_JQ" \
  "$AG_CLI" exec -- printenv PASSWORD >"$OUT" 2>/dev/null
if [ "$(cat "$OUT")" = '[REDACTED]' ]; then
  ok "exec fail-closes a printenv detector pipeline failure"
else
  not_ok "exec loses a printenv detector failure behind the record bundler"
  printf '%s\n' "  out: $(cat "$OUT")"
fi

exec_printenv=$(DEMO_TOKEN="${PRINTENV_VAL}" \
  "$AG_CLI" exec -- printenv -- "$PRINTENV_KEY" 2>/dev/null)
if [ "$exec_printenv" = '[REDACTED]' ]; then
  ok "exec masks a bare printenv value after an option terminator"
else
  not_ok "exec preserves printenv variable context after an option terminator"
  printf '%s\n' "  out: $exec_printenv"
fi

PRINTENV_QUOTED_KEY='TRUNCATED_PASSWORD'
PRINTENV_QUOTED_VAL="\"${DISPLAY_QUOTED_HEAD}-${DISPLAY_QUOTED_TAIL}"
exec_printenv=$(TRUNCATED_PASSWORD="${PRINTENV_QUOTED_VAL}" \
  "$AG_CLI" exec -- printenv "$PRINTENV_QUOTED_KEY" 2>/dev/null)
if [ "$exec_printenv" = '[REDACTED]' ]; then
  ok "exec masks a complete unterminated quoted printenv value"
else
  not_ok "exec matches the reconstructed printenv secret to the captured output"
  printf '%s\n' "  out: $exec_printenv"
fi

PRINTENV_LEADING_VAL=$(printf '\n%s-%s' "$DISPLAY_QUOTED_HEAD" "$DISPLAY_QUOTED_TAIL")
PRINTENV_INTERNAL_VAL=$(printf '%s\n%s' "$DISPLAY_QUOTED_HEAD" "$DISPLAY_QUOTED_TAIL")
PRINTENV_TRAILING_VAL=$(printf '%s-%s\nx' "$DISPLAY_QUOTED_HEAD" "$DISPLAY_QUOTED_TAIL")
PRINTENV_TRAILING_VAL=${PRINTENV_TRAILING_VAL%x}
for PRINTENV_MULTILINE_VAL in \
  "$PRINTENV_LEADING_VAL" "$PRINTENV_INTERNAL_VAL" "$PRINTENV_TRAILING_VAL"; do
  exec_printenv=$(DEMO_TOKEN="${PRINTENV_MULTILINE_VAL}" \
    "$AG_CLI" exec -- printenv DEMO_TOKEN 2>/dev/null)
  if [ "$exec_printenv" = '[REDACTED]' ]; then
    ok "exec masks a newline-bearing printenv value as one complete secret"
  else
    not_ok "exec preserves the complete newline-bearing printenv value"
    printf '%s\n' "  out: $exec_printenv"
  fi
done

PRINTENV_SECOND_KEY='SECONDARY_PASSWORD'
PRINTENV_SECOND_VAL="${DISPLAY_QUOTED_TAIL}-${DISPLAY_QUOTED_HEAD}"
printenv_raw=$(DEMO_TOKEN="${PRINTENV_VAL}" SECONDARY_PASSWORD="${PRINTENV_SECOND_VAL}" \
  printenv "$PRINTENV_KEY" AGENT_GUARD_TEST_UNSET_PASSWORD "$PRINTENV_SECOND_KEY" \
  2>/dev/null)
printenv_raw_status=$?
exec_printenv=$(DEMO_TOKEN="${PRINTENV_VAL}" SECONDARY_PASSWORD="${PRINTENV_SECOND_VAL}" \
  "$AG_CLI" exec -- \
    printenv "$PRINTENV_KEY" AGENT_GUARD_TEST_UNSET_PASSWORD "$PRINTENV_SECOND_KEY" \
    2>/dev/null)
exec_printenv_status=$?
printenv_gnu_output=$(printf '%s\n%s' "$PRINTENV_VAL" "$PRINTENV_SECOND_VAL")
case "$printenv_raw" in
  "$PRINTENV_VAL") exec_expected='[REDACTED]' ;;
  "$printenv_gnu_output") exec_expected=$(printf '[REDACTED]\n[REDACTED]') ;;
  *) exec_expected='unexpected-printenv-output' ;;
esac
if [ "$exec_printenv" = "$exec_expected" ] \
   && [ "$exec_printenv_status" -eq "$printenv_raw_status" ]; then
  ok "exec follows host printenv argument semantics and masks every emitted value"
else
  not_ok "exec preserves host printenv argument and exit-status behavior"
  printf '%s\n' "  raw: $printenv_raw (status $printenv_raw_status)"
  printf '%s\n' "  out: $exec_printenv (status $exec_printenv_status)"
fi

printenv_fixture_dir="$TESTTMP/gnu-printenv"
mkdir -p "$printenv_fixture_dir"
cat >"$printenv_fixture_dir/printenv" <<'STUB'
#!/bin/sh
status=0
for name in "$@"; do
  "$REAL_PRINTENV" "$name" || status=1
done
exit "$status"
STUB
chmod +x "$printenv_fixture_dir/printenv"
PRINTENV_PREFIX_VAL=$(printf '%s\nx' "$DISPLAY_QUOTED_HEAD")
PRINTENV_PREFIX_VAL=${PRINTENV_PREFIX_VAL%x}
PRINTENV_PUBLIC_VAL=$DISPLAY_QUOTED_HEAD
exec_printenv=$(REAL_PRINTENV=$(command -v printenv) \
  FIRST_TOKEN="${PRINTENV_PREFIX_VAL}" PUBLIC_INFO="${PRINTENV_PUBLIC_VAL}" \
  "$AG_CLI" exec -- \
    "$printenv_fixture_dir/printenv" FIRST_TOKEN PUBLIC_INFO 2>/dev/null)
exec_expected=$(printf '[REDACTED]\n%s' "$PRINTENV_PUBLIC_VAL")
if [ "$exec_printenv" = "$exec_expected" ]; then
  ok "exec does not over-mask a later benign printenv value with a stripped prefix"
else
  not_ok "exec strips trailing newlines only when the full secret was not emitted"
  printf '%s\n' "  out: $exec_printenv"
fi

# A trailing empty GNU value is removed by shell capture together with the
# secret value's trailing newline. Match the secret's trimmed form in that
# last content-bearing position rather than leaking the low-entropy value.
PRINTENV_TRAILING_SECRET=$(printf 'abcd\nx')
PRINTENV_TRAILING_SECRET=${PRINTENV_TRAILING_SECRET%x}
exec_printenv=$(REAL_PRINTENV=$(command -v printenv) \
  PUBLIC_INFO=x PASSWORD="${PRINTENV_TRAILING_SECRET}" EMPTY='' \
  "$AG_CLI" exec -- \
    "$printenv_fixture_dir/printenv" PUBLIC_INFO PASSWORD EMPTY 2>/dev/null)
exec_expected=$(printf 'x\n[REDACTED]')
if [ "$exec_printenv" = "$exec_expected" ]; then
  ok "exec masks a GNU secret before a trailing empty value"
else
  not_ok "exec leaks a GNU secret whose newline precedes a trailing empty value"
  printf '%s\n' "  out: $exec_printenv"
fi

exec_printenv=$(EMPTY_PASSWORD='' \
  "$AG_CLI" exec -- printenv EMPTY_PASSWORD 2>/dev/null)
exec_printenv_status=$?
if [ "$exec_printenv_status" -eq 0 ] && [ -z "$exec_printenv" ]; then
  ok "exec leaves an empty requested printenv value empty"
else
  not_ok "exec preserves an empty printenv value and exit status"
  printf '%s\n' "  out: $exec_printenv (status $exec_printenv_status)"
fi

# Exit-code passthrough: the wrapped command's status propagates.
"$AG_CLI" exec -- sh -c 'exit 7' >/dev/null 2>&1
if [ "$?" -eq 7 ]; then
  ok "exec propagates the wrapped command's exit code (7)"
else
  not_ok "exec propagates the wrapped command's exit code (7)"
fi

exec_hi=$("$AG_CLI" exec -- printf hi 2>/dev/null)
exec_hi_status=$?
if [ "$exec_hi_status" -eq 0 ] && [ "$exec_hi" = "hi" ]; then
  ok "exec prints clean output and exits 0"
else
  not_ok "exec prints clean output and exits 0 (out=$exec_hi status=$exec_hi_status)"
fi

# A leading `--` is stripped; with no command, usage goes to stderr and exit is 2.
"$AG_CLI" exec >"$OUT" 2>"$ERR"
if [ "$?" -eq 2 ] && grep -q 'Usage:' "$ERR"; then
  ok "exec with no command prints usage to stderr and exits 2"
else
  not_ok "exec with no command prints usage to stderr and exits 2"
fi

# AGENT_GUARD_OUTPUT_REDACT=off disables secret redaction (raw passthrough).
exec_off=$(AGENT_GUARD_OUTPUT_REDACT=off "$AG_CLI" exec -- printf '%s\n' "$EXEC_LINE" 2>/dev/null)
if printf '%s' "$exec_off" | grep -q "$EXEC_VAL" \
   && ! printf '%s' "$exec_off" | grep -q '\[REDACTED\]'; then
  ok "exec with AGENT_GUARD_OUTPUT_REDACT=off passes the secret through unmasked"
else
  not_ok "exec with AGENT_GUARD_OUTPUT_REDACT=off passes the secret through unmasked"
  printf '%s\n' "  out: $exec_off"
fi

# PII masking composes when AGENT_GUARD_PII_HOOK_MODE=mask.
exec_pii=$(AGENT_GUARD_PII_HOOK_MODE=mask "$AG_CLI" exec -- printf 'ssn 123-45-6789\n' 2>/dev/null)
if printf '%s' "$exec_pii" | grep -q '\[PII:SSN\]' \
   && ! printf '%s' "$exec_pii" | grep -q '123-45-6789'; then
  ok "exec masks PII when AGENT_GUARD_PII_HOOK_MODE=mask"
else
  not_ok "exec masks PII when AGENT_GUARD_PII_HOOK_MODE=mask"
  printf '%s\n' "  out: $exec_pii"
fi

# --- agent-guard shell-init (rc snippet) -------------------------------------
# The emitted snippet must define `agx` and parse cleanly in the target shell.
shellinit_bash=$("$AG_CLI" shell-init --bash 2>/dev/null)
if printf '%s' "$shellinit_bash" | grep -q 'agx()'; then
  ok "shell-init --bash defines the agx wrapper"
else
  not_ok "shell-init --bash defines the agx wrapper"
fi
if printf '%s\n' "$shellinit_bash" | sh -n - 2>"$ERR"; then
  ok "shell-init --bash snippet parses under sh -n"
else
  not_ok "shell-init --bash snippet parses under sh -n"
  sed 's/^/  stderr: /' "$ERR"
fi

if command -v zsh >/dev/null 2>&1; then
  if "$AG_CLI" shell-init --zsh 2>/dev/null | zsh -n - 2>"$ERR"; then
    ok "shell-init --zsh snippet parses under zsh -n"
  else
    not_ok "shell-init --zsh snippet parses under zsh -n"
    sed 's/^/  stderr: /' "$ERR"
  fi
else
  say "zsh not available; skipped shell-init --zsh parse test"
fi

# With no flag, shell-init emits an auto snippet that detects the shell at
# SOURCE time — it must carry BOTH hooks and still parse under sh -n.
shellinit_auto=$("$AG_CLI" shell-init 2>/dev/null)
if printf '%s' "$shellinit_auto" | grep -q 'ZSH_VERSION' \
   && printf '%s' "$shellinit_auto" | grep -q 'BASH_VERSION'; then
  ok "shell-init (auto) emits a source-time shell detector"
else
  not_ok "shell-init (auto) emits a source-time shell detector"
fi
if printf '%s\n' "$shellinit_auto" | sh -n - 2>"$ERR"; then
  ok "shell-init (auto) snippet parses under sh -n"
else
  not_ok "shell-init (auto) snippet parses under sh -n"
  sed 's/^/  stderr: /' "$ERR"
fi

# The bash hook must CHAIN onto a pre-existing DEBUG trap, not clobber it. The
# install is deferred to PROMPT_COMMAND, so simulate the first prompt tick by
# eval-ing PROMPT_COMMAND at top level (where the trap is actually visible).
printf '%s\n' "$shellinit_bash" > "$TESTTMP/shellinit.sh"
chain_out=$(bash -c '
  trap "true PRIOR_MARKER" DEBUG
  __agentguard_nudge() { :; }
  . "$1"
  eval "${PROMPT_COMMAND:-:}"   # first prompt: deferred installer runs, chains
  case "$(trap -p DEBUG)" in *PRIOR_MARKER*) m=kept ;; *) m=lost ;; esac
  case "$(trap -p DEBUG)" in *__agentguard_nudge*) n=chained ;; *) n=missing ;; esac
  printf "%s-%s\n" "$m" "$n"
' _ "$TESTTMP/shellinit.sh" 2>/dev/null)
if [ "$chain_out" = kept-chained ]; then
  ok "shell-init bash hook chains onto an existing DEBUG trap"
else
  not_ok "shell-init bash hook chains onto an existing DEBUG trap (got: $chain_out)"
fi
# With no pre-existing DEBUG trap, the deferred installer still installs cleanly.
fresh_out=$(bash -c '
  __agentguard_nudge() { :; }
  . "$1"
  eval "${PROMPT_COMMAND:-:}"
  case "$(trap -p DEBUG)" in *__agentguard_nudge*) printf installed ;; *) printf missing ;; esac
' _ "$TESTTMP/shellinit.sh" 2>/dev/null)
if [ "$fresh_out" = installed ]; then
  ok "shell-init bash hook installs the nudge when no DEBUG trap exists"
else
  not_ok "shell-init bash hook installs the nudge when no DEBUG trap exists (got: $fresh_out)"
fi

# --- shell-init nudge behavior (warn-only, non-blocking) ---------------------
# Source the emitted bash snippet in an isolated subshell, drop the DEBUG trap
# it installs (so it cannot fire on our explicit probe calls), then invoke the
# nudge directly. The idiom is assembled at runtime so no contiguous
# secret-loading literal sits in a command line.
nudge_idiom="print""env"
printf '%s\n' "$shellinit_bash" > "$TESTTMP/shellinit.sh"
nudge_probe() {
  np_out=$(bash -c '. "$1"; trap - DEBUG; __agentguard_nudge "$2"' _ "$TESTTMP/shellinit.sh" "$1" 2>&1 >/dev/null)
  [ -n "$np_out" ] && printf 'warn\n' || printf 'silent\n'
}

if [ "$(nudge_probe "$nudge_idiom")" = warn ]; then
  ok "shell-init nudge warns on a bare secret-loading idiom"
else
  not_ok "shell-init nudge warns on a bare secret-loading idiom"
fi
if [ "$(nudge_probe "agx $nudge_idiom")" = silent ]; then
  ok "shell-init nudge stays silent when the command is wrapped with agx"
else
  not_ok "shell-init nudge stays silent when the command is wrapped with agx"
fi
if [ "$(nudge_probe "$nudge_idiom >/dev/null 2>&1")" = silent ]; then
  ok "shell-init nudge stays silent when BOTH streams are discarded"
else
  not_ok "shell-init nudge stays silent when BOTH streams are discarded"
fi
if [ "$(nudge_probe "$nudge_idiom >/dev/null")" = warn ]; then
  ok "shell-init nudge still warns on a bare stdout-only redirect (stderr leaks)"
else
  not_ok "shell-init nudge still warns on a bare stdout-only redirect (stderr leaks)"
fi
if [ "$(nudge_probe "$nudge_idiom 2>/dev/null")" = warn ]; then
  ok "shell-init nudge still warns on a bare stderr-only redirect (stdout leaks)"
else
  not_ok "shell-init nudge still warns on a bare stderr-only redirect (stdout leaks)"
fi
if [ "$(nudge_probe "ls -la")" = silent ]; then
  ok "shell-init nudge stays silent on a benign command"
else
  not_ok "shell-init nudge stays silent on a benign command"
fi

# --- shell-init Claude command wrapping (stable, default-on overrides) --------
# The default snippet overrides cat/head/printenv inside Claude Code. A durable
# opt-out omits those functions. The 1.x compatibility flags were removed in
# v3.1.0 (#167) and are rejected outright (asserted below).
shellinit_wrap=$shellinit_auto
if printf '%s' "$shellinit_wrap" | grep -q '__agentguard_wrap_command'; then
  ok "shell-init enables Claude command wrapping by default"
else
  not_ok "shell-init enables Claude command wrapping by default"
fi
shellinit_no_wrap=$("$AG_CLI" shell-init --no-command-wrapping 2>/dev/null)
if printf '%s' "$shellinit_no_wrap" | grep -q '__agentguard_wrap_command'; then
  not_ok "shell-init --no-command-wrapping omits automatic command overrides"
else
  ok "shell-init --no-command-wrapping omits automatic command overrides"
fi
# The 1.x flags were removed in v3.1.0 (#167): shell-init must REJECT them (exit 2, no
# snippet) so a stale 1.x rc line fails loudly at eval time instead of being
# silently reinterpreted. --definitely-unknown pins the same fix for the
# pre-existing swallow: die inside the target substitution used to warn but
# still emit the snippet with exit 0. must-pass control below: a supported
# invocation still emits the wrappers.
for si_v1_flag in --claude-bang-guard --experimental-bang-guard --definitely-unknown; do
  si_v1_out=$("$AG_CLI" shell-init "$si_v1_flag" 2>"$ERR")
  si_v1_status=$?
  if [ "$si_v1_status" -eq 2 ] && [ -z "$si_v1_out" ] \
     && grep -q 'unknown argument' "$ERR"; then
    ok "shell-init rejects unsupported flag $si_v1_flag with no snippet"
  else
    not_ok "shell-init rejects unsupported flag $si_v1_flag with no snippet (status $si_v1_status)"
  fi
done
si_ctrl=$("$AG_CLI" shell-init --zsh 2>/dev/null)
if printf '%s' "$si_ctrl" | grep -q '__agentguard_wrap_command'; then
  ok "shell-init control: supported flags still emit the command wrappers"
else
  not_ok "shell-init control: supported flags still emit the command wrappers"
fi
shellinit_help=$("$AG_CLI" shell-init --help 2>&1)
if printf '%s' "$shellinit_help" | grep -q -- '--no-command-wrapping' \
   && ! printf '%s' "$shellinit_help" | grep -q -- '--claude-bang-guard' \
   && ! printf '%s' "$shellinit_help" | grep -q -- '--experimental-bang-guard'; then
  ok "shell-init help exposes only the 2.x command-wrapping option"
else
  not_ok "shell-init help exposes only the 2.x command-wrapping option"
fi
if printf '%s\n' "$shellinit_wrap" | sh -n - 2>"$ERR"; then
  ok "command-wrapping snippet parses under sh -n"
else
  not_ok "command-wrapping snippet parses under sh -n"; sed 's/^/  stderr: /' "$ERR"
fi
if command -v zsh >/dev/null 2>&1; then
  if printf '%s\n' "$shellinit_wrap" | zsh -n - 2>"$ERR"; then
    ok "command-wrapping snippet parses under zsh -n"
  else
    not_ok "command-wrapping snippet parses under zsh -n"; sed 's/^/  stderr: /' "$ERR"
  fi
fi

# Behavioral routing: use a PATH stub `agent-guard` that only echoes a marker, so
# the test asserts the gating decision (route vs. passthrough) without depending
# on the real masker (covered by the exec tests above).
bg_dir="$TESTTMP/bangguard"
mkdir -p "$bg_dir/bin"
cat >"$bg_dir/bin/agent-guard" <<'STUB'
#!/bin/sh
[ "$1" = exec ] && { printf 'ROUTED\n'; exit 0; }
exit 0
STUB
chmod +x "$bg_dir/bin/agent-guard"
printf 'hello-plain\n' >"$bg_dir/file.txt"
printf '%s\n' "$shellinit_wrap" >"$bg_dir/guard.sh"
# Inside Claude Code the resolver runs the binary AGENT_GUARD_BIN names only
# when the personal settings file under HOME names it too.
# Under TMP_ROOT, where the shim writes a call's settings.
bg_home="$TMP_ROOT/bangguard-home"
bg_bin_setting() {  # $1 = the binary the file names
  mkdir -p "$bg_home/.config/agent-guard"
  printf 'AGENT_GUARD_BIN=%s\n' "$1" >"$bg_home/.config/agent-guard/settings"
  chmod 600 "$bg_home/.config/agent-guard/settings"
}
bg_bin_setting "$bg_dir/bin/agent-guard"
bg_in_cc=$(HOME="$bg_home" PATH="$bg_dir/bin:$PATH" CLAUDECODE=1 AGENT_GUARD_BIN="$bg_dir/bin/agent-guard" \
  sh -c '. "$1"; cat "$2"' _ "$bg_dir/guard.sh" "$bg_dir/file.txt" 2>/dev/null)
if [ "$bg_in_cc" = ROUTED ]; then
  ok "command wrapping routes dump commands through agent-guard exec inside Claude Code"
else
  not_ok "command wrapping routes through exec inside Claude Code (got: $bg_in_cc)"
fi
bg_out_cc=$(PATH="$bg_dir/bin:$PATH" sh -c 'unset CLAUDECODE; . "$1"; cat "$2"' _ "$bg_dir/guard.sh" "$bg_dir/file.txt" 2>/dev/null)
if [ "$bg_out_cc" = hello-plain ]; then
  ok "command wrapping is inert (passthrough) outside Claude Code"
else
  not_ok "command-wrapping passthrough outside Claude Code (got: $bg_out_cc)"
fi
bg_disabled=$(PATH="$bg_dir/bin:$PATH" CLAUDECODE=1 AGENT_GUARD_COMMAND_WRAPPING=off \
  sh -c '. "$1"; cat "$2"' _ "$bg_dir/guard.sh" "$bg_dir/file.txt" 2>/dev/null)
if [ "$bg_disabled" = hello-plain ]; then
  ok "AGENT_GUARD_COMMAND_WRAPPING=off disables wrapping at runtime"
else
  not_ok "runtime command-wrapping opt-out (got: $bg_disabled)"
fi

bg_printenv=$(DEMO_TOKEN="${PRINTENV_VAL}" AGENT_GUARD_BIN="$AG_CLI" \
  CLAUDECODE=1 sh -c '. "$1"; printenv DEMO_TOKEN' _ "$bg_dir/guard.sh" 2>/dev/null)
if printf '%s' "$bg_printenv" | grep -q '\[REDACTED\]' \
   && ! printf '%s' "$bg_printenv" | grep -q "$PRINTENV_VAL"; then
  ok "Claude command wrapping masks a bare printenv value"
else
  not_ok "Claude command wrapping masks a bare printenv value"
  printf '%s\n' "  out: $bg_printenv"
fi

# The shim this runs then writes the scanner into the same file.
bg_bin_setting "$AG_CLI"
HOME="$bg_home" AGENT_GUARD_BIN="$AG_CLI" \
AGENT_GUARD_GITLEAKS_BIN=/nonexistent/gitleaks \
CLAUDECODE=1 sh -c '. "$1"; cat "$2"' _ "$bg_dir/guard.sh" "$bg_dir/file.txt" >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 0 ] && [ "$(cat "$OUT")" = hello-plain ] \
   && grep -q 'dependencies are not ready' "$ERR"; then
  ok "transparent command wrapping fails open with a loud warning when masking is unavailable"
else
  not_ok "transparent command wrapping degraded mode preserves command behavior with a warning (status $status)"
  sed 's/^/  stdout: /' "$OUT"
  sed 's/^/  stderr: /' "$ERR"
fi
# Regression: preserve a pre-existing alias in the normal shell, while keeping
# the wrapper function underneath it for Claude Code's `unalias -a` snapshot.
# Only reproducible in shells that expand aliases.
for bg_sh in bash zsh; do
  command -v "$bg_sh" >/dev/null 2>&1 || continue
  bg_alias_normal=$(PATH="$bg_dir/bin:$PATH" "$bg_sh" -c '
    [ -n "$BASH_VERSION" ] && shopt -s expand_aliases
    alias cat="printf ALIASED"
    . "$1"
    eval "cat \"\$2\""
  ' _ "$bg_dir/guard.sh" "$bg_dir/file.txt" 2>/dev/null)
  if [ "$bg_alias_normal" = ALIASED ]; then
    ok "command wrapping preserves a pre-existing cat alias under $bg_sh"
  else
    not_ok "command wrapping preserves a pre-existing cat alias under $bg_sh (got: $bg_alias_normal)"
  fi
  bg_bin_setting "$bg_dir/bin/agent-guard"
  bg_alias_snapshot=$(HOME="$bg_home" PATH="$bg_dir/bin:$PATH" CLAUDECODE=1 \
    AGENT_GUARD_BIN="$bg_dir/bin/agent-guard" "$bg_sh" -c '
    [ -n "$BASH_VERSION" ] && shopt -s expand_aliases
    alias cat="printf ALIASED"
    . "$1"
    unalias -a
    cat "$2"
  ' _ "$bg_dir/guard.sh" "$bg_dir/file.txt" 2>/dev/null)
  if [ "$bg_alias_snapshot" = ROUTED ]; then
    ok "command wrapping survives Claude alias cleanup under $bg_sh"
  else
    not_ok "command wrapping after Claude alias cleanup under $bg_sh (got: $bg_alias_snapshot)"
  fi
done

# --- CLI-less operation: baked path + resolver (no agent-guard on $PATH) ------
# A plugin-only install never symlinks agent-guard onto $PATH, so the wrappers
# must resolve it via the absolute path baked into the snippet. These tests strip
# $PATH down to a minimal set (no agent-guard) to prove that fallback.
if printf '%s' "$shellinit_wrap" | grep -q '^__agentguard_bin='; then
  ok "shell-init bakes the absolute binary path (__agentguard_bin)"
else
  not_ok "shell-init bakes the absolute binary path (__agentguard_bin)"
fi
if printf '%s' "$shellinit_wrap" | grep -q '__agentguard_exe()'; then
  ok "shell-init emits the __agentguard_exe resolver"
else
  not_ok "shell-init emits the __agentguard_exe resolver"
fi

# Route via the BAKED path when agent-guard is not on $PATH: point the baked line
# at the stub and drop $PATH so `command -v agent-guard` cannot find anything.
bg_baked="$bg_dir/guard-baked.sh"
sed "s#^__agentguard_bin=.*#__agentguard_bin='$bg_dir/bin/agent-guard'#" "$bg_dir/guard.sh" >"$bg_baked"
bg_nopath=$(PATH=/usr/bin:/bin CLAUDECODE=1 sh -c '. "$1"; cat "$2"' _ "$bg_baked" "$bg_dir/file.txt" 2>/dev/null)
if [ "$bg_nopath" = ROUTED ]; then
  ok "command wrapping routes via the baked path when agent-guard is off \$PATH"
else
  not_ok "command wrapping routes via baked path off \$PATH (got: $bg_nopath)"
fi

# $AGENT_GUARD_BIN wins over both $PATH and the baked path.
cat >"$bg_dir/bin/ag-override" <<'STUB'
#!/bin/sh
[ "$1" = exec ] && { printf 'ENVROUTED\n'; exit 0; }
exit 0
STUB
chmod +x "$bg_dir/bin/ag-override"
bg_bin_setting "$bg_dir/bin/ag-override"
bg_env=$(HOME="$bg_home" PATH="$bg_dir/bin:$PATH" CLAUDECODE=1 AGENT_GUARD_BIN="$bg_dir/bin/ag-override" \
  sh -c '. "$1"; cat "$2"' _ "$bg_dir/guard.sh" "$bg_dir/file.txt" 2>/dev/null)
if [ "$bg_env" = ENVROUTED ]; then
  ok "\$AGENT_GUARD_BIN takes priority in the resolver"
else
  not_ok "\$AGENT_GUARD_BIN priority in the resolver (got: $bg_env)"
fi
# Inside Claude Code without the file naming it, the environment's binary does
# not run: the resolver goes on to the binary on PATH.
rm -f "$bg_home/.config/agent-guard/settings"
bg_env=$(HOME="$bg_home" PATH="$bg_dir/bin:$PATH" CLAUDECODE=1 AGENT_GUARD_BIN="$bg_dir/bin/ag-override" \
  sh -c '. "$1"; cat "$2"' _ "$bg_dir/guard.sh" "$bg_dir/file.txt" 2>/dev/null)
if [ "$bg_env" != ENVROUTED ]; then
  ok "inside Claude Code \$AGENT_GUARD_BIN runs only when the personal settings file names it"
else
  not_ok "inside Claude Code \$AGENT_GUARD_BIN ran without the personal settings file naming it"
fi

# When NO binary resolves (stale baked path, nothing on $PATH), the TRANSPARENT
# command wrapping follows the shared infrastructure policy. Default open runs
# the command, and the warning is emitted only once in the shell session.
bg_none="$bg_dir/guard-none.sh"
sed -e "s#^__agentguard_bin=.*#__agentguard_bin='/nonexistent/agent-guard'#" \
    -e "s#^__agentguard_plugin_base=.*#__agentguard_plugin_base='/nonexistent/plugin-cache'#" \
    "$bg_dir/guard.sh" >"$bg_none"
bg_open=$(PATH=/usr/bin:/bin CLAUDECODE=1 sh -c '. "$1"; cat "$2"; cat "$2"' _ "$bg_none" "$bg_dir/file.txt" 2>"$ERR")
if [ "$bg_open" = "hello-plain
hello-plain" ]; then
  ok "command wrapping fails OPEN (runs the command) when no binary resolves"
else
  not_ok "command wrapping fail-open passthrough when no binary resolves (got: $bg_open)"
fi
if [ "$(grep -c 'NOT masked' "$ERR")" -eq 1 ]; then
  ok "command wrapping warns only once per shell session when it cannot mask"
else
  not_ok "command wrapping warns only once per shell session when it cannot mask"
  sed 's/^/  stderr: /' "$ERR"
fi

# agx uses the same default-open policy as transparent command wrapping.
agx_out=$(PATH=/usr/bin:/bin sh -c '. "$1"; agx cat "$2"' _ "$bg_none" "$bg_dir/file.txt" 2>/dev/null)
case "$agx_out" in
  hello-plain) ok "agx follows the default open policy when no binary resolves" ;;
  *)           not_ok "agx follows the default open policy when no binary resolves (got: $agx_out)" ;;
esac

agx_closed=$(PATH=/usr/bin:/bin AGENT_GUARD_INFRA_FAILURE_MODE=closed \
  sh -c '. "$1"; agx cat "$2"; printf "rc=%s" "$?"' _ "$bg_none" "$bg_dir/file.txt" 2>/dev/null)
case "$agx_closed" in
  *hello-plain*) not_ok "agx closed policy does not run the unmasked command (leaked: $agx_closed)" ;;
  *rc=127*)      ok "agx closed policy refuses to run when no binary resolves" ;;
  *)             not_ok "agx closed policy return code (got: $agx_closed)" ;;
esac

wrap_closed=$(PATH=/usr/bin:/bin CLAUDECODE=1 AGENT_GUARD_INFRA_FAILURE_MODE=closed \
  sh -c '. "$1"; cat "$2"; printf "rc=%s" "$?"' _ "$bg_none" "$bg_dir/file.txt" 2>/dev/null)
case "$wrap_closed" in
  *hello-plain*) not_ok "transparent wrapping closed policy does not run unmasked output (leaked: $wrap_closed)" ;;
  *rc=127*)      ok "transparent wrapping supports the opt-in closed infrastructure policy" ;;
  *)             not_ok "transparent wrapping closed policy return code (got: $wrap_closed)" ;;
esac

# --- hook-session-start: drift warning driven by the shell-init marker --------
# The hook no longer re-derives the CLI: it compares the plugin's own VERSION
# against $AGENT_GUARD_SHELL_INIT_VERSION, which the shell-init snippet exports
# at rc-eval time (ground truth for whatever binary actually masks). These tests
# drive the hook purely by that env var; the plugin binary is invoked by
# absolute path with a minimal PATH so nothing else leaks in.
AG_VERSION=$(sed -n 's/^VERSION=//p' "$PLUGIN_ROOT/bin/agent-guard" | head -n1)

# With the marker ABSENT the hook also reads the rc on disk (see #139), so $HOME
# and $SHELL are part of its input and every case below pins them at a controlled
# directory instead of the developer's real home. Default: a home with no rc at
# all (nothing installed). The "setup ran" home is written by the real
# setup-shell, so these cases stay coupled to what setup-shell actually installs.
ss_home_bare="$TESTTMP/sstart-home-bare"
ss_home_setup="$TESTTMP/sstart-home-setup"
ss_home_login_fish="$TESTTMP/sstart-home-login-fish"
ss_login_fish_bin="$TESTTMP/login-fish-bin"
mkdir -p "$ss_home_bare" "$ss_home_setup" "$ss_home_login_fish" "$ss_login_fish_bin"
cat >"$ss_login_fish_bin/getent" <<'STUB'
#!/bin/sh
[ "${1:-}" = passwd ] && [ -n "${2:-}" ] || exit 2
printf '%s:x:1000:1000:Fixture User:/home/%s:/usr/bin/fish\n' "$2" "$2"
STUB
chmod +x "$ss_login_fish_bin/getent"
HOME="$ss_home_setup" SHELL=/bin/zsh "$AG_CLI" setup-shell >/dev/null 2>&1
# Reproduce the standard skill path from #139: the account database says fish,
# while Claude's Bash tool presents zsh in $SHELL. Setup must still recognize
# the fish host and cover either bash or zsh snapshot.
HOME="$ss_home_login_fish" SHELL=/bin/zsh PATH="$ss_login_fish_bin:$ORIGINAL_PATH" \
  "$AG_CLI" setup-shell >/dev/null 2>&1

run_session_start() {  # $1 = marker ('' => unset), $2 = HOME, $3 = $SHELL, $4 = PATH
  sh -c 'unset AGENT_GUARD_SHELL_INIT_VERSION
         [ -n "$1" ] && export AGENT_GUARD_SHELL_INIT_VERSION="$1"
         HOME="$4" SHELL="$5" AGENT_GUARD_GITLEAKS_BIN="$3" PATH="$6" \
           exec "$2" hook-session-start' \
    _ "$1" "$AG_CLI" "$MOCK_BIN/gitleaks" \
    "${2:-$ss_home_bare}" "${3:-/bin/zsh}" "${4:-$MOCK_BIN:$ORIGINAL_PATH}"
}

vd_out=$(run_session_start 0.0.1 2>"$ERR")
vd_status=$?
if [ "$vd_status" -eq 0 ] && printf '%s' "$vd_out" | jq -e '.systemMessage' >/dev/null 2>&1; then
  ok "hook-session-start emits a systemMessage JSON warning on marker mismatch"
else
  not_ok "hook-session-start systemMessage on mismatch (status $vd_status, got: $vd_out)"
fi
case "$vd_out" in
  *"$AG_VERSION"*0.0.1*) ok "drift warning names both the plugin and the masking version" ;;
  *) not_ok "drift warning names both versions (got: $vd_out)" ;;
esac

vd_out=$(run_session_start "$AG_VERSION" 2>"$ERR")
if [ $? -eq 0 ] && [ -z "$vd_out" ]; then
  ok "hook-session-start is silent when the marker matches the plugin version"
else
  not_ok "hook-session-start silent on marker match (got: $vd_out)"
fi

vd_out=$(run_session_start "" 2>"$ERR")
if [ $? -eq 0 ] \
   && printf '%s' "$vd_out" | jq -e '.systemMessage | contains("/agent-guard:setup-shell")' >/dev/null 2>&1; then
  ok "Claude SessionStart guides default command-wrapping setup when the marker is absent"
else
  not_ok "Claude SessionStart guides command-wrapping setup with no marker (got: $vd_out)"
fi
# Like the degraded-dependency guidance, the wrapping nudge must offer the CLI
# form alongside the plugin command: standalone (settings-based) installs have
# no /agent-guard:* commands to run. A standalone install has agent-guard on
# PATH, so model that here (tests/cli-guidance.sh covers plugin-only paths).
SS_STANDALONE_BIN="$TMP_ROOT/session-start-standalone-bin"
mkdir -p "$SS_STANDALONE_BIN"
ln -sf "$PLUGIN_ROOT/bin/agent-guard" "$SS_STANDALONE_BIN/agent-guard"
vd_out=$(run_session_start "" "" "" "$SS_STANDALONE_BIN:$MOCK_BIN:$ORIGINAL_PATH" 2>"$ERR")
if printf '%s' "$vd_out" | jq -e '.systemMessage | contains("or agent-guard setup-shell")' >/dev/null 2>&1; then
  ok "command-wrapping setup guidance offers the standalone CLI form"
else
  not_ok "command-wrapping setup guidance offers the standalone CLI form (got: $vd_out)"
fi

# #139: a fish (or any non-POSIX) login shell — and any GUI/IDE launcher — never
# evals the rc, so the marker can NEVER reach the hook, while the agent's own
# bash/zsh snapshot still loads the wrapping from that same rc. The setup nag was
# a permanent false positive there that rerunning setup-shell could not clear.
# With the managed block on disk the hook must stay quiet (only the drift check is
# lost); without it the nag must still fire (covered above with the bare home).
vd_out=$(run_session_start "" "$ss_home_setup" 2>"$ERR")
if [ $? -eq 0 ] && [ -z "$vd_out" ]; then
  ok "SessionStart stays quiet with no marker when the managed rc block is installed (#139)"
else
  not_ok "SessionStart quiet with no marker but block installed (got: $vd_out)"
fi

# The rc is selected from $SHELL exactly as setup-shell derives it, so a block in
# the OTHER shell's rc must not silence the nag — that gap is real, and is why
# setup-shell writes both rc files for a fish login shell.
vd_out=$(run_session_start "" "$ss_home_setup" /bin/bash 2>"$ERR")
if [ $? -eq 0 ] \
   && printf '%s' "$vd_out" | jq -e '.systemMessage | contains("/agent-guard:setup-shell")' >/dev/null 2>&1; then
  ok "SessionStart still nags when the block is only in the other shell's rc (#139)"
else
  not_ok "SessionStart nags when the snapshot shell's rc has no block (got: $vd_out)"
fi

# A fish login shell gets both rc files even when the setup process reports zsh.
# Consequently either actual snapshot shell must find a loadable block.
for ss_snapshot_shell in /bin/bash /bin/zsh; do
  vd_out=$(run_session_start "" "$ss_home_login_fish" "$ss_snapshot_shell" 2>"$ERR")
  if [ $? -eq 0 ] && [ -z "$vd_out" ]; then
    ok "SessionStart is quiet for ${ss_snapshot_shell##*/} snapshot after fish-login setup (#139)"
  else
    not_ok "SessionStart ${ss_snapshot_shell##*/} snapshot after fish-login setup (got: $vd_out)"
  fi
done

# If the hook still sees the fish login shell, it cannot know whether the host
# snapshot chose bash or zsh. One surviving rc must therefore not validate the
# other missing half: that would make SessionStart stay silent while the actual
# snapshot may be unwrapped. setup-shell writes both, so partial coverage means
# rerunning setup is required.
vd_out=$(run_session_start "" "$ss_home_login_fish" /usr/bin/fish 2>"$ERR")
if [ $? -eq 0 ] && [ -z "$vd_out" ]; then
  ok "SessionStart is quiet when fish snapshot coverage includes both rc files"
else
  not_ok "SessionStart fish snapshot with complete rc coverage (got: $vd_out)"
fi

for ss_missing_rc in .bashrc .zshrc; do
  mv "$ss_home_login_fish/$ss_missing_rc" "$ss_home_login_fish/$ss_missing_rc.removed"
  vd_out=$(run_session_start "" "$ss_home_login_fish" /usr/bin/fish 2>"$ERR")
  vd_status=$?
  mv "$ss_home_login_fish/$ss_missing_rc.removed" "$ss_home_login_fish/$ss_missing_rc"
  if [ "$vd_status" -eq 0 ] \
     && printf '%s' "$vd_out" \
       | jq -e '.systemMessage | contains("does not cover both .bashrc and .zshrc")' >/dev/null 2>&1; then
    ok "SessionStart warns when fish snapshot coverage is missing $ss_missing_rc"
  else
    not_ok "SessionStart fish partial rc coverage for $ss_missing_rc (status $vd_status, got: $vd_out)"
  fi
done

# #155: the delimiters alone must NEVER be read as proof that the integration
# loads. The block's `eval` emits nothing when the binary it resolves has
# disappeared, so neither the wrapping nor the marker is installed — a
# marker-only-plus-delimiter check would go silent on a session whose command
# output is unprotected. That false negative is strictly worse than the false
# positive #139 removed, so both shapes below must still warn, and with wording
# that separates "never set up" from "set up but can no longer load".
ss_clean_path="$MOCK_BIN:$(dirname "$REAL_GIT"):$(dirname "$REAL_JQ"):/usr/bin:/bin"
if PATH="$ss_clean_path" command -v agent-guard >/dev/null 2>&1; then
  say "agent-guard is on the minimal PATH here; skipped unresolvable-block tests"
else
  # A plugin-only install whose cache was updated away / uninstalled: the real
  # setup-shell bakes the real cache paths, then the whole cache disappears.
  ss_home_gone="$TESTTMP/sstart-home-gone"
  ss_gone_bin="$ss_home_gone/.claude/plugins/cache/agent-guard/agent-guard/3.0.1/bin"
  mkdir -p "$ss_gone_bin"
  cp "$PLUGIN_ROOT/bin/agent-guard" "$ss_gone_bin/agent-guard"
  cp -R "$PLUGIN_ROOT/bin/lib" "$ss_gone_bin/lib"
  chmod +x "$ss_gone_bin/agent-guard"
  HOME="$ss_home_gone" SHELL=/bin/zsh "$ss_gone_bin/agent-guard" setup-shell >/dev/null 2>&1
  rm -rf "$ss_home_gone/.claude"
  vd_out=$(run_session_start "" "$ss_home_gone" /bin/zsh "$ss_clean_path" 2>"$ERR")
  if [ $? -eq 0 ] \
     && printf '%s' "$vd_out" | jq -e '.systemMessage | contains("can no longer load")' >/dev/null 2>&1 \
     && printf '%s' "$vd_out" | jq -e '.systemMessage | contains("NOT masked")' >/dev/null 2>&1; then
    ok "SessionStart warns when the managed block can no longer resolve its binary (#155)"
  else
    not_ok "SessionStart warns on an unresolvable managed block (got: $vd_out)"
  fi

  # The degenerate shape: delimiters with nothing between them. Nothing is
  # evaluated, so nothing is protected.
  ss_home_hollow="$TESTTMP/sstart-home-hollow"
  mkdir -p "$ss_home_hollow"
  {
    sed -n 's/^SHELL_INIT_BLOCK_BEGIN=.\(.*\).$/\1/p' "$PLUGIN_ROOT/bin/agent-guard"
    sed -n 's/^SHELL_INIT_BLOCK_END=.\(.*\).$/\1/p' "$PLUGIN_ROOT/bin/agent-guard"
  } >"$ss_home_hollow/.zshrc"
  vd_out=$(run_session_start "" "$ss_home_hollow" /bin/zsh "$ss_clean_path" 2>"$ERR")
  if [ $? -eq 0 ] \
     && printf '%s' "$vd_out" | jq -e '.systemMessage | contains("can no longer load")' >/dev/null 2>&1; then
    ok "SessionStart warns on delimiters with no shell-init inside them (#155)"
  else
    not_ok "SessionStart warns on an empty managed block (got: $vd_out)"
  fi
fi

vd_out=$(AGENT_GUARD_HOOK_HOST=codex AGENT_GUARD_GITLEAKS_BIN="$MOCK_BIN/gitleaks" \
  PATH="$MOCK_BIN:$ORIGINAL_PATH" "$AG_CLI" hook-session-start 2>"$ERR")
if [ $? -eq 0 ] && [ -z "$vd_out" ]; then
  ok "Codex SessionStart does not request Claude command-wrapping setup"
else
  not_ok "Codex SessionStart stays scoped to Codex setup (got: $vd_out)"
fi

vd_out=$(AGENT_GUARD_HOOK_HOST=codex AGENT_GUARD_SHELL_INIT_VERSION=0.0.1 \
  AGENT_GUARD_GITLEAKS_BIN="$MOCK_BIN/gitleaks" PATH="$MOCK_BIN:$ORIGINAL_PATH" \
  "$AG_CLI" hook-session-start 2>"$ERR")
if [ $? -eq 0 ] && [ -z "$vd_out" ]; then
  ok "Codex SessionStart ignores Claude shell-integration version drift"
else
  not_ok "Codex SessionStart ignores Claude shell-integration drift (got: $vd_out)"
fi

vd_out=$(run_session_start 'not a version' 2>"$ERR")
if [ $? -eq 0 ] && [ -z "$vd_out" ]; then
  ok "hook-session-start is silent when the marker cannot be parsed"
else
  not_ok "hook-session-start silent on unparseable marker (got: $vd_out)"
fi

# NO_GITLEAKS_BIN belongs to shard 4, so build the same tool set here: these
# probes need jq and git on PATH but no gitleaks.
SESSION_NO_GITLEAKS_BIN="$TMP_ROOT/session-no-gitleaks-bin"
mkdir -p "$SESSION_NO_GITLEAKS_BIN"
for session_tool in sh dirname pwd awk sleep wc tr rm mkdir rmdir setsid perl jq git head uname; do
  session_tool_path=$(command -v "$session_tool" 2>/dev/null || :)
  [ -n "$session_tool_path" ] \
    && ln -s "$session_tool_path" "$SESSION_NO_GITLEAKS_BIN/$session_tool"
done
codex_setup_ref="\$setup-agent-guard"
claude_setup_ref='/agent-guard:setup-agent-guard'

vd_out=$(AGENT_GUARD_HOOK_HOST=codex AGENT_GUARD_GITLEAKS_BIN=/nonexistent/gitleaks \
  PATH="$SESSION_NO_GITLEAKS_BIN" "$AG_CLI" hook-session-start 2>"$ERR")
if [ $? -eq 0 ] \
   && printf '%s' "$vd_out" | jq -e \
        --arg expected "$codex_setup_ref" \
        --arg unexpected "$claude_setup_ref" \
        '.systemMessage | contains($expected) and (contains($unexpected) | not)' \
        >/dev/null 2>&1; then
  ok "Codex SessionStart uses Codex dependency setup guidance"
else
  not_ok "Codex SessionStart emits host-appropriate degraded guidance (got: $vd_out)"
fi

vd_out=$(AGENT_GUARD_HOOK_HOST=claude AGENT_GUARD_GITLEAKS_BIN=/nonexistent/gitleaks \
  PATH="$SESSION_NO_GITLEAKS_BIN" "$AG_CLI" hook-session-start 2>"$ERR")
if [ $? -eq 0 ] \
   && printf '%s' "$vd_out" | jq -e \
        --arg expected "$claude_setup_ref" \
        --arg unexpected "$codex_setup_ref" \
        '.systemMessage | contains($expected) and (contains($unexpected) | not)' \
        >/dev/null 2>&1; then
  ok "Claude SessionStart uses Claude dependency setup guidance"
else
  not_ok "Claude SessionStart emits host-appropriate degraded guidance (got: $vd_out)"
fi

# --- shell-init exports the resolved binary's version as the marker -----------
# The snippet must export AGENT_GUARD_SHELL_INIT_VERSION = the VERSION of the
# binary __agentguard_exe actually resolves, across all three paths. Stubs whose
# `version` subcommand prints a known string stand in for the resolved binary;
# sourcing the snippet must set the marker to that string.
shellinit_plain=$("$AG_CLI" shell-init 2>/dev/null)
if printf '%s' "$shellinit_plain" | grep -q 'AGENT_GUARD_SHELL_INIT_VERSION'; then
  ok "shell-init snippet exports the AGENT_GUARD_SHELL_INIT_VERSION marker"
else
  not_ok "shell-init snippet exports the marker"
fi
if printf '%s\n' "$shellinit_plain" | sh -n - 2>"$ERR"; then
  ok "shell-init (marker) snippet parses under sh -n"
else
  not_ok "shell-init (marker) snippet parses under sh -n"; sed 's/^/  stderr: /' "$ERR"
fi

mk_dir="$TESTTMP/marker"
mkdir -p "$mk_dir/bin"
# Two version stubs: the one $PATH/baked resolution finds, and the one only
# $AGENT_GUARD_BIN points at (distinct version proves precedence).
printf '#!/bin/sh\n[ "$1" = version ] && { printf "agent-guard 9.9.9\\n"; exit 0; }\nexit 0\n' >"$mk_dir/bin/agent-guard"
printf '#!/bin/sh\n[ "$1" = version ] && { printf "agent-guard 7.7.7\\n"; exit 0; }\nexit 0\n' >"$mk_dir/bin/ag-env"
chmod +x "$mk_dir/bin/agent-guard" "$mk_dir/bin/ag-env"
printf '%s\n' "$shellinit_plain" >"$mk_dir/guard.sh"
# Source a snippet in a clean external shell and echo the resulting marker (or
# UNSET). PATH and AGENT_GUARD_BIN are passed as args and set INSIDE the `sh -c`
# (an external command, so the assignments cannot leak into this test process) —
# the single point of variation between the resolution-path cases below.
source_marker() {  # $1 = snippet file  $2 = PATH  $3 = AGENT_GUARD_BIN ('' => unset)
  sh -c 'unset AGENT_GUARD_SHELL_INIT_VERSION
         PATH=$2
         if [ -n "$3" ]; then AGENT_GUARD_BIN=$3; export AGENT_GUARD_BIN; else unset AGENT_GUARD_BIN; fi
         . "$1"; printf %s "${AGENT_GUARD_SHELL_INIT_VERSION:-UNSET}"' _ "$1" "$2" "$3" 2>/dev/null
}

# (a) resolved via $PATH when no stable/plugin binary is available
mk_path_guard="$mk_dir/guard-path.sh"
sed "s#^__agentguard_bin=.*#__agentguard_bin='/nonexistent/agent-guard'#" "$mk_dir/guard.sh" >"$mk_path_guard"
mk_path=$(source_marker "$mk_path_guard" "$mk_dir/bin:/usr/bin:/bin" "")
if [ "$mk_path" = 9.9.9 ]; then
  ok "shell-init marker reflects the version resolved via \$PATH"
else
  not_ok "shell-init marker via \$PATH (got: $mk_path)"
fi

# (b) resolved via the BAKED path when agent-guard is off $PATH (plugin-only)
mk_baked="$mk_dir/guard-baked.sh"
sed "s#^__agentguard_bin=.*#__agentguard_bin='$mk_dir/bin/agent-guard'#" "$mk_dir/guard.sh" >"$mk_baked"
mk_bakedver=$(source_marker "$mk_baked" "/usr/bin:/bin" "")
if [ "$mk_bakedver" = 9.9.9 ]; then
  ok "shell-init marker reflects the version resolved via the baked path (plugin-only)"
else
  not_ok "shell-init marker via baked path (got: $mk_bakedver)"
fi

# (c) $AGENT_GUARD_BIN outranks both $PATH and the baked path
mk_env=$(source_marker "$mk_dir/guard.sh" "$mk_dir/bin:/usr/bin:/bin" "$mk_dir/bin/ag-env")
if [ "$mk_env" = 7.7.7 ]; then
  ok "shell-init marker honors \$AGENT_GUARD_BIN over \$PATH and the baked path"
else
  not_ok "shell-init marker \$AGENT_GUARD_BIN precedence (got: $mk_env)"
fi

# (d) no binary resolves anywhere => marker stays unset (hook then silent)
mk_none="$mk_dir/guard-none.sh"
sed "s#^__agentguard_bin=.*#__agentguard_bin='/nonexistent/agent-guard'#" "$mk_dir/guard.sh" >"$mk_none"
mk_unset=$(source_marker "$mk_none" "/usr/bin:/bin" "")
if [ "$mk_unset" = UNSET ]; then
  ok "shell-init leaves the marker unset when no binary resolves"
else
  not_ok "shell-init marker unset when nothing resolves (got: $mk_unset)"
fi

# (e) a STALE inherited marker is cleared when this shell's resolution fails, so
# each rc-eval is authoritative ("present iff loaded", not inherited from parent)
mk_reset=$(sh -c 'export AGENT_GUARD_SHELL_INIT_VERSION=1.2.3
  PATH=/usr/bin:/bin; unset AGENT_GUARD_BIN
  . "$1"; printf %s "${AGENT_GUARD_SHELL_INIT_VERSION:-UNSET}"' _ "$mk_none" 2>/dev/null)
if [ "$mk_reset" = UNSET ]; then
  ok "shell-init clears a stale inherited marker when nothing resolves"
else
  not_ok "shell-init clears stale inherited marker on resolution failure (got: $mk_reset)"
fi

# --- setup-shell: one rc line plus a private resolver file (private HOME) -----
run_expect 0 "setup-shell writes a one-line rc block and its resolver file" \
  sh "$ROOT/tests/setup-shell.sh"
run_expect 0 "shell startup respects selected current before cached versions" \
  sh "$ROOT/tests/shell-cache-authority.sh"
# #139: fish cannot eval the POSIX snippet shell-init emits, so there is no fish
# rc to install into — and the agent's `!`/Bash snapshot runs bash OR zsh without
# telling us which. Fish in either the process environment or the account login
# record therefore gets BOTH POSIX rc files, so the wrapping loads whichever one
# the snapshot picks.
ss_fish_home="$TESTTMP/fish-home"
mkdir -p "$ss_fish_home"
ss_fish_out=$(HOME="$ss_fish_home" SHELL=/usr/bin/fish \
  "$AG_CLI" setup-shell 2>&1)
if grep -q '>>> agent-guard shell-init >>>' "$ss_fish_home/.bashrc" 2>/dev/null \
   && grep -q '>>> agent-guard shell-init >>>' "$ss_fish_home/.zshrc" 2>/dev/null; then
  ok "setup-shell installs both POSIX rc files for a fish login shell (#139)"
else
  not_ok "setup-shell installs both POSIX rc files for a fish login shell (#139)"
fi
# The notice must say fish itself gets no agx/nudge — claiming otherwise would
# misreport what is protected — while staying host-neutral like the rest of the CLI.
# Substitute only literal fixture paths: a checkout named Codex is not host prose.
ss_fish_notice=$(printf '%s' "$ss_fish_out" | jq -Rrs \
  --arg home "$ss_fish_home" --arg executable "$AG_CLI" \
  'split($home) | join("<fixture-home>") | split($executable) | join("<fixture-executable>")')
if [ -n "$ss_fish_notice" ] \
   && printf '%s' "$ss_fish_out" | grep -q 'fish' \
   && printf '%s' "$ss_fish_out" | grep -q 'agx' \
   && printf '%s' "$ss_fish_out" | grep -q 'plugin-only' \
   && printf '%s' "$ss_fish_out" | grep -q 'fish executable:' \
   && grep -Fq 'current/bin/agent-guard' "$ROOT/docs/operations.md" \
   && ! printf '%s' "$ss_fish_notice" | grep -Eq 'Claude Code|Codex'; then
  ok "setup-shell reports the fish limitation and plugin-only executable (#139)"
else
  not_ok "setup-shell fish limitation/plugin-only guidance (got: $ss_fish_out)"
fi

# The real #139 skill-path mismatch: passwd/getent reports fish while the Bash
# tool presents zsh, or bash, through $SHELL. Both cases must dual-write and
# explain the fish limitation.
for ss_process_shell in zsh bash; do
  ss_mismatch_home="$TESTTMP/fish-login-process-$ss_process_shell"
  mkdir -p "$ss_mismatch_home"
  ss_mismatch_out=$(HOME="$ss_mismatch_home" SHELL="/bin/$ss_process_shell" \
    PATH="$ss_login_fish_bin:$ORIGINAL_PATH" \
    "$AG_CLI" setup-shell 2>&1)
  if grep -q '>>> agent-guard shell-init >>>' "$ss_mismatch_home/.bashrc" 2>/dev/null \
     && grep -q '>>> agent-guard shell-init >>>' "$ss_mismatch_home/.zshrc" 2>/dev/null \
     && printf '%s' "$ss_mismatch_out" | grep -q 'fish'; then
    ok "setup-shell detects passwd fish with process SHELL=$ss_process_shell (#139)"
  else
    not_ok "setup-shell detects passwd fish with process SHELL=$ss_process_shell (got: $ss_mismatch_out)"
  fi
done

# macOS uses dscl rather than getent for the same account-shell signal.
ss_dscl_fish_bin="$TESTTMP/dscl-fish-bin"
ss_dscl_fish_home="$TESTTMP/dscl-fish-home"
mkdir -p "$ss_dscl_fish_bin" "$ss_dscl_fish_home"
cat >"$ss_dscl_fish_bin/getent" <<'STUB'
#!/bin/sh
exit 1
STUB
cat >"$ss_dscl_fish_bin/dscl" <<'STUB'
#!/bin/sh
printf 'UserShell: /opt/homebrew/bin/fish\n'
STUB
chmod +x "$ss_dscl_fish_bin/getent" "$ss_dscl_fish_bin/dscl"
HOME="$ss_dscl_fish_home" SHELL=/bin/zsh PATH="$ss_dscl_fish_bin:$ORIGINAL_PATH" \
  "$AG_CLI" setup-shell >/dev/null 2>&1
if [ -e "$ss_dscl_fish_home/.bashrc" ] && [ -e "$ss_dscl_fish_home/.zshrc" ]; then
  ok "setup-shell detects a macOS dscl fish login shell"
else
  not_ok "setup-shell macOS dscl fish login-shell detection"
fi

# Dual-write remains idempotent when the standard skill is rerun.
HOME="$ss_home_login_fish" SHELL=/bin/zsh PATH="$ss_login_fish_bin:$ORIGINAL_PATH" \
  "$AG_CLI" setup-shell >/dev/null 2>&1
ss_login_fish_bash_markers=$(grep -c '>>> agent-guard shell-init >>>' \
  "$ss_home_login_fish/.bashrc" 2>/dev/null || :)
ss_login_fish_zsh_markers=$(grep -c '>>> agent-guard shell-init >>>' \
  "$ss_home_login_fish/.zshrc" 2>/dev/null || :)
if [ "$ss_login_fish_bash_markers" = 1 ] && [ "$ss_login_fish_zsh_markers" = 1 ]; then
  ok "setup-shell fish-login dual-write is idempotent"
else
  not_ok "setup-shell fish-login idempotency (bash=$ss_login_fish_bash_markers zsh=$ss_login_fish_zsh_markers)"
fi

# Every explicit selector outranks both process and account-shell detection.
ss_explicit_bash_home="$TESTTMP/fish-explicit-bash"
ss_explicit_zsh_home="$TESTTMP/fish-explicit-zsh"
ss_explicit_rc_home="$TESTTMP/fish-explicit-rc"
mkdir -p "$ss_explicit_bash_home" "$ss_explicit_zsh_home" "$ss_explicit_rc_home"
HOME="$ss_explicit_bash_home" SHELL=/bin/zsh PATH="$ss_login_fish_bin:$ORIGINAL_PATH" \
  "$AG_CLI" setup-shell --bash >/dev/null 2>&1
HOME="$ss_explicit_zsh_home" SHELL=/bin/bash PATH="$ss_login_fish_bin:$ORIGINAL_PATH" \
  "$AG_CLI" setup-shell --zsh >/dev/null 2>&1
HOME="$ss_explicit_rc_home" SHELL=/bin/bash PATH="$ss_login_fish_bin:$ORIGINAL_PATH" \
  "$AG_CLI" setup-shell --rc "$ss_explicit_rc_home/custom.rc" >/dev/null 2>&1
if [ -e "$ss_explicit_bash_home/.bashrc" ] && [ ! -e "$ss_explicit_bash_home/.zshrc" ] \
   && [ -e "$ss_explicit_zsh_home/.zshrc" ] && [ ! -e "$ss_explicit_zsh_home/.bashrc" ] \
   && [ -e "$ss_explicit_rc_home/custom.rc" ] \
   && [ ! -e "$ss_explicit_rc_home/.bashrc" ] && [ ! -e "$ss_explicit_rc_home/.zshrc" ]; then
  ok "setup-shell explicit --bash/--zsh/--rc selectors override shell detection"
else
  not_ok "setup-shell explicit shell selector precedence"
fi

# Account-shell lookup is best-effort. A missing lookup tool and a lookup
# failure must both preserve the process-$SHELL fallback instead of failing
# setup or widening writes unexpectedly.
ss_no_lookup_bin="$TESTTMP/no-login-shell-lookup-bin"
mkdir -p "$ss_no_lookup_bin"
for ss_tool in sh dirname sed mkdir mktemp mv rm id; do
  ss_tool_path=$(command -v "$ss_tool" 2>/dev/null || :)
  [ -n "$ss_tool_path" ] && ln -s "$ss_tool_path" "$ss_no_lookup_bin/$ss_tool"
done
ss_no_lookup_home="$TESTTMP/no-login-shell-lookup-home"
mkdir -p "$ss_no_lookup_home"
HOME="$ss_no_lookup_home" SHELL=/bin/bash PATH="$ss_no_lookup_bin" \
  "$AG_CLI" setup-shell >/dev/null 2>&1

ss_failed_lookup_bin="$TESTTMP/failed-login-shell-lookup-bin"
ss_failed_lookup_home="$TESTTMP/failed-login-shell-lookup-home"
mkdir -p "$ss_failed_lookup_bin" "$ss_failed_lookup_home"
cat >"$ss_failed_lookup_bin/getent" <<'STUB'
#!/bin/sh
exit 1
STUB
cat >"$ss_failed_lookup_bin/dscl" <<'STUB'
#!/bin/sh
exit 1
STUB
chmod +x "$ss_failed_lookup_bin/getent" "$ss_failed_lookup_bin/dscl"
HOME="$ss_failed_lookup_home" SHELL=/bin/zsh \
  PATH="$ss_failed_lookup_bin:$ORIGINAL_PATH" \
  "$AG_CLI" setup-shell >/dev/null 2>&1
if [ -e "$ss_no_lookup_home/.bashrc" ] && [ ! -e "$ss_no_lookup_home/.zshrc" ] \
   && [ -e "$ss_failed_lookup_home/.zshrc" ] && [ ! -e "$ss_failed_lookup_home/.bashrc" ]; then
  ok "setup-shell falls back to process SHELL when login-shell lookup is absent or fails"
else
  not_ok "setup-shell login-shell lookup fallback"
fi

# --- clean-home plugin install -> upgrade -> existing stable PATH -----------
# Model the host cache layout without touching the real HOME. The first plugin
# execution creates `current`, setup-shell writes only that stable path, and an
# upgrade retargets it before the old version directory disappears.
install_cache_payload() {
  cache_base=$1
  cache_version=$2
  cache_root="$cache_base/$cache_version"
  mkdir -p "$cache_root/bin"
  sed "s/^VERSION=.*/VERSION=$cache_version/" \
    "$PLUGIN_ROOT/bin/agent-guard" >"$cache_root/bin/agent-guard"
  chmod +x "$cache_root/bin/agent-guard"
  mkdir -p "$cache_root/bin/lib"
  for cache_lib in "$PLUGIN_ROOT"/bin/lib/*.sh; do
    sed "s/^AG_LIB_VERSION=.*/AG_LIB_VERSION=$cache_version/"       "$cache_lib" >"$cache_root/bin/lib/${cache_lib##*/}"
  done
  cp -R "$PLUGIN_ROOT/config" "$cache_root/config"
}

CLEAN_HOME="$TESTTMP/clean-home"
CLEAN_CACHE="$CLEAN_HOME/.claude/plugins/cache/agent-guard/agent-guard"
CLEAN_RC="$CLEAN_HOME/.zshrc"
mkdir -p "$CLEAN_CACHE"
CLEAN_CACHE=$(CDPATH= cd -- "$CLEAN_CACHE" && pwd -P)
install_cache_payload "$CLEAN_CACHE" 3.0.0
HOME="$CLEAN_HOME" "$CLEAN_CACHE/3.0.0/bin/agent-guard" version >/dev/null 2>&1
HOME="$CLEAN_HOME" "$CLEAN_CACHE/3.0.0/bin/agent-guard" setup-shell --rc "$CLEAN_RC" >/dev/null 2>&1
if [ "$(readlink "$CLEAN_CACHE/current" 2>/dev/null)" = 3.0.0 ]; then
  ok "fresh plugin execution creates the stable current symlink"
else
  not_ok "fresh plugin execution creates the stable current symlink"
fi
if grep -Fq "$CLEAN_CACHE/current/bin/agent-guard" "$CLEAN_HOME/.agent-guard/shell-init.sh" \
   && ! grep -Fq "$CLEAN_CACHE/3.0.0/bin/agent-guard" "$CLEAN_RC" "$CLEAN_HOME/.agent-guard/shell-init.sh"; then
  ok "setup-shell records only the stable plugin path"
else
  not_ok "setup-shell records only the stable plugin path"
fi

install_cache_payload "$CLEAN_CACHE" 3.0.1
HOME="$CLEAN_HOME" "$CLEAN_CACHE/3.0.1/bin/agent-guard" version >/dev/null 2>&1
rm -rf "$CLEAN_CACHE/3.0.0"
if [ "$(readlink "$CLEAN_CACHE/current" 2>/dev/null)" = 3.0.1 \
   ] && PATH="$CLEAN_CACHE/current/bin:/usr/bin:/bin" command -v agent-guard >/dev/null 2>&1; then
  ok "upgrade retargets the stable PATH before the old version is removed"
else
  not_ok "upgrade retargets the stable PATH before the old version is removed"
fi
clean_snapshot_bin=$(HOME="$CLEAN_HOME" PATH=/usr/bin:/bin sh -c '. "$1"; __agentguard_exe' _ "$CLEAN_RC" 2>/dev/null)
if [ "$clean_snapshot_bin" = "$CLEAN_CACHE/current/bin/agent-guard" ]; then
  ok "pre-upgrade shell integration resolves through current after upgrade"
else
  not_ok "pre-upgrade shell integration resolves through current after upgrade (got: $clean_snapshot_bin)"
fi
clean_path_bin=$(HOME="$CLEAN_HOME" PATH=/usr/bin:/bin sh -c '. "$1"; command -v agent-guard' _ "$CLEAN_RC" 2>/dev/null)
if [ "$clean_path_bin" = "$CLEAN_CACHE/current/bin/agent-guard" ]; then
  ok "setup-shell makes the stable binary discoverable without manual PATH injection"
else
  not_ok "setup-shell adds current/bin to PATH (got: $clean_path_bin)"
fi

# A stale version may still be executing in an old session after a newer plugin
# is merely cached. It must not roll `current` backward, but the unselected
# higher sibling must not activate until its own host-selected binary runs.
install_cache_payload "$CLEAN_CACHE" 3.0.0
install_cache_payload "$CLEAN_CACHE" 3.0.2
mkdir -p "$CLEAN_CACHE/9.9.9beta/bin"
cp "$PLUGIN_ROOT/bin/agent-guard" "$CLEAN_CACHE/9.9.9beta/bin/agent-guard"
cp -R "$PLUGIN_ROOT/bin/lib" "$CLEAN_CACHE/9.9.9beta/bin/lib"
chmod +x "$CLEAN_CACHE/9.9.9beta/bin/agent-guard"
HOME="$CLEAN_HOME" "$CLEAN_CACHE/3.0.0/bin/agent-guard" version >/dev/null 2>&1
if [ "$(readlink "$CLEAN_CACHE/current" 2>/dev/null)" = 3.0.1 ]; then
  ok "stale binaries preserve the newer active current without activating cached siblings"
else
  not_ok "stale binary preserves the newer active current (got: $(readlink "$CLEAN_CACHE/current" 2>/dev/null))"
fi
HOME="$CLEAN_HOME" "$CLEAN_CACHE/3.0.2/bin/agent-guard" version >/dev/null 2>&1
if [ "$(readlink "$CLEAN_CACHE/current" 2>/dev/null)" = 3.0.2 ]; then
  ok "running the host-selected newer plugin advances the stable current link"
else
  not_ok "host-selected newer plugin advances current (got: $(readlink "$CLEAN_CACHE/current" 2>/dev/null))"
fi

# --- temp cleanup on abrupt termination (#131) -----------------------------
# PRIVACY.md promises scan temp files are removed when the operation exits.
# The realistic un-clean exits are catchable signals: SIGTERM when the host
# kills the PostToolUse/Stop hook at its timeout, SIGINT on Ctrl-C (delivered to
# the whole foreground process group). Prove a temp file whose owning scan is
# interrupted mid-run is still removed on exit by the centralized trap, rather
# than leaking because the per-return `rm -f` never got to run. SIGKILL is
# un-trappable and intentionally NOT covered.
#
# Note: the scan runs `... | run_gitleaks_stdin`, so the temp file is created and
# normally removed inside a *pipeline subshell*. To reproduce the leak we kill
# the main process AND that scan subshell while it is still blocked waiting on
# the slow gitleaks — matching a host that kills the hook's process tree / a
# group-delivered SIGINT. We deliberately do NOT signal the gitleaks child: that
# would let the subshell's wait return and run its own `rm -f`, masking the leak.
SIGTMP=$(mktemp -d "${TMPDIR:-/tmp}/ag-sigtest.XXXXXX")
SIG_READY="$SIGTMP/ready"
SIG_RUN="$SIGTMP/run"
mkdir -p "$SIG_RUN"
SIG_GL="$SIGTMP/gitleaks"
# Slow gitleaks: on the stdin scan (reached only AFTER agent-guard has created
# its temp file) signal readiness, then block so the tree is guaranteed alive
# and mid-scan when we kill it.
cat >"$SIG_GL" <<EOSH
#!/usr/bin/env sh
case "\${1:-}" in
  version) printf '%s\n' '8.30.1-signal-fixture'; exit 0 ;;
  stdin) : >"$SIG_READY"; sleep 3; exit 0 ;;
  *) exit 0 ;;
esac
EOSH
chmod +x "$SIG_GL"

# Fresh TMPDIR (SIG_RUN, a neutrally-named dir so the -maxdepth 1 root never
# matches the glob) so the only agent-guard* artifacts found are this
# invocation's. The glob matches both the old flat name (agent-guard.XXXXXX) and
# the new rundir (agent-guard-run.XXXXXX), keeping the assertion version-agnostic.
printf '%s' '{"tool_name":"Write","tool_input":{"file_path":"x.txt","content":"benign body"}}' \
  | TMPDIR="$SIG_RUN" AGENT_GUARD_GITLEAKS_BIN="$SIG_GL" \
    "$AG_CLI" hook-pre-tool >/dev/null 2>&1 &
sig_pid=$!

sig_i=0
while [ ! -f "$SIG_READY" ] && [ "$sig_i" -lt 100 ]; do
  sig_i=$((sig_i + 1))
  sleep 0.1 2>/dev/null || sleep 1
done

if find "$SIG_RUN" -maxdepth 1 -name 'agent-guard*' 2>/dev/null | grep -q .; then
  ok "scan temp exists mid-flight (precondition for the cleanup test)"
else
  not_ok "scan temp exists mid-flight (precondition for the cleanup test)"
fi

# Enumerate the scan subshell (a direct child of main) BEFORE killing anything:
# killing main reparents its children and hides them from pgrep. Requires pgrep
# (present on macOS and Linux). Then SIGTERM main and the subshell together,
# leaving the gitleaks child orphaned (it exits on its own via the short sleep).
sig_children=$(pgrep -P "$sig_pid" 2>/dev/null)
# shellcheck disable=SC2086
kill -TERM "$sig_pid" $sig_children 2>/dev/null
wait "$sig_pid" 2>/dev/null
# Give the exit/term trap a bounded moment to remove the rundir.
sig_i=0
while find "$SIG_RUN" -maxdepth 1 -name 'agent-guard*' 2>/dev/null | grep -q . \
  && [ "$sig_i" -lt 20 ]; do
  sig_i=$((sig_i + 1))
  sleep 0.1 2>/dev/null || sleep 1
done

sig_leftover=$(find "$SIG_RUN" -maxdepth 1 -name 'agent-guard*' 2>/dev/null)
if [ -z "$sig_leftover" ]; then
  ok "interrupted scan leaves no leftover scan temp (#131)"
else
  not_ok "interrupted scan leaves no leftover scan temp (#131): $sig_leftover"
fi
rm -rf "$SIGTMP"

# Normal completion must also leave nothing behind: the EXIT trap removes the
# rundir itself (the manual per-file rm only clears its contents).
NORM_PARENT=$(mktemp -d "${TMPDIR:-/tmp}/ag-normtest.XXXXXX")
NORM_RUN="$NORM_PARENT/run"
mkdir -p "$NORM_RUN"
printf '%s' '{"tool_name":"Write","tool_input":{"file_path":"x.txt","content":"benign body"}}' \
  | TMPDIR="$NORM_RUN" "$AG_CLI" hook-pre-tool >/dev/null 2>&1
norm_leftover=$(find "$NORM_RUN" -maxdepth 1 -name 'agent-guard*' 2>/dev/null)
if [ -z "$norm_leftover" ]; then
  ok "normal hook completion leaves no leftover scan temp"
else
  not_ok "normal hook completion leaves no leftover scan temp: $norm_leftover"
fi
rm -rf "$NORM_PARENT"
run_expect 0 "smoke-test keeps the process EXIT trap and leaves no temp directory" sh "$ROOT/tests/exit-trap-cleanup.sh"
run_expect 0 "HUP, INT and TERM remove the run directory on every shell, and stale leftovers are reaped" sh "$ROOT/tests/rundir-cleanup.sh"

# --- pilot security: bounded tree scans and Codex write targets ------------
# Assemble the test-only sentinel so source scans never see the matched value.
PILOT_TOKEN_PART_1="AGENT_GUARD_TEST_"
PILOT_TOKEN_PART_2="SECRET"
PILOT_TOKEN=$(printf '%s%s' "$PILOT_TOKEN_PART_1" "$PILOT_TOKEN_PART_2")
PILOT_REPO="$TMP_ROOT/pilot-security-repo"
mkdir -p "$PILOT_REPO/ignored dir"
(
  cd "$PILOT_REPO" || exit 2
  git init -q
  git config user.email test@example.com
  git config user.name "Agent Guard Tests"
  printf '%s\n' '*.bin -diff' >.gitattributes
  printf '%s\n' clean >payload.bin
  printf '%s\n' 'ignored dir/' >.gitignore
  git add .gitattributes .gitignore payload.bin
  git commit -q -m init
  printf 'TOKEN=%s\n' "$PILOT_TOKEN" >payload.bin
  "$AG_CLI" scan-working-tree
) >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 1 ]; then
  ok "scan-working-tree scans tracked files marked binary and -diff"
else
  not_ok "scan-working-tree scans tracked -diff content (expected 1, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# Preserve a confirmed tracked finding even when the later untracked listing
# is unavailable. The fake delegates every Git operation except ls-files.
PILOT_FAIL_BIN="$TMP_ROOT/pilot-fail-ls-files"
mkdir -p "$PILOT_FAIL_BIN"
cat >"$PILOT_FAIL_BIN/git" <<'EOSH'
#!/usr/bin/env sh
for arg do
  [ "$arg" = ls-files ] && exit 71
done
exec "$AGENT_GUARD_TEST_REAL_GIT" "$@"
EOSH
chmod +x "$PILOT_FAIL_BIN/git"
(
  cd "$PILOT_REPO" || exit 2
  PATH="$PILOT_FAIL_BIN:$PATH" AGENT_GUARD_TEST_REAL_GIT="$REAL_GIT" \
    "$AG_CLI" scan-working-tree
) >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 1 ]; then
  ok "scan-working-tree keeps a finding when a later scan is unavailable"
else
  not_ok "scan-working-tree finding outranks unavailable (expected 1, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi
(cd "$PILOT_REPO" && git checkout -q -- payload.bin)

# The precedence is symmetric: a later confirmed untracked finding must replace
# an earlier unavailable tracked-diff result.
printf '%s\n' "$PILOT_TOKEN" >"$PILOT_REPO/untracked-finding.txt"
PILOT_FAIL_DIFF_BIN="$TMP_ROOT/pilot-fail-diff"
mkdir -p "$PILOT_FAIL_DIFF_BIN"
cat >"$PILOT_FAIL_DIFF_BIN/git" <<'EOSH'
#!/usr/bin/env sh
for arg do
  [ "$arg" = diff ] && exit 72
done
exec "$AGENT_GUARD_TEST_REAL_GIT" "$@"
EOSH
chmod +x "$PILOT_FAIL_DIFF_BIN/git"
(
  cd "$PILOT_REPO" || exit 2
  PATH="$PILOT_FAIL_DIFF_BIN:$PATH" AGENT_GUARD_TEST_REAL_GIT="$REAL_GIT" \
    "$AG_CLI" scan-working-tree
) >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 1 ]; then
  ok "scan-working-tree keeps an untracked finding after an earlier unavailable diff"
else
  not_ok "scan-working-tree later finding outranks unavailable (expected 1, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi
rm -f "$PILOT_REPO/untracked-finding.txt"

# A failed repository scan cannot be used as proof that Git covered the path;
# PostToolUse must directly inspect the named tracked target instead.
printf '%s\n' "$PILOT_TOKEN" >"$PILOT_REPO/payload.bin"
failed_backstop_payload=$(jq -nc --arg d "$PILOT_REPO" \
  '{session_id:"pilot-failed-backstop",tool_name:"Write",cwd:$d,tool_input:{file_path:"payload.bin"}}')
printf '%s' "$failed_backstop_payload" \
  | PATH="$PILOT_FAIL_DIFF_BIN:$PATH" AGENT_GUARD_TEST_REAL_GIT="$REAL_GIT" \
      AGENT_GUARD_HOOK_HOST=claude AGENT_GUARD_WARNING_DIR="$TESTTMP/post-target-warn" \
      "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "hook-post-tool directly scans a tracked target after Git backstop failure"
else
  not_ok "failed Git backstop does not claim target coverage (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi
(cd "$PILOT_REPO" && git checkout -q -- payload.bin)

# A producer that exceeds its third of the aggregate tree-scan budget is an
# infrastructure result, never an empty clean diff.
PILOT_BIG_BIN="$TMP_ROOT/pilot-big-diff"
mkdir -p "$PILOT_BIG_BIN"
cat >"$PILOT_BIG_BIN/git" <<'EOSH'
#!/usr/bin/env sh
for arg do
  if [ "$arg" = diff ]; then
    printf '%s\n' 'diff --git a/x b/x' '--- a/x' '+++ b/x' '@@ -0,0 +1 @@'
    yes '+012345678901234567890123456789012345678901234567890123456789'
    exit 0
  fi
done
exec "$AGENT_GUARD_TEST_REAL_GIT" "$@"
EOSH
chmod +x "$PILOT_BIG_BIN/git"
(
  cd "$PILOT_REPO" || exit 2
  PATH="$PILOT_BIG_BIN:$PATH" AGENT_GUARD_TEST_REAL_GIT="$REAL_GIT" \
    "$AG_CLI" scan-working-tree
) >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 3 ]; then
  ok "scan-working-tree reports an over-budget diff as unavailable"
else
  not_ok "scan-working-tree over-budget diff is unavailable (expected 3, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# Codex apply_patch may write several files, uses the event cwd for relative
# names, and permits spaces and shell metacharacters in its line-based paths.
printf 'TOKEN=%s\n' "$PILOT_TOKEN" >"$PILOT_REPO/ignored dir/clean name.txt"
printf 'TOKEN=%s\n' "$PILOT_TOKEN" >"$PILOT_REPO/ignored dir/semi;name.txt"
pilot_patch=$(printf '%s\n' \
  '*** Begin Patch' \
  '*** Add File: ignored dir/clean name.txt' \
  '+clean' \
  '*** Add File: ignored dir/semi;name.txt' \
  '+clean' \
  '*** End Patch')
pilot_payload=$(jq -nc --arg p "$pilot_patch" --arg d "$PILOT_REPO" \
  '{session_id:"pilot-apply-multi",tool_name:"apply_patch",cwd:$d,tool_input:{input:$p}}')
printf '%s' "$pilot_payload" \
  | AGENT_GUARD_HOOK_HOST=claude AGENT_GUARD_WARNING_DIR="$TESTTMP/post-target-warn" \
      "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "Codex apply_patch directly scans multiple safe relative targets from payload cwd"
else
  not_ok "Codex apply_patch scans every target (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# Large tracked files whose tiny changes were successfully covered by the Git
# diff do not consume the separate direct-scan budget. Their full sizes exceed
# 10 MiB together, while the actual added-line diff stays small.
LARGE_PATCH_REPO="$TMP_ROOT/large-patch-targets"
mkdir -p "$LARGE_PATCH_REPO"
(
  cd "$LARGE_PATCH_REPO" || exit 2
  git init -q
  git config user.email test@example.com
  git config user.name "Agent Guard Tests"
  yes 'clean line' | head -c 5767168 >large-a.txt
  yes 'clean line' | head -c 5767168 >large-b.txt
  git add large-a.txt large-b.txt
  git commit -q -m large-base
  printf '\nsmall clean edit\n' >>large-a.txt
  printf '\nsmall clean edit\n' >>large-b.txt
)
large_patch=$(printf '%s\n' \
  '*** Begin Patch' \
  '*** Update File: large-a.txt' \
  '@@' \
  '+small clean edit' \
  '*** Update File: large-b.txt' \
  '@@' \
  '+small clean edit' \
  '*** End Patch')
large_payload=$(jq -nc --arg p "$large_patch" --arg d "$LARGE_PATCH_REPO" \
  '{session_id:"large-tracked-patch",tool_name:"apply_patch",cwd:$d,tool_input:{patch:$p}}')
printf '%s' "$large_payload" \
  | AGENT_GUARD_HOOK_HOST=claude AGENT_GUARD_INFRA_FAILURE_MODE=closed \
      AGENT_GUARD_WARNING_DIR="$TESTTMP/post-target-warn" \
      "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 0 ]; then
  ok "apply_patch excludes successfully Git-covered tracked files from direct-scan budget"
else
  not_ok "large tracked files with tiny covered diffs pass closed policy (expected 0, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# Once those paths are ignored and untracked, Git no longer covers them; their
# aggregate full size must still take the direct-scan infrastructure path.
(
  cd "$LARGE_PATCH_REPO" || exit 2
  git checkout -q -- large-a.txt large-b.txt
  printf '%s\n' 'large-*.txt' >.gitignore
  git rm -q --cached large-a.txt large-b.txt
  git add .gitignore
  git commit -q -m ignored-large
  printf '\nsmall clean edit\n' >>large-a.txt
  printf '\nsmall clean edit\n' >>large-b.txt
)
large_ignored_payload=$(printf '%s' "$large_payload" | jq -c '.session_id="large-ignored-patch"')
printf '%s' "$large_ignored_payload" \
  | AGENT_GUARD_HOOK_HOST=claude AGENT_GUARD_INFRA_FAILURE_MODE=closed \
      AGENT_GUARD_WARNING_DIR="$TESTTMP/post-target-warn" \
      "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ] && grep -q 'direct-scan targets exceed the scan input limit' "$ERR"; then
  ok "apply_patch still caps ignored targets that require direct scanning"
else
  not_ok "large ignored apply_patch targets follow closed direct-scan budget policy (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

# A failed Git scan cannot claim coverage either. Open policy continues to the
# direct path, where the same aggregate cap is still applied and reported.
(
  cd "$LARGE_PATCH_REPO" || exit 2
  git add -f large-a.txt large-b.txt
  git commit -q -m retrack-large
  printf '\nsmall clean edit two\n' >>large-a.txt
  printf '\nsmall clean edit two\n' >>large-b.txt
)
large_failed_payload=$(printf '%s' "$large_payload" | jq -c '.session_id="large-failed-backstop"')
printf '%s' "$large_failed_payload" \
  | PATH="$PILOT_FAIL_DIFF_BIN:$PATH" AGENT_GUARD_TEST_REAL_GIT="$REAL_GIT" \
      AGENT_GUARD_HOOK_HOST=claude AGENT_GUARD_INFRA_FAILURE_MODE=open \
      AGENT_GUARD_WARNING_DIR="$TESTTMP/large-failed-warn" \
      "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 0 ] && grep -q 'direct-scan targets exceed the scan input limit' "$ERR"; then
  ok "apply_patch still caps tracked targets after the Git backstop fails"
else
  not_ok "failed Git backstop cannot exempt large direct targets (expected open status 0 plus cap, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

malformed_patch='*** Begin Patch
*** Add File:
+clean
*** End Patch'
malformed_payload=$(jq -nc --arg p "$malformed_patch" --arg d "$PILOT_REPO" \
  '{session_id:"pilot-apply-malformed",tool_name:"apply_patch",cwd:$d,tool_input:{patch:$p}}')
printf '%s' "$malformed_payload" \
  | AGENT_GUARD_HOOK_HOST=claude AGENT_GUARD_INFRA_FAILURE_MODE=closed \
      AGENT_GUARD_WARNING_DIR="$TESTTMP/post-target-warn" \
      "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "Codex apply_patch malformed write target follows closed infrastructure policy"
else
  not_ok "Codex apply_patch malformed target is not silently clean (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

many_patch='*** Begin Patch'
many_i=0
while [ "$many_i" -lt 129 ]; do
  many_i=$((many_i + 1))
  many_patch="$many_patch
*** Add File: ignored dir/empty-$many_i
+clean"
done
many_patch="$many_patch
*** End Patch"
many_payload=$(jq -nc --arg p "$many_patch" --arg d "$PILOT_REPO" \
  '{session_id:"pilot-apply-count",tool_name:"apply_patch",cwd:$d,tool_input:{diff:$p}}')
printf '%s' "$many_payload" \
  | AGENT_GUARD_HOOK_HOST=claude AGENT_GUARD_INFRA_FAILURE_MODE=closed \
      AGENT_GUARD_WARNING_DIR="$TESTTMP/post-target-warn" \
      "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "Codex apply_patch target count limit follows closed infrastructure policy"
else
  not_ok "Codex apply_patch bounds empty target count (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

newline_payload=$(jq -nc --arg d "$PILOT_REPO" --arg p "ignored dir/trailing
" '{session_id:"pilot-newline-target",tool_name:"Write",cwd:$d,tool_input:{file_path:$p}}')
printf '%s' "$newline_payload" \
  | AGENT_GUARD_HOOK_HOST=claude AGENT_GUARD_INFRA_FAILURE_MODE=closed \
      AGENT_GUARD_WARNING_DIR="$TESTTMP/post-target-warn" \
      "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 2 ]; then
  ok "structured Write target with a trailing newline is not silently treated as another path"
else
  not_ok "structured Write control-character target follows infrastructure policy (expected 2, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

printf '%s\n' clean >"$PILOT_REPO/ignored dir/normal.txt"
normal_payload=$(jq -nc --arg d "$PILOT_REPO" \
  '{session_id:"pilot-normal-target",tool_name:"Write",cwd:$d,tool_input:{file_path:"ignored dir/normal.txt"}}')
printf '%s' "$normal_payload" \
  | AGENT_GUARD_HOOK_HOST=claude AGENT_GUARD_INFRA_FAILURE_MODE=closed \
      AGENT_GUARD_WARNING_DIR="$TESTTMP/post-target-warn" \
      "$AG_CLI" hook-post-tool >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 0 ]; then
  ok "structured Write normal target passes under closed infrastructure policy"
else
  not_ok "structured Write normal target is not a control-character false positive (expected 0, got $status)"
  sed 's/^/  stderr: /' "$ERR"
fi

fi # end of part 1, second span
fi # end of shard 4

say "passed: $pass"
say "failed: $fail"

[ "$fail" -eq 0 ]
