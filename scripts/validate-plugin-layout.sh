#!/usr/bin/env sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
PLUGIN_ROOT="$ROOT/plugins/agent-guard"
tmpdir=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-layout.XXXXXX")
trap 'rm -rf "$tmpdir"' EXIT INT TERM

failures=0
run_codex=0
run_claude=0
run_marketplace=0
run_archive=0
run_disclosures=0

usage() {
  printf 'usage: %s [--all|--codex|--claude|--marketplace|--archive|--disclosures]\n' "$0" >&2
}

ok() {
  printf 'ok: %s\n' "$1"
}

fail() {
  printf 'not ok: %s\n' "$1" >&2
  failures=$((failures + 1))
}

require_file() {
  if [ -f "$1" ]; then
    ok "$1 exists"
  else
    fail "$1 exists"
  fi
}

require_json() {
  require_file "$1"
  if [ -f "$1" ] && jq -e . "$1" >/dev/null; then
    ok "$1 is valid JSON"
  else
    fail "$1 is valid JSON"
  fi
}

contains_shell_variable_reference() {
  value=$1
  name=$2
  pattern=$(printf '\\$\\{%s([^A-Za-z0-9_]|$)|\\$%s([^A-Za-z0-9_]|$)' "$name" "$name")

  printf '%s\n' "$value" | grep -Eq "($pattern)"
}

validate_hook_commands() {
  manifest=$1
  host=$2
  required=$3

  command_list="$tmpdir/$host-commands.txt"
  jq -r '.hooks | to_entries[] | .value[] | .hooks[]? | select(.type == "command") | .command' "$manifest" >"$command_list"
  if [ -s "$command_list" ]; then
    ok "$host hook commands are declared"
  else
    fail "$host hook commands are declared"
    return
  fi

  # Codex lists a hook without statusMessage as "Unnamed hook" in /hooks.
  if jq -e '[.hooks[][] | .hooks[]? | .statusMessage] as $names
            | ($names | length) > 0
              and all($names[]; type == "string" and startswith("agent-guard: "))
              and ($names | unique | length) == ($names | length)' "$manifest" >/dev/null; then
    ok "$host hooks each declare a distinct agent-guard statusMessage"
  else
    fail "$host hooks each declare a distinct agent-guard statusMessage"
  fi

  while IFS= read -r command; do
    # One short reviewable line that hands the host-selected root to the
    # shipped launcher; the resolver and policy live in hooks/launch.sh.
    case "$command" in
      *'exec sh "$q/hooks/launch.sh" '*' "$r";'*)
        ok "$host hook command delegates to hooks/launch.sh" ;;
      *) fail "$host hook command delegates to hooks/launch.sh" ;;
    esac
    if [ "$(printf '%s' "$command" | wc -c | tr -d ' ')" -le 600 ]; then
      ok "$host hook command stays within 600 bytes"
    else
      fail "$host hook command stays within 600 bytes"
    fi
    case "$required" in
      PLUGIN_ROOT)
        if contains_shell_variable_reference "$command" PLUGIN_ROOT; then
          ok "$host hook command uses PLUGIN_ROOT"
        else
          fail "$host hook command uses PLUGIN_ROOT"
        fi
        if contains_shell_variable_reference "$command" CLAUDE_PLUGIN_ROOT || contains_shell_variable_reference "$command" CODEX_PLUGIN_ROOT; then
          fail "$host hook command avoids CLAUDE_PLUGIN_ROOT and CODEX_PLUGIN_ROOT"
        else
          ok "$host hook command avoids CLAUDE_PLUGIN_ROOT and CODEX_PLUGIN_ROOT"
        fi
        ;;
      *)
        if contains_shell_variable_reference "$command" "$required"; then
          ok "$host hook command uses $required"
        else
          fail "$host hook command uses $required"
        fi
        if contains_shell_variable_reference "$command" CODEX_PLUGIN_ROOT; then
          fail "$host hook command avoids CODEX_PLUGIN_ROOT"
        else
          ok "$host hook command avoids CODEX_PLUGIN_ROOT"
        fi
        if contains_shell_variable_reference "$command" PLUGIN_ROOT; then
          fail "$host hook command avoids generic PLUGIN_ROOT"
        else
          ok "$host hook command avoids generic PLUGIN_ROOT"
        fi
        ;;
    esac
  done <"$command_list"
}

