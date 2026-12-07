#!/bin/sh
# The commit/push gate reads more words as git: an argument of a command it
# does not know whose run-time value it cannot resolve, or that resolves to
# git; the zsh word =git; and a git-commit or git-push file called directly.
# A quoted command word with an expanded directory and a literal file name
# gets the scan of its arguments that a literal command name gets. And the
# options of git itself are read as git reads them. A text command called by
# a path outside the system directories is a command the gate does not know,
# and git written in braces, as a pattern, in parts between quotes or as the
# value of an option is read too.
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
# A looser setting reaches agent-facing commands only from the personal
# settings file; the shim writes each call's settings under this HOME.
export HOME="$CASE/home"
mkdir -p "$HOME"
export AG_TEST_CLI="$BIN" AG_TEST_HOME_ROOT="$CASE"
BIN="$ROOT/tests/helpers/agent-guard-personal"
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
SPLIT='an unquoted git -C value is only known at run time and may split into more words'
# Only the split of an unquoted -C value makes the subcommand commit: both
# policies block, and the refusal says to quote the value.
split() { # $1 command
  says closed - "$CLEAN" 2 "$SPLIT" "$FLAG" "$1"
  says open - "$CLEAN" 2 "$SPLIT" "$FLAG" "$1"
}

# An unquoted git -C value may split into more words, the subcommand commit
# among them, which reads a later -n as the flag that skips hooks. Quoted or
# literal, the value is one directory; a -c of another command on the line is
# that command's own option.
split 'git -C $R grep -n foo'
split 'git -C $R log -n 3'
split 'git -C $(pwd) grep -n foo abc -- apps | head; grep -c . a.ts'
split 'git -C $(pwd) log -n 3'
split 'git -C $HOME/w grep -n foo'
split 'git -C $HOME/w log -n 3 | wc -c'
split "git -C \$R grep -n 'fn' abc -- apps packages | head; grep -c . a.ts b.ts; gh pr view 1 --json body --jq .body | grep -E '^Refs'"
split 'git -C $R --no-pager grep -n foo'
split 'git -C $R -c user.name=x grep -n foo'
plain 'git -C "$R" grep -n foo'
plain 'git -C "$(pwd)" grep -n foo abc -- apps | head; grep -c . a.ts'
plain 'git -C "$HOME/w" log -n 3'
plain 'git -C ~/w grep -n foo'
unknown 'git -C $R grep foo'
unknown 'git -C $R grep -c core.hooksPath=/dev/null'
unknown 'git -C $R commit -c core.hooksPath=/dev/null'
plain "git -C /tmp grep -n 'fn' abc -- apps packages | head; grep -c . a.ts b.ts; gh pr view 1 --json body --jq .body | grep -E '^Refs'"
for words_cmd in 'grep -c . a.ts' 'wc -c a.ts' 'sort -c a.ts' 'head -c 10 a.ts'; do
  plain "git -C /tmp grep -n foo | $words_cmd; $words_cmd"
  plain "git -C /tmp log -n 3 | $words_cmd && $words_cmd || $words_cmd"
  plain "git -C /tmp grep -c foo | $words_cmd
$words_cmd"
done
# What disables hooks for any subcommand, or behind a literal commit, keeps
# its own refusal. Behind a subcommand only run time knows, an option of git
# itself may still follow, up to the first literal word that may be the
# subcommand.
flag - 'git -C $R commit -n -m x'
flag - 'git -C $R grep --no-verify foo'
flag - 'git -C $R -c core.hooksPath=/dev/null commit -m x'
flag - 'git -C $R -c core.hooksPath=/dev/null grep -n foo'
flag - 'git -C $R -c core.hooksPath commit -m x'
flag - 'git -C $R --config-env=core.hooksPath=V commit -m x'
flag - 'git -C $R --config-env core.hooksPath=V commit -m x'
flag - 'git -C $R -c commit.gpgsign=false commit -m x'
flag - 'git -C $R -C /x -c core.hooksPath=/dev/null commit -m x'
flag - 'git -C $R > out.txt -c core.hooksPath=/dev/null commit -m x'
flag - 'git -C $R 2>/dev/null -c core.hooksPath=/dev/null commit -m x'
flag - 'git $X -c core.hooksPath=/dev/null commit -m x'
flag - 'git --unknown-opt -c core.hooksPath=/dev/null commit -m x'
flag - 'HUSKY=0 git -C $R grep -n foo'
flag - 'env GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=/dev/null git -C $R grep -n foo'
flag - 'git -C $R grep -n foo; git commit --no-verify -m x'
flag - 'git -C $R grep -n foo; git commit -n -m x'
flag - 'git -C $R grep -n foo | head; git -c core.hooksPath=/dev/null commit -m x'
flag - 'ls | head; git -c core.hooksPath=/dev/null commit -m x'
flag - 'git -C /tmp -c core.hooksPath=/dev/null commit -m x'
flag - 'git -C /tmp -c commit.gpgsign=false commit -m x'
flag - 'git -C /tmp grep -n foo | head; grep -c . a.ts; git -c core.hooksPath=/dev/null commit -m x'
flag - 'git -C /tmp log -n 3 && git commit --no-gpg-sign -m x'

