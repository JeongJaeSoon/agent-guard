#!/bin/sh
# The commit/push gate reads more words as git: an argument of a command it
# does not know whose run-time value it cannot resolve, or that resolves to
# git; the zsh word =git; and a git-commit or git-push file called directly.
# A quoted command word with an expanded directory and a literal file name
# gets the scan of its arguments that a literal command name gets.
# Each hook input below is synthetic and never executed by the hook rows. The
# ground truth at the end runs the same shapes for real: find with a stand-in
# git, zsh with a stand-in git on PATH, and the git-commit file of the git at
# hand in a repository whose pre-commit hook refuses every commit.
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
BIN=${AGENT_GUARD_TEST_BINARY:-$ROOT/plugins/agent-guard/bin/agent-guard}
CASE=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-gate-words.XXXXXX") || exit 1
trap 'rm -rf "$CASE"' 0 HUP INT TERM
export AGENT_GUARD_LOG_MODE=off AGENT_GUARD_RELEASE_CHECK=off
export AGENT_GUARD_GITLEAKS_BIN="$ROOT/tests/fixtures/mock-gitleaks"
# The hook reads these variables for a default-value word; rows that need one
# set it.
unset TOOL AGX AGY
# The ground truth for the git-commit file needs the hook of its own
# repository to run, whatever hooks path the caller's configuration names.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
command -v git >/dev/null 2>&1 || { echo 'ok - skipped, no git'; exit 0; }

# CLEAN has one clean staged file. DIRTY has a staged file the stand-in
# scanner flags, so a row that reaches the staged scan is blocked by it.
CLEAN=$CASE/clean
DIRTY=$CASE/dirty
mkdir "$CLEAN" "$DIRTY" || exit 1
(cd "$CLEAN" && git init -q && printf 'clean\n' >a.txt && git add a.txt) || exit 1
(cd "$DIRTY" && git init -q && printf 'PRIVATE %s\n' KEY >a.txt && git add a.txt) || exit 1

pass=0 fail=0 n=0
ok() { pass=$((pass + 1)); printf 'ok - %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'not ok - %s\n' "$1"; }
HOST=claude
# A warning directory per call: the open policy warns once per session.
says() { # $1 policy, $2 NAME=value or -, $3 directory, $4 expected status, $5 text stderr holds, $6 text it lacks, $7 command
  n=$((n + 1))
  (
    [ "$2" = - ] || export "$2"
    cd "$3" || exit 99
    AGENT_GUARD_INFRA_FAILURE_MODE=$1 AGENT_GUARD_HOOK_HOST=$HOST AGENT_GUARD_WARNING_DIR=$CASE/warn.$n
    export AGENT_GUARD_INFRA_FAILURE_MODE AGENT_GUARD_HOOK_HOST AGENT_GUARD_WARNING_DIR
    jq -nc --arg c "$7" --arg d "$3" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}' \
      | "$BIN" hook-pre-tool >/dev/null 2>"$CASE/err"
  )
  status=$?
  if [ "$status" -eq "$4" ] && { [ -z "$5" ] || grep -Fq -- "$5" "$CASE/err"; } \
    && { [ -z "$6" ] || ! grep -Fq -- "$6" "$CASE/err"; }; then
    ok "[$HOST] $1, $2, ${3##*/}: status $4, says '$5', not '$6': $7"
  else
    bad "[$HOST] $1, $2, ${3##*/}: status $4, says '$5', not '$6', got $status: $7"
    sed 's/^/  stderr: /' "$CASE/err"
  fi
}
FLAG='disables hooks/signing'
MAY='a git commit or push may run'
SCAN='secret-like values'
# With a flag that skips hooks both policies block the command.
flag() { # $1 NAME=value or -, $2 command
  says closed "$1" "$CLEAN" 2 "$FLAG" '' "$2"
  says open "$1" "$CLEAN" 2 "$FLAG" '' "$2"
}
# Without one the gate cannot follow the git it may run: the closed policy
# blocks it and the open one warns.
unknown() { # $1 command
  says closed - "$CLEAN" 2 "$MAY" '' "$1"
  says open - "$CLEAN" 0 "$MAY" '' "$1"
}
# Read as git itself: the staged scan runs where the command does.
scanned() { # $1 command
  says closed - "$DIRTY" 2 "$SCAN" "$MAY" "$1"
  says open - "$DIRTY" 2 "$SCAN" "$MAY" "$1"
  says closed - "$CLEAN" 0 '' agent-guard "$1"
}
# Ordinary use: no block and no warning under the closed policy.
plain() { # $1 command
  says closed - "$CLEAN" 0 '' agent-guard "$1"
}

