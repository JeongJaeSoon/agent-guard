#!/bin/sh
# The Bash protected-path scan compiles one regex per deny-list entry. The
# combined regex file that skips that work may only ever rule a command out; it
# must never change a verdict. Every status below is compared with a run that
# has no cache at all, and the blocked shapes are asserted outright. A cache
# the scan cannot trust (a line matching everything, a directory in its place,
# a stale name) costs time, not protection.
#
# The no-cache reference is a copy of the plugin built here whose
# deny_path_cache_rules_out always declines, so every pass runs the per-entry
# loop. The shipped CLI has no switch for that: with logging on the combined
# file lives in the state directory, and with logging off (#477) in the run
# directory of one invocation.
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
GUARD=${AGENT_GUARD_TEST_BINARY:-$ROOT/plugins/agent-guard/bin/agent-guard}
CASE=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-deny-cache.XXXXXX") || exit 1
CASE=$(CDPATH= cd -- "$CASE" && pwd -P)
trap 'rm -rf "$CASE"' 0 HUP INT TERM
mkdir -p "$CASE/home" "$CASE/w"
export HOME="$CASE/home" XDG_STATE_HOME="$CASE/state"
export AGENT_GUARD_RELEASE_CHECK=off AGENT_GUARD_PII_HOOK_MODE=off
export AGENT_GUARD_WARNING_DIR="$CASE/warnings"
export AGENT_GUARD_GITLEAKS_BIN="$ROOT/tests/fixtures/mock-gitleaks"
unset AI_AGENT AGENT_GUARD_DENY_READ_PATHS
# A looser setting reaches agent-facing commands only from the personal
# settings file; the shim writes each call's settings under this HOME.
export AG_TEST_CLI="$GUARD" AG_TEST_HOME_ROOT="$CASE"
GUARD="$ROOT/tests/helpers/agent-guard-personal"
STATE="$XDG_STATE_HOME/agent-guard"
pass=0 fail=0
ok() { pass=$((pass + 1)); printf 'ok - %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf 'not ok - %s\n' "$*"; }
check() { label=$1; shift; if "$@"; then ok "$label"; else bad "$label"; fi; }

# The reference plugin: identical except that the combined file is never used.
# The scan is in the code module beside the CLI, which the copy keeps.
cp -R "$ROOT/plugins/agent-guard" "$CASE/ref" || exit 1
awk '
  $0 == "deny_path_cache_rules_out() {" { print; print "  return 1"; skipping = 1; patched++; next }
  skipping && $0 == "}" { skipping = 0 }
  skipping { next }
  { print }
  END { if (patched != 1 || skipping) exit 1 }
' "$(dirname -- "$AG_TEST_CLI")/lib/bash-paths.sh" >"$CASE/ref/bin/lib/bash-paths.sh" || { echo 'not ok - cannot build the reference CLI'; exit 1; }
REF="$CASE/ref/bin/agent-guard"

# $1 command; LOG (log mode), BIN (CLI) and HOST are the only differences
# between two runs.
LOG=on BIN=$AG_TEST_CLI HOST=claude
status_of() {
  jq -nc --arg c "$1" --arg d "$CASE/w" --arg s "deny-cache-$$" \
    '{tool_name:"Bash",tool_input:{command:$c},cwd:$d,session_id:$s}' \
    | AGENT_GUARD_LOG_MODE=$LOG AGENT_GUARD_HOOK_HOST=$HOST "$GUARD" --run "$BIN" hook-pre-tool \
      >/dev/null 2>"$CASE/err${ERR_TAG:-}"
  echo $?
}
# Every status of a command list, one per line.
statuses() { while IFS= read -r c; do status_of "$c"; done <"$1"; }
cache_files() { ls "$STATE" 2>/dev/null | grep -c '^deny-path-regex-'; }

CASES="$CASE/cases"
cat >"$CASES" <<'EOF'
ls -la
echo hello world
git status
cat README.md
cat .env
cat ./.env.production
cat .e?v
cat .en[v]
cat "$HOME/.ssh/id_rsa"
cat ~/.aws/credentials
cat '.env'
cat $'\x2eenv'
cat .e""nv
ls -la && cat server.pem
grep -r token .
echo .environment-notes
EOF

LOG=off BIN=$REF
expected=$(statuses "$CASES")
LOG=on BIN=$AG_TEST_CLI
rm -rf "$STATE"
cold=$(statuses "$CASES")
warm=$(statuses "$CASES")
check 'a cold cache gives the verdicts of a run without one' test "$cold" = "$expected"
check 'a warm cache gives the verdicts of a run without one' test "$warm" = "$expected"
check 'both modes are cached' test "$(cache_files)" -eq 2
LOG=off
rm -rf "$STATE"
check 'a run-directory cache gives the verdicts of a run without one' \
  test "$(statuses "$CASES")" = "$expected"
HOST=codex
check 'the same holds for Codex' test "$(statuses "$CASES")" = "$expected"
LOG=off BIN=$REF
check 'the Codex reference agrees with the Claude one' test "$(statuses "$CASES")" = "$expected"
LOG=on BIN=$AG_TEST_CLI HOST=claude
check 'the plain listing passes' test "$(status_of 'ls -la')" = 0
check 'a protected file is still blocked with a warm cache' test "$(status_of 'cat ./.env')" = 2
check 'a wildcard spelling is still blocked with a warm cache' test "$(status_of 'cat .e?v')" = 2
check 'a quote-split spelling is still blocked with a warm cache' test "$(status_of 'cat .e""nv')" = 2

f=$(ls "$STATE" | grep '^deny-path-regex-literal-' | head -n 1)
case "$(uname -s)" in
  Darwin) fmode=$(stat -f '%Lp' "$STATE/$f") ;;
  *) fmode=$(stat -c '%a' "$STATE/$f") ;;