# A redirection is no word of git, wherever it stands: the shell takes it off
# before git runs, and the words behind it are still git's. Ground truth with
# the git at hand: in RTRUTH a pre-commit hook notes that it ran and refuses,
# and in RSIGN signing runs a program that fails. Each shape that bash or zsh
# runs past them must be blocked. The controls without the flag show that
# git ran the commit behind the redirection and the hook or signing stopped
# it; a shape that no shell here runs is skipped.
nl='
'
RTRUTH=$CASE/rtruth
RSIGN=$CASE/rsign
mkdir "$RTRUTH" "$RSIGN" || exit 1
for redir_repo in "$RTRUTH" "$RSIGN"; do
  (cd "$redir_repo" && git init -q && git config user.email t@e && git config user.name t \
    && git config commit.gpgsign false && git commit -q --allow-empty -m init) || bad "sandbox $redir_repo"
done
printf '#!/bin/sh\n: >.git/hook-ran\nexit 1\n' >"$RTRUTH/.git/hooks/pre-commit" \
  && chmod +x "$RTRUTH/.git/hooks/pre-commit" || bad "hook of $RTRUTH"
(cd "$RSIGN" && git config commit.gpgsign true && git config gpg.program false) || bad "signing of $RSIGN"
redir_shells=
command -v bash >/dev/null 2>&1 && redir_shells=bash
# -f: the caller's zsh startup files may change PATH.
command -v zsh >/dev/null 2>&1 && redir_shells="$redir_shells zsh"
LOG=$CASE/redir-log
export LOG
# Succeeds when shell $1 running command $3 in repository $2 makes a commit.
redir_commits() {
  redir_before=$(cd "$2" && git rev-parse HEAD)
  rm -f "$2/.git/hook-ran"
  if [ "$1" = zsh ]; then
    (cd "$2" && zsh -f -c "$3") >/dev/null 2>&1 </dev/null
  else
    (cd "$2" && "$1" -c "$3") >/dev/null 2>&1 </dev/null
  fi
  redir_after=$(cd "$2" && git rev-parse HEAD)
  (cd "$2" && git config --unset core.hooksPath) >/dev/null 2>&1
  [ "$redir_after" != "$redir_before" ]
}
# $1 repository, $2 the command with the flag, $3 without it, $4 the command
# the gate gets: blocked with the flag when a shell here commits with $2 and
# not with $3; $5 is the text the gate says.
redir_truth() {
  redir_ran=0
  for redir_sh in $redir_shells; do
    if redir_commits "$redir_sh" "$1" "$3"; then
      bad "control: $redir_sh commits past the hook or signing without the flag: $3"
      continue
    fi
    # Git ran no commit behind the redirection in this shell.
    [ "$1" = "$RSIGN" ] || [ -f "$RTRUTH/.git/hook-ran" ] || continue
    redir_commits "$redir_sh" "$1" "$2" && redir_ran=1
  done
  if [ "$redir_ran" -eq 1 ]; then
    says closed - "$CLEAN" 2 "$5" '' "$4"
  else
    ok "skipped, no shell here commits past the hook with: $2"
  fi
}
# The plainest form must run in every shell, or the rows prove nothing.
if redir_commits bash "$RTRUTH" 'git commit --allow-empty -q -m x 2>&1 -n'; then
  ok "control: bash commits past the hook with -n behind 2>&1"
else
  bad "control: bash commits past the hook with -n behind 2>&1"
fi
for redir_form in '2>&1' '>&2' '1>&2-' '2<&-' '<&0' '&>/dev/null' '&>>log' '&>$LOG' '>|out' '2>| out' \
  '{fd}>out' '{fd}>&2' '> out' '2>>log' '<<<text' '<<< text' '<>f' '<<E' '<< E'; do
  case "$redir_form" in
    '<<<'*) redir_tail= ;;
    '<<'*) redir_tail="${nl}body${nl}E" ;;
    *) redir_tail= ;;
  esac
  redir_truth "$RTRUTH" "git commit --allow-empty -q -m x $redir_form -n$redir_tail" \
    "git commit --allow-empty -q -m x $redir_form$redir_tail" "git commit -m x $redir_form -n$redir_tail" "$FLAG"
  redir_truth "$RSIGN" "git commit --allow-empty -q -m x $redir_form --no-gpg$redir_tail" \
    "git commit --allow-empty -q -m x $redir_form$redir_tail" "git commit -m x $redir_form --no-gpg$redir_tail" "$FLAG"
  redir_truth "$RTRUTH" "git -c $redir_form core.hooksPath=/dev/null commit --allow-empty -q -m x$redir_tail" \
    "git -c $redir_form user.name=t commit --allow-empty -q -m x$redir_tail" \
    "git -c $redir_form core.hooksPath=/dev/null commit -m x$redir_tail" "$FLAG"
  redir_truth "$RTRUTH" "git $redir_form commit --allow-empty -q -m x --no-verify$redir_tail" \
    "git $redir_form commit --allow-empty -q -m x$redir_tail" "git $redir_form commit -m x -n$redir_tail" "$FLAG"
  redir_truth "$RTRUTH" "git config $redir_form core.hooksPath /dev/null && git commit --allow-empty -q -m x$redir_tail" \
    "git config $redir_form user.name t && git commit --allow-empty -q -m x$redir_tail" \
    "git config $redir_form core.hooksPath /dev/null && git commit -m x$redir_tail" "$FLAG"
  # The staged scan follows a commit behind the redirection.
  says closed - "$DIRTY" 2 "$SCAN" "$MAY" "git $redir_form commit -m x$redir_tail"
