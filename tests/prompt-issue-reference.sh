#!/usr/bin/env sh
set -u

# A prose line can name a function that ends in Secret, then a colon and an
# issue-tracker id (`ABC-123`, `94S-1654`). The id is a reference, not a
# credential, so the prompt guard must pass it and the output masker must keep
# it. The exemption needs a camelCase Secret name, a colon, an unquoted or
# backticked uppercase id, and a sentence after it: letters of any script,
# ASCII digits, spaces, punctuation and symbols to the end of the line, judged
# the same way in Korean, Japanese, Chinese, Cyrillic, accented Latin and
# ASCII. The same id under another credential key, as a YAML scalar, after
# `=` or in a quoted field, a lowercase or longer id, an id with a token in
# the sentence, with a digit outside ASCII, an invisible character or bytes
# that are not UTF-8 text after it, and random or vendor-prefixed values
# after the same key stay blocked and masked.
# Kept out of tests/run.sh: the monolith is already near ShellCheck's memory
# limit in CI, so each added line there risks the Lint job.

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
GUARD=${AGENT_GUARD_TEST_BINARY:-$ROOT/plugins/agent-guard/bin/agent-guard}
FIXTURE="$ROOT/tests/fixtures/prompt-issue-reference.txt"
CASE=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-issue-ref.XXXXXX") || exit 1
[ -n "$CASE" ] || exit 1
CASE=$(CDPATH= cd -- "$CASE" && pwd -P) || exit 1
trap 'rm -rf "$CASE"' EXIT INT TERM
mkdir "$CASE/home"
export HOME="$CASE/home" AGENT_GUARD_LOG_MODE=off AGENT_GUARD_RELEASE_CHECK=off
export AGENT_GUARD_HOOK_HOST=claude AGENT_GUARD_PII_HOOK_MODE=off
export AGENT_GUARD_PROMPT_GUARD_MODE=block AGENT_GUARD_INFRA_FAILURE_MODE=open
export AGENT_GUARD_WARNING_DIR="$CASE/warnings"
export AGENT_GUARD_GITLEAKS_CONFIG="$ROOT/plugins/agent-guard/config/gitleaks.toml"
unset AGENT_GUARD_OUTPUT_REDACT AI_AGENT
# Prefer the real scanner so a pass is end to end; the mock still exercises
# the assignment probe, which is what this file is about.
GITLEAKS=${AGENT_GUARD_TEST_REAL_GITLEAKS-$(command -v gitleaks 2>/dev/null || true)}
if [ -n "$GITLEAKS" ]; then
  unset AGENT_GUARD_GITLEAKS_BIN
  PATH="$(dirname "$GITLEAKS"):$PATH"
else
  export AGENT_GUARD_GITLEAKS_BIN="$ROOT/tests/fixtures/mock-gitleaks"
fi
# A looser setting reaches agent-facing commands only from the personal
# settings file; the shim writes each call's settings under this HOME.
export AG_TEST_CLI="$GUARD" AG_TEST_HOME_ROOT="$CASE"
GUARD="$ROOT/tests/helpers/agent-guard-personal"
# Assembled at run time, as tests/run.sh does, so the repository's own scan
# finds no credential-shaped literal here. Nothing below prints these values.
rnd=$(od -An -N12 -tx1 /dev/urandom | tr -d ' \n')
pat="$(printf '%s%s' gh p_)${rnd}${rnd}abcd"
pw=$(printf '%s%s' pass word)
env_key=$(printf '%s%s' CLIENT _SECRET)
json_key=$(printf '%s%s' client Secret)
setter=$(printf '%s%s' setClient Secret)
snake_setter=$(printf '%s%s' client_ Secret)
bare_name=$(printf '%s%s' Sec ret)
nl='
'
pass=0
fail=0

ok() { pass=$((pass + 1)); printf 'ok - %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'not ok - %s\n' "$1"; }

# detector_row EXPECTED LABEL LINE: a row the detector alone judges at the end
# of this file, without a hook around it.
detector_row() {
  printf '%s\n' "$2" >>"$CASE/labels-$1"
  printf '%s\n' "$3" >>"$CASE/rows-$1"
}

prompt_case() {
  expected=$1 label=$2 prompt=$3
  case $prompt in *"$nl"*) ;; *) detector_row "$expected" "$label" "$prompt" ;; esac
  jq -nc --arg p "$prompt" '{prompt:$p, hook_event_name:"UserPromptSubmit"}' \
    | "$GUARD" hook-user-prompt >"$CASE/out" 2>"$CASE/err"
  status=$?
  if [ "$status" -eq "$expected" ]; then ok "prompt: $label"
  else bad "prompt: $label: expected $expected got $status"; fi
}

