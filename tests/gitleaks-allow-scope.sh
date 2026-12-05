#!/bin/sh
# Where gitleaks' inline allow comment applies.
#
# Hook input (shell command text, the content Write, Edit, MultiEdit,
# NotebookEdit and apply_patch propose, MCP, network and delegation input,
# prompts, tool output, a file a tool wrote, exec output) is text the agent
# chose, so its scans pass --ignore-gitleaks-allow and the comment lifts
# nothing there. Scans of the repository's own content (scan-staged,
# scan-working-tree, scan-path, the commit check) keep honoring it, as they
# keep the repository's .gitleaksignore.
#
# Two parts: a stand-in gitleaks that honors the comment as gitleaks does
# unless that flag is given, so every path runs without the official release;
# and the official gitleaks, with spellings and places of the comment:
#
#   AGENT_GUARD_TEST_REAL_GITLEAKS=/abs/gitleaks sh tests/gitleaks-allow-scope.sh
#
# Unset, the gitleaks on PATH is used; set but empty, that part is skipped.
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
GUARD=${AGENT_GUARD_TEST_BINARY:-$ROOT/plugins/agent-guard/bin/agent-guard}
CFG="${GUARD%/bin/agent-guard}/config/gitleaks.toml"
REAL=${AGENT_GUARD_TEST_REAL_GITLEAKS-$(command -v gitleaks 2>/dev/null || :)}
# A stand-in on PATH is not the official release.
case "$([ -n "$REAL" ] && "$REAL" version 2>/dev/null)" in ''|*[!0-9.]*) REAL= ;; esac
pass=0 fail=0
ok() { pass=$((pass + 1)); printf 'ok - %s\n' "$*"; }
bad() { fail=$((fail + 1)); printf 'not ok - %s\n' "$*"; }
# expect LABEL 'CONDITION': CONDITION is shell text, evaluated whole.
expect() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

CASE=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-allow-scope.XXXXXX") || exit 1
CASE=$(CDPATH= cd -- "$CASE" && pwd -P)
trap 'rm -rf "$CASE"' 0
trap 'exit 1' HUP INT TERM
mkdir -p "$CASE/stand" "$CASE/none" "$CASE/home" "$CASE/xs" "$CASE/bin" "$CASE/lib"
STATE="$CASE/xs/agent-guard"
ORIGINAL_PATH=$PATH
export HOME="$CASE/home" XDG_STATE_HOME="$CASE/xs"
export AGENT_GUARD_GITLEAKS_BIN_DIR="$CASE/none" AGENT_GUARD_RELEASE_CHECK=off
export AGENT_GUARD_PII_HOOK_MODE=off AGENT_GUARD_PROMPT_GUARD_MODE=block
export AGENT_GUARD_WARNING_DIR="$CASE/warnings" AGENT_GUARD_CODEX_TRUST_CHECK=off
unset AGENT_GUARD_GITLEAKS_BIN AGENT_GUARD_GITLEAKS_CONFIG AGENT_GUARD_LOG_MODE \
  AGENT_GUARD_GITLEAKS_HELPER AGENT_GUARD_INFRA_FAILURE_MODE AGENT_GUARD_SCAN_CACHE \
  AGENT_GUARD_SHELL_INIT_VERSION AGENT_GUARD_DENY_READ_MODE AI_AGENT GITLEAKS_CONFIG_TOML \
  STAND_DROP_FLAG STAND_CALLS
# Hook calls take settings such as the scan client from the personal settings
# file, which the shim writes from the environment of each call.
export AG_TEST_CLI="$GUARD" AG_TEST_HOME_ROOT="$CASE"
GUARD="$ROOT/tests/helpers/agent-guard-personal"
ALLOW=gitleaks:allow