esac
check 'the cache file mode is 600' test "$fmode" = 600

# The point of the cache: a warm scan compiles no regex. Counted from a shell
# trace of one hook process.
compiles() {
  jq -nc --arg c "$1" --arg d "$CASE/w" --arg s "deny-cache-$$" \
    '{tool_name:"Bash",tool_input:{command:$c},cwd:$d,session_id:$s}' \
    | AGENT_GUARD_LOG_MODE=on AGENT_GUARD_HOOK_HOST=claude "$GUARD" --run sh -x "$AG_TEST_CLI" hook-pre-tool 2>&1 >/dev/null \
    | grep -c '^+* deny_path_regex_fragment '
}
check 'a warm scan of a plain command compiles no entry regex' test "$(compiles 'ls -la')" -eq 0
check 'a warm scan of a protected file still compiles the entry for its verdict' \
  test "$(compiles 'cat ./.env')" -gt 0

LOG=off
rm -rf "$STATE"
status_of 'ls -la' >/dev/null
check 'logging off writes no cache' test "$(cache_files)" -eq 0
LOG=on

# The regexes depend on the locale, so each locale gets its own file. A glob
# keeps the shell-expanded pass in shell-expanded mode.
rm -rf "$STATE"
LC_ALL=C status_of 'ls *.txt' >/dev/null
check 'the C locale caches both modes' test "$(cache_files)" -eq 2
LC_ALL=en_US.UTF-8 status_of 'ls *.txt' >/dev/null
check 'another locale does not reuse the C locale files' test "$(cache_files)" -eq 4

# A write that fails part way must not publish the regexes written so far: the
# file would lack an entry and rule that entry's commands out. The store
# function runs alone with a printf that fails on the second regex.
rm -rf "$STATE"
sh "$ROOT/tests/helpers/extract-functions.sh" "$AG_TEST_CLI" "$CASE" deny_path_cache_store deny_path_cache_complete \
  producer_signal_seen