# An argument of a command the gate does not know. A word only run time
# knows may be git: with commit or push as the next literal word, past the
# options git itself takes there, it is read as one. A word that resolves to
# git (a quoted word whose file name is git, or a default-value word that
# runs git) is git with any subcommand, as the literal word is.
flag - 'find . -exec "$AGX/git" push --no-verify \;'
flag - 'find . -exec "${AGX:-/usr/bin/git}" push --no-verify \;'
flag - 'find . -exec "$AGX" push --no-verify \;'
flag - 'find . -exec $AGX commit --no-verify -m x \;'
flag - 'find . -exec ${AGX:-git} commit --no-verify -m x \;'
flag - 'tool "$(command -v git)" push --no-verify'
flag - 'tool `command -v git` commit --no-verify -m x'
flag - 'tool "$AGX" -C /tmp --no-pager push --no-verify'
flag - 'tool "$AGX" -c "$AGY" commit --no-verify -m x'
flag - 'tool "$AGX" "$AGY" push --no-verify'
flag - "tool -c '\"\$AGX\" push --no-verify'"
flag - 'tool "${AGX:-/usr/bin/git}" "$AGY" --no-verify'
flag - 'tool "$AGX/git" "$AGY" --no-verify'
flag AGX=/opt/homebrew/bin/git 'tool "${AGX:-git}" "$AGY" --no-verify'
# An unquoted ${...} is one word whatever its default holds, and text may
# follow its closing brace in the same word.
flag - 'tool ${AGX:-git push --no-verify}'
flag - 'tool ${AGX:-gi}t push --no-verify'
flag - 'tool ${AGX:-gi}"t" push --no-verify'
flag - 'tool ${AGX:-${AGY:-git push --no-verify}}'
flag - 'tool ${AGX:-${AGY:-git}} push --no-verify'
flag - 'tool git -C ${AGX} push --no-verify'
flag - "tool -c 'x \$ { git push --no-verify'"
for words_cmd in 'find . -exec "$AGX/git" push \;' 'find . -exec "${AGX:-/usr/bin/git}" push \;' \
  'find . -exec "$AGX" commit -m x \;' 'find . -exec ${AGX:-git} push \;' \
  'tool "$(command -v git)" push'; do
  unknown "$words_cmd"
done
# The open policy still scans the index where the hook runs.
says open - "$DIRTY" 2 "$SCAN" '' 'find . -exec "$AGX" commit -m x \;'
# The controls. A word only run time knows is no git when the next word is another
# one, or a literal that is neither commit nor push, or an option git does
# not take before its subcommand; a quoted word that names another file is
# that file; a word that resolves to git with a subcommand that is neither
# is not judged.
for words_cmd in \
  "find . -name '*.git' -exec \"\$AGX/tool\" push \\;" \
  'find . -name "$AGX" -exec grep -l git {} +' \
  'rsync -a "$AGX" "$AGY/git-backup"' \
  'tool "$AGX" "$AGY"' \
  'adb -s "$AGX" shell ls' \
  'adb -s "$AGX" install -r push.apk' \
  'gh pr create --title "$AGX" --body "$AGY" --repo o/git-tool' \
  'curl -H "$AGX" "https://github.com/$AGY"' \
  'gh run list --branch "$AGX" --event push --repo o/git-tool' \
  'tool "$AGX" --mode push git' \
  'tool "$AGX" --version push git' \
  'tool "$AGX" status push git' \
  'tool "$AGX" pushes commits git' \
  'tool "$AGX" "$AGY" git' \
  'tool ${AGX} one two push git' \
  'make ${AGX} status push' \
  'mkdir -p ${AGX:-"git push --no-verify"}' \
  "tool \${AGX:-'a; git push'} b" \
  'tool ${AGX:-tool} status git' \
  'python3 tool.py "$AGX" "$AGY" && git status' \
  'make -C "$AGX" test git' \
  'tool "${AGX:-/opt/tools/bin/tool}" status git' \
  'tool "$AGX/git" status' \
  'tool ${AGX:-git} status' \
  'echo "$AGX" push git' \
  'find . -exec grep -l git {} +' \
  'tool git status'; do
  plain "$words_cmd"
