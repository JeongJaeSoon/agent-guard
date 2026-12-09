#!/bin/sh
# Release candidates (scripts/prepare-release-candidate.sh and
# .github/workflows/release-candidate.yml), on copies of this tree's files: the
# candidate tree differs from its source only in version lines, the manifest
# versions and a pin that already named the CLI, and the workflow publishes
# nothing a user who did not ask for a candidate can receive. It builds no
# core and proves nothing about a real tag or prerelease.
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
CASE=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-release-candidate.XXXXXX") || exit 1
trap 'rm -rf "$CASE"' EXIT HUP INT TERM
pass=0
fail=0
ok() { pass=$((pass + 1)); printf 'ok - %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'not ok - %s\n' "$1"; }

# tree NAME: a copy of every file the bump and the candidate script read.
tree() {
  t="$CASE/$1"
  mkdir -p "$t/scripts" "$t/plugins/agent-guard" "$t/.claude-plugin" "$t/.agents/plugins" "$t/deployment" "$t/native/hook-core"
  cp "$ROOT/scripts/bump-release-version.sh" "$ROOT/scripts/prepare-release-candidate.sh" "$t/scripts/"
  cp -R "$ROOT/plugins/agent-guard/bin" "$ROOT/plugins/agent-guard/.claude-plugin" \
    "$ROOT/plugins/agent-guard/.codex-plugin" "$t/plugins/agent-guard/"
  cp "$ROOT/.claude-plugin/marketplace.json" "$t/.claude-plugin/"
  cp "$ROOT/.agents/plugins/marketplace.json" "$t/.agents/plugins/"
  cp "$ROOT/deployment/claude-managed-settings.example.json" "$t/deployment/"
  cp "$ROOT/README.md" "$t/"
  sums "$t" >"$t/native/hook-core/reviewed-cli.sha256"
}
sums() { (cd "$1" && shasum -a 256 plugins/agent-guard/bin/agent-guard plugins/agent-guard/bin/lib/*); }
listing() { (cd "$1" && find . -type f -exec cksum {} + | sort -k 3); }

tree fresh
cp -R "$CASE/fresh" "$CASE/before"
if sh "$CASE/fresh/scripts/prepare-release-candidate.sh" 98.7.6 3 >"$CASE/out" 2>&1; then
  ok "a candidate tree is prepared"
else
  bad "a candidate tree is prepared: $(cat "$CASE/out")"
fi
t="$CASE/fresh"
if [ "$(sed -n 's/^VERSION=//p' "$t/plugins/agent-guard/bin/agent-guard")" = 98.7.6 ] \
    && [ -z "$(for f in "$t"/plugins/agent-guard/bin/lib/*.sh; do [ "$(tail -n 1 "$f")" = AG_LIB_VERSION=98.7.6 ] || echo "$f"; done)" ]; then
  ok "the CLI and bin/lib name the release the candidate is for"
else
  bad "the CLI and bin/lib name the release the candidate is for"
fi
if [ "$(jq -r .version "$t/plugins/agent-guard/.claude-plugin/plugin.json")" = 98.7.6-rc.3 ] \
    && [ "$(jq -r .version "$t/plugins/agent-guard/.codex-plugin/plugin.json")" = 98.7.6-rc.3 ] \
    && [ "$(jq -r '.plugins[] | select(.name == "agent-guard") | .version' "$t/.claude-plugin/marketplace.json")" = 98.7.6-rc.3 ] \
    && [ "$(jq -r '.plugins | length' "$t/.claude-plugin/marketplace.json")" = "$(jq -r '.plugins | length' "$ROOT/.claude-plugin/marketplace.json")" ]; then
  ok "the manifests and the catalog name the candidate, so a host caches it apart from the release"
else
  bad "the manifests and the catalog name the candidate, so a host caches it apart from the release"
fi
# Each catalog fetches the plugin from the candidate tag, the commit with the
# core; nothing else in either entry changes.
catalogs_ok=yes
for f in .claude-plugin/marketplace.json .agents/plugins/marketplace.json; do
  [ "$(jq -c '.plugins[] | select(.name == "agent-guard") | .source | del(.ref)' "$t/$f")" \
      = "$(jq -c '.plugins[] | select(.name == "agent-guard") | .source | del(.ref)' "$ROOT/$f")" ] \
    && [ "$(jq -r '.plugins[] | select(.name == "agent-guard") | .source.ref' "$t/$f")" = v98.7.6-rc.3 ] \
    && [ "$(jq -c '.plugins[] | select(.name == "agent-guard") | del(.source, .version)' "$t/$f")" \
      = "$(jq -c '.plugins[] | select(.name == "agent-guard") | del(.source, .version)' "$ROOT/$f")" ] \
    || catalogs_ok="no ($f)"
done
if [ "$catalogs_ok" = yes ]; then
  ok "both catalogs fetch the plugin from the candidate tag"
else
  bad "both catalogs fetch the plugin from the candidate tag: $catalogs_ok"
fi
# Every changed line of bin/agent-guard and bin/lib is a version line.
other=$(diff -r "$CASE/before/plugins/agent-guard/bin" "$t/plugins/agent-guard/bin" \
  | grep '^[<>]' | grep -Ev '^[<>] (VERSION|AG_LIB_VERSION)=[0-9]+\.[0-9]+\.[0-9]+$')
changed=$(diff -r "$CASE/before/plugins/agent-guard/bin" "$t/plugins/agent-guard/bin" | grep -c '^[<>]')
if [ -z "$other" ] && [ "$changed" -ge 4 ]; then
  ok "the candidate's CLI differs from its source in version lines alone ($changed lines)"
else
  bad "the candidate's CLI differs from its source in version lines alone: $other"
fi
if [ "$(cat "$t/native/hook-core/reviewed-cli.sha256")" = "$(sums "$t")" ] \
    && ! cmp -s "$t/native/hook-core/reviewed-cli.sha256" "$CASE/before/native/hook-core/reviewed-cli.sha256"; then
  ok "a pin that named the CLI names it after the bump, so the core builds at the candidate version"
else
  bad "a pin that named the CLI names it after the bump, so the core builds at the candidate version"
fi

# A release bump alone points both catalogs at the release tag it creates.
tree release
if sh "$CASE/release/scripts/bump-release-version.sh" 98.7.6 >"$CASE/out" 2>&1 \
    && [ "$(jq -r '.plugins[] | select(.name == "agent-guard") | "\(.version) \(.source.ref)"' "$CASE/release/.claude-plugin/marketplace.json")" = "98.7.6 v98.7.6" ] \
    && [ "$(jq -r '.plugins[] | select(.name == "agent-guard") | .source.ref' "$CASE/release/.agents/plugins/marketplace.json")" = v98.7.6 ]; then
  ok "a release bump points both catalogs at the release tag"
else
  bad "a release bump points both catalogs at the release tag"
fi

# The control: a CLI the pin does not name was not reviewed for the core, and
# the bump must not make it look reviewed.
tree stale
printf '# a change the core was not reviewed against\n' >>"$CASE/stale/plugins/agent-guard/bin/agent-guard"
cp "$CASE/stale/native/hook-core/reviewed-cli.sha256" "$CASE/stale-pin"
if sh "$CASE/stale/scripts/prepare-release-candidate.sh" 98.7.6 3 >"$CASE/out" 2>&1 \
    && cmp -s "$CASE/stale/native/hook-core/reviewed-cli.sha256" "$CASE/stale-pin" \
    && [ "$(cat "$CASE/stale-pin")" != "$(sums "$CASE/stale")" ]; then
  ok "a pin that did not name the CLI is left as it was, and the core build still refuses"
else
  bad "a pin that did not name the CLI is left as it was, and the core build still refuses"
fi

# A malformed version or candidate number changes nothing.
tree input
listing "$CASE/input" >"$CASE/input.before"
input_ok=yes
for args in '98.7.6 0' '98.7.6 01' '98.7.6 x' '98.7.6 1.2' '98.7.6 -1' '98.7 1' '98.7.6-rc.1 1' 'v98.7.6 1' '98.7.6'; do
  # shellcheck disable=SC2086 # two arguments, or one
  sh "$CASE/input/scripts/prepare-release-candidate.sh" $args >"$CASE/out" 2>&1
  status=$?
  listing "$CASE/input" >"$CASE/input.after"
  [ "$status" -eq 2 ] && cmp -s "$CASE/input.before" "$CASE/input.after" || input_ok="no ($args: status $status)"
done
sh "$CASE/input/scripts/prepare-release-candidate.sh" 98.7.6 '' >"$CASE/out" 2>&1
[ "$?" -eq 2 ] && listing "$CASE/input" | cmp -s - "$CASE/input.before" || input_ok="no (empty candidate number)"
if [ "$input_ok" = yes ]; then
  ok "a malformed version or candidate number is refused before anything changes"
else
  bad "a malformed version or candidate number is refused before anything changes: $input_ok"
fi

# What the workflow may publish: one tag, pushed by name, and a prerelease
# that is not the latest release. No branch, no moving tag, no archive,
# installer or formula, and nothing for the Homebrew tap.
wf="$ROOT/.github/workflows/release-candidate.yml"
steps=$(sed -n '/^jobs:/,$p' "$wf")
if [ "$(printf '%s\n' "$steps" | grep -c 'git push')" -eq 1 ] \
    && printf '%s\n' "$steps" | grep -Fxq '          git push origin "refs/tags/$tag"' \
    && printf '%s\n' "$steps" | grep -Fxq '          tag="v$RELEASE_VERSION-rc.$CANDIDATE"' \
    && ! printf '%s\n' "$steps" | grep -Eq 'tag -f|--force|push -f|refs/heads/[^m]'; then
  ok "the candidate workflow pushes one rc tag and no branch or moving tag"
else
  bad "the candidate workflow pushes one rc tag and no branch or moving tag"
fi
if [ "$(printf '%s\n' "$steps" | grep -c 'gh release')" -eq 1 ] \
    && printf '%s\n' "$steps" | grep -Fq 'gh release create "$tag" --verify-tag --prerelease --latest=false' \
    && ! printf '%s\n' "$steps" | grep -Eq 'publish-homebrew-tap|render-homebrew-formula|HOMEBREW_|build-release-tarball|\.tar\.gz|agent-guard\.rb|bootstrap\.sh|install\.sh|gh pr |gh workflow'; then
  ok "the candidate is a prerelease that is never latest, with no archive, installer, formula or tap change"
else
  bad "the candidate is a prerelease that is never latest, with no archive, installer, formula or tap change"
fi
if printf '%s\n' "$steps" | grep -Fq '[ "$DISPATCH_REF" = refs/heads/main ] && [ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ]' \
    && [ "$(printf '%s\n' "$steps" | grep -c 'if \[ "$DRY_RUN" = true \]; then')" -eq 1 ] \
    && [ "$(printf '%s\n' "$steps" | sed -n '/if \[ "$DRY_RUN" = true \]; then/,$p' | grep -c 'git push\|gh release')" -eq 2 ] \
    && printf '%s\n' "$steps" | grep -Fq 'sh tests/native-hook-differential.sh'; then
  ok "a candidate is cut from current main after the native differential, and a dry run publishes nothing"
else
  bad "a candidate is cut from current main after the native differential, and a dry run publishes nothing"
fi
# The release flow reads X.Y.Z tags alone, so a candidate tag is never the
# previous version or the measured base, though its commit sits beside main
# as a release tag's does.
strict='^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'
if grep -Fq -- "grep -E '$strict'" "$ROOT/.github/workflows/release.yml" \
    && [ "$(printf 'v3.17.5\nv3.17.6-rc.1\nv3.17.6-rc.12\n' | grep -Ec "$strict")" -eq 1 ] \
    && grep -Fq -- "| grep -E '$strict'); do" "$ROOT/.github/workflows/performance.yml"; then
  ok "the release and performance workflows do not read a candidate tag"
else
  bad "the release and performance workflows do not read a candidate tag"
fi
printf 'passed: %s\nfailed: %s\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