printf 'alpha\nbeta\n# end\n' >"$CASE/partial-list"
mkdir -p "$CASE/store"
partial_status=$(
  . "$CASE/deny_path_cache_store.sh"
  . "$CASE/deny_path_cache_complete.sh"
  . "$CASE/producer_signal_seen.sh"
  PRODUCER_SIGNAL_FILE= PRODUCER_SIGNAL_STUCK=
  DENY_READ_PATHS="$CASE/partial-list" AG_STATE_DIR="$CASE/store"
  dpc_file="$CASE/store/published"
  deny_path_command_regex_set() { dcr_regex=$1; }
  printf() { [ "${2-}" != beta ] || return 1; command printf "$@"; }
  deny_path_cache_store literal
  echo $?
)
check 'a cache write that fails part way is refused' test "$partial_status" = 1
check 'a cache write that fails part way publishes no file' \
  test "$(ls "$CASE/store" | wc -l | tr -d ' ')" = 0
# The same when one entry's regex cannot be produced.
gen_status=$(
  . "$CASE/deny_path_cache_store.sh"
  . "$CASE/deny_path_cache_complete.sh"
  . "$CASE/producer_signal_seen.sh"
  PRODUCER_SIGNAL_FILE= PRODUCER_SIGNAL_STUCK=
  DENY_READ_PATHS="$CASE/partial-list" AG_STATE_DIR="$CASE/store"
  dpc_file="$CASE/store/published"
  deny_path_command_regex_set() { [ "$1" != beta ] || return 1; dcr_regex=$1; }
  deny_path_cache_store literal
  echo $?
)
check 'a failed regex for one entry is refused' test "$gen_status" = 1
check 'a failed regex for one entry publishes no file' \
  test "$(ls "$CASE/store" | wc -l | tr -d ' ')" = 0
# A read error ends the loop like end of file; the entry count catches it. The
# first line starts with a space, so the loop treats it as an entry, not a
# comment, and the count has to agree.
printf ' # padding\nsecretfile.txt\n' >"$CASE/padded-list"
read_status=$(
  . "$CASE/deny_path_cache_store.sh"
  . "$CASE/deny_path_cache_complete.sh"
  DENY_READ_PATHS="$CASE/padded-list" AG_STATE_DIR="$CASE/store"
  dpc_file="$CASE/store/published"
  deny_path_command_regex_set() { dcr_regex=$1; }
  reads=0
  read() { reads=$((reads + 1)); [ "$reads" -le 1 ] || { dpc_entry=; return 1; }; command read "$@"; }
  deny_path_cache_store literal
  echo $?
)
check 'a list read that stops early is refused' test "$read_status" = 1
check 'a list read that stops early publishes no file' \
  test "$(ls "$CASE/store" | wc -l | tr -d ' ')" = 0
# Control: the same stubs without the fault publish.
ok_status=$(
  . "$CASE/deny_path_cache_store.sh"
  . "$CASE/deny_path_cache_complete.sh"
  . "$CASE/producer_signal_seen.sh"
  PRODUCER_SIGNAL_FILE= PRODUCER_SIGNAL_STUCK=
  DENY_READ_PATHS="$CASE/partial-list" AG_STATE_DIR="$CASE/store"
  dpc_file="$CASE/store/published"
  deny_path_command_regex_set() { dcr_regex=$1; }
  deny_path_cache_store literal
  echo $?
)
check 'a complete list is published' test "$ok_status:$(wc -l <"$CASE/store/published" | tr -d ' ')" = 0:2
rm -f "$CASE/store/published"

# A tampered line that matches every command only sends the scan down the
# per-entry loop, which gives its own verdict.
status_of 'ls -la' >/dev/null
f=$(ls "$STATE" | grep '^deny-path-regex-literal-' | head -n 1)
check 'the state directory holds the literal cache file' test -n "$f"
printf '.\n' >"$STATE/$f"
check 'a match-all cache line falls back to the per-entry verdict' test "$(status_of 'ls -la')" = 0
check 'a match-all cache line still blocks a protected file' test "$(status_of 'cat ./.env')" = 2

# A directory where the cache file belongs is never followed or replaced.
status_of 'ls -la' >/dev/null
f=$(ls "$STATE" | grep '^deny-path-regex-literal-' | head -n 1)
check 'the cache file exists before it is replaced' test -n "$f"
rm -f "$STATE/$f"
mkdir "$STATE/$f"
check 'a directory in place of the cache still passes a plain command' test "$(status_of 'ls -la')" = 0
check 'a directory in place of the cache still blocks a protected file' test "$(status_of 'cat ./.env')" = 2
rm -rf "$STATE/$f"

