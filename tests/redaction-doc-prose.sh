#!/usr/bin/env sh
set -u

# A document that explains masking names keys and shows empty-key code spans
# (`token=`), the bare word `value` and the mask marker. Read through the
# Read tool, its lines that name the value of an example must come back
# unchanged, and the lines below a masked span whose quotes close keep their
# words. A value glued to the key in such a line, a value later on the span
# line, and a provider token after an empty-key span, on its line or the next,
# are masked and block.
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
# A host that passes the variable empty means "no real gitleaks": the mock
# then runs every check except the one only the real scanner can pass.
GITLEAKS=${AGENT_GUARD_TEST_REAL_GITLEAKS-$(command -v gitleaks 2>/dev/null || true)}
if [ -n "$GITLEAKS" ]; then
  unset AGENT_GUARD_GITLEAKS_BIN
  PATH="$(dirname "$GITLEAKS"):$PATH"
else
  export AGENT_GUARD_GITLEAKS_BIN="$ROOT/tests/fixtures/mock-gitleaks"
fi
unset AGENT_GUARD_OUTPUT_REDACT AI_AGENT
# A looser setting reaches agent-facing commands only from the personal
# settings file; the shim writes each call's settings under this HOME.
export AG_TEST_CLI="$GUARD" AG_TEST_HOME_ROOT="$CASE"
GUARD="$ROOT/tests/helpers/agent-guard-personal"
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

# $1 label, $2 text the hook rewrites, $3 line below that must come back whole.
kept() {
  read_file "$1" "$2"
  if [ "$read_status" -ne 0 ] || [ ! -s "$CASE/out" ]; then
    bad "Read: $1: the text was not rewritten (status $read_status)"
  elif ! grep -Fq -- "$3" "$CASE/out"; then
    bad "Read: $1: the line below was masked"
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

same_secret="$logs The password $secret belongs to the worker."
masked 'a value later on the line of an empty-key span' "$same_secret" "$secret" 'consecutive masked lines merge'
prompt 2 "$same_secret" 'a value later on the line of an empty-key span blocks'

# A refused span whose quotes all close on its line takes no value words from
# the lines below, so words such as digest names there stay.
digest='The digest is sha256 and the body is base64 in every event.'
kept 'the line after an empty-key span keeps its words' "$(printf '%s\n%s' "$logs" "$digest")" "$digest"
upload='Each upload is checked with sha256 before it is stored.'
kept 'a later paragraph keeps its words' "$(printf '%s\n\n%s' "$logs" "$upload")" "$upload"

# Only the real scanner finds this one: the key-name heuristic no longer
# reads the line below a closed span.
next_line=$(printf '%s\n%s is the token for the next step.' "$logs" "$provider")
if [ -n "$GITLEAKS" ]; then
  masked 'a provider token on the line after an empty-key span' "$next_line" "$provider" 'consecutive masked lines merge'
fi
prompt 2 "$next_line" 'a provider token on the line after an empty-key span blocks'

korean_next=$(printf '%s\n%s 토큰으로 다음 단계를 실행한다.' "$korean" "$provider")
masked 'a provider token on the line after a Korean empty-key span' "$korean_next" "$provider" '로그 규칙은'
prompt 2 "$korean_next" 'a provider token on the line after a Korean empty-key span blocks'

# A quote left open at the end of the span line carries the reading onto the
# next line, so a value there is still the key-name heuristic's to find.
korean_secret=$(printf '%s\n%s 비밀번호로 다음 단계를 실행한다.' "$korean" "$secret")
masked 'a value on the line after a Korean empty-key span' "$korean_secret" "$secret" '로그 규칙은'
prompt 2 "$korean_secret" 'a value on the line after a Korean empty-key span blocks'

# A backquote after an empty-key span that the scan reads as opening a value
# (a word such as field's after it is not plain prose) runs to the next
# backquote, here on a line two paragraphs down. Read as prose, only the
# words that can be values are masked, not the paragraphs in between.
colon_doc=$(printf '%s\n\n%s\n\n%s' \
  'The mapper hides the whole text when a field'"'"'s value follows a colon, so a YAML file holding `password:` disappears from the events. The lists also differ.' \
  '## Who can read the events' \
  'Events are read only by a principal with the `sessions:read` scope, and other sessions answer 404.')
read_file 'span capture' "$colon_doc"
if [ "$read_status" -eq 0 ] && [ ! -s "$CASE/out" ]; then
  ok 'Read: paragraphs after a span capture come back unchanged'
else
  bad "Read: paragraphs after a span capture come back unchanged (status $read_status)"
fi
prompt 0 "$colon_doc" 'a document with a span capture across paragraphs passes'

# Controls: a value inside such a capture is still masked, and a capture of
# fewer than eight words, which can be a passphrase, is still masked whole.
colon_secret=$(printf '%s\n%s\n%s' \
  'The mapper hides the whole text when a field'"'"'s value follows a colon, so a YAML file holding `password:` disappears from the events. The lists also differ.' \
  "The worker reads $secret from the vault at start." \
  'Events are read only by a principal with the `sessions:read` scope.')
masked 'a value inside a span capture across lines' "$colon_secret" "$secret" 'The lists also differ.'
prompt 2 "$colon_secret" 'a value inside a span capture across lines blocks'
short_capture=$(printf '%s\n%s' 'Set `API_KEY=` here, it'"'"'s' 'correct horse battery staple` in the vault.')
masked 'a short span capture across lines' "$short_capture" 'battery staple' 'in the vault.'
prompt 2 "$short_capture" 'a short span capture across lines blocks'

# A real multiline value after a quote that opens it is masked whole.
pk_line=$(od -An -N30 -tx1 /dev/urandom | tr -d ' \n')
pk_doc=$(printf '%s\n%s\n%s\n%s' "PRIVATE_KEY=\"-----BEGIN OPENSSH PRIV""ATE KEY-----" "$pk_line" "-----END OPENSSH PRIV""ATE KEY-----\"" 'The key above is for the worker.')
masked 'a quoted key block across lines' "$pk_doc" "$pk_line" 'The key above is for the worker.'
token_doc=$(printf '%s\n%s\n%s' "api_token: \"$secret" "$pk_line\"" 'The token above is for the worker.')
masked 'a quoted token that continues on the next line' "$token_doc" "$pk_line" 'The token above is for the worker.'

printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