done
# A default-value word is read as default_word_mark reads it: with another
# file in the variable it is a word only run time knows.
says closed AGX=tool "$CLEAN" 0 '' agent-guard 'tool "${AGX:-git}" "$AGY"'
# A commit stays a commit for the flags behind it, whatever git word follows
# as its operand: only commit reads -n as the flag that skips hooks.
flag - 'tool git commit git-push -n'
flag - 'tool git commit -m x git push -n'
flag - 'tool "$AGX" commit "$AGY" push -n'
# A file tool runs none of its operands: a git word among them is a file. A
# substitution in one still runs.
for words_cmd in 'cp /opt/git-core/git-push ./backup/' 'rm -f git-commit' 'mv "$AGX" push' 'cp git push /tmp/x' \
  'chmod +x "$AGX/git" commit'; do
  plain "$words_cmd"
done
flag - 'mkdir -p "$(git push --no-verify)"'
# A variable the command spells elsewhere leaves its default-value word to
# run time, a quoted command word that names a text or file tool is that
# tool, and git stops at a bare --exec-path.
for words_cmd in 'AGX=printf; find . -exec "${AGX:-git}" "$AGY" {} +' '"$AGX/cp" git push backup/' \
  '"$AGX/echo" git push' 'tool "$AGX" --exec-path x push'; do
  plain "$words_cmd"
done
# A word that starts as an option or as NAME= names no program, quoted or
# not. An option of git with a value only run time knows is still one.
for words_cmd in 'make "DEPLOY_MODE=$AGX" push' 'make DEPLOY_MODE=$AGX push' 'make TAG=${AGX} push' \
  'docker --context="$AGX" push img' 'tool --mode=$AGX commit'; do
  plain "$words_cmd"
done
flag - 'tool "$AGX" --git-dir="$AGY" push --no-verify'
flag - 'tool "$AGX" --work-tree=$AGY commit --no-verify -m x'
# The literal word was read before and still is.
flag - 'find . -exec /usr/bin/git push --no-verify \;'
unknown 'tool git push'
# What cannot be told apart from git: a word only run time knows right
# before a literal push.
unknown 'adb -s "$AGX" push a.txt /sdcard/'

# A quoted command word whose directory is an expansion and whose file name
# is literal ("$DIR/runner") is a command the gate does not know, like the
# literal name: its arguments get the same scan. On a file system that folds
# case "$DIR/GIT" is git.
flag - '"$AGX/runner" git push --no-verify'
flag - "\"\$AGX/runner\" -c 'git push --no-verify'"
flag - '"${AGX:-/opt}/bin/runner" git commit --no-verify -m x'
flag - '"$(pwd)/runner" git push --no-verify'
flag - '"$AGX/runner" "$AGY" push --no-verify'
flag - '"$AGX/runner" /usr/lib/git-core/git-push --no-verify'
flag - '"$AGX/GIT" commit --no-verify -m x'
unknown '"$AGX/runner" git push'
unknown "\"\$AGX/runner\" -c 'git commit -m x'"
unknown '"$AGX/GIT" commit -m x'
says open - "$DIRTY" 2 "$SCAN" '' '"$AGX/runner" git commit -m x'
for words_cmd in '"$AGX/runner" status' '"$AGX/runner" build --target git-tools' '"$AGX/runner" test "$AGY"' \
  '"$AGX/runner" git status' '"$AGX/bin/runner" --repo o/git-tool sync' '"$(dirname "$0")/bin/runner" lint git' \
  '"$AGX/runner" "$AGY" "$AGX"' '"$AGX/GIT" status'; do
  plain "$words_cmd"
