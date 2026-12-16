#!/usr/bin/env sh
# Synthetic hook inputs only: no command below is executed, and every file is
# written here with placeholder text.
# An env example file (a name ending in .example, .sample or .template) that
# the repository tracks is readable through the Read tool and through a shell
# command, and so is text that only names one: a file-name filter after
# `git ls-files`, or a comment handed to a CLI that opens no file. A real env
# file, an example-named symlink to one, and a command that feeds the names to
# a reader stay blocked, and a secret inside an example file is still masked
# in the tool output.
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
GUARD=${AGENT_GUARD_TEST_BINARY:-$ROOT/plugins/agent-guard/bin/agent-guard}
CASE_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-env-example.XXXXXX") || exit 1
CASE_ROOT=$(CDPATH= cd -P -- "$CASE_ROOT" && pwd -P) || exit 1
trap 'rm -rf "$CASE_ROOT"' EXIT HUP INT TERM
export HOME="$CASE_ROOT/home" AGENT_GUARD_LOG_MODE=off AGENT_GUARD_RELEASE_CHECK=off
export AGENT_GUARD_PII_HOOK_MODE=off
export AGENT_GUARD_GITLEAKS_BIN="$ROOT/tests/fixtures/mock-gitleaks"
# A looser setting reaches agent-facing commands only from the personal
# settings file; the shim writes each call's settings under this HOME.
export AG_TEST_CLI="$GUARD" AG_TEST_HOME_ROOT="$CASE_ROOT"
GUARD="$ROOT/tests/helpers/agent-guard-personal"
unset AGENT_GUARD_TRACKED_FILE_EXCEPTION AGENT_GUARD_DENY_READ_MODE AGENT_GUARD_DENY_READ_PATHS \
  AGENT_GUARD_OUTPUT_REDACT AGENT_GUARD_INFRA_FAILURE_MODE GREP_OPTIONS AI_AGENT
REPO=$CASE_ROOT/repo
mkdir -p "$HOME" "$REPO/infra"
TRACKED='.env.example infra/test-ops.env.example infra/app.env.sample infra/svc.env.template'
for f in $TRACKED; do printf 'NAME=placeholder\n' >"$REPO/$f"; done
(
  cd "$REPO" && git init -q . >/dev/null 2>&1 && git add . >/dev/null 2>&1 \
    && git -c user.name=fixture -c user.email=fixture@example.invalid -c commit.gpgsign=false \
      -c core.hooksPath=/dev/null commit -q -m fixture >/dev/null 2>&1
) || { printf 'not ok - could not build the fixture repository\n'; exit 1; }
# Untracked: a real env file, and an example-named symlink that points at it.
printf 'NAME=placeholder\n' >"$REPO/.env"
ln -s "$REPO/.env" "$REPO/infra/link.env.example"
# The same name under the pathspec word itself, and under zsh's reading of its
# parentheses as a glob group, links to the real env file.
mkdir "$REPO/:(literal)infra" "$REPO/:globinfra"
ln -s "$REPO/.env" "$REPO/:(literal)infra/svc.env.template"
ln -s "$REPO/.env" "$REPO/:globinfra/svc.env.template"

