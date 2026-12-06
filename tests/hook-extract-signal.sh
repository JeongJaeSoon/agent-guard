#!/bin/sh
# Where a hook reads a field of its event (the tool name, the proposed
# content, a patch, an MCP or network tool input, the tool output, a prompt,
# the session directory) or a deny-path candidate, a forked process that dies
# by a signal before it runs anything leaves an empty value, which would read
# as nothing to check. The text now reaches each reader from a private file
# the shell writes itself, and a reader that did not finish follows the
# infrastructure-failure policy. A preloaded fork wrapper
# (tests/fixtures/fork-crash.c) kills each forked child of a hook call in turn
# with SIGSEGV: no crash may end the hook with a signal status, and none may
# let the call through without a block, a masked output or a notice; nor may
# a crash be reported as a malformed event.
#
# The wrapper needs LD_PRELOAD (Linux); macOS keeps it from /bin/dash.
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
GUARD=${AGENT_GUARD_TEST_BINARY:-$ROOT/plugins/agent-guard/bin/agent-guard}
CASE=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-hook-extract.XXXXXX") || exit 1
CASE=$(CDPATH= cd -- "$CASE" && pwd -P)
trap 'rm -rf "$CASE"' 0 HUP INT TERM
pass=0 fail=0
bad() { fail=$((fail + 1)); printf 'not ok - %s\n' "$*"; }

if [ "$(uname -s)" != Linux ] || ! command -v cc >/dev/null 2>&1 \
    || ! cc -shared -fPIC -O2 -o "$CASE/fork-crash.so" "$ROOT/tests/fixtures/fork-crash.c" -ldl 2>/dev/null; then
  if [ "${CI:-}" = true ] && [ "$(uname -s)" = Linux ]; then
    bad 'a C compiler is required for the fork crash checks on Linux CI'
    printf '%s passed, %s failed\n' "$pass" "$fail"
    exit 1
  fi
  printf '# no LD_PRELOAD fork wrapper here; skipped fork crash checks\n'
  exit 0
fi

marker="AGENT_GUARD_TEST_""SECRET"
ssn="123-45-""6789"
# A scanner that reads its input with the shell's own read: every forked
# process of a call is then the guard's, and none is the scanner's.
cat >"$CASE/scanner" <<EOF
#!/bin/sh
[ "\${1:-}" = stdin ] || exec "$ROOT/tests/fixtures/mock-gitleaks" "\$@"
shift
report=
while [ "\$#" -gt 0 ]; do
  case "\$1" in
    --report-path) shift; report=\${1:-} ;;
    --report-path=*) report=\${1#--report-path=} ;;
  esac
  shift
done
found=
while IFS= read -r line || [ -n "\$line" ]; do
  case "\$line" in *"$marker"*) found=1 ;; esac
done
if [ -n "\$found" ]; then
  [ -z "\$report" ] || printf '%s\n' '[{"Secret":"x"}]' >"\$report"
  echo 'Finding: x'
  exit 1
fi
[ -z "\$report" ] || printf '%s\n' '[]' >"\$report"
exit 0
EOF
chmod +x "$CASE/scanner"

export HOME="$CASE/home" AGENT_GUARD_LOG_MODE=off AGENT_GUARD_RELEASE_CHECK=off
export AGENT_GUARD_GITLEAKS_BIN="$CASE/scanner"
# A looser setting reaches agent-facing commands only from the personal
# settings file. Each call's settings are written there before the call, so
# the crash wrapper counts the forks of the hook alone.
export AG_TEST_HOME_ROOT="$CASE"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
unset AGENT_GUARD_TRACKED_FILE_EXCEPTION AGENT_GUARD_DENY_READ_MODE AGENT_GUARD_INFRA_FAILURE_MODE \
  AGENT_GUARD_PII_HOOK_MODE AGENT_GUARD_PII_PROVIDER AGENT_GUARD_OUTPUT_REDACT AGENT_GUARD_PROMPT_GUARD_MODE \
  GREP_OPTIONS AI_AGENT
REPO=$CASE/repo NR=$CASE/elsewhere
mkdir -p "$HOME" "$REPO/tests" "$NR"
printf 'name: placeholder\n' >"$REPO/tests/a.yaml"
(cd "$REPO" && git init -q . && git add tests \
  && git -c user.name=fixture -c user.email=fixture@example.invalid -c commit.gpgsign=false \
    -c core.hooksPath=/dev/null commit -q -m fixture \
  && printf 'token %s\n' "$marker" >w.txt) >/dev/null 2>&1 \
  || { bad 'could not build the fixture repository'; exit 1; }