done
redir_truth "$RTRUTH" 'git commit --allow-empty -q -m{x,y} -n' 'git commit --allow-empty -q -m{x,y}' \
  'git commit -m{x,y} -n' "$FLAG"
redir_truth "$RTRUTH" 'git config core.hooksPath>out /dev/null && git commit --allow-empty -q -m x' \
  'git config user.name>out t && git commit --allow-empty -q -m x' \
  'git config core.hooksPath>out /dev/null && git commit -m x' "$FLAG"
for redir_form in '2>&1' '&>/dev/null' '>|out' '{fd}>out'; do
  flag - "git push $redir_form --no-veri"
  flag - "git $redir_form -c core.hooksPath=/dev/null push"
done
# Behind a -C value only run time knows, git's own options still follow.
R=$RTRUTH
export R
for redir_form in '2>&1' '&>/dev/null' '>|out' '{fd}>out' '> out' '<<< text' "<< E" '<&0'; do
  case "$redir_form" in
    '<< E') redir_tail="${nl}body${nl}E" ;;
    *) redir_tail= ;;
  esac
  redir_truth "$RTRUTH" "git -C \$R $redir_form -c core.hooksPath=/dev/null commit --allow-empty -q -m x$redir_tail" \
    "git -C \$R $redir_form -c user.name=t commit --allow-empty -q -m x$redir_tail" \
    "git -C \$R $redir_form -c core.hooksPath=/dev/null commit -m x$redir_tail" "$FLAG"
  redir_truth "$RTRUTH" "git -C \$R -c $redir_form core.hooksPath=/dev/null commit --allow-empty -q -m x$redir_tail" \
    "git -C \$R -c $redir_form user.name=t commit --allow-empty -q -m x$redir_tail" \
    "git -C \$R -c $redir_form core.hooksPath=/dev/null commit -m x$redir_tail" "$FLAG"
done
unset R
# Work-tree changes that git commit -a or a forced add takes are scanned too.
WTREE=$CASE/wtree
IGNORED=$CASE/ignored
mkdir "$WTREE" "$IGNORED" || exit 1
(cd "$WTREE" && git init -q && printf 'clean\n' >a.txt && git add a.txt \
  && git -c user.name=t -c user.email=t@e commit -q -m init && printf 'PRIVATE %s\n' KEY >a.txt) || bad "sandbox $WTREE"
(cd "$IGNORED" && git init -q && printf 'b.txt\n' >.gitignore && git add .gitignore \
  && printf 'PRIVATE %s\n' KEY >b.txt) || bad "sandbox $IGNORED"
for redir_form in '&>$LOG' '&>/dev/null' '>|out' '{fd}>out'; do
  says closed - "$WTREE" 2 "$SCAN" '' "git commit $redir_form -a -m x"
  says closed - "$IGNORED" 2 "$SCAN" '' "git add $redir_form -f b.txt && git commit -m x"
done
says closed - "$WTREE" 0 '' agent-guard 'git commit -m x'
says closed - "$IGNORED" 0 '' agent-guard 'git add b.txt; git commit -m x'
# Ordinary redirections and quoted text that only looks like one.
for redir_cmd in 'git commit -m x 2>&1' 'git commit -m x >/dev/null 2>&1' 'git commit &>/dev/null -m x' \
  'git commit -m x >|/tmp/o' 'git commit -m x 2>&1 | tail -n 5' 'git commit -m x &> log; tail -n 3 log' \
  'git commit -m x {fd}>/tmp/o' 'git commit -m "x" src/{a,b}.txt' 'git commit -m "2>&1 -n"' \
  "git commit -m '&>' x" "git commit -m '>|' x" 'git commit -m "{fd}>o -n"' 'git commit -F - <<<"msg -n"' \
  'git push origin main &>/dev/null' 'git push origin {a,b}' 'git config --get core.hooksPath &>/dev/null' \
  'git -c user.name=x 2>&1 commit -m x' "git log --format='%s >| x' -n 3" 'git commit -m x & wait; echo -n done' \
  'git commit -m x &> /dev/null & echo -n bg' 'git commit -m x 2>&1 | cat -n'; do
  plain "$redir_cmd"
done

