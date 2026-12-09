#!/bin/sh
# bump-release-version.sh X.Y.Z: write the release version into every tracked
# file that names it. release.yml runs it before opening the release PR, and
# native-redaction.yml runs it to test the native core against a bumped CLI.
set -eu
v=${1:?release version X.Y.Z required}
case $v in
  *[!0-9.]* | .* | *. | *..* | *.*.*.*) v= ;;
  *.*.*) ;;
  *) v= ;;
esac
[ -n "$v" ] || { echo "release version must be X.Y.Z (got: $1)" >&2; exit 2; }
CDPATH= cd -- "$(dirname -- "$0")/.."
# The native hook core's pin (scripts/build-hook-core.sh) names bin/agent-guard
# and bin/lib byte for byte. A pin that names them now is written again after
# the version lines change, so the core stays reviewed against the same CLI;
# one that does not is left for the review it is waiting for.
pin=native/hook-core/reviewed-cli.sha256
cli_sums() { shasum -a 256 plugins/agent-guard/bin/agent-guard plugins/agent-guard/bin/lib/*; }
pinned=
if [ -f "$pin" ] && [ "$(cat "$pin")" = "$(cli_sums)" ]; then pinned=1; fi
new=
trap 'rm -f "$new"' EXIT
# rewrite FILE COMMAND...: replace FILE with what COMMAND prints for it, by a
# rename from a new file beside it. Git records only 755 or 644, by FILE's
# executable bit.
rewrite() {
  f=$1
  shift
  new=$(mktemp "$f.XXXXXX")
  "$@" "$f" >"$new"
  if [ -x "$f" ]; then chmod 755 "$new"; else chmod 644 "$new"; fi
  mv -f "$new" "$f"
}
for f in plugins/agent-guard/.claude-plugin/plugin.json plugins/agent-guard/.codex-plugin/plugin.json; do
  rewrite "$f" jq --arg v "$v" '.version=$v'
done
# Marketplace catalogs: the agent-guard entry names the release tag, which the
# release creates on a commit beside main that adds the hook core.
mp=.claude-plugin/marketplace.json
if [ -f "$mp" ]; then
  rewrite "$mp" jq --arg v "$v" '(.plugins[] | select(.name=="agent-guard")) |= (.version = $v | .source.ref = "v" + $v)'
fi
mp=.agents/plugins/marketplace.json
if [ -f "$mp" ]; then
  rewrite "$mp" jq --arg v "$v" '(.plugins[] | select(.name=="agent-guard") | .source.ref) = "v" + $v'
fi
# Keep the copy-pasteable managed Claude settings pinned to the same
# release as the plugin manifests and marketplace catalog.
managed=deployment/claude-managed-settings.example.json
if [ -f "$managed" ]; then
  rewrite "$managed" jq --arg ref "v${v}" '
    .extraKnownMarketplaces["agent-guard"].source.ref = $ref
    | (.strictKnownMarketplaces[] | select(.source == "github" and .repo == "JeongJaeSoon/agent-guard") | .ref) = $ref
  '
fi
# Replace any pinned semver in README install snippets (no-op if none).
rewrite README.md sed -E "s|agent-guard@[0-9]+\.[0-9]+\.[0-9]+|agent-guard@${v}|g"
# Bump the VERSION constant the CLI reports via 'agent-guard version'.
# Without this the binary ships a stale literal even after a tag bump
# (v1.1.1 shipped with VERSION=1.0.0 because this step was missing).
rewrite plugins/agent-guard/bin/agent-guard sed -E "s|^VERSION=[0-9]+\.[0-9]+\.[0-9]+$|VERSION=${v}|"
# Each bin/lib file names its release on its last line, and the CLI
# refuses one that names another.
for f in plugins/agent-guard/bin/lib/*.sh; do
  rewrite "$f" sed -E "s|^AG_LIB_VERSION=[0-9]+\.[0-9]+\.[0-9]+$|AG_LIB_VERSION=${v}|"
done
[ -z "$pinned" ] || rewrite "$pin" cli_sums