# Ground truth is the rewritten tool output, not the hook status: the id must
# survive and a real value in the same output must not.
mask_case() {
  label=$1 text=$2 keep=$3 gone=$4
  jq -nc --arg t "$text" \
    '{hook_event_name:"PostToolUse",tool_name:"Bash",tool_input:{command:"cat notes"},tool_response:{stdout:$t,stderr:"",interrupted:false}}' \
    | "$GUARD" hook-post-tool >"$CASE/out" 2>"$CASE/err"
  if [ ! -s "$CASE/out" ]; then
    bad "mask: $label: no rewritten output"
    return
  fi
  if [ -n "$keep" ] && ! grep -Fq -- "$keep" "$CASE/out"; then
    bad "mask: $label: kept text was masked"
    return
  fi
  if grep -Fq -- "$gone" "$CASE/out"; then
    bad "mask: $label: secret survived"
    return
  fi
  ok "mask: $label"
}

[ -s "$FIXTURE" ] || { bad "fixture is missing"; exit 1; }
prompt_case 0 'reported spec line with a ticket id after a Secret-suffixed name' \
  "$(cat "$FIXTURE")"
prompt_case 0 'getter name, team key, Korean prose' '- getSecret: PROJ-42 이슈를 참고한다.'
prompt_case 0 'ticket id with a particle' '- setClientSecret: 94S-1654의 수용 조건'
prompt_case 0 'backticked ticket id' 'clientSecret: `WERFT-9` follow-up'
# The passing side of each limit, so an off-by-one tightening shows up.
prompt_case 0 'ten-character team key' "${setter}: WORKSPACES-12 참고"
prompt_case 0 'six-digit number' "${setter}: AB-123456 참고"
prompt_case 0 'two-syllable particle' "${setter}: AB-12에서 확인"
prompt_case 0 'backticked id with a trailing comma' "${setter}: \`AB-12,\` 참고"
# One rule for every script. After the id comes a sentence: letters, digits,
# spaces, punctuation and symbols to the end of the line. Each language gets the same
# shapes: a list item, a backticked id, and the id kept in tool output next to
# a real value that is masked. Where a language puts no space after the id,
# the sentence is glued to it.
sentence_rows() { # $1 language, $2 the line after the id
  prompt_case 0 "$1: list item" "- ${setter}: PROJ-42$2"
  prompt_case 0 "$1: backticked id" "${json_key}: \`PROJ-42\`$2"
  mask_case "$1: id stays, real value is masked" \
    "${setter}: PROJ-42$2
api_secret: ${rnd}Zq" 'PROJ-42' "${rnd}Zq"
}
sentence_rows Korean ' 이슈의 수용 조건을 따른다.'
sentence_rows 'Korean, glued' '의 수용 조건을 따른다.'
sentence_rows Japanese ' を参照する。'
sentence_rows 'Japanese, glued' 'の受け入れ条件に従う。'
sentence_rows Chinese ' 参见验收条件。'
sentence_rows 'Chinese, glued' '的验收条件，详见说明。'
sentence_rows Cyrillic ' добавляет проверку «ключа».'
sentence_rows 'accented Latin' ' décrit les critères d’acceptation.'
sentence_rows 'accented Latin, combining marks' "$(printf ' de\314\201crit les crite\314\200res.')"
sentence_rows Vietnamese ' mô tả điều kiện chấp nhận.'
sentence_rows ASCII " adds a check; it doesn't change (yet): see the notes."
# Any script, not only the six above.
prompt_case 0 'Greek: list item' "- ${setter}: PROJ-42 προσθέτει έλεγχο."
detector_row 0 'Arabic, with its comma' "${setter}: PROJ-42 يضيف فحصا، ثم يراجع."
detector_row 0 'Hebrew' "${setter}: PROJ-42 מוסיף בדיקה."
detector_row 0 'Hindi, with its full stop' "${setter}: PROJ-42 जाँच जोड़ता है।"
detector_row 0 'Thai, glued words' "${setter}: PROJ-42 เพิ่มการตรวจสอบ"
detector_row 0 'Japanese, a middle dot and an iteration mark' "${setter}: PROJ-42はユーザー・キーを様々に確認する。"
prompt_case 0 'any run of letters glued to the id' "${setter}: AB-1234의의 참고"
prompt_case 0 'a glued sentence with ASCII words in it' "${setter}: AB-12のAPI仕様に従う。"
prompt_case 0 'a glued sentence that ends the line' "${setter}: AB-12的验收条件"
prompt_case 0 'a carriage return at the line end' "$(printf '%s: AB-12 adds a check.\r' "$setter")"
# A JSON string that holds the line ends the sentence at its closing quote or
# at an escape.
prompt_case 0 'the line in a JSON string' "{\"title\":\"${setter}: AB-12 adds a check\"}"
prompt_case 0 'the line before an escaped newline' "{\"body\":\"- ${setter}: AB-12의 조건을 따른다.\\n2\"}"
prompt_case 0 'a glued sentence before an escaped newline' "{\"body\":\"${setter}: AB-12の条件に従う。\\n2\"}"
detector_row 0 'the line before an escaped CRLF' "{\"body\":\"${setter}: AB-12 adds a check.\\r\\nnext 2\"}"
detector_row 0 'the line in a JSON string before another member' "{\"a\":\"${setter}: AB-12 adds a check\",\"b\":2}"
detector_row 0 'a quoted sentence in plain text' "the note says \"${setter}: AB-12 adds a check\" and no more"
# A glued sentence is one sentence: after its first letter a mark may follow
# a space, as in a spaced one.
prompt_case 0 'a glued sentence, then a bracketed word' "${setter}: PROJ-42の条件 「参照」"
detector_row 0 'a spaced sentence, then a bracketed word' "${setter}: PROJ-42 の条件 「参照」"
detector_row 0 'an escaped quote before the key in a string' "{\"t\":\"a 5\\\" disk, ${setter}: AB-12 adds a check\"}"
detector_row 0 'halfwidth katakana' "${setter}: AB-12 see ﾕｰｻﾞｰ"
detector_row 0 'a glued sentence that ends a JSON string' "{\"body\":\"${setter}: AB-12の条件に従う。\"}"
detector_row 0 'the line in a JSON string behind an earlier field' "{\"t\":\"token: v:10, ${setter}: AB-12 adds a check\"}"
detector_row 0 'Tifinagh' "${setter}: PROJ-42 ⴰⵣⵓⵍ ⴼⵍⵍⴰⵡⵏ"

