#!/bin/sh
# scripts/set-repo-owner.sh rewrites the old repository path everywhere except
# the CLI's AG_LEGACY_REPO line, which keeps naming the path the repository
# moved from. The owner stays a separate word here so the script cannot rewrite
# this test.
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
OLD_OWNER=JeongJaeSoon
OLD_REPO=$OLD_OWNER/agent-guard
CLI=plugins/agent-guard/bin/agent-guard
CASE=$(mktemp -d "${TMPDIR:-/tmp}/ag-set-repo-owner.XXXXXX") || exit 1
trap 'rm -rf "$CASE"' 0
trap 'exit 1' HUP INT TERM
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
pass=0 fail=0
expect() {
  if eval "$2"; then
    pass=$((pass + 1)); printf 'ok - %s\n' "$1"
  else
    fail=$((fail + 1)); printf 'not ok - %s\n' "$1"
    [ ! -s "$CASE/err" ] || sed 's/^/  stderr: /' "$CASE/err"
  fi
}

expect 'the CLI defines one legacy repository, the old path' \
  '[ "$(grep -c "^AG_LEGACY_REPO=" "$ROOT/$CLI")" -eq 1 ] && grep -Fxq "AG_LEGACY_REPO=$OLD_REPO" "$ROOT/$CLI"'

repo=$CASE/repo
mkdir -p "$repo/scripts" "$repo/plugins/agent-guard/bin" "$repo/docs"
cp "$ROOT/scripts/set-repo-owner.sh" "$repo/scripts/"
# The CLI as it was before the move: AG_REPO names the old path too.
sed "s|^AG_REPO=.*|AG_REPO=$OLD_REPO|" "$ROOT/$CLI" >"$repo/$CLI"
printf '# see https://github.com/%s\n' "$OLD_REPO" >>"$repo/$CLI"
printf 'AG_LEGACY_REPO=%s\nhttps://github.com/%s\n' "$OLD_REPO" "$OLD_REPO" >"$repo/docs/notes.md"
git -C "$repo" init -q
git -C "$repo" add -A
git -C "$repo" -c user.name=test -c user.email=test@example.invalid commit -qm fixture

(cd "$repo" && sh scripts/set-repo-owner.sh NewOwner) >"$CASE/out" 2>"$CASE/err"
status=$?
expect 'set-repo-owner.sh succeeds on the fixture' '[ "$status" -eq 0 ]'
expect 'the CLI legacy repository keeps the old path' \
  'grep -Fxq "AG_LEGACY_REPO=$OLD_REPO" "$repo/$CLI"'
expect 'the CLI repository moves to the new owner' \
  'grep -Fxq "AG_REPO=NewOwner/agent-guard" "$repo/$CLI"'
expect 'other old paths in the CLI are rewritten' \
  '[ "$(grep -cF "$OLD_REPO" "$repo/$CLI")" -eq 1 ] && grep -Fxq "# see https://github.com/NewOwner/agent-guard" "$repo/$CLI"'
expect 'the same line in another file is rewritten' \
  '! grep -Fq "$OLD_REPO" "$repo/docs/notes.md" && grep -Fxq "AG_LEGACY_REPO=NewOwner/agent-guard" "$repo/docs/notes.md"'

printf 'set-repo-owner: %s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
