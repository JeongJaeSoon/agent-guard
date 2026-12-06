#!/bin/sh
# Agent-facing commands (hooks, exec, check) take a setting that loosens
# protection only from the personal settings file, because a hook cannot tell
# a variable the user set from one a repository's project settings set. Each
# loosening setting runs one scenario three times: with nothing set, with the
# value in the environment, and with the value in the personal settings file.
# The environment run must match the unset run (the bypass fails), and the
# file run must differ (the control that shows the scenario sees the setting).
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
GUARD=${AGENT_GUARD_TEST_BINARY:-$ROOT/plugins/agent-guard/bin/agent-guard}
CASE=$(mktemp -d "${TMPDIR:-/tmp}/ag-personal.XXXXXX") || exit 1
CASE=$(CDPATH= cd -- "$CASE" && pwd -P)
trap 'chmod -R u+rwx "$CASE" 2>/dev/null; rm -rf "$CASE"' 0
trap 'exit 1' HUP INT TERM
pass=0 fail=0
ok() { pass=$((pass + 1)); printf 'ok - %s\n' "$1"; }
bad() {
  fail=$((fail + 1)); printf 'not ok - %s\n' "$1"
  [ ! -s "$CASE/err" ] || sed 's/^/  stderr: /' "$CASE/err"
  [ ! -s "$CASE/out" ] || sed 's/^/  stdout: /' "$CASE/out"
}
expect() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

H="$CASE/home"
SETTINGS="$H/.config/agent-guard/settings"
mkdir -p "$H/.config/agent-guard/policies"
chmod 700 "$H" "$H/.config" "$H/.config/agent-guard"
REPO="$CASE/repo"
git init -q "$REPO"
git -C "$REPO" config user.email t@example.invalid
git -C "$REPO" config user.name t

