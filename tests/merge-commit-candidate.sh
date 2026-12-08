#!/usr/bin/env sh
set -u

# A commit that concludes a merge records the lines its parents already hold.
# The commit check, scan-staged and scan-working-tree diff against HEAD, so
# without MERGE_HEAD they would report every line the merged branch brought
# in. While a merge is in progress only lines new to every parent are scanned:
# a value already committed on either side passes, while a value added in a
# conflict resolution, in an unrelated file, in the work tree for -a, or copied
# into another file still blocks. A squash merge (no MERGE_HEAD) and an
# unreadable MERGE_HEAD keep the full scan.
# Kept out of tests/run.sh: the monolith is already near ShellCheck's memory
# limit in CI, so each added line there risks the Lint job.

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
GUARD="$ROOT/plugins/agent-guard/bin/agent-guard"
CASE=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-merge.XXXXXX") || exit 1
[ -n "$CASE" ] || exit 1
CASE=$(CDPATH= cd -- "$CASE" && pwd -P) || exit 1
trap 'rm -rf "$CASE"' EXIT INT TERM
mkdir "$CASE/home" "$CASE/bin"
cp "$ROOT/tests/fixtures/mock-gitleaks" "$CASE/bin/gitleaks" || exit 1
chmod +x "$CASE/bin/gitleaks"
export HOME="$CASE/home" AGENT_GUARD_LOG_MODE=off AGENT_GUARD_RELEASE_CHECK=off
export AGENT_GUARD_PII_HOOK_MODE=off AGENT_GUARD_WARNING_DIR="$CASE/warnings"
export AGENT_GUARD_GITLEAKS_BIN="$CASE/bin/gitleaks"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
# Closed: a scan that could not run blocks, so a passing row was really scanned.
export AGENT_GUARD_INFRA_FAILURE_MODE=closed
unset AGENT_GUARD_OUTPUT_REDACT AI_AGENT GIT_DIR GIT_WORK_TREE
PATH="$CASE/bin:$PATH"
pass=0
fail=0
n=0

ok() { pass=$((pass + 1)); printf 'ok - %s\n' "$1"; }
not_ok() {
  fail=$((fail + 1))
  printf 'not ok - %s\n' "$1"
  cut -c1-200 "$CASE/err" | sed 's/^/  stderr: /'
}

# The mock scanner flags this marker; built from pieces so this file holds none.
SECRET=$(printf '%s %s' PRIVATE KEY)
OTHER="$SECRET two"

# $1 directory. A base commit, then `side` adds a secret file and edits
# shared.txt, and `main` edits a different line of shared.txt.
make_repo() {
  git init -q -b main "$1" || exit 1
  (
    cd "$1" || exit 1
    printf '%s\n' one two three four five >shared.txt
    printf '%s\n' clean >README.md
    git add . && git commit -q -m base
    git checkout -q -b side
    printf '%s\n' "$SECRET" >bundle.txt
    printf '%s\n' one two three four side-five >shared.txt
    git add . && git commit -q -m side
    git checkout -q main
    printf '%s\n' main-one two three four five >shared.txt
    git commit -q -am main
  ) || exit 1
}

# $1 host, $2 expected status, $3 label, $4 repository, $5 Bash command.
pre_case() {
  n=$((n + 1))
  jq -nc --arg c "$5" --arg d "$4" --arg s "merge-$n" \
    '{session_id:$s,hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c},cwd:$d}' |
    (cd "$4" && AGENT_GUARD_HOOK_HOST=$1 "$GUARD" hook-pre-tool) >"$CASE/out" 2>"$CASE/err"
  status=$?
  if [ "$status" -ne "$2" ]; then
    not_ok "$1 PreToolUse: $3 (expected $2, got $status)"
  elif [ "$2" -eq 2 ] && ! grep -q 'secret-like values' "$CASE/err"; then
    not_ok "$1 PreToolUse: $3 (blocked without the secret message)"
  else
    ok "$1 PreToolUse: $3"
  fi
}

# $1 subcommand, $2 expected status, $3 label, $4 repository.
cli_case() {
  (cd "$4" && "$GUARD" "$1") >"$CASE/out" 2>"$CASE/err"
  status=$?
  if [ "$status" -eq "$2" ]; then
    ok "$1: $3"
  else
    not_ok "$1: $3 (expected $2, got $status)"
  fi
}