# Must still block: real secret shapes after the same key, and id-shaped values
# outside the narrow colon form.
prompt_case 2 'random value after the same key' "- setClientSecret: ${rnd}Zq 인수 조건"
prompt_case 2 'vendor token prefix after the same key' "- setClientSecret: ${pat} 인수 조건"
prompt_case 2 'id-shaped value in an env assignment' "${env_key}=ABC-1234"
prompt_case 2 'id-shaped value in a quoted JSON field' "{\"${json_key}\": \"ABC-1234\"}"
prompt_case 2 'id-shaped value in single quotes' "${pw}: 'ABC-1234'"
prompt_case 2 'random value in backticks' "${pw}: \`${rnd}Zq\`"
prompt_case 2 'lowercase id-shaped value' "${pw}: hunter-1234"
prompt_case 2 'mixed-case id-shaped value' "${pw}: Hunter-1234"
prompt_case 2 'id with a long digit run' "${pw}: AB-12345678"
prompt_case 2 'id with a long prefix' "${pw}: ABCDEFGHIJK-12"
prompt_case 2 'id with a trailing letter' "${pw}: ABC-123x"
prompt_case 2 'id with a leading zero number' "${pw}: ABC-0123 참고"
# The id shape alone is not enough: only a camelCase Secret name followed by
# prose qualifies. Other credential keys, and a YAML scalar, stay blocked.
prompt_case 2 'id shape under a password key, YAML scalar' "${pw}: ABC-2024"
prompt_case 2 'id shape under a password key, then prose' "${pw}: ABC-2024 참고"
prompt_case 2 'id shape under an env-style key in YAML' "  ${env_key}: ABC-2024"
prompt_case 2 'id shape under a lowercase secret key' "${json_key%Secret}_secret: ABC-2024 참고"
prompt_case 2 'id shape under a Secret name at line end' 'setClientSecret: ABC-2024'
prompt_case 2 'id shape under a Secret name before a comment' 'clientSecret: ABC-2024 # rotate'
prompt_case 2 'backticked id shape under a password key' "${pw}: \`ABC-2024\` 참고"
# The blocking side of each value limit, under a qualifying name and prose, so
# loosening any one of them fails here.
prompt_case 2 'eleven-character team key' "${setter}: WORKSPACESX-12 참고"
prompt_case 2 'seven-digit number' "${setter}: AB-1234567 참고"
prompt_case 2 'leading-zero number' "${setter}: AB-0123 참고"
prompt_case 2 'all-digit team key' "${setter}: 2024-1234 참고"
prompt_case 2 'lowercase id' "${setter}: ab-1234 참고"
prompt_case 2 'letters after the number' "${setter}: AB-1234X 참고"
prompt_case 2 'lowercase letter after the number' "${setter}: AB-1234x 참고"
prompt_case 2 'lowercase prefix before the id' "${setter}: xAB-1234 참고"
prompt_case 2 'backticked id ending in a period' "${setter}: \`AB-1234.\` 참고"
prompt_case 2 'backticked id ending in a paren' "${setter}: \`AB-1234)\` 참고"
prompt_case 2 'backticked id at line end' "${setter}: \`AB-1234\`"
prompt_case 2 'backticked id before a comment' "${setter}: \`AB-1234\` # rotate"
prompt_case 2 'backticked id in a flow mapping' "{${setter}: \`AB-1234\`, next: x}"
prompt_case 2 'number after the id' "${setter}: AB-1234 2024 참고"
prompt_case 2 'em dash after the id' "${setter}: AB-1234 — 참고"
prompt_case 2 'underscore before Secret' "${snake_setter}: AB-1234 참고"
prompt_case 2 'bare Secret name' "${bare_name}: AB-1234 참고"
prompt_case 2 'id in single quotes' "${setter}: 'AB-1234' 참고"
prompt_case 2 'id in double quotes' "${setter}: \"AB-1234\" 참고"
# What follows must be a word: a flow mapping, a comment or punctuation is not.
prompt_case 2 'flow mapping' "{${setter}: AB-1234, next: x}"
prompt_case 2 'slash comment' "${setter}: AB-1234 // rotate"
prompt_case 2 'semicolon comment' "${setter}: AB-1234 ; rotate"
prompt_case 2 'dash after the value' "${setter}: AB-1234 - rotate"
# A token after the id is not a sentence: hex, base64 or mixed, right after
# the id, after a word, inside a sentence, or glued to the id.
token_rows() { # $1 kind, $2 token
  prompt_case 2 "$1 after the id" "${setter}: AB-1234 $2"
  prompt_case 2 "$1 after a word" "${setter}: AB-1234 see $2"
  prompt_case 2 "$1 after a Korean particle" "${setter}: AB-1234의 $2 참고"
  detector_row 2 "$1 in a Japanese sentence" "${setter}: AB-1234の$2を参照する。"
  detector_row 2 "$1 after a Cyrillic word" "${setter}: AB-1234 смотри $2"
  prompt_case 2 "$1 glued to the id" "${setter}: AB-1234$2"
  detector_row 2 "$1 glued after a letter" "${setter}: AB-1234의$2"
}
token_rows hex "f0${rnd}"
token_rows base64 "dGhpc${rnd}9+/A=="
token_rows 'mixed token' "Zq${rnd}xK7pLm"
# Punctuation alone is not a sentence, and a sentence does not start with it.
prompt_case 2 'a full stop after the id' "${setter}: AB-1234 ."
prompt_case 2 'a full stop glued to the id' "${setter}: AB-1234. 참고"
prompt_case 2 'an ideographic full stop glued to the id' "${setter}: AB-1234。"
for tail in ' ...' ' !?' ' ()' ' 。' ' 、' ' …' ' «»' ' (see the notes)' ' 「参照」' '、参照する'; do
  detector_row 2 "punctuation after the id:$tail" "${setter}: AB-1234$tail"