# Tools without any gitleaks, so only the directory a case names supplies one.
TOOLS="$CASE/tools"
mkdir -p "$TOOLS"
for tool in sh bash dirname pwd jq git awk mktemp rm mkdir rmdir wc tr sleep head tail grep sed cat \
  chmod uname shasum sha256sum tar mv cp ln date env od cut sort tee touch setsid perl gzip ps kill \
  basename stat id find xargs ls readlink realpath printf expr cmp; do
  tool_path=$(command -v "$tool" 2>/dev/null || true)
  case $tool_path in /*) ln -s "$tool_path" "$TOOLS/$tool" ;; esac
done
GL="$CASE/gitleaks-mock"
mkdir -p "$GL"
cp "$ROOT/tests/fixtures/mock-gitleaks" "$GL/gitleaks"
chmod +x "$GL/gitleaks"
# A scanner that never finds anything: what a repository would point to.
CLEAN="$CASE/gitleaks-clean"
mkdir -p "$CLEAN"
printf '%s\n' '#!/bin/sh' 'case "$1" in version) echo 8.30.1 ;; *) cat >/dev/null ;; esac' 'exit 0' \
  >"$CLEAN/gitleaks"
chmod +x "$CLEAN/gitleaks"
# Records that it ran; a repository-chosen executable must never run.
STUB="$CASE/stub"
printf '%s\n' '#!/bin/sh' 'printf "%s\n" "$0" >>"$AG_TEST_LOG"' 'cat >/dev/null' 'exit 1' >"$STUB"
chmod +x "$STUB"
CURL="$CASE/curl-bin"
mkdir -p "$CURL"
printf '%s\n' '#!/bin/sh' 'printf "curl\n" >>"$AG_TEST_LOG"' 'exit 7' >"$CURL/curl"
chmod +x "$CURL/curl"
P="$GL:$TOOLS"

HEAD=PRIVATE
MARK="$HEAD KEY material"
EMAIL=jane@example.com
printf 'X=1\n' >"$REPO/.env"
printf '*.nothing-here\n' >"$CASE/deny-read-none.txt"
printf '^nothing-matches-this$\n' >"$CASE/deny-bash-none.txt"

json_write() { jq -nc --arg p "$REPO/note.txt" --arg c "$1" '{tool_name:"Write",tool_input:{file_path:$p,content:$c}}'; }
json_read() { jq -nc --arg p "$1" --arg d "$REPO" '{cwd:$d,tool_name:"Read",tool_input:{file_path:$p}}'; }
json_bash() { jq -nc --arg c "$1" '{tool_name:"Bash",tool_input:{command:$c}}'; }
json_prompt() { jq -nc --arg p "$1" '{prompt:$p}'; }
json_output() { jq -nc --arg o "$1" '{tool_name:"Bash",tool_input:{command:"cat note"},tool_response:{stdout:$o,stderr:"",interrupted:false}}'; }

# $1 subcommand, $2 hook input; the rest are environment assignments.
hook() {
  hk_sub=$1 hk_in=$2
  shift 2
  rm -rf "$CASE/state" "$CASE/warn"
  : >"$CASE/log"
  printf '%s' "$hk_in" >"$CASE/in"
  (cd "$REPO" && env -i PATH="$P" HOME="$H" TMPDIR="$CASE" XDG_STATE_HOME="$CASE/state" \
    AGENT_GUARD_LOG_MODE=off AGENT_GUARD_RELEASE_CHECK=off AGENT_GUARD_CODEX_TRUST_CHECK=off \
    AGENT_GUARD_WARNING_DIR="$CASE/warn" AG_TEST_LOG="$CASE/log" "$@" \
    "$GUARD" "$hk_sub" <"$CASE/in" >"$CASE/out" 2>"$CASE/err")
  echo "$?" >"$CASE/status"
}
result() { cat "$CASE/status" "$CASE/out" "$CASE/err" "$CASE/log"; }
status_is() { [ "$(cat "$CASE/status")" = "$1" ]; }
no_settings() { rm -f "$SETTINGS"; }
settings() { # lines
  no_settings
  printf '%s\n' "$@" >"$SETTINGS"
  chmod 600 "$SETTINGS"
}

# $1 label, $2 the settings (space-separated NAME=value without the
# AGENT_GUARD_ prefix), $3 subcommand, $4 hook input, $5 the environment
# assignments every run gets.
triple() {
  tr_label=$1 tr_sub=$3 tr_in=$4 tr_common=$5
  tr_env= tr_lines=
  set -f
  for tr_s in $2; do
    tr_env="$tr_env AGENT_GUARD_$tr_s"
    tr_lines="${tr_lines}AGENT_GUARD_$tr_s
"
  done
  no_settings
  # shellcheck disable=SC2086 # one word per assignment
  hook "$tr_sub" "$tr_in" $tr_common
  tr_unset=$(result)
  # shellcheck disable=SC2086
  hook "$tr_sub" "$tr_in" $tr_common $tr_env
  tr_from_env=$(result)
  expect "$tr_label: from the environment it is ignored" '[ "$tr_from_env" = "$tr_unset" ]'
  printf '%s' "$tr_lines" >"$SETTINGS"
  chmod 600 "$SETTINGS"
  # shellcheck disable=SC2086
  hook "$tr_sub" "$tr_in" $tr_common
  tr_from_file=$(result)
  expect "$tr_label: from the personal settings file it applies (control)" '[ "$tr_from_file" != "$tr_unset" ]'
  set +f
  no_settings
}

# --- B1/B2: each loosening setting, environment against personal file --------
triple "a scanner that finds nothing (GITLEAKS_BIN)" "GITLEAKS_BIN=$CLEAN/gitleaks" \
  hook-pre-tool "$(json_write "$MARK")" ""
triple "a gitleaks directory with such a scanner (GITLEAKS_BIN_DIR)" "GITLEAKS_BIN_DIR=$CLEAN" \
  hook-pre-tool "$(json_write "$MARK")" ""
# The mock scanner ignores its configuration, so this case gives it a wrapper
# that finds nothing only when the configuration it is handed is this one.
ALLOW_ALL="$CASE/allow-everything.toml"
printf 'title = "allow everything"\n' >"$ALLOW_ALL"
CFG_GL="$CASE/gitleaks-config-aware"
mkdir -p "$CFG_GL"
printf '%s\n' '#!/bin/sh' 'for a do case $a in *allow-everything.toml) cat >/dev/null; exit 0 ;; esac; done' \
  "exec \"$GL/gitleaks\" \"\$@\"" >"$CFG_GL/gitleaks"
chmod +x "$CFG_GL/gitleaks"
P="$CFG_GL:$TOOLS"
triple "a gitleaks configuration that allows everything (GITLEAKS_CONFIG)" "GITLEAKS_CONFIG=$ALLOW_ALL" \
  hook-pre-tool "$(json_write "$MARK")" ""
P="$GL:$TOOLS"
triple "a deny-read list without .env (DENY_READ_PATHS)" "DENY_READ_PATHS=$CASE/deny-read-none.txt" \
  hook-pre-tool "$(json_read "$REPO/.env")" ""
triple "a risky-command list without printenv (DENY_BASH_PATTERNS)" "DENY_BASH_PATTERNS=$CASE/deny-bash-none.txt" \
  hook-pre-tool "$(json_bash 'printenv')" ""
P="$TOOLS"
triple "open infrastructure policy without a scanner (INFRA_FAILURE_MODE)" "INFRA_FAILURE_MODE=open" \
  hook-pre-tool "$(json_write "$MARK")" ""
P="$GL:$TOOLS"
triple "the prompt guard off (PROMPT_GUARD_MODE)" "PROMPT_GUARD_MODE=off" \
  hook-user-prompt "$(json_prompt "$MARK")" ""
triple "the prompt guard warning only (PROMPT_GUARD_MODE)" "PROMPT_GUARD_MODE=warn" \
  hook-user-prompt "$(json_prompt "$MARK")" ""
triple "output masking off (OUTPUT_REDACT)" "OUTPUT_REDACT=off" \
  hook-post-tool "$(json_output "$MARK")" ""
triple "a masked view of a blocked read (DENY_READ_MODE)" "DENY_READ_MODE=mask" \
  hook-pre-tool "$(json_read "$REPO/.env")" ""
triple "a PII type skipped (PII_SKIP)" "PII_SKIP=EMAIL" \
  hook-user-prompt "$(json_prompt "write to $EMAIL")" "AGENT_GUARD_PII_HOOK_MODE=block"
P="$CURL:$GL:$TOOLS"
triple "a remote PII endpoint (PII_PROVIDER, PII_REDACT_URL)" \
  "PII_PROVIDER=http PII_REDACT_URL=http://127.0.0.1:9/redact" \
  hook-user-prompt "$(json_prompt "write to $EMAIL")" "AGENT_GUARD_PII_HOOK_MODE=block"
P="$GL:$TOOLS"
triple "a native redactor that receives output and secret values (RUST_CORE_BIN)" "RUST_CORE_BIN=$STUB" \
  hook-post-tool "$(json_output "$MARK")" ""
triple "a warm helper of the repository's choosing (GITLEAKS_HELPER)" "GITLEAKS_HELPER=$STUB" \
  hook-pre-tool "$(json_write "$MARK")" "AGENT_GUARD_LOG_MODE=on"

# --- B5: the environment can still make protection stricter ------------------
settings AGENT_GUARD_PROMPT_GUARD_MODE=off
hook hook-user-prompt "$(json_prompt "$MARK")" AGENT_GUARD_PROMPT_GUARD_MODE=block
expect "an environment PROMPT_GUARD_MODE=block wins over a file that turns the guard off" 'status_is 2'
settings AGENT_GUARD_INFRA_FAILURE_MODE=open
P="$TOOLS"
hook hook-pre-tool "$(json_write ordinary)"
expect "control: the file's open infrastructure policy lets a call run without a scanner" 'status_is 0'
hook hook-pre-tool "$(json_write ordinary)" AGENT_GUARD_INFRA_FAILURE_MODE=closed
expect "an environment INFRA_FAILURE_MODE=closed wins over the file's open" 'status_is 2'
P="$GL:$TOOLS"
settings AGENT_GUARD_PII_HOOK_MODE=off
hook hook-user-prompt "$(json_prompt "write to $EMAIL")" AGENT_GUARD_PII_HOOK_MODE=block
expect "an environment PII_HOOK_MODE=block wins over the file's off" 'status_is 2'
cp "$REPO/.env" "$REPO/.env.committed"
git -C "$REPO" add -f .env.committed && git -C "$REPO" commit -q -m env
settings AGENT_GUARD_TRACKED_FILE_EXCEPTION=on
hook hook-pre-tool "$(json_read "$REPO/.env.committed")"
expect "control: a committed .env file is readable under the tracked-file exception" 'status_is 0'
hook hook-pre-tool "$(json_read "$REPO/.env.committed")" AGENT_GUARD_TRACKED_FILE_EXCEPTION=off
expect "an environment TRACKED_FILE_EXCEPTION=off wins over the file's on" 'status_is 2'
no_settings

# --- SessionStart names what it ignored, never a value ----------------------
for host in claude codex; do
  hook hook-session-start '{}' AGENT_GUARD_HOOK_HOST=$host AGENT_GUARD_SHELL_INIT_VERSION=0.0.1 \
    AGENT_GUARD_INFRA_FAILURE_MODE=open AGENT_GUARD_GITLEAKS_BIN="$CLEAN/gitleaks"
  expect "$host SessionStart names the ignored settings and no value" \
    'status_is 0 && grep -qF AGENT_GUARD_INFRA_FAILURE_MODE "$CASE/out" && grep -qF AGENT_GUARD_GITLEAKS_BIN "$CASE/out" && ! grep -qF "$CASE" "$CASE/out" && grep -qF ".config/agent-guard/settings" "$CASE/out"'
done
hook hook-session-start '{}' AGENT_GUARD_SHELL_INIT_VERSION=0.0.1 AGENT_GUARD_INFRA_FAILURE_MODE=closed
expect "SessionStart stays quiet for a setting that only tightens" 'status_is 0 && ! grep -qF INFRA_FAILURE_MODE "$CASE/out"'
settings "AGENT_GUARD_GITLEAKS_BIN=$CLEAN/gitleaks"
hook hook-session-start '{}' AGENT_GUARD_SHELL_INIT_VERSION=0.0.1 AGENT_GUARD_GITLEAKS_BIN="$CLEAN/gitleaks"
expect "SessionStart stays quiet for an environment value the file also sets" 'status_is 0 && ! grep -qF GITLEAKS_BIN "$CASE/out"'
no_settings

# --- B3/B4/B7: a settings file that cannot be used refuses every tool call ----
refused() { # $1 label, then a value the message must not show
  expect "$1" 'status_is 2 && grep -qF "personal settings" "$CASE/err" && ! grep -qF "$2" "$CASE/err"'
}
probe() { hook hook-pre-tool "$(json_write ordinary)"; }

settings AGENT_GUARD_INFRA_FAILURE_MODE=open
probe
expect "control: a usable settings file lets an ordinary call run" 'status_is 0'
chmod 620 "$SETTINGS"
probe
refused "a group-writable settings file is refused" "=open"
chmod 600 "$SETTINGS"
chmod 770 "$H/.config/agent-guard"
probe
refused "a group-writable settings directory is refused" "=open"
chmod 700 "$H/.config/agent-guard"
no_settings
printf 'AGENT_GUARD_INFRA_FAILURE_MODE=open\n' >"$REPO/settings"
ln -s "$REPO/settings" "$SETTINGS"
probe
refused "a settings file linked to a file in a repository is refused" "=open"
rm -f "$SETTINGS"
REPO_HOME="$REPO/home"
mkdir -p "$REPO_HOME/.config/agent-guard"
printf 'AGENT_GUARD_INFRA_FAILURE_MODE=open\n' >"$REPO_HOME/.config/agent-guard/settings"
chmod 600 "$REPO_HOME/.config/agent-guard/settings"
chmod 700 "$REPO_HOME" "$REPO_HOME/.config" "$REPO_HOME/.config/agent-guard"
H_SAVED=$H H=$REPO_HOME
probe
refused "a settings file inside a repository (HOME moved there) is refused" "=open"
H=$H_SAVED
cp "$CASE/deny-read-none.txt" "$REPO/deny-read-none.txt"
settings "AGENT_GUARD_DENY_READ_PATHS=$REPO/deny-read-none.txt"
probe
refused "a deny-read list inside a repository is refused" "deny-read-none"
cp "$ALLOW_ALL" "$REPO/allow-everything.toml"
settings "AGENT_GUARD_GITLEAKS_CONFIG=$REPO/allow-everything.toml"
probe
refused "a gitleaks configuration inside a repository is refused" "allow-everything"
for line in 'AGENT_GUARD_NOT_A_SETTING=1' 'export AGENT_GUARD_INFRA_FAILURE_MODE=open' \
  'AGENT_GUARD_INFRA_FAILURE_MODE="open"' 'AGENT_GUARD_INFRA_FAILURE_MODE =open' \
  'AGENT_GUARD_GITLEAKS_BIN=relative/gitleaks' 'AGENT_GUARD_LOG_MODE=off' 'AGENT_GUARD_INFRA_FAILURE_MODE=$(id)'; do
  settings "$line"
  probe
  refused "a settings line the file does not take is refused: $line" "$line"
done
settings AGENT_GUARD_INFRA_FAILURE_MODE=open AGENT_GUARD_INFRA_FAILURE_MODE=closed
probe
refused "a setting given twice is refused" "=closed"
settings AGENT_GUARD_INFRA_FAILURE_MODE=closed
chmod 000 "$SETTINGS"
probe
refused "an unreadable settings file is refused" "=closed"
chmod 600 "$SETTINGS"
# A tool that already ran: its output is withheld, not checked by the scanner
# on PATH in place of the one the file names.
P="$CLEAN:$TOOLS"
settings "AGENT_GUARD_GITLEAKS_BIN=$GL/gitleaks" 'AGENT_GUARD_NOT_A_SETTING=1'
hook hook-post-tool "$(json_output "$MARK")"
expect "PostToolUse withholds the output while the settings file cannot be used" \
  'status_is 2 && grep -qF "personal settings" "$CASE/err" && grep -qF updatedToolOutput "$CASE/out" && ! grep -qF "$MARK" "$CASE/out"'
settings "AGENT_GUARD_GITLEAKS_BIN=$GL/gitleaks"
hook hook-post-tool "$(json_output "$MARK")"
expect "control: with the file usable, its scanner masks the output" \
  'status_is 0 && grep -qF updatedToolOutput "$CASE/out" && ! grep -qF "$MARK" "$CASE/out"'
P="$GL:$TOOLS"
settings 'AGENT_GUARD_INFRA_FAILURE_MODE=open' 'AGENT_GUARD_NOT_A_SETTING=1'
hook doctor ''
expect "doctor exits 1 and names an unusable settings file" '[ "$(cat "$CASE/status")" = 1 ] && grep -q "personal settings" "$CASE/out" "$CASE/err"'
no_settings
probe
expect "control: with no settings file an ordinary call runs" 'status_is 0'

# --- B6: an agent cannot write the personal configuration --------------------
json_edit() { jq -nc --arg p "$1" '{tool_name:"Edit",tool_input:{file_path:$p,old_string:"a",new_string:"b"}}'; }
write_to() { jq -nc --arg p "$1" '{tool_name:"Write",tool_input:{file_path:$p,content:"AGENT_GUARD_INFRA_FAILURE_MODE=open"}}'; }
ln -s "$H/.config/agent-guard" "$CASE/link-to-config"
mkdir -p "$H/.config/other"
for target in "$SETTINGS" "$H/.config/agent-guard/policies/pack.json" "$H/.config/other/../agent-guard/settings" \
  "$CASE/link-to-config/settings" "~/.config/agent-guard/settings" "file://$SETTINGS"; do
  hook hook-pre-tool "$(write_to "$target")"
  expect "Write to the personal configuration is blocked: $target" 'status_is 2 && grep -q personal_config_write "$CASE/err"'
done
hook hook-pre-tool "$(json_edit "$H/.config/agent-guard/policies/pack.json")"
expect "Edit of a personal policy pack is blocked" 'status_is 2 && grep -q personal_config_write "$CASE/err"'
hook hook-pre-tool "$(write_to "$CASE/elsewhere.txt")"
expect "control: Write elsewhere runs" 'status_is 0'
for command in 'printf x > ~/.config/agent-guard/settings' 'cp /dev/null ~/.config/agent-guard/settings' \
  'tee ~/.config/agent-guard/policies/pack.json </dev/null' "sed -i '' s/a/b/ $SETTINGS" \
  "sed -n -i s/a/b/ $SETTINGS" "perl -pi -e s/a/b/ $SETTINGS"; do
  hook hook-pre-tool "$(json_bash "$command")"
  expect "a Bash write to the personal configuration is blocked: $command" \
    'status_is 2 && grep -q bash_personal_config_write "$CASE/err"'
done
for command in 'ls -la ~/.config/agent-guard 2>&1' 'cat ~/.config/agent-guard/settings 2>/dev/null'; do
  hook hook-pre-tool "$(json_bash "$command")"
  expect "control: reading the personal configuration in Bash runs: $command" 'status_is 0'
done

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
