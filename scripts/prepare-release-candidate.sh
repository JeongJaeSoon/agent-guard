#!/bin/sh
# prepare-release-candidate.sh X.Y.Z N: turn this tree into release candidate
# vX.Y.Z-rc.N. release-candidate.yml runs it on current main, builds the
# native hook core into plugins/agent-guard/libexec and tags the result on a
# commit beside main, so no branch ever holds a candidate.
#
# bin/agent-guard and bin/lib name X.Y.Z: their version lines hold digits and
# dots only, and the core embeds those files. The plugin manifests and the
# marketplace catalog name X.Y.Z-rc.N, so a host keeps the candidate apart
# from the release X.Y.Z in its plugin cache.
set -eu
v=${1-}
n=${2-}
case $n in
  ''|0*|*[!0-9]*) echo "candidate number must be a positive integer (got: $n)" >&2; exit 2 ;;
esac
CDPATH= cd -- "$(dirname -- "$0")/.."
sh scripts/bump-release-version.sh "$v"
new=
trap 'rm -f "$new"' EXIT
for f in plugins/agent-guard/.claude-plugin/plugin.json plugins/agent-guard/.codex-plugin/plugin.json \
  .claude-plugin/marketplace.json .agents/plugins/marketplace.json; do
  new=$(mktemp "$f.XXXXXX")
  # The catalogs name the candidate tag, the commit that carries its core.
  jq --arg v "$v-rc.$n" '
    if has("plugins") then (.plugins[] | select(.name == "agent-guard")) |=
      ((if has("version") then .version = $v else . end) | .source.ref = "v" + $v)
    else .version = $v end' "$f" >"$new"
  chmod 644 "$new"
  mv -f "$new" "$f"
done
