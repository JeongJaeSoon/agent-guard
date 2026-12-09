#!/bin/sh
# A release tag is a commit beside main that adds the qualified hook core and
# nothing else; the release and performance workflows still find the release
# commit on main behind it. Real Git trees, a stand-in core.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
case_dir=$(mktemp -d)
trap 'rm -rf "$case_dir"' 0
pass=0
fail=0
ok() { pass=$((pass + 1)); printf 'ok - %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'not ok - %s\n' "$1"; }
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid
repo="$case_dir/head"
mkdir -p "$repo/scripts" "$repo/plugins/agent-guard/bin"
cp "$ROOT/scripts/commit-release-core.sh" "$repo/scripts/"
cp "$ROOT/.gitignore" "$repo/"
printf 'release\n' > "$repo/plugins/agent-guard/bin/agent-guard"
g() { git -C "$repo" "$@"; }
g init -q -b main
commit() { printf '%s\n' "$1" >> "$repo/plugins/agent-guard/bin/agent-guard"; g add -A; g commit -q -m "$1"; g rev-parse HEAD; }
core="$case_dir/core"
mkdir "$core"
printf '#!/bin/sh\nexit 3\n' > "$core/agent-guard-hook"
(cd "$core" && shasum -a 256 agent-guard-hook > agent-guard-hook.sha256)
core_line=$(cat "$core/agent-guard-hook.sha256")
lib=plugins/agent-guard/libexec

c1=$(commit one)
g tag v1.0.0
c2=$(commit two)
g checkout -q --detach "$c2"
tag_commit=$(sh "$repo/scripts/commit-release-core.sh" "$core")
g tag v1.1.0 "$tag_commit"
if [ "$(g rev-parse "$tag_commit^")" = "$c2" ] \
    && [ "$(g diff --name-only "$c2" "$tag_commit")" = "$lib/agent-guard-hook
$lib/agent-guard-hook.sha256" ] \
    && [ "$(g ls-tree v1.1.0 "$lib/agent-guard-hook" | awk '{ print $1 }')" = 100755 ] \
    && [ "$(g show "v1.1.0:$lib/agent-guard-hook.sha256")" = "$core_line" ] \
    && g show "v1.1.0:$lib/agent-guard-hook" | cmp -s - "$core/agent-guard-hook"; then
  ok 'the tag commit adds the executable core and its checksum to the release commit alone'
else
  bad 'the tag commit adds the executable core and its checksum to the release commit alone'
fi
# The launcher's own acceptance: the checksum line of the core as it lands.
checkout="$case_dir/tag-tree"
g worktree add -q --detach "$checkout" v1.1.0
if grep -Fq 'nb="$nr/libexec/agent-guard-hook"' "$ROOT/plugins/agent-guard/hooks/launch.sh" \
    && [ "$(cd "$checkout/$lib" && shasum -a 256 agent-guard-hook)" = "$(head -n 1 "$checkout/$lib/agent-guard-hook.sha256")" ] \
    && [ -x "$checkout/$lib/agent-guard-hook" ]; then
  ok 'a checkout of the tag holds the core where the launcher looks, matching its checksum'
else
  bad 'a checkout of the tag holds the core where the launcher looks, matching its checksum'
fi
g worktree remove "$checkout"
g checkout -q main
if [ -z "$(g ls-tree -r --name-only main -- "$lib")" ] && ! g merge-base --is-ancestor v1.1.0 main; then
  ok 'main holds no core and the tag commit is not on it'
else
  bad 'main holds no core and the tag commit is not on it'
fi

# A core whose checksum does not match is never committed.
g checkout -q --detach "$c2"
printf 'x' >> "$core/agent-guard-hook"
if sh "$repo/scripts/commit-release-core.sh" "$core" > /dev/null 2> "$case_dir/err"; then
  bad 'a core that differs from its checksum is refused'
elif [ "$(g rev-parse HEAD)" = "$c2" ] && [ -z "$(g diff --cached --name-only)" ] \
    && grep -Fq 'hook core checksum mismatch' "$case_dir/err"; then
  ok 'a core that differs from its checksum is refused'
else
  bad 'a core that differs from its checksum is refused'
fi
printf '#!/bin/sh\nexit 3\n' > "$core/agent-guard-hook"
# Any other staged change would ride along in the tag commit.
printf 'stray\n' > "$repo/stray"
g add stray
if sh "$repo/scripts/commit-release-core.sh" "$core" > /dev/null 2> "$case_dir/err"; then
  bad 'a staged change is refused before the core is committed'
elif [ "$(g rev-parse HEAD)" = "$c2" ] && grep -Fq 'the index already holds changes' "$case_dir/err"; then
  ok 'a staged change is refused before the core is committed'
else
  bad 'a staged change is refused before the core is committed'
fi
g rm -q --cached stray
rm "$repo/stray" "$repo/$lib/agent-guard-hook" "$repo/$lib/agent-guard-hook.sha256"
g checkout -q main

# release.yml's tag step: run it as written, with the push left out.
release_yml="$ROOT/.github/workflows/release.yml"
awk '/# Idempotent tag create\./ { on = 1 } on { print substr($0, 11) } on && /git tag -f "\$\{maj\}" "\$core_sha"/ { exit }' \
  "$release_yml" > "$case_dir/tag-step.sh"
printf 'printf "%%s\\n" "$core_sha"\n' >> "$case_dir/tag-step.sh"
mkdir "$case_dir/bin"
real_git=$(command -v git)
printf '#!/bin/sh\n[ "$1" = push ] && exit 0\nexec "%s" "$@"\n' "$real_git" > "$case_dir/bin/git"
chmod 755 "$case_dir/bin/git"
tag_step() { (cd "$repo" && PATH="$case_dir/bin:$PATH" v=$1 maj=$2 head_sha=$3 core_sha=$4 sh -eu "$case_dir/tag-step.sh"); }
c3=$(commit three)
g checkout -q --detach "$c3"
first=$(GIT_COMMITTER_DATE='2026-12-10T00:00:00Z' sh "$repo/scripts/commit-release-core.sh" "$core")
g checkout -q --detach "$c3"
retry=$(GIT_COMMITTER_DATE='2026-12-10T01:00:00Z' sh "$repo/scripts/commit-release-core.sh" "$core")
g checkout -q main
if [ "$first" != "$retry" ] && [ "$(tag_step 1.2.0 v1 "$c3" "$first" | tail -n 1)" = "$first" ] \
    && [ "$(g rev-parse 'v1.2.0^{commit}')" = "$first" ] && [ "$(g rev-parse 'v1^{commit}')" = "$first" ]; then
  ok 'the release and major tags name the core commit'
else
  bad 'the release and major tags name the core commit'
fi
if out=$(tag_step 1.2.0 v1 "$c3" "$retry") && [ "$(printf '%s\n' "$out" | tail -n 1)" = "$first" ] \
    && printf '%s\n' "$out" | grep -Fq 'skip create' && [ "$(g rev-parse 'v1^{commit}')" = "$first" ]; then
  ok 'a retry keeps an existing tag on the same core tree of the same release commit'
else
  bad 'a retry keeps an existing tag on the same core tree of the same release commit'
fi
g tag v1.3.0 "$c3"
if tag_step 1.3.0 v1 "$c3" "$retry" > /dev/null 2>&1; then
  bad 'a tag on the release commit without the core aborts'
else
  ok 'a tag on the release commit without the core aborts'
fi
if tag_step 1.2.0 v1 "$c2" "$tag_commit" > /dev/null 2>&1; then
  bad 'a tag on a core commit of another release commit aborts'
else
  ok 'a tag on a core commit of another release commit aborts'
fi
g tag -d v1.3.0 > /dev/null

# A candidate tag also sits beside main and must never be the base.
g checkout -q --detach "$c3"
g commit -q --allow-empty -m candidate
g tag v1.4.0-rc.1
g checkout -q main
c4=$(commit four)
# The performance baseline: the step's loop as written, from the measured commit.
perf="$ROOT/.github/workflows/performance.yml"
awk '/^          head_sha=\$\(git -C head rev-parse HEAD\)$/ { on = 1 } on && /worktree add --detach/ { exit } on { print substr($0, 11) }' \
  "$perf" > "$case_dir/base-step.sh"
printf 'printf "%%s %%s\\n" "$tag" "$release"\n' >> "$case_dir/base-step.sh"
base_at() { g checkout -q --detach "$1"; (cd "$case_dir" && sh -eu base-step.sh); }
if [ "$(base_at "$c4")" = "v1.2.0 $c3" ] && [ "$(base_at "$c3")" = "v1.1.0 $c2" ] \
    && [ "$(base_at "$c2")" = "v1.0.0 $c1" ]; then
  ok 'the performance base is the release commit behind the newest earlier release tag'
else
  bad 'the performance base is the release commit behind the newest earlier release tag'
fi
g checkout -q main
# release.yml's CHANGELOG range starts at the previous release commit.
changelog_last=$(grep -F 'last=$(git merge-base "v$PREVIOUS_VERSION" HEAD' "$release_yml" | sed 's/^ *//')
if [ "$(cd "$repo" && PREVIOUS_VERSION=1.2.0 sh -c "$changelog_last"' && printf "%s\n" "$last"')" = "$c3" ] \
    && [ "$(cd "$repo" && PREVIOUS_VERSION=1.0.0 sh -c "$changelog_last"' && printf "%s\n" "$last"')" = "$c1" ]; then
  ok 'the CHANGELOG range starts at the previous release commit, beside-main tag or not'
else
  bad 'the CHANGELOG range starts at the previous release commit, beside-main tag or not'
fi
printf 'passed: %s\nfailed: %s\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