# Both hosts' manifest commands exec this launcher, so it must ship as a plain
# file the host's `sh` can parse. A symlink could point outside the plugin
# payload that Codex hashes for trust.
validate_hook_launcher() {
  launcher="$PLUGIN_ROOT/hooks/launch.sh"
  if [ -f "$launcher" ] && [ ! -L "$launcher" ]; then
    ok "$1 hook launcher hooks/launch.sh is a regular file"
  else
    fail "$1 hook launcher hooks/launch.sh is a regular file"
    return
  fi
  if sh -n "$launcher"; then
    ok "$1 hook launcher passes sh -n"
  else
    fail "$1 hook launcher passes sh -n"
  fi
}

validate_archive_contains() {
  archive=$1
  path=$2

  if grep -Fxq "$path" "$archive.list"; then
    ok "release archive includes $path"
  else
    fail "release archive includes $path"
  fi
}

validate_codex_setup_skill() {
  skill="$PLUGIN_ROOT/codex-skills/setup-agent-guard/SKILL.md"
  metadata="$PLUGIN_ROOT/codex-skills/setup-agent-guard/agents/openai.yaml"

  require_file "$skill"
  require_file "$metadata"
  if [ -f "$skill" ] \
     && [ "$(sed -n '1p' "$skill")" = "---" ] \
     && [ "$(sed -n '2p' "$skill")" = "name: setup-agent-guard" ] \
     && sed -n '3p' "$skill" | grep -Eq '^description: .+' \
     && [ "$(sed -n '4p' "$skill")" = "---" ] \
     && grep -Fq '../../skills/setup-agent-guard/SKILL.md' "$skill"; then
    ok "Codex setup-agent-guard wrapper has valid frontmatter and canonical reference"
  else
    fail "Codex setup-agent-guard wrapper has valid frontmatter and canonical reference"
  fi
  if [ -f "$metadata" ] \
     && grep -Eq '^[[:space:]]*display_name:[[:space:]]+"?.+"?$' "$metadata" \
     && grep -Eq '^[[:space:]]*short_description:[[:space:]]+"?.+"?$' "$metadata" \
     && grep -Fq '$setup-agent-guard' "$metadata" \
     && grep -Fxq '  allow_implicit_invocation: false' "$metadata"; then
    ok "Codex setup-agent-guard UI metadata is explicit-only"
  else
    fail "Codex setup-agent-guard UI metadata is explicit-only"
  fi
}

validate_codex_shell_setup_skill() {
  skill="$PLUGIN_ROOT/codex-skills/setup-shell/SKILL.md"
  metadata="$PLUGIN_ROOT/codex-skills/setup-shell/agents/openai.yaml"
  legacy_command="$PLUGIN_ROOT/commands/setup-shell.md"

  require_file "$skill"
  require_file "$metadata"
  if [ -f "$skill" ] \
     && [ "$(sed -n '1p' "$skill")" = "---" ] \
     && [ "$(sed -n '2p' "$skill")" = "name: setup-shell" ] \
     && sed -n '3p' "$skill" | grep -Eq '^description: .+' \
     && [ "$(sed -n '4p' "$skill")" = "---" ] \
     && grep -Fq '../../skills/setup-shell/SKILL.md' "$skill"; then
    ok "Codex setup-shell wrapper has valid frontmatter and canonical reference"
  else
    fail "Codex setup-shell wrapper has valid frontmatter and canonical reference"
  fi
  if [ -f "$metadata" ] \
     && grep -Eq '^[[:space:]]*display_name:[[:space:]]+"?.+"?$' "$metadata" \
     && grep -Eq '^[[:space:]]*short_description:[[:space:]]+"?.+"?$' "$metadata" \
     && grep -Fq '$setup-shell' "$metadata"; then
    ok "Codex setup-shell UI metadata is complete"
  else
    fail "Codex setup-shell UI metadata is complete"
  fi
  if [ ! -e "$legacy_command" ]; then
    ok "setup-shell has a single skill implementation"
  else
    fail "setup-shell has a single skill implementation"
  fi
}