done
# A sentence holds counts, versions and symbols in every script: a digit or a
# symbol is sentence text. The first three are ticket lines as their owner
# writes them; a count glued to a letter may start one.
prompt_case 0 'a count glued to a letter starts the sentence' "${setter}: 94S-2044 2차 수정"
prompt_case 0 'a count in a Korean sentence' "${setter}: AB-1234 PR 3개 머지"
prompt_case 0 'a version in a Korean sentence' "${setter}: AB-1234 v3.16.4 배포"
prompt_case 0 'a digit in an ASCII sentence' "${setter}: AB-1234 adds 2 checks"
prompt_case 0 'a digit in a glued Korean sentence' "${setter}: AB-1234의 조건 3개"
prompt_case 0 'an issue number and a version' "${setter}: PROJ-42 fixes #12 (v1.2)."
detector_row 0 'a digit in a Japanese sentence' "${setter}: AB-1234の第2条件"
detector_row 0 'a digit in a Chinese sentence' "${setter}: AB-1234的第2个条件"
detector_row 0 'a digit in a Cyrillic sentence' "${setter}: AB-1234 добавляет 2 проверки"
detector_row 0 'a digit in an accented sentence' "${setter}: AB-1234 décrit 2 critères"
detector_row 0 'a link, a path, a date and a short commit id' "${setter}: AB-1234 see https://example.test/owner/repo/pull/735, tests/run.sh, 2026-11-29 and $(printf 'c0%s' "$rnd" | cut -c1-12)"
detector_row 0 'a long word without a digit' "${setter}: AB-1234 see Datenschutzgrundverordnung here"
for sym in '#' = / _ '|' '$' '<' '>' '*' @ '{' '}' '[' ']' + '~' % '&' '^' '`' '"' '\'; do
  detector_row 0 "the symbol $sym in the sentence" "${setter}: AB-1234 see a${sym}b"
