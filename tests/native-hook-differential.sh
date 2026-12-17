#!/bin/sh
# native-hook-differential.sh DEVTOOLS SCANNER JQ OUT: with a built native hook
# core in plugins/agent-guard/libexec, a hook call through the launcher with
# AGENT_GUARD_NATIVE_HOOKS=on ends as the CLI alone ends it, over the generated
# corpora, and the core answers only a Read, Write, Edit, Bash command, prompt
# or tool output the CLI allows.
# DEVTOOLS is agent-guard-devtools, SCANNER the pinned gitleaks and JQ the
# reference jq, all absolute; results go to the existing directory OUT.
# native-redaction.yml, native-platforms.yml and release-candidate.yml run it.
# macOS arm64 only.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
devtools=${1:?agent-guard-devtools required}
scanner=${2:?gitleaks required}
jq=${3:?jq required}
out=${4:?output directory required}
cd "$ROOT"
# The corpora are generated; a stale fixture fails here.
python3 -I native/hook-core/corpus.py tests/fixtures/cli-differential.json \
  "$out/native-hook-corpus.json" plugins/agent-guard/config/deny-read-paths.txt \
  "$out/native-hook-control-corpus.json" "$out/native-hook-policy-pack-corpus.json" \
  "$out/native-hook-policy-pack-org-corpus.json" "$out/native-hook-org-pack.json"
cmp "$out/native-hook-corpus.json" tests/fixtures/native-hook-differential.json
cmp "$out/native-hook-control-corpus.json" tests/fixtures/native-hook-helper-control.json
cmp "$out/native-hook-policy-pack-corpus.json" tests/fixtures/native-hook-policy-pack.json
cmp "$out/native-hook-policy-pack-org-corpus.json" tests/fixtures/native-hook-policy-pack-org.json
cmp "$out/native-hook-org-pack.json" tests/fixtures/native-hook-org-pack.json
# A case installs a helper stand-in as setup --install-gitleaks-helper installs
# the warm helper, so both sides run a copy of the plugin that also pins the
# checksums such an install records.
cp -R plugins/agent-guard "$out/plugin"
cat tests/fixtures/native-hook-helper-pins.sha256 >>"$out/plugin/config/gitleaks-helper.sha256"
# Until the launcher offers PreToolUse Bash to the core under on as it does
# under ab, the copy does, so the corpus's Bash steps reach the core.
sed -e 's/^    if \[ -n "\$nk" \] && \[ "\${AGENT_GUARD_NATIVE_HOOKS:-}" = ab \] \\$/    if [ -n "$nk" ] \\/' \
  plugins/agent-guard/hooks/launch.sh >"$out/plugin/hooks/launch.sh"
if [ "$(diff plugins/agent-guard/hooks/launch.sh "$out/plugin/hooks/launch.sh" | grep -c '^[<>]')" -ne 2 ]; then
  echo '::error::the launcher no longer has the ab-only Bash offer this step widens'
  exit 1
fi
"$devtools" cli-differential \
  --baseline "$out/plugin/bin/agent-guard" --candidate "$out/plugin/bin/agent-guard" \
  --scanner "$scanner" --entry manifest --candidate-native \
  --native-allow Read --native-allow Write --native-allow Edit --native-allow Bash --native-allow UserPromptSubmit \
  --native-allow PostToolUse:Read --native-allow PostToolUse:Grep --native-allow PostToolUse:Glob \
  --native-allow PostToolUse:WebFetch --native-allow PostToolUse:Agent \
  --native-allow PostToolUse:Bash --native-allow PostToolUse:Write --native-allow PostToolUse:Edit \
  --native-allow PostToolUse:MultiEdit --native-allow PostToolUse:NotebookEdit \
  --native-allow PostToolUse:mcp__notes__read --native-allow PostToolUse:mcp__notes__write \
  --corpus tests/fixtures/native-hook-differential.json --out "$out/native-hook-differential.json"