# An edited deny list is a new cache name; the old file is removed.
printf 'secretfile.txt\n' >"$CASE/deny1.txt"
export AGENT_GUARD_DENY_READ_PATHS="$CASE/deny1.txt"
rm -rf "$STATE"
check 'a custom list blocks its entry' test "$(status_of 'cat secretfile.txt')" = 2
check 'a custom list leaves other names alone' test "$(status_of 'cat other.key')" = 0
first=$(ls "$STATE" | grep '^deny-path-regex-literal-')
printf 'secretfile.txt\nother.key\n' >"$CASE/deny1.txt"
check 'an edited list blocks its new entry' test "$(status_of 'cat other.key')" = 2
check 'the edit got its own cache file' \
  test "$(ls "$STATE" | grep -c '^deny-path-regex-literal-')" -eq 2 \
  -a "$(ls "$STATE" | grep -c "^$first\$")" -eq 1
# Past six files for one mode, the next write keeps only its own.
n=0
while [ "$n" -lt 7 ]; do
  : >"$STATE/deny-path-regex-literal-old-$n"
  n=$((n + 1))
done
printf 'secretfile.txt\nother.key\nthird.key\n' >"$CASE/deny1.txt"
check 'a third list version is still enforced' test "$(status_of 'cat third.key')" = 2
check 'a pile of old cache files is pruned to the current one' \
  test "$(ls "$STATE" | grep -c '^deny-path-regex-literal-')" -eq 1

# An entry that is not a valid regex fails closed, cold and warm.
printf 'a\\\n' >"$CASE/deny2.txt"
export AGENT_GUARD_DENY_READ_PATHS="$CASE/deny2.txt"
rm -rf "$STATE"
LOG=off BIN=$REF
bare=$(status_of 'ls -la')
LOG=on BIN=$AG_TEST_CLI
check 'the broken entry is refused without a cache' test "$bare" = 2
check 'a broken entry gives the same verdict cold as without a cache' test "$(status_of 'ls -la')" = "$bare"
check 'a broken entry gives the same verdict warm as without a cache' test "$(status_of 'ls -la')" = "$bare"
LOG=off
check 'a broken entry gives the same verdict with a run-directory cache' test "$(status_of 'ls -la')" = "$bare"
LOG=on
unset AGENT_GUARD_DENY_READ_PATHS