done
# The start stays strict: a number that no letter is glued to does not start
# a sentence, and neither does a count before a mark of a script.
detector_row 2 'a decimal number after the id' "${setter}: AB-1234 1.2 버전 배포"
detector_row 2 'a count before a mark of a script' "${setter}: AB-1234 2। 참고"
# What masks a sentence is a token in it: a long run of ASCII letters and
# digits. Each of the sentences above with one in it keeps masking.
hex40=$(printf '%s%s' "$rnd" "$rnd" | cut -c1-40)
b64=$(printf 'aB3d%s' "$(printf '%s' "$rnd" | base64 | cut -c1-28)")
mixed24=$(printf 'Zq%s' "$rnd" | cut -c1-24)
token_in() { # $1 kind, $2 token
  prompt_case 2 "$1 after a count glued to a letter" "${setter}: 94S-2044 2차 수정 $2"
  detector_row 2 "$1 in a count sentence" "${setter}: AB-1234 PR 3개 머지 $2"
  detector_row 2 "$1 in a version sentence" "${setter}: AB-1234 v3.16.4 배포 ($2)"
  detector_row 2 "$1 in an ASCII sentence" "${setter}: AB-1234 adds 2 checks to $2."
  detector_row 2 "$1 in a glued Korean sentence" "${setter}: AB-1234의 조건 3개 $2"
  prompt_case 2 "$1 next to an issue number" "${setter}: PROJ-42 fixes #12 (v1.2) with $2."
}
token_in 'forty hex characters' "$hex40"
token_in 'thirty-two base64 characters' "$b64"
token_in 'twenty-four mixed characters' "$mixed24"
# The limit, both sides: twenty characters with a digit among them. A name
# with a digit in it is shorter, and a long word has no digit.
detector_row 0 'nineteen hex characters' "${setter}: AB-1234 see $(printf 'f0%s' "$rnd" | cut -c1-19) here"
detector_row 2 'twenty hex characters' "${setter}: AB-1234 see $(printf 'f0%s' "$rnd" | cut -c1-20) here"
detector_row 0 'names with a digit in them' "${setter}: AB-1234 moves Base64Encoder and getUserById2 to OAuth2Client"
# In a glued word nothing parts a value from the text around it, so there the
# delimiters of a base64 value count into the run; a version does not make one.
detector_row 2 'a base64 value with its delimiters glued after a letter' "${setter}: AB-1234の$(printf 'aB3%s/xY7%s+Kq9%s' "$(printf '%s' "$rnd" | cut -c1-9)" "$(printf '%s' "$rnd" | cut -c10-18)" "$(printf '%s' "$rnd" | cut -c4-12)")を参照する。"
detector_row 0 'a version glued inside a sentence' "${setter}: AB-1234的v1.2.3版本"
# Characters that are neither a letter of a script nor a visible mark:
# invisible and format characters, lookalike digits and letters, numbers of
# any other kind, private-use characters, and the replacement character jq
# writes for bytes that are not UTF-8. Glued to the id or inside the
# sentence, each keeps masking.
not_text() { # $1 name, $2 the character as printf octal escapes
  ch=$(printf "$2")
  detector_row 2 "$1 glued to the id" "${setter}: AB-1234${ch}참고"
  detector_row 2 "$1 inside the sentence" "${setter}: AB-1234 참고${ch}한다"
}
not_text 'a zero-width space' '\342\200\213'
not_text 'a right-to-left override' '\342\200\256'
not_text 'a no-break space' '\302\240'
not_text 'a fullwidth digit' '\357\274\221'
not_text 'a fullwidth Latin letter' '\357\274\241'
not_text 'a fullwidth small Latin letter' '\357\275\201'
not_text 'a mathematical bold letter' '\360\235\220\200'
not_text 'a private-use character' '\356\200\200'
not_text 'the replacement character' '\357\277\275'
not_text 'a byte order mark' '\357\273\277'
not_text 'a variation selector with no symbol before it' '\357\270\217'
not_text 'a zero-width joiner' '\342\200\215'
not_text 'a soft hyphen' '\302\255'
not_text 'a word joiner' '\342\201\240'
not_text 'a blank Braille pattern' '\342\240\200'
not_text 'a halfwidth Hangul filler' '\357\276\240'
not_text 'a circled digit' '\342\221\240'
not_text 'a dingbat digit' '\342\235\266'
not_text 'a fraction' '\302\275'
not_text 'a superscript digit' '\302\262'
not_text 'a Roman numeral' '\342\205\243'
# A visible symbol or punctuation mark outside ASCII is sentence text like an
# ASCII one: it continues a sentence and starts none, and a token next to it
# keeps masking. A symbol may carry the variation selector that makes it an
# emoji.
symbol_rows() { # $1 name, $2 the character
  detector_row 0 "$1 inside the sentence" "${setter}: AB-1234 참고 $2 한다"
  detector_row 0 "$1 inside a glued sentence" "${setter}: AB-1234의 조건 $2 참고"
  detector_row 2 "$1 glued to the id" "${setter}: AB-1234${2}참고"
  detector_row 2 "$1 after the id" "${setter}: AB-1234 $2 참고"
  detector_row 2 "$1 next to a token" "${setter}: AB-1234 참고 $2 $hex40"
}
symbol_rows 'an arrow' '→'
symbol_rows 'a multiplication sign' '×'
symbol_rows 'a reference mark' '※'
symbol_rows 'a won sign' '₩'
symbol_rows 'a baht sign' '฿'
symbol_rows 'a check mark' '✅'
symbol_rows 'a squared unit' '㎡'
symbol_rows 'a fullwidth slash' '／'
symbol_rows 'a postal mark' '〒'
symbol_rows 'an emoji' "$(printf '\360\237\224\221')"
symbol_rows 'an emoji with its variation selector' "$(printf '\342\232\240\357\270\217')"
prompt_case 0 'an arrow and a check mark in the sentence' "${setter}: AB-1234 A안 → B안 변경 ✅"
prompt_case 2 'a zero-width space glued to the id' "${setter}: AB-1234$(printf '\342\200\213')참고"
prompt_case 2 'the replacement character in the sentence' "${setter}: AB-1234 참고$(printf '\357\277\275')한다"
# Bytes that are not UTF-8 reach the detector from tool output as they are,
# while jq turns them into U+FFFD on the way into a hook, so these rows go to
# the detector alone.
raw_row() { # $1 label, $2 what follows the id, as a printf format
  detector_row 2 "$1" "$(printf "%s: AB-1234$2" "$setter")"
}
raw_row 'a stray continuation byte glued to the id' '\200abc'
raw_row 'a stray continuation byte in a word' ' abc\200def'
raw_row 'a character cut off at the line end' ' abc \352\260'
raw_row 'a lead byte before an ASCII letter' ' \352\260a'
raw_row 'an overlong two-byte form' ' abc\300\257'
raw_row 'an overlong three-byte form' ' abc\340\200\257'
raw_row 'a surrogate' ' abc\355\240\200'
raw_row 'a code point past U+10FFFF' ' abc\364\220\200\200'
raw_row 'a byte no UTF-8 text holds' ' abc\377'
raw_row 'a stray byte inside a glued word' '\354\235\230\200abc'
raw_row 'a stray byte after a glued word' '\354\235\230 abc\200def'
# Inside a string the sentence ends where the string ends it, at an escaped
# line break or at its closing quote, and what follows is not read. Anywhere
# else a quote or a backslash is a symbol and the whole line is read, so a
# token behind either keeps masking.
prompt_case 2 'an escaped line break outside a string' "${setter}: AB-1234 see\\nf0${rnd}"
prompt_case 2 'a quoted token after the sentence' "${setter}: AB-1234 see \"f0${rnd}\""
detector_row 2 'a closing quote outside a string' "${setter}: AB-1234 see\", f0${rnd}"
detector_row 2 'an escaped line break outside a string, glued' "${setter}: AB-1234の条件\\nf0${rnd}"
detector_row 0 'a quote inside the sentence' "${setter}: AB-1234 see\"x"
detector_row 0 'a backslash inside the sentence' "${setter}: AB-1234 see\\x"
prompt_case 0 'an escaped digit in a string' "{\"t\":\"${setter}: AB-1234 see\\u0033\"}"
detector_row 2 'an escaped tab in a string' "{\"t\":\"${setter}: AB-1234 see\\tf0${rnd}\"}"
detector_row 2 'an escaped quote in a string' "{\"t\":\"${setter}: AB-1234 see \\\"f0${rnd}\\\"\"}"
detector_row 2 'an escaped backslash in a string' "{\"t\":\"${setter}: AB-1234 see\\\\nf0${rnd}\"}"
detector_row 0 'an escaped digit in a glued sentence in a string' "{\"t\":\"${setter}: AB-1234の条件\\u0033\"}"
detector_row 2 'an escaped tab in a glued sentence in a string' "{\"t\":\"${setter}: AB-1234の条件\\tf0${rnd}\"}"
detector_row 0 'a token on the next line of a string' "{\"body\":\"${setter}: AB-12 adds a check.\\nf0${rnd}\"}"
detector_row 0 'a token on the next line of a string, glued' "{\"body\":\"${setter}: AB-12の条件に従う。\\nf0${rnd}\"}"
detector_row 0 'a token in the next member' "{\"a\":\"${setter}: AB-12 adds a check\",\"b\":\"f0${rnd}\"}"
detector_row 0 'a token in the next member, glued' "{\"a\":\"${setter}: AB-12の条件に従う。\",\"b\":\"f0${rnd}\"}"
# Backticks hold the id alone: text glued to it inside them is part of a
# literal, and the sentence comes after the closing backtick.
prompt_case 2 'text glued to the id inside backticks' "${json_key}: \`PROJ-42の条件\`"
detector_row 2 'text glued to the id inside backticks, then a sentence' "${json_key}: \`PROJ-42の条件\` です"
detector_row 2 'a particle glued to the id inside backticks' "${json_key}: \`AB-12의\` 참고"
# After a glued word, an ASCII mark opens a comment or the next field, as it
# does right after the id; a mark of a script goes on with the sentence.
prompt_case 2 'semicolon comment after a glued particle' "${setter}: AB-1234의 ; rotate"
detector_row 2 'dash after a glued particle' "${setter}: AB-1234의 - rotate"
detector_row 2 'parenthesis after a glued particle' "${setter}: AB-1234의 (참고)"
detector_row 2 'comma after a glued word' "${setter}: AB-1234의, 참고"
# A bracket that closed the value token is not dropped after a glued word:
# a flow mapping or a list that ends there holds a value, not a sentence.
prompt_case 2 'a flow mapping that ends at a glued word' "{${setter}: AB-1234의}"
detector_row 2 'a list that ends at a glued word' "[${setter}: AB-1234의]"
detector_row 2 'a parenthesis that ends at a glued word' "(${setter}: AB-1234의)"
# Whether the key sits inside a string is counted on the whole line, also
# when an earlier field on it was read first.
detector_row 2 'a quote after the sentence, behind an earlier quoted field' "\"a\": \"token: v:10\" , ${setter}: AB-1234 see\" f0${rnd}"
# A sentence is short. One that has not ended after 4096 bytes keeps masking,
# so the work for one key does not grow with the line it is on.
words() { awk -v n="$1" 'BEGIN { for (i = 0; i < n; i++) printf " word" }'; }
detector_row 0 'a sentence just under the limit' "${setter}: AB-12$(words 800)"
detector_row 2 'a sentence over the limit' "${setter}: AB-12$(words 900)"
detector_row 2 'a glued run over the limit' "${setter}: AB-12$(awk 'BEGIN { for (i = 0; i < 1400; i++) printf "\354\235\230" }')"
detector_row 2 'a glued run over the limit before a line break in a string' "{\"t\":\"${setter}: AB-12$(awk 'BEGIN { for (i = 0; i < 1400; i++) printf "\354\235\230" }')\\n2\"}"
detector_row 0 'a short sentence in a long JSON string' "{\"b\":\"${setter}: AB-12 adds a check.\\n$(words 1200)\"}"
detector_row 0 'a glued word and a sentence under the limit together' "${setter}: AB-12$(awk 'BEGIN { for (i = 0; i < 600; i++) printf "\354\235\230" }')$(words 400)"
detector_row 2 'a glued word and a sentence over the limit together' "${setter}: AB-12$(awk 'BEGIN { for (i = 0; i < 800; i++) printf "\354\235\230" }')$(words 400)"
detector_row 2 'an escaped quote that carries a sentence over the limit in a string' "{\"b\":\"${setter}: AB-12$(words 819) \\\"x\"}"
detector_row 0 'a sentence of the limit that ends a string' "{\"b\":\"${setter}: AB-12$(words 819) x\"}"
detector_row 0 'a sentence of the limit before a line break in a string' "{\"b\":\"${setter}: AB-12$(words 819) x\\n2\"}"
detector_row 2 'a sentence one byte over the limit that ends a string' "{\"b\":\"${setter}: AB-12$(words 819) xy\"}"
detector_row 2 'a backslash that ends a glued word in a string' "{\"t\":\"${setter}: AB-1234の条件\\ f0${rnd}\"}"
# A digit is a digit in every script, and a block that holds a script also
# holds numbers and characters that show nothing: neither is text.
wide_rows() { # $1 name, $2 the character
  detector_row 2 "$1 glued to the id" "${setter}: AB-1234$2"
  detector_row 2 "$1 in the sentence" "${setter}: AB-1234 참고 $2 한다"
}
wide_rows 'an Arabic-Indic digit' '٣'
wide_rows 'a Devanagari digit' '३'
wide_rows 'a Thai digit' '๓'
wide_rows 'an Ethiopic number' '፫'
wide_rows 'the ideographic zero' '〇'
wide_rows 'a circled number' '㉑'
wide_rows 'a Hangul filler' "$(printf '\343\205\244')"
wide_rows 'an Arabic letter mark' "$(printf '\330\234')"
prompt_case 2 'an Arabic-Indic digit glued to the id' "${setter}: AB-1234٣"
prompt_case 2 'a Hangul filler in the sentence' "${setter}: AB-1234 참고$(printf '\343\205\244')한다"
# A combining mark or a modifier symbol continues a sentence too, and starts none.
detector_row 2 'a combining mark glued to the id' "${setter}: AB-1234$(printf '\314\201')abc"
detector_row 2 'a combining mark after the id' "${setter}: AB-1234 $(printf '\314\201')abc"
detector_row 2 'a modifier symbol after the id' "${setter}: AB-1234 $(printf '\313\202') abc"
detector_row 2 'a modifier symbol glued to the id' "${setter}: AB-1234$(printf '\313\202')abc"
detector_row 0 'a combining mark inside a word' "${setter}: AB-1234 de$(printf '\314\201')crit"
# The punctuation of a script is a mark like the ASCII marks: alone it is no
# sentence, and no sentence starts with it.
prompt_case 2 'a Devanagari full stop after the id' "${setter}: AB-1234 ।"
for tail in ' ،' '・参照' ' ؟ نص' '।'; do
  detector_row 2 "script punctuation after the id:$tail" "${setter}: AB-1234$tail"