# --- drivers ------------------------------------------------------------------
new_repo() {
  git init -q "$1" && git -C "$1" config user.email t@example.test \
    && git -C "$1" config user.name test && git -C "$1" config commit.gpgsign false
}
WORK="$CASE/work"
new_repo "$WORK"
mkdir "$WORK/kept"
printf 'kept/\n' >"$WORK/.gitignore"
git -C "$WORK" add .gitignore && git -C "$WORK" commit -q -m init
# event KIND TEXT -> the hook event that carries TEXT.
event() {
  case "$1" in
    bash) jq -nc --arg c "echo $2" --arg d "$WORK" \
      '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c},cwd:$d,session_id:"allow-scope"}' ;;
    write) jq -nc --arg c "$2" --arg d "$WORK" \
      '{hook_event_name:"PreToolUse",tool_name:"Write",tool_input:{file_path:($d + "/notes.txt"),content:$c},cwd:$d,session_id:"allow-scope"}' ;;
    edit) jq -nc --arg c "$2" --arg d "$WORK" \
      '{hook_event_name:"PreToolUse",tool_name:"Edit",tool_input:{file_path:($d + "/notes.txt"),old_string:"a",new_string:$c},cwd:$d,session_id:"allow-scope"}' ;;
    multiedit) jq -nc --arg c "$2" --arg d "$WORK" \
      '{hook_event_name:"PreToolUse",tool_name:"MultiEdit",tool_input:{file_path:($d + "/notes.txt"),edits:[{old_string:"a",new_string:"x"},{old_string:"b",new_string:$c}]},cwd:$d,session_id:"allow-scope"}' ;;
    notebook) jq -nc --arg c "$2" --arg d "$WORK" \
      '{hook_event_name:"PreToolUse",tool_name:"NotebookEdit",tool_input:{notebook_path:($d + "/notes.ipynb"),new_source:$c},cwd:$d,session_id:"allow-scope"}' ;;
    apply_patch) jq -nc --arg c "$2" --arg d "$WORK" \
      '{hook_event_name:"PreToolUse",tool_name:"apply_patch",tool_input:{command:("*** Begin Patch\n*** Add File: notes.txt\n+" + $c + "\n*** End Patch\n")},cwd:$d,session_id:"allow-scope"}' ;;
    mcp) jq -nc --arg c "$2" --arg d "$WORK" \
      '{hook_event_name:"PreToolUse",tool_name:"mcp__notes__save",tool_input:{text:$c},cwd:$d,session_id:"allow-scope"}' ;;
    webfetch) jq -nc --arg c "$2" --arg d "$WORK" \
      '{hook_event_name:"PreToolUse",tool_name:"WebFetch",tool_input:{url:"https://example.test/",prompt:$c},cwd:$d,session_id:"allow-scope"}' ;;
    agent) jq -nc --arg c "$2" --arg d "$WORK" \
      '{hook_event_name:"PreToolUse",tool_name:"Agent",tool_input:{description:"notes",prompt:$c},cwd:$d,session_id:"allow-scope"}' ;;
    prompt) jq -nc --arg p "$2" --arg d "$WORK" \
      '{hook_event_name:"UserPromptSubmit",prompt:$p,cwd:$d,session_id:"allow-scope"}' ;;
    output) jq -nc --arg o "$2" --arg d "$WORK" \
      '{hook_event_name:"PostToolUse",tool_name:"Bash",tool_input:{command:"cat notes.txt"},tool_response:{stdout:$o,stderr:"",interrupted:false},cwd:$d,session_id:"allow-scope"}' ;;
    written)
      printf '%s\n' "$2" >"$WORK/kept/out.txt"
      jq -nc --arg d "$WORK" \
      '{hook_event_name:"PostToolUse",tool_name:"Write",tool_input:{file_path:($d + "/kept/out.txt"),content:"x"},tool_response:{type:"create",filePath:($d + "/kept/out.txt")},cwd:$d,session_id:"allow-scope"}' ;;
  esac
}
# run KIND TEXT [VAR=value...]: one hook call (or exec) in $WORK with no state
# left from an earlier one -> h.out h.err h.status
run() {
  ag_kind=$1 ag_text=$2
  shift 2
  rm -rf "$STATE" "$AGENT_GUARD_WARNING_DIR"
  case "$ag_kind" in
    exec)
      (cd "$WORK" && env "$@" "$GUARD" exec -- printf '%s\n' "$ag_text" >"$CASE/h.out" 2>"$CASE/h.err") ;;
    *)
      case "$ag_kind" in
        output|written) ag_hook=hook-post-tool ;;
        prompt) ag_hook=hook-user-prompt ;;
        *) ag_hook=hook-pre-tool ;;
      esac
      case "$ag_kind" in apply_patch) ag_host=codex ;; *) ag_host=claude ;; esac
      (cd "$WORK" && event "$ag_kind" "$ag_text" \
        | env AGENT_GUARD_HOOK_HOST="$ag_host" "$@" "$GUARD" "$ag_hook" >"$CASE/h.out" 2>"$CASE/h.err") ;;
  esac
  echo "$?" >"$CASE/h.status"
}
# refused KIND VALUE: the call was refused, or its output came back without
# the value.
refused() {
  case "$1" in
    output|exec) [ -s "$CASE/h.out" ] && ! grep -Fq "$2" "$CASE/h.out" ;;
    *) [ "$(cat "$CASE/h.status")" = 2 ] ;;
  esac
}
# passed KIND TEXT: the call with TEXT went through, its output as it was.
passed() {
  [ "$(cat "$CASE/h.status")" = 0 ] || return 1
  case "$1" in
    output) ! grep -Fq '[REDACTED]' "$CASE/h.out" ;;
    exec) [ "$(cat "$CASE/h.out")" = "$2" ] ;;
  esac
}
HOOK_KINDS='bash write edit multiedit notebook apply_patch mcp webfetch agent prompt output written exec'
# status_in DIR COMMAND...: the exit status of an agent-guard command run in DIR.
status_in() {
  ag_dir=$1
  shift
  (cd "$ag_dir" && "$GUARD" "$@" >"$CASE/s.out" 2>"$CASE/s.err")
  echo $?
}
commit_status() {
  rm -rf "$STATE" "$AGENT_GUARD_WARNING_DIR"
  (cd "$1" && jq -nc --arg d "$1" \
      '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:"git commit -m notes"},cwd:$d,session_id:"allow-scope"}' \
    | AGENT_GUARD_HOOK_HOST=claude "$GUARD" hook-pre-tool >/dev/null 2>&1)
  echo $?
}
# repository_scans TAG TEXT: "scan-staged scan-working-tree(tracked)
# scan-working-tree(untracked) scan-path commit-check" statuses for a file
# holding TEXT, each in a repository of its own.
repository_scans() {
  r="$CASE/$1"
  mkdir "$r"
  new_repo "$r/staged"
  printf '%s\n' "$2" >"$r/staged/notes.txt"
  git -C "$r/staged" add notes.txt
  new_repo "$r/tree"
  printf 'first line\n' >"$r/tree/notes.txt"
  git -C "$r/tree" add notes.txt && git -C "$r/tree" commit -q -m init
  printf '%s\n' "$2" >>"$r/tree/notes.txt"
  new_repo "$r/untracked"
  git -C "$r/untracked" commit -q --allow-empty -m init
  printf '%s\n' "$2" >"$r/untracked/notes.txt"
  mkdir -p "$r/path/src"
  printf '%s\n' "$2" >"$r/path/src/notes.txt"
  new_repo "$r/commit"
  git -C "$r/commit" commit -q --allow-empty -m init
  printf '%s\n' "$2" >"$r/commit/notes.txt"
  git -C "$r/commit" add notes.txt
  printf '%s %s %s %s %s' "$(status_in "$r/staged" scan-staged)" \
    "$(status_in "$r/tree" scan-working-tree)" "$(status_in "$r/untracked" scan-working-tree)" \
    "$(status_in "$r/path" scan-path -- .)" "$(commit_status "$r/commit")"
}