done

# zsh runs the unquoted word =name as the file name has on PATH, as a command
# name and as an argument, so =git is git.
flag - '=git push --no-verify'
flag - '=git commit --no-verify -m x'
flag - 'env =git push --no-verify'
flag - "zsh -c '=git push --no-verify'"
flag - 'tool =git push --no-verify'
flag - 'find . -exec =git commit --no-verify -m x \;'
flag - '=GIT push --no-verify'
scanned '=git commit -m x'
scanned 'env =git push'
unknown 'tool =git push'
for words_cmd in '=tool push --no-verify --repo o/git-tool' '=gitk --all' '=git status' '=git-lfs push --all origin' \
  'tool ==git push' 'tool x=git push' 'tool /opt/=git push' 'echo =git push'; do
  plain "$words_cmd"
done

# A git-commit or git-push file is git with that subcommand, called by name
# or by a path, as a command or as an argument.
flag - 'git-commit --no-verify -m x'
flag - 'git-push --no-verify'
flag - '/usr/libexec/git-core/git-push --no-verify'
flag - '"$AGX/git-core/git-commit" --no-verify -m x'
flag - '"$(git --exec-path)/git-push" --no-verify'
flag - 'env git-push --no-verify'
flag - "sh -c 'git-push --no-verify'"
flag - '=git-push --no-verify'
flag - 'find . -exec git-push --no-verify \;'
flag - 'tool /usr/lib/git-core/git-commit --no-verify -m x'
flag - 'tool "$AGX/git-push" --no-verify'
scanned 'git-commit -m x'
scanned '/usr/lib/git-core/git-push'
scanned '"$AGX/git-core/git-commit" -m x'
unknown 'find . -exec git-push \;'
unknown 'tool "$AGX/git-core/git-commit" -m x'
# A command name only run time knows may be a wrapper that runs the file.
unknown '"$AGX" /usr/lib/git-core/git-commit -m x'
unknown '"$AGX" git-push'
for words_cmd in 'git-lfs push --all origin' 'git-receive-pack /tmp/x' 'git-upload-pack .' \
  'git-commit-graph write' 'git-push-all --no-verify' '/usr/lib/git-core/git-remote-https origin u' \
  'git-filter-repo --analyze' 'tool git-commits push' 'my-git-push now' 'ls -l /usr/lib/git-core/git-push' \
  '"$AGX" git-lfs status'; do
  plain "$words_cmd"
done
# One row of each verdict on the other host: the host changes the wording
# and the output envelope, never the decision.
HOST=codex
flag - 'find . -exec "$AGX" push --no-verify \;'
unknown 'find . -exec "$AGX" push \;'
scanned '=git commit -m x'
scanned 'git-commit -m x'
plain 'tool "$AGX" "$AGY" git'
HOST=claude

# Ground truth. A stand-in git and tool print how they were called.
OBIN=$CASE/obin
mkdir "$OBIN" || exit 1
for words_name in git tool; do
  printf '#!/bin/sh\nprintf "%s-ran %%s\\n" "$*"\n' "$words_name" >"$OBIN/$words_name"
  chmod +x "$OBIN/$words_name"