done

mask_case 'ticket id stays, real value is masked' \
  "setClientSecret: 94S-1654 adds a check
api_secret: ${rnd}Zq" '94S-1654' "${rnd}Zq"
mask_case 'backticked ticket id stays, real value is masked' \
  "clientSecret: \`WERFT-9\` follow-up
api_secret: ${rnd}Zq" 'WERFT-9' "${rnd}Zq"
mask_case 'id shape in a YAML password field is masked' \
  "${pw}: ABC-2024" '' 'ABC-2024'
mask_case 'env assignment of an id-shaped value is masked' \
  "${env_key}=ABC-1234" '' 'ABC-1234'

mask_case 'a token after the id: the id is masked' \
  "${setter}: PROJ-42 f0${rnd}" '' 'PROJ-42'
mask_case 'a token glued to the id is masked' \
  "${setter}: PROJ-42f0${rnd}" '' "f0${rnd}"
mask_case 'a count and a version in the sentence: id stays, real value is masked' \
  "${setter}: 94S-2044 2차 수정, v3.16.4 배포
api_secret: ${rnd}Zq" '94S-2044' "${rnd}Zq"
mask_case 'a token in the same sentence: the id is masked' \
  "${setter}: 94S-2044 2차 수정 ${hex40}" '' '94S-2044'