failed=0
checked=0
# check EXPECTED HOST LABEL JSON
check() {
  checked=$((checked + 1))
  printf '%s' "$4" | (cd "$REPO" && AGENT_GUARD_HOOK_HOST=$2 "$GUARD" hook-pre-tool) >"$CASE_ROOT/out" 2>"$CASE_ROOT/err"
  status=$?
  if [ "$status" -eq "$1" ]; then
    printf 'ok - [%s] %s\n' "$2" "$3"
  else
    printf 'not ok - [%s] %s: expected %s got %s\n' "$2" "$3" "$1" "$status"
    sed 's/^/#   /' "$CASE_ROOT/err"
    failed=$((failed + 1))
  fi
}
read_json() {
  jq -nc --arg p "$REPO/$1" --arg d "$REPO" \
    '{hook_event_name:"PreToolUse",tool_name:"Read",tool_input:{file_path:$p},cwd:$d}'
}
bash_json() {
  case "$1" in
    codex) jq -nc --arg c "$2" --arg d "$REPO" '{tool_name:"Bash",tool_input:{command:$c,workdir:$d}}' ;;
    *) jq -nc --arg c "$2" --arg d "$REPO" '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c},cwd:$d}' ;;
  esac
}
# The host changes the block message and the output envelope, never the
# decision, and the hook runs inside the repository on both. Codex's event
# shape keeps the first passing and the first blocking command.
codex_kept=
shell() { # EXPECTED LABEL COMMAND
  check "$1" claude "$2" "$(bash_json claude "$3")"
  case "$codex_kept" in *":$1:"*) return ;; esac
  codex_kept="$codex_kept:$1:"
  check "$1" codex "$2" "$(bash_json codex "$3")"
}

for f in $TRACKED; do
  check 0 claude "Read of tracked $f" "$(read_json "$f")"
  shell 0 "cat of tracked $f" "cat $f"
done
check 2 claude "Read of a real env file" "$(read_json .env)"
shell 2 "cat of a real env file" "cat .env"
check 2 claude "Read of an example-named symlink to a real env file" "$(read_json infra/link.env.example)"
shell 2 "cat of an example-named symlink to a real env file" "cat infra/link.env.example"

# Text that names an example file without opening one, with a control that
# still blocks. An option of the Orca CLI is read as written, so the item
# comment shapes block; the same text as a gh comment body is data.
shell 0 "tracked names filtered by an example-name pattern" \
  "git ls-files | grep -iE '\\.env\\.example|\\.env\\.sample|test-ops'"
shell 2 "the same names fed to a reader" \
  "git ls-files | grep -iE '\\.env\\.example|test-ops' | xargs cat"
shell 0 "a gh comment that names an example file" \
  'gh pr comment 135 --body "checked infra/test-ops.env.example against the template"'
shell 0 "a gh comment that quotes a deny entry" \
  "gh pr comment 135 --body \"the entry ('*.env.*') matched the example name\""
shell 2 "an item comment that names an example file" \
  'orca bot item set 135 --comment "checked infra/test-ops.env.example against the template"'
shell 2 "an item comment that quotes a deny entry" \
  "orca bot item set 135 --comment \"the entry ('*.env.*') matched the example name\""
shell 2 "a needs-you item with a question and options" \
  'orca bot item set 135 --status needs-you --comment "the .env.example file is ready" --ask "Copy it to .env.local?" --option "Yes" --option "No"'
shell 2 "an item comment read from a real env file" 'orca bot item set 135 --comment-file .env'
shell 2 "a quoted item comment file that is a real env file" "orca bot item set 135 --comment-file '.env'"
shell 2 "a real env file attached to an item comment" 'orca bot item set 135 --comment "see attachment" --file .env'
shell 2 "an item comment built from a real env file" 'orca bot item set 135 --comment "$(cat .env)"'
shell 2 "a read after the item comment" 'orca bot item set 135 --comment "checked .env.example"; cat .env'
shell 2 "another orca command with a comment option" 'orca worktree create --comment "from .env.local" x'

# A git pathspec with `:(glob)` or `:(literal)` magic and no wildcard names
# one file: its name is judged as the plain name is. A wildcard that can reach
# a protected name outside the template and source-module exemptions blocks
# (`.envexample`, `x.env.local.test.ts`, `.env.test.ts`).
shell 0 "git grep of an example file through glob magic" \
  "git grep -n \"AUTH_MODE\\|SCHEDULER\" -- ':(glob)*.example' ':(glob).env.example'"
shell 0 "git grep of an example file through literal magic" \
  'git grep -n NAME -- ":(literal)infra/app.env.sample"'