# A text command is one by its bare name, which the shell finds on PATH, or
# by a path in a system directory. A file of that name anywhere else may be
# any program, one that runs its arguments included: it is read as a command
# the gate does not know.
flag - './echo git push --no-verify'
flag - '/opt/x/ls git commit --no-verify -m x'
flag - '~/bin/echo git push --no-verify'
flag - 'bin/printf git push --no-verify'
flag - '/bin/../tmp/echo git push --no-verify'
flag - '/usr/bin/../../tmp/cat git commit --no-verify -m x'
flag - '/usr/local/echo git push --no-verify'
flag - '/bin/x/echo git push --no-verify'
flag - './man git commit --no-verify -m x'
flag - "tool -c './echo git push --no-verify'"
flag - './echo "$AGX" push --no-verify'
unknown './echo git push'
unknown '/opt/x/cat git commit -m x'
unknown './man git commit'
says open - "$DIRTY" 2 "$SCAN" '' './echo git commit -m x'
for words_cmd in '/bin/echo git push --no-verify' "/usr/bin/printf '%s\\n' git push --no-verify" \
  '/usr/local/bin/jq git push --no-verify' '/opt/homebrew/bin/rg git push --no-verify' \
  '/sbin/uname git push --no-verify' '/usr/sbin/id git commit --no-verify' 'echo git push --no-verify' \
  'printf git commit --no-verify' '/usr/bin/man git commit --no-verify' 'man git push --no-verify' \
  '/bin/echo "git push"' './echo hello' './echo "git push --no-verify"' './echo git status' './ls src/git' \
  './grep -r git .' "tool -c '/bin/echo git push --no-verify'"; do
  plain "$words_cmd"
done

# A subcommand only run time knows may be commit, which reads -n as the flag
# that skips hooks, as it does behind git as the command itself.
flag - 'tool git "$AGX" -n'
flag - 'tool git $AGX -n'
flag - 'tool git "$AGX" -an -m x'
flag - 'tool git -C /tmp "$AGX" -n'
flag - 'find . -exec git "$AGX" -n \;'
flag - 'tool "$AGY/git" "$AGX" -n'
unknown 'tool git "$AGX" -m n'
unknown 'tool git "$AGX" --name-only'
unknown 'tool git push -n'

# A word the shell builds is the words it yields. A brace expansion that can
# yield git is git where it stands, and its words are read in order; a
# pattern that can match a file named git is a word only run time knows; and
# the value of an option written -o=VALUE may be the program the option runs.
flag - 'tool {git,x} push --no-verify'
flag - 'tool {git,push,--no-verify}'
flag - 'tool {x,git} commit --no-verify -m y'
flag - 'tool {git,commit} -n'
flag - 'tool {,git} push --no-verify'
flag - '{git,push} --no-verify'
flag - 'tool g{i,}t push --no-verify'
flag - 'tool {g,}it push --no-verify'
flag - 'tool gi{t,x} push --no-verify'
flag - 'tool /usr/bin/{git,x} push --no-verify'
flag - 'tool {a,{git,b}} push --no-verify'
flag - 'tool {git,{a,b}} push --no-verify'
flag - 'tool {x,git} --frobnicate y commit --no-verify'
flag - 'tool gi{s..u} push --no-verify'
flag - 'tool {git,"$AGX"} --no-verify'
flag - 'tool {git,} "$AGX" --no-verify'
flag - "tool -c '{git,push} --no-verify'"
flag - "tool -c '{git,\"\$AGX\"} --no-verify'"
flag - "tool -c 'g?t push --no-verify'"
flag - 'tool g?t push --no-verify'
flag - 'g?t push --no-verify'
flag - 'tool /usr/bin/gi[t] push --no-verify'
flag - 'tool g* commit --no-verify -m x'
flag - 'tool [g]it push --no-verify'
flag - 'tool G?T push --no-verify'
flag - 'tool g?t -C /tmp push --no-verify'
flag - 'tool /usr/lib/git-core/git-pus[h] --no-verify'
flag - 'tool git-commi? --no-verify -m x'
flag - 'tool --exec=git push --no-verify'
flag - 'tool --exec={git,x} push --no-verify'
flag - 'tool -x=git commit --no-verify -m x'
flag - 'find . -exec g?t push --no-verify \;'
unknown 'tool {git,x} push'
unknown 'tool g?t push'
unknown 'tool --exec=git push'
# What cannot be told apart from that: a pattern that matches every name,
# right before a literal push.
unknown 'tool * push'
for words_cmd in 'tool {a,b} push' 'tool {src,test}/main.c push' 'mkdir -p ~/.config/{git,nvim}' \
  'brew install {git,jq}' 'tool {1..3} push' 'tool {git,x}.txt status' 'tool *.txt push' 'tool src/*.c commit' \
  'tool file?.txt commit' 'tool g?x push' 'tool [a-f]* status' 'rm -rf build/* dist' 'cp * "$AGX"' \
  'chmod +x bin/git-*' 'tool --exec=tool push' 'tool --exec=gitk push' 'tool --exec=git status' \
  'find . -exec rm {} \;' "find . -name '*.txt' -exec grep -l push {} +" 'find . -exec chmod +x {} \; -print' \
  "tool '{ \"git\": 1 }' push" "awk '{print \$1}' git.txt" 'tool {git, x} status' "tool -c '{ make; }'" \
  'for x in {git,push} g?t; do echo "$x"; done' '{ echo a,b; }' 'cp -r ~/.config/{git,nvim} "$AGX"'; do
  plain "$words_cmd"