validate_claude_setup_skill() {
  skill="$PLUGIN_ROOT/skills/setup-agent-guard/SKILL.md"

  require_file "$skill"
  if [ -f "$skill" ] \
     && [ "$(sed -n '1p' "$skill")" = "---" ] \
     && [ "$(sed -n '2p' "$skill")" = "name: setup-agent-guard" ] \
     && sed -n '3p' "$skill" | grep -Eq '^description: .+' \
     && [ "$(sed -n '4p' "$skill")" = "disable-model-invocation: true" ] \
     && [ "$(sed -n '5p' "$skill")" = "---" ]; then
    ok "Claude setup-agent-guard skill is explicit-only"
  else
    fail "Claude setup-agent-guard skill is explicit-only"
  fi
}

validate_claude_shell_setup_skill() {
  skill="$PLUGIN_ROOT/skills/setup-shell/SKILL.md"

  require_file "$skill"
  if [ -f "$skill" ] \
     && [ "$(sed -n '1p' "$skill")" = "---" ] \
     && [ "$(sed -n '2p' "$skill")" = "name: setup-shell" ] \
     && sed -n '3p' "$skill" | grep -Eq '^description: .+' \
     && [ "$(sed -n '4p' "$skill")" = "---" ]; then
    ok "Claude setup-shell skill has valid required frontmatter"
  else
    fail "Claude setup-shell skill has valid required frontmatter"
  fi
}

