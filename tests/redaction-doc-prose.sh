#!/usr/bin/env sh
set -u

# A document that explains masking names keys and shows empty-key code spans
# (`token=`), the bare word `value` and the mask marker. Read through the
# Read tool, its lines that name the value of an example must come back
# unchanged, while a value glued to the key in such a line is masked, and a
# provider token after an empty-key span, on its line or the next, is masked
# and blocks.
# Kept out of tests/run.sh: the monolith is already near ShellCheck's memory
# limit in CI, so each added line there risks the Lint job.

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
GUARD="$ROOT/plugins/agent-guard/bin/agent-guard"
# Exit before the cleanup trap exists: an empty CASE would make `cd -- ""`
# resolve to the current directory, which the trap then removes.
CASE=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-doc-prose.XXXXXX") || exit 1
[ -n "$CASE" ] || exit 1
CASE=$(CDPATH= cd -- "$CASE" && pwd -P) || exit 1
trap 'rm -rf "$CASE"' EXIT INT TERM
# A host that passes the variable empty means "no real gitleaks": PATH then
# holds only run.sh's mock, which cannot find a provider token.
GITLEAKS=${AGENT_GUARD_TEST_REAL_GITLEAKS-$(command -v gitleaks 2>/dev/null || true)}
if [ -z "$GITLEAKS" ]; then
  printf 'skip - real gitleaks is not installed\n'
  exit 0
fi
unset AGENT_GUARD_GITLEAKS_BIN AGENT_GUARD_OUTPUT_REDACT AI_AGENT
PATH="$(dirname "$GITLEAKS"):$PATH"
mkdir "$CASE/home" "$CASE/work"
export HOME="$CASE/home" AGENT_GUARD_LOG_MODE=off AGENT_GUARD_RELEASE_CHECK=off
export AGENT_GUARD_PII_HOOK_MODE=off AGENT_GUARD_PROMPT_GUARD_MODE=block
export AGENT_GUARD_INFRA_FAILURE_MODE=open AGENT_GUARD_WARNING_DIR="$CASE/warnings"
export AGENT_GUARD_GITLEAKS_CONFIG="$ROOT/plugins/agent-guard/config/gitleaks.toml"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
# Generated at run time so the repository holds no credential-shaped literal;
# nothing below prints them.
secret=$(od -An -N18 -tu1 /dev/urandom \
  | awk '{ for (i = 1; i <= NF; i++) printf "%c", (i % 3 == 0 ? 48 + $i % 10 : (i % 3 == 1 ? 65 : 97) + $i % 26) }')
provider=gh"p_"$(od -An -N36 -tu1 /dev/urandom \
  | awk '{ for (i = 1; i <= NF; i++) { c = $i % 62; printf "%c", (c < 10 ? 48 + c : (c < 36 ? 55 + c : 61 + c)) } }')
pass=0
fail=0

ok() { pass=$((pass + 1)); printf 'ok - %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'not ok - %s\n' "$1"; }

events='- **Events.** The worker replaces the values of keys such as `authorization`, `secret` and `api_key` with `[REDACTED]`. Inside a string, `api_key=value` masks only the value when it is clear where the value ends.'
logs='- **Process logs.** Values shaped like `Bearer …` or `sk-…`, and strings holding a fragment such as `token=` become `[REDACTED]`. Multi-line values are masked line by line, and consecutive masked lines merge into one.'
korean='로그 규칙은 비밀 모양이나 `token=` 조각을 보면 문자열 전체를 `[REDACTED]`로 바꾼다. 그러나 mapper의 `hideNamedValues`는 `password:` 뒤에 이어지는 값을 보면 텍스트 전체를 가린다.'
below='The GitHub Packages route and the NetworkPolicy boundary are described below.'
doc=$(printf '%s\n%s' "$events" "$below")

# $1 label, $2 file text. Sends a Claude Read result and leaves the hook's
# stdout in $CASE/out; status in read_status.
read_file() {
  jq -nc --arg t "$2" --arg p "$CASE/work/doc.mdx" \
    '{hook_event_name:"PostToolUse",session_id:"doc-prose",cwd:"/",tool_name:"Read",tool_input:{file_path:$p},tool_response:{type:"text",file:{filePath:$p,content:$t,numLines:1,startLine:1,totalLines:1}}}' \
    | (cd "$CASE/work" && AGENT_GUARD_HOOK_HOST=claude "$GUARD" hook-post-tool) >"$CASE/out" 2>"$CASE/err"
  read_status=$?
}

prompt() {
  jq -nc --arg p "$2" '{hook_event_name:"UserPromptSubmit",prompt:$p}' \
    | AGENT_GUARD_HOOK_HOST=claude "$GUARD" hook-user-prompt >/dev/null 2>&1
  prompt_status=$?
  if [ "$prompt_status" -eq "$1" ]; then ok "prompt: $3"
  else bad "prompt: $3: expected $1 got $prompt_status"; fi
}

# $1 label, $2 text, $3 value that must not survive, $4 prose that must.
masked() {
  read_file "$1" "$2"
  if [ "$read_status" -ne 0 ] || [ ! -s "$CASE/out" ]; then
    bad "Read: $1: no rewritten output (status $read_status)"
  elif grep -Fq -- "$3" "$CASE/out"; then
    bad "Read: $1: the value survived"
  elif ! grep -Fq -- "$4" "$CASE/out"; then
    bad "Read: $1: the prose around it was masked"
  else
    ok "Read: $1"
  fi
}

read_file 'doc' "$doc"
if [ "$read_status" -eq 0 ] && [ ! -s "$CASE/out" ]; then
  ok 'Read: a document about masking comes back unchanged'
else
  bad "Read: a document about masking comes back unchanged (status $read_status)"
fi
prompt 0 "$doc" 'a document about masking passes'

glued=$(printf '%s\n%s' "$events" "$(printf '%s' "$logs" | sed "s/\`token=\`/\`token=$secret\`/")")
masked 'a value glued to the key in a doc line' "$glued" "$secret" 'consecutive masked lines merge'
prompt 2 "$glued" 'a value glued to the key in a doc line blocks'

same_line="$logs The token $provider belongs to the worker."
masked 'a provider token later on the line of an empty-key span' "$same_line" "$provider" 'consecutive masked lines merge'
prompt 2 "$same_line" 'a provider token later on the line of an empty-key span blocks'

next_line=$(printf '%s\n%s is the token for the next step.' "$logs" "$provider")
masked 'a provider token on the line after an empty-key span' "$next_line" "$provider" 'consecutive masked lines merge'
prompt 2 "$next_line" 'a provider token on the line after an empty-key span blocks'

korean_next=$(printf '%s\n%s 토큰으로 다음 단계를 실행한다.' "$korean" "$provider")
masked 'a provider token on the line after a Korean empty-key span' "$korean_next" "$provider" '로그 규칙은'
prompt 2 "$korean_next" 'a provider token on the line after a Korean empty-key span blocks'

printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