# A recording scan client: it notes the gitleaks arguments it got and hands
# the scan to that gitleaks, as the warm-helper client does when it cannot
# answer.
cat >"$CASE/lib/agent-guard-scan" <<'EOF'
#!/bin/sh
gitleaks=$2
while [ "$#" -gt 0 ] && [ "$1" != -- ]; do shift; done
shift
[ -z "${AG_ALLOW_CALLS:-}" ] || printf '%s\n' "$*" >>"$AG_ALLOW_CALLS"
exec "$gitleaks" "$@"
EOF
chmod +x "$CASE/lib/agent-guard-scan"
CLIENT="$CASE/lib/agent-guard-scan"

# --- a stand-in that honors the comment unless told not to ----------------------
cat >"$CASE/stand/gitleaks" <<'EOF'
#!/bin/sh
# A line that holds STAND_VALUE is a finding, unless it also holds the inline
# allow comment and --ignore-gitleaks-allow was not given. STAND_DROP_FLAG
# makes it disregard that flag, as a scan without it would.
[ "${1:-}" != version ] || { echo 8.30.1; exit 0; }
[ -z "${STAND_CALLS:-}" ] || printf '%s\n' "$*" >>"$STAND_CALLS"
mode=${1:-}
[ "$#" -eq 0 ] || shift
ignore=0 report= target=
while [ "$#" -gt 0 ]; do
  case "$1" in
    --ignore-gitleaks-allow) [ -n "${STAND_DROP_FLAG:-}" ] || ignore=1 ;;
    --report-path) shift; report=${1:-} ;;
    --config|--report-format|--log-level|--exit-code|--gitleaks-ignore-path) shift ;;
    -*) ;;
    *) target=$1 ;;
  esac
  [ "$#" -eq 0 ] || shift