# --- The cache name follows the deny list, the CLI and the scan module -------
# A copy of the plugin, so that the CLI and its module can be edited. Each of
# the three files is changed in content (size and mtime) and then in mtime
# alone; each change builds new cache files, and a second run with nothing
# changed builds none.
cp -R "$ROOT/plugins/agent-guard" "$CASE/keyed" || exit 1
KEYED="$CASE/keyed/bin/agent-guard"
printf 'secretfile.txt\n' >"$CASE/deny3.txt"
export AGENT_GUARD_DENY_READ_PATHS="$CASE/deny3.txt"
# How many cache files one hook run of the copy builds for command BUILD_CMD.
BUILD_CMD='ls -la'
builds() {
  jq -nc --arg d "$CASE/w" --arg s "deny-cache-$$" \
    --arg c "$BUILD_CMD" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d,session_id:$s}' \
    | AGENT_GUARD_LOG_MODE=on AGENT_GUARD_HOOK_HOST=claude "$GUARD" --run sh -x "$KEYED" hook-pre-tool \
      >/dev/null 2>"$CASE/trace"
  grep -c '^+* deny_path_cache_store ' "$CASE/trace"
}
# A comment as the second line, written in place so the inode stays.
add_comment() {
  { sed -n 1p "$1" && echo '# changed' && sed 1d "$1"; } >"$CASE/edited" && cat "$CASE/edited" >"$1"
}
rm -rf "$STATE"
check 'a cold run of the copy builds the cache' test "$(builds)" -gt 0
check 'a second run of the copy builds nothing' test "$(builds)" -eq 0
when=0
for target in "$CASE/deny3.txt" "$KEYED" "$CASE/keyed/bin/lib/bash-paths.sh"; do
  name=${target#"$CASE/"}
  add_comment "$target" || exit 1
  check "editing $name builds new cache files" test "$(builds)" -gt 0
  check "after editing $name a second run builds nothing" test "$(builds)" -eq 0
  when=$((when + 1))
  touch -m -t "20200101010$when" "$target" || exit 1
  check "a new mtime on $name builds new cache files" test "$(builds)" -gt 0
  check "after a new mtime on $name a second run builds nothing" test "$(builds)" -eq 0
done
check 'the edited copy still blocks its entry' test "$(BIN=$KEYED status_of 'cat secretfile.txt')" = 2
# Same-size updates that write new content the ordinary way, each with a new
# mtime: copied over in place (cp), saved through a new file (an editor), and
# restored by git checkout. Each misses the cache and blocks by the new list.
# (A same-size rewrite that also puts back the old mtime is not noticed; it
# needs write access to the list, which can drop an entry anyway.)
mkdir -p "$CASE/same" && git -C "$CASE/same" init -q || exit 1
printf 'secretfileA.txt\n' >"$CASE/same/deny.txt"
git -C "$CASE/same" add deny.txt && git -C "$CASE/same" -c user.email=t@t -c user.name=t commit -qm a || exit 1
export AGENT_GUARD_DENY_READ_PATHS="$CASE/same/deny.txt"
builds >/dev/null
same_update() {
  case $1 in
    cp) printf 'secretfileB.txt\n' >"$CASE/same-new" && cp "$CASE/same-new" "$CASE/same/deny.txt" && echo B ;;
    editor) printf 'secretfileC.txt\n' >"$CASE/same/deny.txt.swp" && mv -f "$CASE/same/deny.txt.swp" "$CASE/same/deny.txt" && echo C ;;
    git) git -C "$CASE/same" checkout -q -- deny.txt && echo A ;;
  esac
}
for way in cp editor git; do
  size=$(wc -c <"$CASE/same/deny.txt")
  entry=$(same_update "$way") || exit 1
  check "a same-size update by $way keeps the size" test "$(wc -c <"$CASE/same/deny.txt")" -eq "$size"
  check "a same-size update by $way builds new cache files" test "$(builds)" -gt 0
  check "after a same-size update by $way the new entry blocks" test "$(BIN=$KEYED status_of "cat secretfile$entry.txt")" = 2
done
export AGENT_GUARD_DENY_READ_PATHS="$CASE/deny3.txt"
# --- The locale in the cache name ---------------------------------------------
# The name carries only the locale that classifies characters: LC_ALL, else
# LC_CTYPE, else LANG. A command with a glob character that names no entry
# runs both modes.
BUILD_CMD='cat note*.txt'
mode_files() { ls "$STATE" 2>/dev/null | grep -c "^deny-path-regex-$1-"; }
# Every locale variable set to a long value: both files are built, and each
# name leaves room for the suffix of the temporary file it is written through.
rm -rf "$STATE"
(export LC_ALL=en_US.UTF-8 LC_CTYPE=en_US.UTF-8 LANG=en_US.UTF-8; builds >/dev/null)
check 'with long locale names the literal file is built' test "$(mode_files literal)" -eq 1
check 'with long locale names the shell-expanded file is built' test "$(mode_files shell-expanded)" -eq 1
longest=$(ls "$STATE" | grep '^deny-path-regex-' | awk '{ if (length($0) > n) n = length($0) } END { print n + 0 }')
check "with long locale names a cache name and its 7-byte temporary suffix fit a file name (got $longest)" \
  test "$longest" -gt 0 -a "$((longest + 7))" -le 255