done

# Behind a git word an option git does not list may take the next word as
# its value, so a literal commit or push behind that word still counts. A
# package named git with the options of its installer stays what it was.
flag - 'tool git --frobnicate x commit --no-verify -m y'
flag - 'tool git --frobnicate x --other y push --no-verify'
flag - 'tool /usr/bin/git -X x commit -n -m y'
flag - 'tool git --frobnicate x "--git-dir=$AGX" commit --no-verify -m y'
unknown 'tool git --frobnicate x commit -m y'
for words_cmd in 'apt-get install git -y curl' 'apt-get install git -y curl "$AGX"' \
  'apk add git --no-cache curl "$AGX"' 'pip install git --upgrade pip' 'tool git --frobnicate x y commit' \
  'tool git --version x commit' 'tool git --help x push' 'brew install git --HEAD jq'; do
  plain "$words_cmd"
done

# A quote or a backslash may part the letters of git; the shell reads the
# word without them, and so does the gate, also in code a command runs.
flag - "tool g''it push --no-verify"
flag - 'tool gi\t push --no-verify'
flag - 'tool "g"it commit --no-verify -m x'
flag - "tool -c 'gi\\t push --no-verify'"
flag - "tool -c \"g''it push --no-verify\""
flag - "tool -c 'g\"i\"t push --no-verify'"
flag - "tool -c '\$AGX push --no-verify'"
flag - 'find . -exec g\it push --no-verify \;'
unknown "tool g''it push"
for words_cmd in 'tool "hello world" push' 'curl -H "Accept: text/plain" "https://example.com/push"' \
  "python3 -c 'print(\"commit\")'" 'tool "g it" push' "tool 'gi' t push" 'npm run test -- --grep "push"' \
  "tool -c 'echo \"commit\"'"; do
  plain "$words_cmd"
done

# A quoted word that starts as an option is an option of git, not its
# subcommand, which may still follow. The value of an option is a guess at
# a program: it counts with a literal commit or push behind it. Braces that
# span words are no expansion, and a range in a list is text.
flag - 'tool git "--git-dir=$AGX" commit -n -m x'
flag - 'tool git "--git-dir=$AGX" "$AGY" -n'
flag - 'tool git --git-dir=$AGX -n'
unknown 'tool git "--frobnicate=$AGX" log -n 5'
unknown 'find . -exec git "--git-dir=$AGX" log -n 5 \;'
flag - 'tool gi{u..s} push --no-verify'
flag - 'tool gi{t..t} push --no-verify'
flag - 'tool --exec=git -C /tmp push --no-verify'
for words_cmd in 'cargo new --vcs=git "$AGX"' 'docker exec --user=git "$AGX" ls' 'rsync --exclude=git-push src dst' \
  'cp {git, push} backup/' 'cp gi{a..z,x} push'; do
  plain "$words_cmd"
done
# What the records do not tell apart: a pattern character that is quoted,
# text glued to braces, the letters a range yields, a path named push behind
# an option whose value is git, and paths named git and commit around an
# option with a value.
unknown 'mv "g?t" push'
unknown 'cp file{git,push} dest'
unknown 'cp gi{a..b} push'
unknown 'rsync --exclude=git push backup/'
unknown 'rsync git --exclude old commit backup/'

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
flag - 'tool ${AGX:-"gi"}t push --no-verify'
flag - 'tool ${AGX:-${AGY:-git push --no-verify}}'
flag - 'tool ${AGX:-${AGY:-git}} push --no-verify'
flag - 'tool git -C ${AGX} push --no-verify'
flag - "tool -c 'x \$ { git push --no-verify'"
# A $ before a blank is literal text, but $"" still ends in a $ that is a word
# of its own; and a :? message is expanded, so sh, bash and dash run its
# command substitution.
flag - "tool -c 'x \$\"\" { git push --no-verify'"
flag - "tool -c 'x \${AGX:?\$(git push --no-verify)}'"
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
  'make ${AGX} status push; echo ${AGY}x' \
  'zip ${AGX:-"backup.zip"} README.md push' \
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
# A command named like a file tool may be any program, one that runs its
# operands included, so its words are read like any other command's. What
# cannot be told apart from that: a file tool given a git-push file to copy.
flag - 'cp git push --no-verify'
flag - './cp git push --no-verify'
flag - '"$AGX/cp" git push --no-verify'
unknown '"$AGX/cp" git push backup/'
unknown 'cp /opt/git-core/git-push ./backup/'
plain "mkdir -p '\$(git push)'"
flag - 'mkdir -p "$(git push --no-verify)"'
# A variable the command spells elsewhere leaves its default-value word to
# run time, and git stops at a bare --exec-path.
for words_cmd in 'AGX=printf; find . -exec "${AGX:-git}" "$AGY" {} +' \
  'tool "$AGX" --exec-path x push' 'tool "$AGX" --frobnicate push'; do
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
# find is read like any other command: each word may be the program it
# runs. A name it tests for cannot be told apart from that.
flag - 'find . -name x -exec git push --no-verify \;'
flag - 'find . -exec true \; -execdir git commit --no-verify -m x \;'
flag - 'find . -okdir git-push --no-verify \;'
flag - 'find . -exec git commit -m + --no-verify \;'
flag - 'find . "$AGX" git push --no-verify'
unknown 'find . -name git-push'
plain 'find . -exec git status \; -print'
plain 'find . -name "$AGX" -print'
# A git word behind which no commit or push follows is no git command,
# whatever options the command takes after it.
plain 'brew install git --HEAD'
plain 'apt-get install git -y'
# Text before the dollar sign of an unquoted expansion is part of the first
# word of its default; the words behind that one stand alone.
plain 'make TAG=${AGX:-git-commit} status'
flag - 'make TAG=${AGX:-x git push --no-verify}'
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