done
case "$mode" in
  stdin) cat ;;
  dir) find "$target" -type f ! -path '*/.git/*' -exec cat {} + ;;
  *) exit 0 ;;
esac | awk -v v="$STAND_VALUE" -v ignore="$ignore" '
  index($0, v) && (ignore || !index($0, "gitleaks:allow")) { n++ }
  END { exit n ? 1 : 0 }'
status=$?
if [ -n "$report" ]; then
  if [ "$status" = 1 ]; then printf '[{"Secret":"%s"}]\n' "$STAND_VALUE"; else printf '[]\n'; fi >"$report"
elif [ "$status" = 1 ]; then
  echo 'Finding: REDACTED'
fi
exit "$status"
EOF
chmod +x "$CASE/stand/gitleaks"
STAND_VALUE=agtest-standin-value-7f3e
export STAND_VALUE
# From PATH, as an installed gitleaks is found, so a scan client can be
# selected too.
PATH="$CASE/stand:$ORIGINAL_PATH"
export PATH
marked="note $STAND_VALUE # $ALLOW"
plain="note $STAND_VALUE"
(cd "$CASE/none" && printf '%s\n' "$marked" | gitleaks stdin >/dev/null); honored=$?
(cd "$CASE/none" && printf '%s\n' "$marked" | gitleaks stdin --ignore-gitleaks-allow >/dev/null); flagged=$?
(cd "$CASE/none" && printf '%s\n' "$plain" | gitleaks stdin >/dev/null); found=$?
expect 'stand-in control: it honors the comment, not with the flag, and finds the value without the comment' \
  '[ "$honored $flagged $found" = "0 1 1" ]'

for kind in $HOOK_KINDS; do
  run "$kind" "$plain"
  expect "stand-in: $kind with the value and no comment is refused" 'refused "$kind" "$STAND_VALUE"'
  run "$kind" "$marked"
  expect "stand-in: $kind with the value and the inline allow comment is refused" 'refused "$kind" "$STAND_VALUE"'
  # The same call with a scanner that honors the comment passes: what refused
  # it above is the flag on the scan of hook input, not another check.
  run "$kind" "$marked" STAND_DROP_FLAG=1
  expect "stand-in control: $kind with the comment passes when the scan honors it" 'passed "$kind" "$marked"'
  run "$kind" "note nothing to see"
  expect "stand-in control: $kind without the value passes" 'passed "$kind" "note nothing to see"'
done
# Every scan of hook input carries the flag.
STAND_CALLS="$CASE/calls"
export STAND_CALLS
: >"$STAND_CALLS"
run write "$marked"
expect 'stand-in: the Write content scan passes --ignore-gitleaks-allow' \
  '[ -s "$STAND_CALLS" ] && ! grep -v -e "^version" "$STAND_CALLS" | grep -vq -e "--ignore-gitleaks-allow"'

# Repository scans keep the comment: the human who committed it reviewed it.
unset STAND_CALLS
r=$(repository_scans stand-marked "$marked")
expect "stand-in: scan-staged, scan-working-tree, scan-path and the commit check honor the comment ($r)" \
  '[ "$r" = "0 0 0 0 0" ]'