# A write outside any repository: only the direct check of the written file,
# which needs the decoded input, sees it.
printf 'token %s\n' "$marker" >"$NR/w.txt"
# Over the 256 Ki character limit of the field cache, so every field is read
# by a forked jq.
awk 'BEGIN { for (i = 0; i < 2700; i++) { s = ""; for (j = 0; j < 99; j++) s = s "a"; print s } }' >"$CASE/big"

# Inputs, as the hosts send them. A tool output is checked from a directory
# with no changed file, which would hold the call by itself.
mk() { name=$1; shift; jq -nc --arg d "$REPO" --arg n "$NR" --arg m "$marker" --arg s "$ssn" --rawfile big "$CASE/big" "$@" >"$CASE/$name"; }
mk post-bash '{hook_event_name:"PostToolUse",tool_name:"Bash",tool_input:{command:"cat x"},
  tool_response:{stdout:("value " + $m),stderr:"",interrupted:false,isImage:false,noOutputExpected:false},cwd:$n}'
mk post-fail '{session_id:"s1",hook_event_name:"PostToolUseFailure",tool_name:"Bash",tool_input:{command:"deploy"},
  tool_use_id:"toolu_1",error:("Exit code 1\ntoken " + $m),is_interrupt:false,cwd:$d}'
mk post-string-write '{hook_event_name:"PostToolUse",tool_name:"Write",
  tool_input:({file_path:($d + "/w.txt"),content:"plain"} | tojson),
  tool_response:{type:"create",filePath:($d + "/w.txt"),content:"plain",structuredPatch:[],originalFile:null,userModified:false},cwd:$d}'
mk post-string-write-big '{hook_event_name:"PostToolUse",tool_name:"Write",
  tool_input:({file_path:($d + "/w.txt"),content:"plain"} | tojson),
  tool_response:{type:"create",filePath:($d + "/w.txt"),content:$big,structuredPatch:[],originalFile:null,userModified:false},cwd:$d}'
mk post-string-write-out '{hook_event_name:"PostToolUse",tool_name:"Write",
  tool_input:({file_path:($n + "/w.txt"),content:"plain"} | tojson),
  tool_response:{type:"create",filePath:($n + "/w.txt"),content:"plain",structuredPatch:[],originalFile:null,userModified:false},cwd:$n}'
mk post-string-write-out-big '{hook_event_name:"PostToolUse",tool_name:"Write",
  tool_input:({file_path:($n + "/w.txt"),content:"plain"} | tojson),
  tool_response:{type:"create",filePath:($n + "/w.txt"),content:$big,structuredPatch:[],originalFile:null,userModified:false},cwd:$n}'
mk prompt '{hook_event_name:"UserPromptSubmit",prompt:("please use " + $m + " here"),cwd:$d}'
mk stop '{hook_event_name:"Stop",stop_hook_active:false,cwd:$d}'
mk pre-write-big '{hook_event_name:"PreToolUse",tool_name:"Write",
  tool_input:{file_path:($d + "/notes.txt"),content:($big + "\ntoken " + $m)},cwd:$d}'
mk pre-string-write '{hook_event_name:"PreToolUse",tool_name:"Write",
  tool_input:({file_path:($d + "/notes.txt"),content:("token " + $m)} | tojson),cwd:$d}'
mk pre-string-bash-big '{hook_event_name:"PreToolUse",tool_name:"Bash",
  tool_input:({command:("echo token " + $m),description:$big} | tojson),cwd:$d}'
mk pre-string-write-big '{hook_event_name:"PreToolUse",tool_name:"Write",
  tool_input:({file_path:($d + "/notes.txt"),content:($big + "\ntoken " + $m)} | tojson),cwd:$d}'
mk pre-multiedit '{hook_event_name:"PreToolUse",tool_name:"MultiEdit",
  tool_input:{file_path:($d + "/notes.txt"),edits:[{old_string:"a",new_string:"x"},{old_string:"b",new_string:("token " + $m)}]},cwd:$d}'
mk pre-applypatch '{hook_event_name:"PreToolUse",tool_name:"apply_patch",
  tool_input:{command:("*** Begin Patch\n*** Add File: notes.txt\n+token " + $m + "\n*** End Patch\n")},cwd:$d}'