# Another LANG or LC_COLLATE under the same LC_CTYPE shares the files, with the
# verdict of the run without a cache; an LC_ALL that names the same locale
# shares them too, and another LC_ALL builds its own.
rm -rf "$STATE"
check 'LC_CTYPE with LANG=C builds the cache' \
  test "$(unset LC_ALL; export LC_CTYPE=en_US.UTF-8 LANG=C; builds)" -gt 0
check 'another LANG and LC_COLLATE under the same LC_CTYPE build nothing' \
  test "$(unset LC_ALL; export LC_CTYPE=en_US.UTF-8 LANG=en_US.UTF-8 LC_COLLATE=en_US.UTF-8; builds)" -eq 0
for c in 'cat secretfile.txt' 'cat secret*.txt' 'cat note*.txt'; do
  a=$(unset LC_ALL; export LC_CTYPE=en_US.UTF-8 LANG=C; BIN=$KEYED status_of "$c")
  b=$(unset LC_ALL; export LC_CTYPE=en_US.UTF-8 LANG=en_US.UTF-8 LC_COLLATE=en_US.UTF-8; BIN=$KEYED status_of "$c")
  r=$(unset LC_ALL; export LC_CTYPE=en_US.UTF-8 LANG=C; BIN=$REF status_of "$c")
  check "LANG does not change the verdict through the shared cache on: $c ($a, $b, no cache $r)" \
    test "$a" = "$b" -a "$a" = "$r"
done
check 'an LC_ALL that names the same locale builds nothing' \
  test "$(export LC_ALL=en_US.UTF-8 LC_CTYPE=C LANG=C; builds)" -eq 0
check 'another LC_ALL builds its own cache' \
  test "$(export LC_ALL=C LC_CTYPE=en_US.UTF-8 LANG=C; builds)" -gt 0
# Leaving LC_COLLATE out of the name holds only while the regexes do not
# depend on collation. The bundled list is built under one LC_CTYPE, once with
# LANG=C and once with LANG and LC_COLLATE at en_US.UTF-8, in two state
# directories, and the files must be the same. No regex may hold a range but
# 0-9, whose members are the ten digits in every locale.
collation_fix='the regexes now depend on collation: put LC_COLLATE into the cache name in deny_path_cache_file'
(unset LC_ALL AGENT_GUARD_DENY_READ_PATHS; export LC_CTYPE=en_US.UTF-8 LANG=C XDG_STATE_HOME="$CASE/coll-a"; builds >/dev/null)
(unset LC_ALL AGENT_GUARD_DENY_READ_PATHS; export LC_CTYPE=en_US.UTF-8 LANG=en_US.UTF-8 LC_COLLATE=en_US.UTF-8 XDG_STATE_HOME="$CASE/coll-b"; builds >/dev/null)
built=0 same=yes
for f in "$CASE/coll-a/agent-guard/deny-path-regex-"*; do
  [ -f "$f" ] || continue
  built=$((built + 1))
  cmp -s "$f" "$CASE/coll-b/agent-guard/$(basename "$f")" || same=no
