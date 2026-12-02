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
cd "$(dirname -- "$0")/.."
for f in plugins/agent-guard/.claude-plugin/plugin.json plugins/agent-guard/.codex-plugin/plugin.json; do
  jq --arg v "$v" '.version=$v' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
done
# Marketplace catalog: bump the agent-guard plugin entry's version field.
mp=.claude-plugin/marketplace.json
if [ -f "$mp" ]; then
  jq --arg v "$v" '(.plugins[] | select(.name=="agent-guard") | .version) = $v' \
    "$mp" > "$mp.tmp" && mv "$mp.tmp" "$mp"
fi
# Keep the copy-pasteable managed Claude settings pinned to the same
# release as the plugin manifests and marketplace catalog.
managed=deployment/claude-managed-settings.example.json
if [ -f "$managed" ]; then
  jq --arg ref "v${v}" '
    .extraKnownMarketplaces["agent-guard"].source.ref = $ref
    | (.strictKnownMarketplaces[] | select(.source == "github" and .repo == "JeongJaeSoon/agent-guard") | .ref) = $ref
  ' "$managed" > "$managed.tmp" && mv "$managed.tmp" "$managed"
fi
# sed_i SCRIPT FILE: in place, keeping the file's mode. An attached -i suffix
# means the same in GNU and BSD sed.
sed_i() {
  sed -i.bump -E "$1" "$2"
  rm -f "$2.bump"
}
# Replace any pinned semver in README install snippets (no-op if none).
sed_i "s|agent-guard@[0-9]+\.[0-9]+\.[0-9]+|agent-guard@${v}|g" README.md
# Bump the VERSION constant the CLI reports via 'agent-guard version'.
# Without this the binary ships a stale literal even after a tag bump
# (v1.1.1 shipped with VERSION=1.0.0 because this step was missing).
sed_i "s|^VERSION=[0-9]+\.[0-9]+\.[0-9]+$|VERSION=${v}|" plugins/agent-guard/bin/agent-guard
# Each bin/lib file names its release on its last line, and the CLI
# refuses one that names another.
for f in plugins/agent-guard/bin/lib/*.sh; do
  sed_i "s|^AG_LIB_VERSION=[0-9]+\.[0-9]+\.[0-9]+$|AG_LIB_VERSION=${v}|" "$f"
done