shell 0 "git checkout of a tracked example file" 'git checkout origin/main -- .env.example'
shell 0 "git checkout of a tracked example file through glob magic" \
  "git checkout origin/main -- ':(glob).env.example'"
shell 0 "an env source-module test file named in place of the glob" \
  'git ls-files -- "tests/docs*.test.ts" "tests/env.test.ts" "apps/docs/**/*.test.ts"'
shell 2 "a glob that can match a dotenv name ending in example without a separator" \
  "git grep -n \"AUTH_MODE\\|SCHEDULER\" -- ':(glob)*.example' ':(glob).env*example'"
shell 2 "a glob that can match a multi-part env test name" \
  'git ls-files -- "tests/docs*.test.ts" "tests/*env*.test.ts" "apps/docs/**/*.test.ts"'
shell 2 "a real env file through glob magic" "git grep -n NAME -- ':(glob).env'"
shell 2 "git checkout of a real env file through glob magic" "git checkout origin/main -- ':(glob).env'"
shell 2 "git checkout of a real env file" 'git checkout origin/main -- .env'
shell 2 "git show of a real env file" 'git show HEAD:.env'
shell 2 "an example-named symlink to a real env file through glob magic" \
  "git grep -n NAME -- ':(glob)infra/link.env.example'"
shell 2 "a real env file after an example file under glob magic" \
  "git grep -n NAME -- ':(glob).env.example' .env"
shell 2 "top magic resolves from the repository top" "git grep -n NAME -- ':(top).env.example'"
# A string literal of a jq, awk, python or node program whose whole text is an
# example name is judged as the plain name is, as in a filter over the files
# of a pull request, when the program can open no file and run no command. A
# literal that names a real env file or an example-named symlink to one, from
# the event workdir or from the directory the command changes to, still
# blocks, and so does every literal of a program whose quoting the scan cannot
# follow (a comment) or that could open a name cut out of the literal.
shell 0 "a gh api jq filter that selects an example file" \
  "gh api repos/o/r/pulls/1/files --jq '.[] | select(.filename==\".env.example\") | .patch'"
shell 0 "a paginated jq filter over two example files with an interpolation" \
  "gh api repos/o/r/pulls/1/files --paginate --jq '.[] | select(.filename == \".env.example\" or .filename == \"infra/test-ops.env.example\") | \"\\(.filename)\\n\\(.patch)\"'"
shell 0 "a gh pr view jq filter that selects an example file" \
  "gh pr view 1 --json files --jq '.files[] | select(.path==\"infra/test-ops.env.example\")'"
shell 0 "a jq filter over a saved file list" \
  "jq -r '.[] | select(.filename==\"infra/app.env.sample\") | .patch' files.json"
shell 0 "a python filter over a diff that names an example file" \
  "gh pr diff 1 | python3 -c 'import sys; print([l for l in sys.stdin if \".env.example\" in l])'"
shell 0 "an awk comparison with an example name" "git diff --name-only | awk '\$1==\"infra/svc.env.template\"'"
shell 0 "a node program that compares a name with an example name" \
  "git diff --name-only | node -e 'let s=\"\"; process.stdin.on(\"data\", d => s += d).on(\"end\", () => console.log(s.includes(\".env.example\")))'"
shell 2 "a node program that can open a file named in an example literal" \
  "node -e 'console.log(require(\"fs\").readFileSync(\".env.example\".slice(0, 4), \"utf8\"))'"
shell 2 "a python program that can open a name cut out of an example literal" \
  "python3 -c 'print(open(\".env.example\"[:4]).read())'"
shell 2 "a jq filter that imports a module keeps its literals" \
  "jq -n 'import \"lib\" as l; \".env.example\"'"
shell 2 "a jq filter that selects a real env file" \
  "gh api repos/o/r/pulls/1/files --jq '.[] | select(.filename==\".env\") | .patch'"
shell 2 "a jq filter with an example name and a real env file name" \
  "gh api repos/o/r/pulls/1/files --jq '.[] | select(.filename==\".env.example\" or .filename==\".env.local\")'"