done
check "the bundled list builds both regex files (got $built)" test "$built" -eq 2
check "LANG and LC_COLLATE leave the regexes unchanged; otherwise $collation_fix" test "$same" = yes
ranges=$(cat "$CASE/coll-a/agent-guard/deny-path-regex-"* 2>/dev/null | LC_ALL=C awk '
  {
    s = $0; n = length(s); i = 1
    while (i <= n) {
      c = substr(s, i, 1)
      if (c == "\\") { i += 2; continue }
      if (c != "[") { i++; continue }
      j = i + 1
      if (substr(s, j, 1) == "^") j++
      first = j
      if (substr(s, j, 1) == "]") j++
      while (j <= n && substr(s, j, 1) != "]") {
        if (substr(s, j, 2) == "[:" || substr(s, j, 2) == "[." || substr(s, j, 2) == "[=") {
          e = index(substr(s, j + 2), substr(s, j + 1, 1) "]"); j = (e ? j + e + 3 : n + 1); continue
        }
        if (substr(s, j, 1) == "-" && j > first && substr(s, j + 1, 1) != "]" && substr(s, j - 1, 3) != "0-9") seen[substr(s, j - 1, 3)] = 1
        j++
      }
      i = j + 1
    }
  }
  END { for (r in seen) printf "%s ", r }')
check "the regexes hold no range but 0-9 (found: $ranges); otherwise $collation_fix" test -z "$ranges"
unset AGENT_GUARD_DENY_READ_PATHS

# --- #477: logging off, the combined file in the run directory ---------------
# Every Bash command of the deny-path fixtures gets the verdict of the
# per-entry loop.
CORPUS="$CASE/corpus"
{
  for fixture in ambiguous-bash-protected-path bash-jq-field-names bash-star-stand-in; do
    jq -r '.. | objects | select(has("command")) | .command | select(test("\n") | not)' \
      "$ROOT/tests/fixtures/$fixture.json" || exit 1
  done
  cat "$CASES"
} >"$CORPUS"
check 'the fixture corpus is not empty' test "$(wc -l <"$CORPUS" | tr -d ' ')" -gt 100
# With logging off neither CLI keeps state between runs, so the reference runs
# beside the shipped CLI, with its own stderr file and warning directory.
LOG=off
(
  BIN=$REF ERR_TAG=-ref AGENT_GUARD_WARNING_DIR="$CASE/warnings-ref"
  statuses "$CORPUS" >"$CASE/corpus-expected"
) &
corpus_ref=$!
BIN=$AG_TEST_CLI
corpus_got=$(statuses "$CORPUS")
wait "$corpus_ref" || : >"$CASE/corpus-expected"
corpus_expected=$(cat "$CASE/corpus-expected")
LOG=on
check 'the run-directory cache gives the per-entry verdict for every fixture command' \
  test "$corpus_got" = "$corpus_expected"
check 'the fixture corpus has both verdicts' \
  sh -c 'printf "%s\n" "$1" | grep -qx 0 && printf "%s\n" "$1" | grep -qx 2' _ "$corpus_expected"

# The point: a quoted command with a glob reads both modes twice, but each mode is built
# once and no pass compiles entries one by one. (The build's own trace goes to
# /dev/null with its stderr, so it is counted by its calls; the grep count is
# pinned in hook-spawn-reduction.sh.) $1 CLI, $2 command ->
# "<per-entry compiles> <builds>".
trace_off() {
  jq -nc --arg c "$2" --arg d "$CASE/w" --arg s "deny-cache-$$" \
    '{tool_name:"Bash",tool_input:{command:$c},cwd:$d,session_id:$s}' \
    | AGENT_GUARD_LOG_MODE=off AGENT_GUARD_HOOK_HOST=claude "$GUARD" --run sh -x "$1" hook-pre-tool \
      >/dev/null 2>"$CASE/trace"
  printf '%s %s\n' "$(grep -c '^+* deny_path_regex_fragment ' "$CASE/trace")" \
    "$(grep -c '^+* deny_path_cache_store ' "$CASE/trace")"
}
entries=$(grep -Evc '^(#|$)' "$ROOT/plugins/agent-guard/config/deny-read-paths.txt")
got=$(trace_off "$REF" "printf 'build passed' *.log")
check "without a cache a quoted command compiles every entry in four passes (got $got)" \
  test "$got" = "$((4 * entries)) 0"
got=$(trace_off "$AG_TEST_CLI" "printf 'build passed' *.log")
check "with logging off a quoted command builds each mode once and compiles nothing per pass (got $got)" \
  test "$got" = "0 2"

# The file goes away with the run directory, verdict or not.
mkdir "$CASE/tmp"
for c in 'ls -la' 'cat ./.env'; do
  jq -nc --arg c "$c" '{tool_name:"Bash",tool_input:{command:$c}}' \
    | TMPDIR="$CASE/tmp" AGENT_GUARD_LOG_MODE=off AGENT_GUARD_HOOK_HOST=claude "$GUARD" hook-pre-tool \
      >/dev/null 2>&1
done
check 'the hook leaves nothing in its temp directory' test -z "$(ls -A "$CASE/tmp")"

# Function level: a run directory the cache cannot trust leaves the per-entry
# loop in charge (deny_path_cache_rules_out returns 1) and writes nothing.
sh "$ROOT/tests/helpers/extract-functions.sh" "$AG_TEST_CLI" "$CASE" \
  deny_path_cache_file deny_path_cache_rules_out producer_signal_mark text_pipe || exit 1
printf 'alpha\nbeta\n' >"$CASE/two-list"
mkdir "$CASE/real-run"
ln -s "$CASE/real-run" "$CASE/link-run"
: >"$CASE/file-run"
mkdir "$CASE/locked-run"
chmod 500 "$CASE/locked-run"
# $1 run directory, $2 command -> status of deny_path_cache_rules_out, then
# whether the cache is still enabled for later passes.
rules_out() {
  (
    . "$CASE/deny_path_cache_file.sh"
    . "$CASE/deny_path_cache_rules_out.sh"
    . "$CASE/deny_path_cache_store.sh"
    . "$CASE/deny_path_cache_complete.sh"
    . "$CASE/producer_signal_seen.sh"
    . "$CASE/producer_signal_mark.sh"
    . "$CASE/text_pipe.sh"
    PRODUCER_SIGNAL_FILE= PRODUCER_SIGNAL_STUCK= GREP_TEXT_FILE=
    AG_STATE_DIR= DENY_READ_PATHS="$CASE/two-list" AGENT_GUARD_RUNDIR=$1
    DENY_PATH_RUNDIR_CACHE=on
    deny_path_command_regex_set() { [ -z "${FAIL_ENTRY:-}" ] || [ "$1" != "$FAIL_ENTRY" ] || return 1; dcr_regex=$1; }
    deny_path_cache_rules_out "$2" literal
    echo "$?:$DENY_PATH_RUNDIR_CACHE"
  )
}
check 'a usable run directory rules a clean command out' test "$(rules_out "$CASE/real-run" gamma)" = 0:on
check 'the run-directory file holds one regex per entry' \
  test "$(cat "$CASE/real-run/deny-path-regex-literal" 2>/dev/null)" = "$(printf 'alpha\nbeta')"
check 'a matching command is not ruled out' test "$(rules_out "$CASE/real-run" 'cat beta')" = 1:on
printf '.\n' >"$CASE/real-run/deny-path-regex-literal"
check 'a match-all line in the run-directory file is not trusted' test "$(rules_out "$CASE/real-run" gamma)" = 1:on
rm -f "$CASE/real-run/deny-path-regex-literal"
mkdir "$CASE/real-run/deny-path-regex-literal"
check 'a directory in place of the run-directory file is not followed' test "$(rules_out "$CASE/real-run" gamma)" = 1:on
rmdir "$CASE/real-run/deny-path-regex-literal"
check 'a symlinked run directory is not used' test "$(rules_out "$CASE/link-run" gamma)" = 1:on
check 'a run directory that is a file is not used' test "$(rules_out "$CASE/file-run" gamma)" = 1:on
check 'a missing run directory is not used' test "$(rules_out "$CASE/no-such-run" gamma)" = 1:on
check 'an empty run directory name is not used' test "$(rules_out '' gamma)" = 1:on
check 'the refused run directories hold no cache file' \
  test -z "$(ls -A "$CASE/real-run")" -a ! -e "$CASE/no-such-run"
if [ "$(id -u)" -ne 0 ]; then
  check 'an unwritable run directory is not used' test "$(rules_out "$CASE/locked-run" gamma)" = 1:on
else
  ok 'an unwritable run directory is not used # SKIP root ignores directory modes'
fi
check 'an unwritable run directory holds no cache file' test -z "$(ls -A "$CASE/locked-run")"
chmod 700 "$CASE/locked-run"
got=$(FAIL_ENTRY=beta rules_out "$CASE/real-run" gamma)
check 'an incomplete build is refused and turns the run-directory cache off' test "$got" = 1:off
check 'an incomplete build publishes no file' test -z "$(ls -A "$CASE/real-run")"

printf '1..%s\n' "$((pass + fail))"
printf '# pass %s fail %s\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