validate_versions() {
  cli_version=$(sed -n 's/^VERSION=//p' "$PLUGIN_ROOT/bin/agent-guard")
  claude_version=$(jq -r '.version // ""' "$PLUGIN_ROOT/.claude-plugin/plugin.json")
  codex_version=$(jq -r '.version // ""' "$PLUGIN_ROOT/.codex-plugin/plugin.json")
  marketplace_version=$(jq -r '.plugins[] | select(.name == "agent-guard") | .version // ""' "$ROOT/.claude-plugin/marketplace.json")
  managed_claude_ref=$(jq -r '.extraKnownMarketplaces["agent-guard"].source.ref // ""' "$ROOT/deployment/claude-managed-settings.example.json")
  lib_versions_ok=yes
  for lib_file in "$PLUGIN_ROOT"/bin/lib/*.sh; do
    [ -e "$lib_file" ] || continue
    [ "$(sed -n 's/^AG_LIB_VERSION=//p' "$lib_file")" = "$cli_version" ] || lib_versions_ok=no
  done
  if [ -n "$cli_version" ] && [ "$lib_versions_ok" = yes ]; then
    ok "bin/lib files name the CLI version ($cli_version)"
  else
    fail "bin/lib files name the CLI version ($cli_version)"
  fi

  if printf '%s\n' "$cli_version" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$'; then
    ok "Agent Guard CLI version is plain semver"
  else
    fail "Agent Guard CLI version is plain semver"
  fi
  if [ -n "$cli_version" ] \
     && [ "$claude_version" = "$cli_version" ] \
     && [ "$codex_version" = "$cli_version" ] \
     && [ "$marketplace_version" = "$cli_version" ] \
     && [ "$managed_claude_ref" = "v$cli_version" ]; then
    ok "CLI, Claude, Codex, marketplace, and managed settings versions match ($cli_version)"
  else
    fail "CLI, Claude, Codex, marketplace, and managed settings versions match"
  fi
}

validate_codex() {
  require_json "$PLUGIN_ROOT/.codex-plugin/plugin.json"
  require_json "$PLUGIN_ROOT/hooks.json"
  validate_codex_setup_skill
  validate_codex_shell_setup_skill

  if jq -e '.hooks == "./hooks.json" and .skills == "./codex-skills/"' "$PLUGIN_ROOT/.codex-plugin/plugin.json" >/dev/null; then
    ok "Codex plugin manifest declares hook and skill paths"
  else
    fail "Codex plugin manifest declares hook and skill paths"
  fi

  validate_hook_commands "$PLUGIN_ROOT/hooks.json" "Codex" "PLUGIN_ROOT"
  validate_hook_launcher Codex
}

validate_claude() {
  require_json "$PLUGIN_ROOT/.claude-plugin/plugin.json"
  require_json "$PLUGIN_ROOT/hooks/hooks.json"
  validate_claude_setup_skill
  validate_claude_shell_setup_skill
  if jq -e 'has("skills") | not' "$PLUGIN_ROOT/.claude-plugin/plugin.json" >/dev/null; then
    ok "Claude manifest uses the additive default skills directory"
  else
    fail "Claude manifest uses the additive default skills directory"
  fi
  validate_hook_commands "$PLUGIN_ROOT/hooks/hooks.json" "Claude" "CLAUDE_PLUGIN_ROOT"
  validate_hook_launcher Claude

  command_count=0
  for command_file in "$PLUGIN_ROOT"/commands/*.md; do
    [ -e "$command_file" ] || continue
    command_count=$((command_count + 1))
    if grep -Eq '(\$\{CLAUDE_PLUGIN_ROOT([^A-Za-z0-9_]|$)|\$CLAUDE_PLUGIN_ROOT([^A-Za-z0-9_]|$))' "$command_file"; then
      ok "$command_file uses CLAUDE_PLUGIN_ROOT"
    else
      fail "$command_file uses CLAUDE_PLUGIN_ROOT"
    fi
  done

  if [ "$command_count" -gt 0 ]; then
    ok "Claude slash command markdown files are present"
  else
    fail "Claude slash command markdown files are present"
  fi
}

validate_marketplace() {
  require_json "$ROOT/.agents/plugins/marketplace.json"
  require_json "$ROOT/.claude-plugin/marketplace.json"
  validate_versions

  # Both catalogs fetch the plugin from the release tag, the commit beside
  # main that adds the hook core; main itself holds no binary.
  cli_version=$(sed -n 's/^VERSION=//p' "$PLUGIN_ROOT/bin/agent-guard")
  if jq -e --arg ref "v$cli_version" '.plugins[] | select(.name == "agent-guard") | .source
      == {source: "git-subdir", url: "https://github.com/JeongJaeSoon/agent-guard.git", path: "./plugins/agent-guard", ref: $ref}' \
      "$ROOT/.agents/plugins/marketplace.json" >/dev/null; then
    ok "Codex marketplace fetches ./plugins/agent-guard from tag v$cli_version"
  else
    fail "Codex marketplace fetches ./plugins/agent-guard from tag v$cli_version"
  fi

  if jq -e --arg ref "v$cli_version" '.plugins[] | select(.name == "agent-guard") | .source
      == {source: "git-subdir", url: "https://github.com/JeongJaeSoon/agent-guard.git", path: "plugins/agent-guard", ref: $ref}' \
      "$ROOT/.claude-plugin/marketplace.json" >/dev/null; then
    ok "Claude marketplace fetches plugins/agent-guard from tag v$cli_version"
  else
    fail "Claude marketplace fetches plugins/agent-guard from tag v$cli_version"
  fi
}

# The repo root and the shipped plugin each carry their own copy of these
# disclosures: GitHub reads the root ones, the plugin ships its own so a
# standalone install is self-contained. They must stay byte-identical — an edit
# to one and not the other publishes two different policies under one name.
# Links in them must be absolute, since the plugin copy is installed outside
# the repo.
SHARED_DISCLOSURES='LICENSE PRIVACY.md SECURITY.md SUPPORT.md THIRD_PARTY_NOTICES.md'

validate_shared_disclosures() {
  for doc in $SHARED_DISCLOSURES; do
    if cmp -s "$ROOT/$doc" "$PLUGIN_ROOT/$doc"; then
      ok "$doc is identical at the repo root and in the plugin"
    else
      fail "$doc is identical at the repo root and in the plugin"
    fi
  done
}

validate_archive() {
  validate_shared_disclosures

  archive="$tmpdir/agent-guard-validation.tar.gz"

  "$ROOT/scripts/build-release-tarball.sh" 0.0.0 "$archive"
  tar -tzf "$archive" | sed 's#^\./##' >"$archive.list"

  validate_archive_contains "$archive" ".codex-plugin/plugin.json"
  validate_archive_contains "$archive" ".claude-plugin/plugin.json"
  validate_archive_contains "$archive" "hooks.json"
  validate_archive_contains "$archive" "hooks/hooks.json"
  validate_archive_contains "$archive" "hooks/launch.sh"
  validate_archive_contains "$archive" "README.md"
  for doc in $SHARED_DISCLOSURES; do
    validate_archive_contains "$archive" "$doc"
  done
  validate_archive_contains "$archive" "codex-skills/setup-agent-guard/SKILL.md"
  validate_archive_contains "$archive" "codex-skills/setup-agent-guard/agents/openai.yaml"
  validate_archive_contains "$archive" "codex-skills/setup-shell/SKILL.md"
  validate_archive_contains "$archive" "codex-skills/setup-shell/agents/openai.yaml"
  validate_archive_contains "$archive" "skills/setup-agent-guard/SKILL.md"
  validate_archive_contains "$archive" "skills/setup-shell/SKILL.md"
  validate_archive_contains "$archive" "deployment/claude-managed-settings.example.json"

  if [ -d "$PLUGIN_ROOT/commands" ]; then
    archive_command_count=$(find "$PLUGIN_ROOT/commands" -type f -name '*.md' | wc -l | tr -d ' ')
  else
    archive_command_count=0
  fi
  if [ "$archive_command_count" -gt 0 ]; then
    for command_file in "$PLUGIN_ROOT"/commands/*.md; do
      command_name=${command_file#"$PLUGIN_ROOT/"}
      validate_archive_contains "$archive" "$command_name"
    done
  else
    fail "release archive has command markdown files to validate"
  fi
}

if [ "$#" -eq 0 ]; then
  run_codex=1
  run_claude=1
  run_marketplace=1
  run_archive=1
fi

for mode in "$@"; do
  case "$mode" in
    --all)
      run_codex=1
      run_claude=1
      run_marketplace=1
      run_archive=1
      ;;
    --codex) run_codex=1 ;;
    --claude) run_claude=1 ;;
    --marketplace) run_marketplace=1 ;;
    --archive) run_archive=1 ;;
    --disclosures) run_disclosures=1 ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      usage
      exit 2
      ;;
  esac
done

[ "$run_codex" -eq 1 ] && validate_codex
[ "$run_claude" -eq 1 ] && validate_claude
[ "$run_marketplace" -eq 1 ] && validate_marketplace
[ "$run_archive" -eq 1 ] && validate_archive
[ "$run_disclosures" -eq 1 ] && [ "$run_archive" -eq 0 ] && validate_shared_disclosures

if [ "$failures" -eq 0 ]; then
  printf 'plugin layout validation passed\n'
else
  printf 'plugin layout validation failed: %s issue(s)\n' "$failures" >&2
  exit 1
fi