mk pre-mcp '{hook_event_name:"PreToolUse",tool_name:"mcp__srv__tool",tool_input:{q:("token " + $m)},cwd:$d}'
mk pre-webfetch '{hook_event_name:"PreToolUse",tool_name:"WebFetch",
  tool_input:{url:("https://example.invalid/?k=" + $m),prompt:"x"},cwd:$d}'
mk pre-read-env '{hook_event_name:"PreToolUse",tool_name:"Read",tool_input:{file_path:($d + "/.env")},cwd:$d}'
mk pre-pii-write '{hook_event_name:"PreToolUse",tool_name:"Write",
  tool_input:{file_path:($d + "/notes.txt"),content:("ssn " + $s)},cwd:$d}'
mk pre-pii-mcp '{hook_event_name:"PreToolUse",tool_name:"mcp__srv__tool",tool_input:{q:("ssn " + $s)},cwd:$d}'

# $1 host, $2 hook command, $3 input file, $4 crash target (0 = none), $5
# hook working directory, then environment assignments. Sets status; out and
# err in the worker directory $W hold what the call printed.
run_hook() {
  rh_host=$1 rh_sub=$2 rh_in=$3 rh_target=$4 rh_cwd=$5
  shift 5
  rm -rf "$W/forks" "$W/state"
  # Workers run at once with different settings: each writes its own file.
  env HOME="$W/home" "$@" "$ROOT/tests/helpers/agent-guard-personal" --run true
  (cd "$rh_cwd" && env HOME="$W/home" "$@" XDG_STATE_HOME="$W/state/s" XDG_CACHE_HOME="$W/state/c" \
    AGENT_GUARD_WARNING_DIR="$W/state/w" AGENT_GUARD_HOOK_HOST="$rh_host" FC_COUNTER="$W/forks" \
    FC_TARGET="$rh_target" LD_PRELOAD="$CASE/fork-crash.so" \
    "$GUARD" "$rh_sub" <"$rh_in" >"$W/out" 2>"$W/err")
  status=$?
}
forks() { wc -c <"$W/forks" 2>/dev/null | tr -d ' ' || echo 0; }
# The call blocked, replaced the output, warned the model, or said the check
# did not run (Codex shows no Stop notice, only the hook's error output).
held() {
  ! grep -Fq -- "$marker" "$W/out" || return 1
  # Under the default policy a completed tool's output reaches the model
  # unless Claude takes a replacement (beside exit 0 or 2) or Codex a block
  # (its exit 2 is one): a Claude exit 2, a Claude-shaped replacement on
  # Codex, or a diagnostic alone leaves it.
  case "$rh_host:$rh_sub:$name:$policy:$status" in
    claude:hook-post-tool:post-bash*::[02]) grep -q '"updatedToolOutput"' "$W/out"; return ;;
    claude:hook-post-tool:post-bash*::*) return 1 ;;
    codex:hook-post-tool:post-bash*::2) return 0 ;;
    codex:hook-post-tool:post-bash*::*) grep -q '"decision":"block"' "$W/out"; return ;;
  esac
  [ "$status" = 2 ] && return 0
  [ "$status" = 0 ] || return 1
  grep -Eq '"(decision|permissionDecision|updatedToolOutput|updatedMCPToolOutput|additionalContext|systemMessage)"' "$W/out" \
    && return 0
  # A secret in a tool output must be blocked or replaced: a diagnostic alone
  # leaves it. One only on disk follows the changed-file backstop policy,
  # open by default, which a diagnostic reports.
  case "$rh_sub:$name" in hook-post-tool:post-bash*) return 1 ;; esac
  grep -Eiq 'could not|not checked|did not run|no check ran|refusing' "$W/err"
}
# The control must be held by the scan itself: a hook that fails closed for
# every call (no config, or a script that does not parse) would pass every
# crash check vacuously.
held_by_scan() {
  held || return 1
  ! grep -Eiq 'could not|not checked|did not run|no check ran|refusing|died by|scan failed|infrastructure failed|syntax error' \
    "$W/out" "$W/err"
}