shell 2 "a jq literal that names an example-named symlink to a real env file" "jq -n '\"infra/link.env.example\"'"
shell 2 "a jq literal that names such a symlink from the directory the command changes to" \
  "cd ./infra && jq -n '\"link.env.example\"'"
shell 2 "a jq literal of a file under a directory with a key name" "jq -n '\"certs.key/notes.txt\"'"
shell 2 "a jq literal of an example name beside a comment" "jq -n '\".env.example\" # note'"
shell 2 "a python literal of an example name beside a comment" \
  "gh pr diff 1 | python3 -c 'import sys; print(\".env.example\" in sys.stdin.read())  # note'"
# A plain variable given to echo or printf cannot move the directory a
# relative example name resolves from, or link a file there; a substitution,
# a `${...}` form, or an expansion that may be a command or run as code can.
shell 0 "an example file linted before an echo of the status" \
  'bunx biome check apps/control-host/src/api/keys.ts tests/architecture.baseline.ts changelog.d .env.example; echo exit=$?'
shell 0 "an example file read before a printf of a variable" 'npx eslint .env.example; printf "%s\n" "$HOME"'
shell 0 "an echo of variables before an example file is read" 'echo "$PWD" $HOME | cat; cat .env.example'
shell 2 "an example file after an echo of a command substitution" 'echo "$(ln -sf $T .env.example)"; cat .env.example'
shell 2 "an example file after an echo of a backquoted command" 'echo `ln -sf $T .env.example`; cat .env.example'
shell 2 "an example file after an echo of a prompt expansion" 'echo "${X@P}"; cat .env.example'
shell 0 "an example file under a static cd before an echo of the status" 'cd ./infra && cat app.env.sample; echo exit=$?'
shell 2 "an example file after an expansion in command position" '$X sub; cat .env.example'
shell 2 "an example file after eval of a variable" 'eval "$X"; cat .env.example'
shell 2 "an example file after an expansion on a later line" 'echo $X
$Y sub; cat .env.example'
shell 2 "an example file after an expansion behind a background job" 'echo $X & $Y sub; cat .env.example'
shell 2 "a real env file beside an example file after an echo" 'echo exit=$?; cat .env.example .env'
shell 2 "an example-named symlink to a real env file before an echo" 'cat infra/link.env.example; echo exit=$?'
shell 2 "a pathspec word that names a symlink to a real env file" "cat ':(literal)infra/svc.env.template'"
shell 2 "a pathspec word whose zsh glob group names a symlink to a real env file" \
  "git grep -n NAME -- ':(glob)infra/svc.env.template'"

# A secret inside an example file is still masked in the Read output.
S=AGENT_GUARD_TEST
S="${S}_SECRET"
post=$(jq -nc --arg p "$REPO/infra/test-ops.env.example" --arg d "$REPO" --arg c "API_TOKEN=$S" \
  '{hook_event_name:"PostToolUse",tool_name:"Read",tool_input:{file_path:$p},cwd:$d,
    tool_response:{type:"text",file:{filePath:$p,content:$c,numLines:1,startLine:1,totalLines:1}}}')
checked=$((checked + 1))
printf '%s' "$post" | (cd "$REPO" && AGENT_GUARD_HOOK_HOST=claude "$GUARD" hook-post-tool) >"$CASE_ROOT/out" 2>"$CASE_ROOT/err"
status=$?
if [ "$status" -eq 0 ] && [ -s "$CASE_ROOT/out" ] && ! grep -Fq -- "$S" "$CASE_ROOT/out" "$CASE_ROOT/err"; then
  printf 'ok - [claude] Read output of an example file has its secret masked\n'
else
  printf 'not ok - [claude] Read output of an example file has its secret masked (status %s)\n' "$status"
  failed=$((failed + 1))
fi

printf '%s env example checks, %s failed\n' "$checked" "$failed"
[ "$failed" -eq 0 ]
