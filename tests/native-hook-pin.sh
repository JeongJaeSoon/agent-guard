#!/bin/sh
# native-hook-pin.sh PLUGIN_ROOT: with a built native hook core in
# PLUGIN_ROOT/libexec, a release whose bin/agent-guard differs from the one the
# core embeds (a release that did not update native/hook-core/reviewed-cli.sha256)
# is answered by the CLI alone: the core defers at its root check, and the
# result is the one AGENT_GUARD_NATIVE_HOOKS off gives. macOS arm64 only.
set -u
src=${1:?plugin root with libexec/agent-guard-hook required}
[ -x "$src/libexec/agent-guard-hook" ] || { echo "no native core in $src/libexec" >&2; exit 2; }
work=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-pin.XXXXXX") || exit 2
trap 'rm -rf "$work"' EXIT
cp -R "$src" "$work/plugin"
printf '\n# a later release\n' >>"$work/plugin/bin/agent-guard"
mkdir -p "$work/home" "$work/state" "$work/tmp" "$work/repo"
chmod 700 "$work/state" "$work/tmp"
printf 'plain\n' >"$work/repo/notes.txt"
payload=$(printf '{"session_id":"pin","hook_event_name":"PreToolUse","tool_name":"Read","tool_input":{"file_path":"%s/repo/notes.txt"},"cwd":"%s/repo"}' "$work" "$work")
# run SETTING: status, standard output and standard error of one clean Read.
run() {
  printf '%s' "$payload" | (cd "$work/repo" && env -i PATH="$PATH" HOME="$work/home" XDG_STATE_HOME="$work/state" TMPDIR="$work/tmp" \
    AGENT_GUARD_NATIVE_HOOKS="$1" AGENT_GUARD_NATIVE_TRACE="$work/trace" \
    sh "$work/plugin/hooks/launch.sh" claude hook-pre-tool "$work/plugin") >"$work/out.$1" 2>"$work/err.$1"
  echo $? >"$work/status.$1"
}
run off
run on
fail=0
# A clean Read the CLI could check: an infrastructure failure on both sides
# would compare equal without showing anything.
[ "$(cat "$work/status.off")" = 0 ] || { echo "the clean Read did not pass with native hooks off" >&2; fail=1; }
[ "$(cat "$work/trace" 2>/dev/null)" = "defer root-bin" ] || { echo "trace: $(cat "$work/trace" 2>/dev/null)" >&2; fail=1; }
for part in status out err; do
  cmp -s "$work/$part.off" "$work/$part.on" || { echo "$part differs between off and on" >&2; fail=1; }
done
if [ "$fail" -eq 0 ]; then
  echo "ok - a CLI the native core was not built from is answered by the CLI alone (status $(cat "$work/status.on"))"
else
  echo "not ok - a CLI the native core was not built from is answered by the CLI alone" >&2
fi
exit "$fail"