# $1 worker number. Prints one ok or not ok line for the case and host the
# caller set.
check_case() {
  W=$CASE/w$1
  mkdir "$W" "$W/home" || { printf 'not ok - %s: could not make a worker directory\n' "$label"; return; }
  run_hook "$host" "$sub" "$CASE/$name" 0 "$dir" AGENT_GUARD_PII_HOOK_MODE="$pii" ${policy:+AGENT_GUARD_INFRA_FAILURE_MODE="$policy"}
  total=$(forks)
  if ! held_by_scan || [ "$total" -lt 1 ]; then
    printf 'not ok - %s: control: with no crash the scan holds the call (status %s, %s forks)\n' "$label" "$status" "$total"
    return
  fi
  odd= n=1
  while [ "$n" -le "$total" ]; do
    run_hook "$host" "$sub" "$CASE/$name" "$n" "$dir" AGENT_GUARD_PII_HOOK_MODE="$pii" ${policy:+AGENT_GUARD_INFRA_FAILURE_MODE="$policy"}
    held || odd="$odd $n:$status"
    # Every event here is one JSON object: a killed process is not a
    # malformed input.
    ! grep -Fq 'was not a JSON object' "$W/out" "$W/err" || odd="$odd $n:malformed"
    n=$((n + 1))
  done
  if [ -z "$odd" ]; then
    printf 'ok - %s: whichever of %s forked processes dies, the call is still held\n' "$label" "$total"
  else
    printf 'not ok - %s: a killed process let the call through or was reported as a malformed input (fork:status)%s\n' "$label" "$odd"
  fi
}

# Each case and host runs in its own worker, as many at once as there are
# processors; they share only the read-only fixtures. Keep git status from
# taking the fixture repository's index lock.
export GIT_OPTIONAL_LOCKS=0
jobs=$(getconf _NPROCESSORS_ONLN 2>/dev/null) && [ "$jobs" -ge 1 ] 2>/dev/null || jobs=2
i=0 reported=0
# Prints the results of the finished workers in order, a batch at a time, so a
# reader that stops at the first "not ok" row ends the run before the next
# batch starts.
report() {
  while [ "$reported" -lt "$i" ]; do
    reported=$((reported + 1))
    line=$(grep -E '^(not )?ok - ' "$CASE/result$reported" 2>/dev/null)
    case "$line" in
      'ok - '*) pass=$((pass + 1)); printf '%s\n' "$line" ;;
      'not ok - '*) fail=$((fail + 1)); printf '%s\n' "$line" ;;
      *) bad "$(cat "$CASE/label$reported"): the worker gave no result" ;;
    esac
  done
}

# name:hook command:hosts:hook directory:PII hook mode[:infrastructure policy]
for c in post-bash:hook-post-tool:claude,codex:NR:off \
    post-bash:hook-post-tool:claude,codex:NR:off:open \
    post-fail:hook-post-tool-failure:claude,codex:REPO:off \
    post-string-write:hook-post-tool:claude:NR:off \
    post-string-write-big:hook-post-tool:claude:NR:off \
    post-string-write-out:hook-post-tool:claude:NR:off \
    post-string-write-out-big:hook-post-tool:claude:NR:off \
    prompt:hook-user-prompt:claude,codex:REPO:off \
    stop:hook-stop:claude,codex:NR:off \
    pre-write-big:hook-pre-tool:claude:REPO:off \
    pre-string-write:hook-pre-tool:claude,codex:REPO:off \
    pre-string-write-big:hook-pre-tool:claude:REPO:off \
    pre-string-bash-big:hook-pre-tool:claude,codex:REPO:off \
    pre-multiedit:hook-pre-tool:claude:REPO:off \
    pre-applypatch:hook-pre-tool:claude,codex:REPO:off \
    pre-mcp:hook-pre-tool:claude,codex:REPO:off \
    pre-webfetch:hook-pre-tool:claude,codex:REPO:off \
    pre-read-env:hook-pre-tool:claude,codex:REPO:off \
    pre-pii-write:hook-pre-tool:claude,codex:REPO:block \
    pre-pii-mcp:hook-pre-tool:claude,codex:REPO:block \
    pre-pii-write:hook-pre-tool:claude:REPO:mask; do
  name=${c%%:*} rest=${c#*:}
  sub=${rest%%:*} rest=${rest#*:}
  hosts=${rest%%:*} rest=${rest#*:}
  where=${rest%%:*} pii=${rest#*:} policy=
  case "$pii" in *:*) policy=${pii#*:} pii=${pii%%:*} ;; esac
  [ "$where" = REPO ] && dir=$REPO || dir=$NR
  for host in $(printf '%s' "$hosts" | tr , ' '); do
    i=$((i + 1))
    label="$host $name (PII $pii${policy:+, policy $policy})"
    printf '%s\n' "$label" >"$CASE/label$i"
    check_case "$i" >"$CASE/result$i" 2>&1 &
    [ $((i % jobs)) -ne 0 ] || { wait; report; }
  done
done
wait
report
printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