mask_case 'the line in a JSON string: id stays, real value is masked' \
  "{\"body\":\"- ${setter}: 94S-1650의 수용 조건을 따른다.\\n\"}
api_secret: ${rnd}Zq" '94S-1650' "${rnd}Zq"

# The detector alone, on every single-line row above. It must agree with the
# hooks, and give the same verdicts in every locale and awk.
SOURCE=${AGENT_GUARD_UNIT_SOURCE:-"$ROOT/plugins/agent-guard/bin/agent-guard"}
sh "$ROOT/tests/helpers/extract-functions.sh" "$SOURCE" "$CASE" \
  secretish_env_values frame_plaintext_leaf || exit 1
# verdicts AWK_DIR LOCALE: the expected status of each row and whether the
# detector kept or masked it, pass rows first. A record is one quoted value;
# a detector that fails, warns or prints anything else gives neither verdict.
verdicts() (
  PATH="$1:$PATH"
  LC_ALL=$2 LANG=$2
  export LC_ALL LANG
  . "$CASE/secretish_env_values.sh"
  . "$CASE/frame_plaintext_leaf.sh"
  for expected in 0 2; do
    while IFS= read -r line; do
      verdict=error
      if record=$(printf '%s' "$line" | frame_plaintext_leaf | secretish_env_values json 2>"$CASE/detector-stderr") \
          && [ ! -s "$CASE/detector-stderr" ]; then
        case $record in
          '') verdict=kept ;;
          '"'*'"') verdict=masked ;;
        esac
      fi
      printf '%s %s\n' "$expected" "$verdict"
    done <"$CASE/rows-$expected"
  done
) 2>/dev/null
mkdir "$CASE/default-bin"
verdicts "$CASE/default-bin" C >"$CASE/verdicts"
cat "$CASE/labels-0" "$CASE/labels-2" >"$CASE/labels"
kept=0
masked=0
while IFS= read -r verdict <&3 && IFS= read -r label <&4; do
  case $verdict in
    '0 kept') kept=$((kept + 1)) ;;
    '2 masked') masked=$((masked + 1)) ;;
    *) bad "detector: $label: expected and got $verdict" ;;
  esac