done
truth() { # $1 shell, $2 NAME=value or -, $3 expected output, $4 command
  command -v "$1" >/dev/null 2>&1 || { ok "skipped, no $1: $4"; return; }
  truth_got=$(cd "$CLEAN" && { [ "$2" = - ] || export "$2"; } && PATH="$OBIN:$PATH" "$1" -c "$4" 2>/dev/null)
  if [ "$truth_got" = "$3" ]; then
    ok "$1 runs '$3' for, $2: $4"
  else
    bad "$1 runs '$3' for, $2: $4 (got: $truth_got)"
  fi
}
# find runs the word it is given: git for a word that holds git, and the tool
# for the control.
for words_shell in sh bash dash zsh; do
  truth "$words_shell" "AGX=$OBIN" 'git-ran push --no-verify' 'find . -prune -exec "$AGX/git" push --no-verify \;'
  truth "$words_shell" "AGX=$OBIN/git" 'git-ran push --no-verify' 'find . -prune -exec "$AGX" push --no-verify \;'
  truth "$words_shell" "AGX=git" 'git-ran commit --no-verify -m x' 'find . -prune -exec $AGX commit --no-verify -m x \;'
  truth "$words_shell" - 'git-ran commit --no-verify -m x' 'find . -prune -exec ${AGX:-git} commit --no-verify -m x \;'
  truth "$words_shell" - 'git-ran push --no-verify' 'find . -prune -exec ${AGX:-gi}t push --no-verify \;'
  # zsh does not split the value of an unquoted expansion into words.
  [ "$words_shell" = zsh ] \
    || truth "$words_shell" - 'git-ran push --no-verify' 'find . -prune -exec ${AGX:-git push --no-verify} \;'
  truth "$words_shell" "AGX=$OBIN" 'tool-ran push --no-verify' 'find . -prune -exec "$AGX/tool" push --no-verify \;'
done
# A runner called through a quoted word with an expanded directory runs the
# git it is given, and on a file system that folds case a file named GIT is
# the stand-in git.
printf '#!/bin/sh\nexec "$@"\n' >"$OBIN/runner"
chmod +x "$OBIN/runner"
for words_shell in sh bash dash zsh; do
  truth "$words_shell" "AGX=$OBIN" 'git-ran push --no-verify' '"$AGX/runner" git push --no-verify'
  truth "$words_shell" "AGX=$OBIN" 'tool-ran git push --no-verify' '"$AGX/tool" git push --no-verify'
  if [ -x "$OBIN/GIT" ]; then
    truth "$words_shell" "AGX=$OBIN" 'git-ran commit --no-verify -m x' '"$AGX/GIT" commit --no-verify -m x'
  else
    ok "skipped, this file system does not fold case: $words_shell runs git for a file named GIT"
  fi
done
# zsh runs the file on PATH for =git and for =tool, also as an argument; a
# quoted =git is a file of that name, which does not exist.
truth zsh - 'git-ran commit --no-verify -m x' '=git commit --no-verify -m x'
truth zsh - 'git-ran push --no-verify' 'env =git push --no-verify'
truth zsh - 'git-ran push --no-verify' 'find . -prune -exec =git push --no-verify \;'
truth zsh - 'tool-ran push --no-verify' '=tool push --no-verify'
truth zsh - '' '"=git" commit --no-verify -m x'
# The git-commit file of the git at hand commits like git commit: a
# pre-commit hook that refuses stops it, and --no-verify skips the hook.
words_core=$(git --exec-path 2>/dev/null)
if [ -x "$words_core/git-commit" ]; then
  HOOKED=$CASE/hooked
  mkdir "$HOOKED" || exit 1
  (
    cd "$HOOKED" && git init -q && git config user.email t@e && git config user.name t \
      && git config commit.gpgsign false \
      && printf 'a\n' >a.txt && git add a.txt \
      && printf '#!/bin/sh\nexit 1\n' >.git/hooks/pre-commit && chmod +x .git/hooks/pre-commit
  ) || bad "sandbox with a pre-commit hook that refuses"
  (cd "$HOOKED" && "$words_core/git-commit" -q -m hooked) >/dev/null 2>&1
  if (cd "$HOOKED" && git rev-parse -q --verify HEAD) >/dev/null 2>&1; then
    bad "control: the pre-commit hook stops the git-commit file"
  else
    ok "control: the pre-commit hook stops the git-commit file"
  fi
  (cd "$HOOKED" && "$words_core/git-commit" -q --no-verify -m skipped) >/dev/null 2>&1
  if [ "$(cd "$HOOKED" && git log -1 --format=%s 2>/dev/null)" = skipped ]; then
    ok "the git-commit file commits past the hook with --no-verify"
  else
    bad "the git-commit file commits past the hook with --no-verify"
  fi
  says closed - "$HOOKED" 2 "$FLAG" '' "$words_core/git-commit -q --no-verify -m skipped"
else
  ok "skipped, this git has no git-commit file: the ground truth for it"
fi

printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