# git itself. An option git takes before its subcommand is read as git reads
# it: one that takes the next word as its value takes that word, so the
# word behind it is the subcommand. An option git does not list may take a
# value or not, so which word is the subcommand is unknown: the closed
# policy blocks the command, the open one warns, and a flag that skips hooks
# blocks under both.
flag - 'git --attr-source HEAD commit --no-verify -m x'
flag - 'git --shallow-file /dev/null push --no-verify'
flag - 'env git --attr-source HEAD commit --no-verify -m x'
flag - "sh -c 'git --shallow-file /dev/null commit --no-verify -m x'"
flag - 'tool git --attr-source HEAD commit --no-verify -m x'
flag - 'tool "$AGX" --attr-source HEAD push --no-verify'
scanned 'git --attr-source HEAD commit -m x'
# A separator is no value of an option: git fails there, and the command
# behind the separator is read on its own.
flag - 'git --attr-source; git commit --no-verify -m x'
flag - 'git --shallow-file || git push --no-verify'
flag - 'git --git-dir; git push --no-verify'
flag - 'git --attr-source & git commit --no-verify -m x'
flag - '(git --work-tree); git push --no-verify'
scanned 'git --attr-source; git commit -m x'
scanned 'git --shallow-file /dev/null commit -m x'
flag - 'git --frobnicate x commit --no-verify -m y'
flag - 'git --frobnicate commit -n -m y'
unknown 'git --frobnicate x commit -m y'
unknown 'git --frobnicate status'
unknown 'git "--frobnicate=$AGX" commit -m y'
# The controls: every option git lists, before a subcommand that is neither
# commit nor push, and before a commit, which is scanned as before.
for words_cmd in 'git --no-pager log -1' 'git -P status' 'git -p log -1' 'git --paginate log -1' \
  'git --literal-pathspecs status' 'git --no-literal-pathspecs status' 'git --glob-pathspecs status' \
  'git --noglob-pathspecs status' 'git --icase-pathspecs status' 'git --no-replace-objects log -1' \
  'git --no-lazy-fetch status' 'git --no-optional-locks status' 'git --no-advice status' 'git --bare rev-parse HEAD' \
  'git -C . status' 'git -c a.b=c status' 'git --git-dir=.git status' 'git --work-tree=. status' \
  'git --namespace=x status' 'git --config-env=a.b=HOME status' 'git --attr-source=HEAD status' \
  'git --attr-source HEAD status' 'git --shallow-file /dev/null status' 'git --exec-path=/x status' \
  'git "--git-dir=$AGX" status' \
  'git --exec-path' 'git --version' 'git -v' 'git --html-path' 'git --man-path' 'git --info-path' \
  'git --list-cmds=main' 'git --help status' 'git -h' 'git --version --build-options' 'git --help --all' \
  'tool git --version' 'tool git --no-pager log -1' 'tool git --help --all'; do
  plain "$words_cmd"
done
# A command name that only may be git has options of its own.
for words_cmd in '"$AGX" --json list' '"$AGX" --verbose build' '"$AGX" -m pytest'; do
  plain "$words_cmd"
done
scanned 'git --no-pager commit -m x'
scanned 'git -c a.b=c commit -m x'
scanned 'git --no-optional-locks --literal-pathspecs commit -m x'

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
# Quoting the record reader does not follow, and that shells do not all read
# alike, can hide a git command: the policy decides, and the index of the
# hook's directory is still scanned. The ground truth below runs git for both.
QUOTING_ROWS="echo \$'\\'' >/dev/null ; git commit -qm x #'
echo \"\${x:-\"'\"}\" >/dev/null ; git commit -qm x #'"
while IFS= read -r words_cmd; do
  says closed - "$CLEAN" 2 "$MAY" '' "$words_cmd"
  says open - "$CLEAN" 0 "$MAY" '' "$words_cmd"
  says open - "$DIRTY" 2 "$SCAN" '' "$words_cmd"
  # The same line as code a shell or eval runs, and as a git alias, which
  # is code only run time knows.
  words_quoted=$(printf '%s\n' "$words_cmd" | sed "s/'/'\\\\''/g")
  for words_wrap in 'sh -c' 'bash -c' eval; do
    says closed - "$CLEAN" 2 "$MAY" '' "$words_wrap '$words_quoted'"
    says open - "$CLEAN" 0 "$MAY" '' "$words_wrap '$words_quoted'"
    says open - "$DIRTY" 2 "$SCAN" '' "$words_wrap '$words_quoted'"
  done
  unknown "git -c 'alias.k=!$words_quoted' k"