# Generated Bash commands, the shell CLI the oracle: a command the core answers
# must be one the CLI passes with status 0 and no output.
python3 -I native/hook-core/bash_oracle.py "$out/plugin" "$scanner" "$jq" 4000 >"$out/native-bash-oracle.json"
# The other half of the control below, in that corpus: the control's stand-in
# on a clean call compares the same. The core leaves that call to the CLI
# before it reads a clock, so each side ran the stand-in once at any runner
# speed: the step left the helper's directory and, with the record of calls,
# the stand-in's file there, none of them excused.
"$jq" -e --slurpfile corpus tests/fixtures/native-hook-differential.json \
  --slurpfile control tests/fixtures/native-hook-helper-control.json \
  '($corpus[0][] | select(.name == "helper-unlisted-clean") | .helper) == $control[0][0].helper
  and ([.cases[] | select(.name == "helper-unlisted-clean")] | length == 1 and (.[0].steps[-1]
    | .equal and .native[1] == ["defer env-setting"] and (.state.helper_excused | not)
      and (.state.changes.baseline | .["state-directory"] == 1 and .["state-file"] == 2)))' \
  "$out/native-hook-differential.json"
# The control: a helper stand-in that records its calls outside the
# helper allowlist must make the comparison fail, on that case alone.
if "$devtools" cli-differential \
  --baseline "$out/plugin/bin/agent-guard" --candidate "$out/plugin/bin/agent-guard" \
  --scanner "$scanner" --entry manifest --candidate-native \
  --corpus tests/fixtures/native-hook-helper-control.json --out "$out/native-hook-helper-control.json"; then
  echo '::error::the helper control found no difference: helper state outside the allowlist is no longer compared'
  exit 1
fi
# It fails for the reason it exists: the core started the helper, deferred,
# and the same answer reached the host, so only the helper's record
# mark differs, one file on each side; the rest of the state, the core's
# call to the helper (the same as the CLI's) and every earlier step match.
# On a slow runner the scan outruns its limit before it reports the token
# (defer scan-timeout): the core started the helper and deferred all the same.
"$jq" -e '.complete == true and .different_cases == ["helper-unlisted-finding"]
  and (.cases[0].steps | .[:-1] | all(.equal)) and (.cases[0].steps[-1]
    | (.native[1] == ["helper", "defer scan-finding"] or .native[1] == ["helper", "defer scan-timeout"]) and .status[0] == .status[1]
    and .stdout.equal and .stderr.equal and (.state.equal | not) and .state.helper_excused
    and .state.differing == {"baseline": {"state-file": 1}, "candidate": {"state-file": 1}, "in_helper_directory": true}
    and .calls.equal)' \
  "$out/native-hook-helper-control.json"
# The control for a step's native line: only the core's own time (defer late)
# may stand in for allow. The first call in an empty state directory is one
# the core leaves to the CLI for another reason, so marking it allow must
# fail the comparison as unexpected and not count it late; the second call,
# which the core answers, keeps that the only reason it fails.
read_step='{"args": ["hook-pre-tool"], "native": "allow", "input": {"hook_event_name": "PreToolUse", "session_id": "parity", "cwd": "{{REPO}}", "tool_name": "Read", "tool_input": {"file_path": "{{REPO}}/README.md"}}}'
printf '[{"name": "cold-read-marked-allow", "steps": [%s, %s]}]\n' "$read_step" "$read_step" \
  >"$out/native-hook-native-line-control-corpus.json"
if "$devtools" cli-differential \
  --baseline "$out/plugin/bin/agent-guard" --candidate "$out/plugin/bin/agent-guard" \
  --scanner "$scanner" --entry manifest --candidate-native --native-allow Read \
  --corpus "$out/native-hook-native-line-control-corpus.json" --out "$out/native-hook-native-line-control.json" \
  2>"$out/native-hook-native-line-control.err"; then
  echo '::error::the native line control passed: a call the core left to the CLI for another reason than its time no longer fails a step marked allow'
  exit 1
fi
grep -qF 'the native core traced another line than a step marks native' "$out/native-hook-native-line-control.err"
"$jq" -e '.complete == true and .differences == 0 and .native.allow == 1 and .native.defer == {"state-missing": 1}
  and .native_expected == {"steps": 2, "unexpected": 1} and .native_late == {"steps": 0, "cases": []}
  and .native_slow == {"steps": 0, "cases": []}' \
  "$out/native-hook-native-line-control.json"
