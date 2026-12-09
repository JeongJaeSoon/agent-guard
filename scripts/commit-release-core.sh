#!/bin/sh
# commit-release-core.sh CORE_DIR: commit the qualified native hook core onto
# the checked-out release commit and print the new commit. release.yml tags it
# vX.Y.Z beside main: libexec is ignored so that no branch holds a binary, and
# the marketplace entry names that tag, so a marketplace install carries the
# core the launcher looks for in $plugin_root/libexec.
set -eu
core=${1:?directory with agent-guard-hook and agent-guard-hook.sha256 required}
CDPATH= cd -- "$(dirname -- "$0")/.."
dest=plugins/agent-guard/libexec
base=$(git rev-parse --verify HEAD)
[ -z "$(git diff --cached --name-only)" ] || { echo 'the index already holds changes' >&2; exit 2; }
mkdir -p "$dest"
cp "$core/agent-guard-hook" "$core/agent-guard-hook.sha256" "$dest/"
chmod 755 "$dest/agent-guard-hook"
chmod 644 "$dest/agent-guard-hook.sha256"
(CDPATH= cd -- "$dest" && shasum -a 256 -c agent-guard-hook.sha256 >/dev/null) \
  || { echo 'hook core checksum mismatch' >&2; exit 2; }
git add -f "$dest/agent-guard-hook" "$dest/agent-guard-hook.sha256"
git commit -q -m "chore(release): add the native hook core beside $base"
# The tag commit differs from the release commit by the core alone.
changes=$(git diff-tree --no-commit-id -r --raw HEAD | awk '{ print $2, $5, $6 }')
expected="100755 A $dest/agent-guard-hook
100644 A $dest/agent-guard-hook.sha256"
[ "$changes" = "$expected" ] && [ "$(git rev-parse HEAD^)" = "$base" ] \
  || { echo 'the tag commit changes more than the hook core' >&2; exit 2; }
git rev-parse HEAD