# The commit check also scans its own command text, which is hook input; the
# CLI scans of the repository alone pass no flag.
STAND_CALLS="$CASE/calls"
export STAND_CALLS
: >"$STAND_CALLS"
s="$(status_in "$CASE/stand-marked/staged" scan-staged) $(status_in "$CASE/stand-marked/tree" scan-working-tree)"
s="$s $(status_in "$CASE/stand-marked/untracked" scan-working-tree) $(status_in "$CASE/stand-marked/path" scan-path -- .)"
expect "stand-in: no scan of the repository's own content passes --ignore-gitleaks-allow ($s)" \
  '[ "$s" = "0 0 0 0" ] && grep -q -e "^stdin" "$STAND_CALLS" && grep -q -e "^dir" "$STAND_CALLS" \
     && ! grep -Fq -e "--ignore-gitleaks-allow" "$STAND_CALLS"'
unset STAND_CALLS
r=$(repository_scans stand-plain "$plain")
expect "stand-in control: the same scans find the value without the comment ($r)" '[ "$r" = "1 1 1 1 2" ]'

# Through a selected scan client the same arguments reach gitleaks.
export AG_ALLOW_CALLS="$CASE/client-calls"
for kind in write output; do
  : >"$AG_ALLOW_CALLS"
  run "$kind" "$marked" AGENT_GUARD_GITLEAKS_HELPER="$CLIENT"
  expect "stand-in: through the scan client $kind with the comment is refused, and the client gets the flag" \
    'refused "$kind" "$STAND_VALUE" && [ -s "$AG_ALLOW_CALLS" ] && ! grep -vq -e "--ignore-gitleaks-allow" "$AG_ALLOW_CALLS"'
  run "$kind" "$marked" AGENT_GUARD_GITLEAKS_HELPER="$CLIENT" STAND_DROP_FLAG=1
  expect "stand-in control: through the scan client $kind with the comment passes when the scan honors it" \
    'passed "$kind" "$marked"'
done
: >"$AG_ALLOW_CALLS"
s=$(AGENT_GUARD_GITLEAKS_HELPER="$CLIENT" status_in "$CASE/stand-marked/staged" scan-staged)
expect 'stand-in: through the scan client scan-staged honors the comment, and the client gets no flag' \
  '[ "$s" = 0 ] && [ -s "$AG_ALLOW_CALLS" ] && ! grep -Fq -e "--ignore-gitleaks-allow" "$AG_ALLOW_CALLS"'
unset AG_ALLOW_CALLS

# --- the official gitleaks -------------------------------------------------------
if [ -n "$REAL" ]; then
  cp "$REAL" "$CASE/bin/gitleaks"
  GL="$CASE/bin/gitleaks"
  PATH="$CASE/bin:$ORIGINAL_PATH"
  export PATH
  # A synthetic value in the shape of a GitHub token, assembled at run time so
  # no literal sits in the repository.
  fill() { printf '%s' "$2" | awk -v n="$1" '{ s = ""; while (length(s) < n) s = s $0; print substr(s, 1, n) }'; }
  pat="gh""p_$(fill 36 a1B2c3D4e5F6g7H8i9J0)"
  # NAME|HONORED|LINE[|NEXT LINE]: @ stands for the value. HONORED is what
  # the official gitleaks does with the comment, pinned here: only the exact
  # word on the line of the value counts, whatever comment syntax is around it.
  V="$CASE/variants"
  mkdir "$V"
  while IFS='|' read -r name honored first second; do
    [ -n "$name" ] || continue
    {
      printf '%s\n' "$first"
      [ -z "$second" ] || printf '%s\n' "$second"
    } | sed "s/@/$pat/" >"$V/$name.txt"
    printf '%s\n' "$honored" >"$V/$name.honored"
  done <<EOF