# Policy packs: through a copy of the plugin whose launcher offers the
# core every call, the core must answer beside a pack only where the CLI
# would apply no rule and refuse no pack, leave every other call to the
# CLI, and leave a call beside a settings file to it (the launcher's own
# check is the other defense). Its launcher starts from the copy above,
# which offers PreToolUse Bash too, so the corpus's Bash steps reach the core.
cp -R plugins/agent-guard "$out/pack-plugin"
sed -e 's/^  on:claude:hook-pre-tool|ab:claude:hook-pre-tool) settings_file_present || native_run ;;$/  on:claude:hook-pre-tool|ab:claude:hook-pre-tool) native_run ;;/' \
  -e 's/^  on:claude:hook-user-prompt|on:codex:hook-user-prompt|on:claude:hook-post-tool) settings_file_present || native_run ;;$/  on:claude:hook-user-prompt|on:codex:hook-user-prompt|on:claude:hook-post-tool) native_run ;;/' \
  -e 's/^  ab:claude:hook-user-prompt|ab:codex:hook-user-prompt|ab:claude:hook-post-tool) settings_file_present || native_run ;;$/  ab:claude:hook-user-prompt|ab:codex:hook-user-prompt|ab:claude:hook-post-tool) native_run ;;/' \
  "$out/plugin/hooks/launch.sh" >"$out/pack-plugin/hooks/launch.sh"
if [ "$(grep -c ') native_run ;;$' plugins/agent-guard/hooks/launch.sh)" -ne 0 ] ||
  [ "$(grep -c ') native_run ;;$' "$out/pack-plugin/hooks/launch.sh")" -ne 3 ]; then
  echo '::error::the launcher no longer has the settings checks this step removes'
  exit 1
fi
# pack_differential CORPUS REPORT TOOL...: the comparison, in which the core
# must answer a call of each TOOL, then what the CLI answered at each step
# the corpus marks with "expect", on both sides.
pack_differential() {
  pd_corpus=$1
  pd_report=$2
  shift 2
  for pd_tool do
    set -- "$@" --native-allow "$pd_tool"
    shift
  done
  "$devtools" cli-differential \
    --baseline plugins/agent-guard/bin/agent-guard --candidate "$out/pack-plugin/bin/agent-guard" \
    --scanner "$scanner" --entry manifest --candidate-native "$@" \
    --corpus "$pd_corpus" --out "$pd_report"
  set -- "$pd_corpus" "$pd_report"
  "$jq" -e --slurpfile corpus "$1" '
    (.cases | map({key: .name, value: .steps}) | from_entries) as $report
    | [$corpus[0][] | .name as $name | .steps | to_entries[] | select(.value.expect != null)
       | {name: $name, step: .key, expect: .value.expect, got: $report[$name][.key].decision}
       | select(.got != [.expect, .expect])]
    | if . == [] then true else (.[] | tostring | stderr | false) end' "$2" >/dev/null
}
pack_differential tests/fixtures/native-hook-policy-pack.json "$out/native-hook-policy-pack.json" \
  Read Write Edit Bash UserPromptSubmit PostToolUse:Read PostToolUse:Bash PostToolUse:Write
# An audit or count record is the CLI's to write: the comparison holds it,
# and the CLI wrote one.
"$jq" -e '[.cases[] | select(.name == "pack-audit" or .name == "pack-count-mode" or .name == "pack-rule-count-mode")
  | .steps[2].state.changes.baseline["policy-audit"]] | . == [1, 1, 1]' \
  "$out/native-hook-policy-pack.json" >/dev/null
# Organization packs live at a fixed root-owned path, so this corpus runs
# only where sudo needs no password (CI); the directory must not exist
# before, and is removed after.
org_parent='/Library/Application Support/agent-guard'
if [ "$(uname -s)" = Darwin ] && sudo -n true 2>/dev/null; then
  if [ -e "$org_parent" ] || [ -L "$org_parent" ]; then
    echo "::error::$org_parent exists; the organization pack cases need it absent"
    exit 1
  fi
  trap 'sudo rm -rf "$org_parent"' EXIT
  sudo mkdir -p "$org_parent/policies"
  sudo install -m 644 tests/fixtures/native-hook-org-pack.json "$org_parent/policies/org-base.json"
  pack_differential tests/fixtures/native-hook-policy-pack-org.json "$out/native-hook-policy-pack-org.json" \
    Read Write Edit Bash
  sudo rm -rf "$org_parent"
  trap - EXIT
elif [ -n "${GITHUB_ACTIONS:-}" ]; then
  echo '::error::the organization pack cases need sudo without a password'
  exit 1
else
  echo 'native-hook-differential: organization pack cases skipped (sudo needs a password)' >&2
fi
sh tests/native-hook-pin.sh "$ROOT/plugins/agent-guard"
sh tests/native-hook-prune.sh "$ROOT/plugins/agent-guard"