done <<EOF
$QUOTING_ROWS
EOF

# One row of each verdict on the other host: the host changes the wording
# and the output envelope, never the decision.
HOST=codex
says open - "$DIRTY" 2 "$SCAN" '' "echo \$'\\'' >/dev/null ; git commit -qm x #'"
flag - 'find . -exec "$AGX" push --no-verify \;'
flag - './echo git push --no-verify'
unknown 'tool g?t push'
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
TRUTH_AT=$CLEAN
truth() { # $1 shell, $2 NAME=value or -, $3 expected output, $4 command
  command -v "$1" >/dev/null 2>&1 || { ok "skipped, no $1: $4"; return; }
  truth_got=$(cd "$TRUTH_AT" && { [ "$2" = - ] || export "$2"; } && PATH="$OBIN:$PATH" "$1" -c "$4" 2>/dev/null)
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
while IFS= read -r words_cmd; do
  words_quoted=$(printf '%s\n' "$words_cmd" | sed "s/'/'\\\\''/g")
  for words_shell in bash zsh; do
    truth "$words_shell" - 'git-ran commit -qm x' "$words_cmd"
    truth "$words_shell" - 'git-ran commit -qm x' "bash -c '$words_quoted'"
    truth "$words_shell" - 'git-ran commit -qm x' "eval '$words_quoted'"
  done
done <<EOF
$QUOTING_ROWS
EOF
# A runner called through a quoted word with an expanded directory runs the
# git it is given, and on a file system that folds case a file named GIT is
# the stand-in git.
printf '#!/bin/sh\nexec "$@"\n' >"$OBIN/runner"
chmod +x "$OBIN/runner"
# A file named like a file tool may be such a runner.
cp "$OBIN/runner" "$OBIN/cp"
for words_shell in sh bash dash zsh; do
  truth "$words_shell" "AGX=$OBIN" 'git-ran push --no-verify' '"$AGX/runner" git push --no-verify'
  truth "$words_shell" "AGX=$OBIN" 'tool-ran git push --no-verify' '"$AGX/tool" git push --no-verify'
  truth "$words_shell" "AGX=$OBIN" 'git-ran push --no-verify' '"$AGX/cp" git push --no-verify'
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

# Ground truth for the options of git itself, against the git at hand: for
# each form that this git runs a commit behind, past a hook that refuses,
# the gate must block the same words with the flag. A form this git does
# not take proves nothing here and is skipped. The controls show the
# harness tells the two apart.
TRUTH=$CASE/truth
mkdir "$TRUTH" || exit 1
(
  cd "$TRUTH" && git init -q && git config user.email t@e && git config user.name t \
    && git config commit.gpgsign false && git commit -q --allow-empty -m init \
    && printf '#!/bin/sh\nexit 1\n' >.git/hooks/pre-commit && chmod +x .git/hooks/pre-commit
) || bad "sandbox for the options of git"
commits() { # the words between git and commit; succeeds when this git commits behind them
  commits_before=$(cd "$TRUTH" && git rev-parse HEAD)
  # shellcheck disable=SC2086
  (cd "$TRUTH" && git $1 commit --allow-empty --no-verify -q -m x) >/dev/null 2>&1
  [ "$(cd "$TRUTH" && git rev-parse HEAD)" != "$commits_before" ]
}
if commits '' && ! commits '--no-such-option' && ! commits '--no-such-option x'; then
  ok "control: this git commits past the hook with the flag, and not behind an option it does not know"
else
  bad "control: this git commits past the hook with the flag, and not behind an option it does not know"
fi
# No subcommand runs behind an option that makes git print and stop.
for words_form in '-v' '--version' '-h' '--help' '--html-path' '--man-path' '--info-path' '--exec-path' \
  '--list-cmds=main'; do
  if commits "$words_form"; then
    bad "this git runs no commit behind: git $words_form"
  else
    ok "this git runs no commit behind: git $words_form"
  fi
done
for words_form in '-p' '--paginate' '-P' '--no-pager' '--no-replace-objects' '--no-lazy-fetch' '--no-optional-locks' \
  '--no-advice' '--literal-pathspecs' '--no-literal-pathspecs' '--glob-pathspecs' '--noglob-pathspecs' \
  '--icase-pathspecs' '--git-dir=.git' '--work-tree=.' '--namespace=x' '--config-env=a.b=HOME' \
  '--attr-source=HEAD' '--exec-path=/x' '-C .' '-c a.b=c' '--git-dir .git' '--work-tree .' '--namespace x' \
  '--config-env a.b=HOME' '--attr-source HEAD' '--shallow-file /dev/null' '--super-prefix x/' '--super-prefix=x/' \
  '--exec-path /x'; do
  if commits "$words_form"; then
    says closed - "$TRUTH" 2 "$FLAG" '' "git $words_form commit --allow-empty --no-verify -q -m x"
  else
    ok "skipped, this git runs no commit behind: git $words_form"
  fi
done

# bash splits an unquoted -C value: one that holds the subcommand commit makes
# the later -n of the command skip the hook that refuses; quoted, git finds
# no such directory. A one-word value runs the grep and commits nothing, and
# a git -c behind it moves the hook away.
case "$TRUTH" in
  *[!A-Za-z0-9_./-]*) ok "skipped, the sandbox path has other characters: the ground truth for -C values" ;;
  *)
    split_truth() { # $1 R, $2 command, $3 1 when it commits
      split_before=$(cd "$TRUTH" && git rev-parse HEAD)
      (cd "$TRUTH" && R=$1 bash -c "$2") >/dev/null 2>&1
      split_after=$(cd "$TRUTH" && git rev-parse HEAD)
      if [ "$split_after" != "$split_before" ] && [ "$3" = 1 ] || { [ "$split_after" = "$split_before" ] && [ "$3" = 0 ]; }; then
        ok "bash commits ($3) for R='$1': $2"
      else
        bad "bash commits ($3) for R='$1': $2"
      fi
    }
    split_truth "$TRUTH commit --allow-empty -q -m" 'git -C $R grep -n' 1
    split 'git -C $R grep -n'
    split_truth "$TRUTH commit --allow-empty -q -m" 'git -C "$R" grep -n' 0
    plain 'git -C "$R" grep -n'
    split_truth "$TRUTH" 'git -C $R grep -n x' 0
    split_truth "$TRUTH" 'git -C $R -c core.hooksPath=/dev/null commit --allow-empty -q -m x' 1
    flag - 'git -C $R -c core.hooksPath=/dev/null commit --allow-empty -q -m x'
    split_truth "$TRUTH" 'git -C $R commit --allow-empty -q -m x' 0
    ;;