# $1 expected PreToolUse status, $2 expected scan status, $3 label, $4 repo.
all_hosts() {
  pre_case claude "$1" "$3" "$4" 'git commit -q --no-edit'
  pre_case codex "$1" "$3" "$4" 'git commit -q --no-edit'
  cli_case scan-staged "$2" "$3" "$4"
  cli_case scan-working-tree "$2" "$3" "$4"
}

# A value already on the merged branch.
R=$CASE/clean
make_repo "$R"
git -C "$R" merge -q --no-commit --no-ff side >/dev/null 2>&1
all_hosts 0 0 'merge of a branch whose secret is already committed passes' "$R"
pre_case claude 0 'git commit -a concluding the same merge passes' "$R" 'git commit -q -a --no-edit'
git -C "$R" commit -q --no-edit && ok 'the merge commit itself succeeds' || not_ok 'the merge commit itself succeeds'

# A value already on HEAD, in a file the merge also changes.
R=$CASE/head-side
make_repo "$R"
(cd "$R" && printf '%s\n' "$OTHER" main-one two three four five >shared.txt && git commit -q -am head-secret)
git -C "$R" merge -q --no-commit --no-ff side >/dev/null 2>&1
all_hosts 0 0 'a secret only on HEAD in a file the merge changes passes' "$R"

# The same index without MERGE_HEAD: a squash merge has one parent.
R=$CASE/squash
make_repo "$R"
git -C "$R" merge -q --squash side >/dev/null 2>&1
all_hosts 2 1 'a squash merge still scans everything it brings in' "$R"

# An unreadable MERGE_HEAD falls back to the full scan.
R=$CASE/garbage
make_repo "$R"
git -C "$R" merge -q --no-commit --no-ff side >/dev/null 2>&1
printf '%s\n' not-a-commit >"$(git -C "$R" rev-parse --absolute-git-dir)/MERGE_HEAD"
all_hosts 2 1 'a MERGE_HEAD that is no commit id keeps the full scan' "$R"
printf '%s\n' 0123456789abcdef0123456789abcdef01234567 >"$(git -C "$R" rev-parse --absolute-git-dir)/MERGE_HEAD"
all_hosts 2 1 'a MERGE_HEAD naming a missing commit keeps the full scan' "$R"

# A filter that cannot run (a changed path holding a newline) scans it all.
R=$CASE/newline
make_repo "$R"
NL_NAME=$(printf 'odd\nname.txt')
(cd "$R" && printf '%s\n' base >"$NL_NAME" && git add . && git commit -q -m nl-base \
  && git checkout -q side && git merge -q main >/dev/null && printf '%s\n' side >"$NL_NAME" && git commit -q -am nl-side \
  && git checkout -q main && printf '%s\n' main >"$NL_NAME" && git commit -q -am nl-main)
git -C "$R" merge -q --no-commit --no-ff side >/dev/null 2>&1
(cd "$R" && printf '%s\n' resolved >"$NL_NAME" && git add .)
all_hosts 2 1 'a merge the filter cannot read keeps the full scan' "$R"

# A lock file both sides changed: the lockfile filter reads state from the
# lines before, so lines are compared raw and filtered only once kept.
R=$CASE/lockfile
make_repo "$R"
lock() {
  printf '[[package]]\nname = "%s"\nchecksum = "%064d"\n\n' a "$1" b 2 c "$2" >"$R/Cargo.lock"
}
(cd "$R" && git checkout -q side && lock 1 3 && git add Cargo.lock && git commit -q -m lock-base \
  && git checkout -q main && git merge -q side >/dev/null && git checkout -q side && lock 11 3 \
  && git commit -q -am lock-side && git checkout -q main && lock 1 33 && git commit -q -am lock-main)
git -C "$R" merge -q --no-commit --no-ff side >/dev/null 2>&1
all_hosts 0 0 'a lock file both sides changed merges without a finding' "$R"
(cd "$R" && awk -v v="$OTHER" '{ print } /^name = "b"$/ { print "note = \"" v "\"" }' Cargo.lock >lock.tmp \
  && mv lock.tmp Cargo.lock && git add Cargo.lock)