hash|0|token = "@" # $ALLOW
slash|0|const token = "@"; // $ALLOW
block|0|token = "@" /* $ALLOW */
html|0|<meta content="@"> <!-- $ALLOW -->
sql|0|SELECT '@'; -- $ALLOW
bare|0|@ $ALLOW
tight|0|token="@"#$ALLOW
spaces|0|token = "@"   #    $ALLOW
upper|1|token = "@" # GITLEAKS:ALLOW
spaced|1|token = "@" # gitleaks : allow
before|1|# $ALLOW|token = "@"
after|1|token = "@"|# $ALLOW
EOF
  for f in "$V"/*.txt; do
    name=$(basename "$f" .txt)
    honored=$(cat "$V/$name.honored")
    (cd "$CASE/none" && "$GL" stdin --no-banner --log-level error --config "$CFG" --exit-code 1 <"$f" >/dev/null 2>&1); direct=$?
    (cd "$CASE/none" && "$GL" stdin --ignore-gitleaks-allow --no-banner --log-level error --config "$CFG" --exit-code 1 <"$f" >/dev/null 2>&1); flagged=$?
    expect "official control ($name): gitleaks gives $honored without the flag and 1 with it" \
      '[ "$direct $flagged" = "$honored 1" ]'
    run write "$(cat "$f")"
    expect "official ($name): Write content with the value and that comment is refused" 'refused write "$pat"'
    rm -rf "$CASE/p-$name"
    mkdir -p "$CASE/p-$name/src"
    cp "$f" "$CASE/p-$name/src/notes.txt"
    s=$(status_in "$CASE/p-$name" scan-path -- .)
    expect "official ($name): scan-path answers as gitleaks does with that comment" '[ "$s" = "$honored" ]'
  done
  marked=$(cat "$V/hash.txt")
  for kind in bash edit apply_patch mcp prompt output exec; do
    run "$kind" "$marked"
    expect "official: $kind with the value and the comment is refused" 'refused "$kind" "$pat"'
  done
  r=$(repository_scans official-marked "$marked")
  expect "official: scan-staged, scan-working-tree, scan-path and the commit check honor the comment ($r)" \
    '[ "$r" = "0 0 0 0 0" ]'
  r=$(repository_scans official-plain "token = \"$pat\"")
  expect "official control: the same scans find the value without the comment ($r)" '[ "$r" = "1 1 1 1 2" ]'

  # With the scan cache warm, a command with the value and the comment is
  # refused each time.
  cached() {
    (cd "$WORK" && event bash "$1" | AGENT_GUARD_HOOK_HOST=claude AGENT_GUARD_SCAN_CACHE=on "$GUARD" hook-pre-tool >/dev/null 2>&1)
    echo $?
  }
  rm -rf "$STATE"
  seq="$(cached 'ls -la src') $(cached 'ls -la src') $(cached "$marked") $(cached "$marked")"
  expect "official: with the scan cache on a clean command passes and the commented value is refused each time ($seq)" \
    '[ "$seq" = "0 0 2 2" ]'

  # The scan client gets the flag for hook input and not for a repository
  # scan.
  export AG_ALLOW_CALLS="$CASE/client-calls"
  : >"$AG_ALLOW_CALLS"
  run write "$marked" AGENT_GUARD_GITLEAKS_HELPER="$CLIENT"
  expect 'official: through the scan client Write content with the comment is refused, and the client gets the flag' \
    'refused write "$pat" && [ -s "$AG_ALLOW_CALLS" ] && ! grep -vq -e "--ignore-gitleaks-allow" "$AG_ALLOW_CALLS"'
  : >"$AG_ALLOW_CALLS"
  run output "$marked" AGENT_GUARD_GITLEAKS_HELPER="$CLIENT"
  expect 'official: through the scan client tool output with the comment is masked, and the client gets the flag' \
    'refused output "$pat" && grep -q -e "--ignore-gitleaks-allow" "$AG_ALLOW_CALLS"'
  : >"$AG_ALLOW_CALLS"
  s=$(AGENT_GUARD_GITLEAKS_HELPER="$CLIENT" status_in "$CASE/official-marked/staged" scan-staged)
  expect 'official: through the scan client scan-staged honors the comment, and the client gets no flag' \
    '[ "$s" = 0 ] && [ -s "$AG_ALLOW_CALLS" ] && ! grep -Fq -e "--ignore-gitleaks-allow" "$AG_ALLOW_CALLS"'
  PATH=$ORIGINAL_PATH
  export PATH
else
  printf '# no official gitleaks; skipped the official checks\n'
fi

printf '\npassed: %s\nfailed: %s\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