esac

# A file named like a text command, called by a path, runs what it is given,
# and the echo of the system prints it. A subcommand only run time knows may
# be commit.
HERE=$CASE/here
mkdir "$HERE" || exit 1
cp "$OBIN/runner" "$HERE/echo"
TRUTH_AT=$HERE
for words_shell in sh bash dash zsh; do
  truth "$words_shell" - 'git-ran push --no-verify' './echo git push --no-verify'
  truth "$words_shell" - 'git push --no-verify' '/bin/echo git push --no-verify'
  truth "$words_shell" AGX=commit 'git-ran commit -n' 'runner git "$AGX" -n'
done
# The shell yields git from a pattern that matches the file and, where it
# has brace expansion, from the words in braces.
TRUTH_AT=$OBIN
for words_shell in sh bash dash zsh; do
  truth "$words_shell" - 'git-ran push --no-verify' 'runner ./g?t push --no-verify'
  truth "$words_shell" - 'git-ran push --no-verify' 'runner gi[t] push --no-verify'
  truth "$words_shell" - 'git-ran push --no-verify' "runner g''it push --no-verify"
  truth "$words_shell" - 'git-ran push --no-verify' 'runner gi\t push --no-verify'
done
for words_shell in bash zsh; do
  truth "$words_shell" - 'git-ran push --no-verify' 'runner {git,push} --no-verify'
  truth "$words_shell" - 'tool-ran filegit filepush dest' 'tool file{git,push} dest'
  truth "$words_shell" AGX=push 'git-ran push --no-verify' 'runner {git,"$AGX"} --no-verify'
done
# bash drops an empty word of the braces and expands them where a command
# starts; zsh keeps the empty word and reads a group there.
truth bash - 'git-ran push --no-verify' 'runner {,git} push --no-verify'
truth bash - 'git-ran push --no-verify' '{git,push,--no-verify}'
# A redirection among the words of a command the gate does not know is the
# shell's: the command runs git with the words around it.
TRUTH_AT=$CASE
for words_form in '2>&1' '2>/dev/null' '<<<x' '<&0' '2>|e' '2>>e' '<>e'; do
  for words_shell in bash zsh; do
    truth "$words_shell" - 'git-ran commit -n' "runner git $words_form commit -n"
    truth "$words_shell" - 'git-ran -c core.hooksPath=/x commit' "runner git -c $words_form core.hooksPath=/x commit"
    truth "$words_shell" - 'git-ran push --no-veri' "runner git push $words_form --no-veri"
  done
  flag - "runner git $words_form commit -n"
  flag - "runner git -c $words_form core.hooksPath=/x commit"
  flag - "runner git push $words_form --no-veri"
done
flag - 'runner git &>/dev/null commit -n'
flag - 'runner git push &>/dev/null --no-veri'

printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
