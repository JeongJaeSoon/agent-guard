#!/bin/sh
# Usage: scripts/set-repo-owner.sh NEW_OWNER
# Rewrites every tracked reference to the old owner path to NEW_OWNER/agent-guard,
# including the gitleaks helper Go module path. Kept on purpose:
#   CHANGELOG.md                            released notes link to tags and commits as published
#   tests/fixtures/handback-bot-mail.json   verbatim mail captured as scanner input
#   AG_LEGACY_REPO in the CLI               installs registered from the old path keep working
# Other references to the owner account (sponsor links, author URL, the
# JeongJaeSoon/tap Homebrew tap) are not repository paths and stay unchanged.
set -eu

old_owner=JeongJaeSoon
repo=agent-guard

[ "$#" -eq 1 ] || { echo "usage: $0 NEW_OWNER" >&2; exit 2; }
new_owner=$1
if ! printf '%s\n' "$new_owner" | grep -Eqx '[A-Za-z0-9]([A-Za-z0-9-]{0,37}[A-Za-z0-9])?'; then
  echo "$0: invalid GitHub owner name: $new_owner" >&2
  exit 2
fi
if [ "$(printf '%s' "$new_owner" | tr '[:upper:]' '[:lower:]')" = "$(printf '%s' "$old_owner" | tr '[:upper:]' '[:lower:]')" ]; then
  echo "$0: new owner equals the old owner" >&2
  exit 2
fi

cd "$(git rev-parse --show-toplevel)"
if ! git diff --quiet || ! git diff --cached --quiet; then
  echo "$0: commit or discard local changes first" >&2
  exit 1
fi

tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT HUP INT TERM

git grep -lF "$old_owner/$repo" -- . \
  ':!CHANGELOG.md' \
  ':!tests/fixtures/handback-bot-mail.json' \
  ':!scripts/set-repo-owner.sh' |
while IFS= read -r file; do
  keep=
  [ "$file" != plugins/agent-guard/bin/agent-guard ] || keep='/^AG_LEGACY_REPO=/!'
  sed "${keep}s|$old_owner/$repo|$new_owner/$repo|g" "$file" > "$tmp"
  # cat keeps the file's mode and inode.
  cat "$tmp" > "$file"
  echo "rewrote $file"
done

echo "remaining references (expected only in the kept files):"
git grep -cF "$old_owner/$repo" || true
# The Go module path is linked into the helper binaries, so their pinned sums change.
echo "next: replace the sum lines of plugins/agent-guard/config/gitleaks-helper.sha256 with the output of"
echo "      sh scripts/build-gitleaks-helper.sh --print-pins   (needs Go; the release helper assets change)"