all_hosts 2 1 'a new secret beside lock file checksums in the merge blocks' "$R"

# A new secret in an unrelated file staged during the merge.
R=$CASE/unrelated
make_repo "$R"
git -C "$R" merge -q --no-commit --no-ff side >/dev/null 2>&1
(cd "$R" && printf '%s\n' "$OTHER" >new.txt && git add new.txt)
all_hosts 2 1 'a new secret staged in another file during the merge blocks' "$R"

# The merged branch's secret line copied into a different file.
R=$CASE/copied
make_repo "$R"
git -C "$R" merge -q --no-commit --no-ff side >/dev/null 2>&1
(cd "$R" && printf '%s\n' "$SECRET" >>README.md && git add README.md)
all_hosts 2 1 "a parent's secret line copied into another file blocks" "$R"

# A conflict resolved with a new secret line.
R=$CASE/conflict
make_repo "$R"
(cd "$R" && printf '%s\n' one two three four main-five >shared.txt && git commit -q -am conflict)
git -C "$R" merge -q side >/dev/null 2>&1
(cd "$R" && printf '%s\n' main-one two three four "$OTHER" >shared.txt && git add shared.txt)
all_hosts 2 1 'a conflict resolution that adds a secret blocks' "$R"
(cd "$R" && printf '%s\n' main-one two three four side-five >shared.txt && git add shared.txt)
all_hosts 0 0 'the same conflict resolved without a new secret passes' "$R"

# A tracked edit left in the work tree, which git commit -a records.
R=$CASE/worktree
make_repo "$R"
git -C "$R" merge -q --no-commit --no-ff side >/dev/null 2>&1
printf '%s\n' "$OTHER" >>"$R/README.md"
pre_case claude 2 'git commit -a with a new secret left in the work tree blocks' "$R" 'git commit -q -a --no-edit'
pre_case claude 2 'git commit naming that path blocks' "$R" 'git commit -q --no-edit README.md'
pre_case claude 0 'git commit of the index alone passes' "$R" 'git commit -q --no-edit'
cli_case scan-working-tree 1 'the new work-tree secret is reported during the merge' "$R"

# An octopus merge: a line passes only when every parent holds it somewhere.
R=$CASE/octopus
make_repo "$R"
# side2 also puts its value into shared.txt, which differs from every parent
# after the merge: only the second merge parent holds that line there.
(cd "$R" && git checkout -q -b side2 main && printf '%s\n' "$OTHER" >other.txt \
  && printf '%s\n' main-one two "$OTHER" four five >shared.txt \
  && git add other.txt shared.txt && git commit -q -m side2 && git checkout -q main)
git -C "$R" merge -q --no-commit --no-ff side side2 >/dev/null 2>&1
if [ "$(wc -l <"$(git -C "$R" rev-parse --absolute-git-dir)/MERGE_HEAD" | tr -d ' ')" -eq 2 ]; then
  all_hosts 0 0 'an octopus merge of two branches with their own secrets passes' "$R"
  (cd "$R" && printf '%s\n' "$SECRET three" >third.txt && git add third.txt)
  all_hosts 2 1 'a new secret staged during an octopus merge blocks' "$R"
else
  not_ok 'octopus merge setup records two merge parents'
fi

# A linked worktree keeps MERGE_HEAD in its own git directory.
R=$CASE/linked-main
make_repo "$R"
git -C "$R" worktree add -q "$CASE/linked" main-linked 2>/dev/null || git -C "$R" worktree add -q -b main-linked "$CASE/linked" main
git -C "$CASE/linked" merge -q --no-commit --no-ff side >/dev/null 2>&1
all_hosts 0 0 'a merge in a linked worktree passes' "$CASE/linked"
(cd "$CASE/linked" && printf '%s\n' "$OTHER" >new.txt && git add new.txt)
all_hosts 2 1 'a new secret in a linked-worktree merge blocks' "$CASE/linked"

printf '%s merge commit checks, %s failed\n' "$((pass + fail))" "$fail"
[ "$fail" -eq 0 ]