done 3<"$CASE/verdicts" 4<"$CASE/labels"
# Both sides must hold real rows, or agreement says nothing.
if [ "$kept" -ge 40 ] && [ "$masked" -ge 150 ]; then
  ok "detector: $kept rows kept and $masked masked, as the hooks did"
else
  bad "detector: only $kept rows kept and $masked masked"
fi
for locale in C.UTF-8 en_US.UTF-8; do
  verdicts "$CASE/default-bin" "$locale" >"$CASE/verdicts-variant"
  if cmp -s "$CASE/verdicts" "$CASE/verdicts-variant"; then
    ok "detector: $locale gives the same verdicts as C"
  else
    bad "detector: $locale gives different verdicts from C"
  fi
done
compared=0
for variant in mawk gawk 'busybox awk'; do
  command -v "${variant%% *}" >/dev/null 2>&1 || continue
  mkdir "$CASE/awk-bin"
  printf '#!/bin/sh\nexec %s "$@"\n' "$variant" >"$CASE/awk-bin/awk"
  chmod +x "$CASE/awk-bin/awk"
  verdicts "$CASE/awk-bin" C >"$CASE/verdicts-variant"
  rm -rf "$CASE/awk-bin"
  compared=$((compared + 1))
  if cmp -s "$CASE/verdicts" "$CASE/verdicts-variant"; then
    ok "detector: $variant gives the same verdicts as the default awk"
  else
    bad "detector: $variant gives different verdicts from the default awk"
  fi
done
printf '# awk variants compared: %s\n' "$compared"
if [ "${AGENT_GUARD_TEST_REQUIRE_AWK_VARIANTS:-0}" = 1 ] && [ "$compared" -ne 3 ]; then
  bad "expected mawk, gawk and busybox awk, compared $compared"
fi

printf '%s issue-reference checks, %s failed\n' "$((pass + fail))" "$fail"
[ "$fail" -eq 0 ]
