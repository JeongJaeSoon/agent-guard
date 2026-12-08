#!/bin/sh
# Direct contract for the compact token records of detect_output_secret_records:
# the JWT records, then the bearer records, each as a JSON string, in the
# order they occur, whatever else the output holds. The scanner is a stub that
# reports nothing and the env heuristic is off, so every record comes from the
# two token rules. Expected records are built from the generated tokens, not
# by running the rules.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
SOURCE=${AGENT_GUARD_UNIT_SOURCE:-"$ROOT/plugins/agent-guard/bin/agent-guard"}
CASE=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-unit-token-records.XXXXXX")
trap 'rm -rf "$CASE"' 0
sh "$ROOT/tests/helpers/extract-functions.sh" "$SOURCE" "$CASE" mktemp_files mktemp_file
# The detector body is a subshell: from its definition line to the first ")".
# It is in the CLI or in a code module beside it, as extract-functions.sh reads.
set -- "$SOURCE"
for lib in "$(dirname -- "$SOURCE")"/lib/*.sh; do
  if [ -f "$lib" ]; then set -- "$@" "$lib"; fi
done
awk '
  $0 == "detect_output_secret_records() (" { starts++; copying=1 }
  copying { print }
  copying && $0 == ")" { ends++; copying=0 }
  END { if (starts != 1 || ends != 1 || copying) exit 1 }
' "$@" >"$CASE/detect.sh" || { printf 'not ok - cannot isolate detect_output_secret_records exactly once\n'; exit 1; }
sh -n "$CASE/detect.sh"
. "$CASE/mktemp_files.sh"
. "$CASE/mktemp_file.sh"
. "$CASE/detect.sh"
unset AGENT_GUARD_RUNDIR
mkdir "$CASE/scan" "$CASE/tmp"
TMPDIR=$CASE/tmp
: >"$CASE/gitleaks.toml"
cat >"$CASE/gitleaks" <<'EOF'
#!/bin/sh
cat >/dev/null
while [ "$#" -gt 0 ]; do
  [ "$1" != --report-path ] || { printf '[]\n' >"$2"; exit 0; }
  shift
done
exit 2
EOF
chmod +x "$CASE/gitleaks"
GITLEAKS_READY_BIN=$CASE/gitleaks GITLEAKS_CONFIG=$CASE/gitleaks.toml
GITLEAKS_HOOK_INPUT_FLAG=--ignore-gitleaks-allow
output_scan_input_exceeds_cap() { return 1; }
gitleaks_hook_scan_dir() { GITLEAKS_HOOK_CWD=$CASE/scan GITLEAKS_HOOK_CONFIG=$GITLEAKS_CONFIG; }
gitleaks_hook_scan_refusal() { :; }
gitleaks_helper_selected() { return 1; }
known_value_redact_enabled() { return 1; }

pass=0 fail=0
# $1 name, $2 expected status; the response is in input, the records in
# expected. No temp file may be left behind.
check() {
  status=0
  detect_output_secret_records "$(cat "$CASE/input")" no >"$CASE/actual" 2>"$CASE/error" || status=$?
  if [ "$status" -eq "$2" ] && cmp -s "$CASE/expected" "$CASE/actual" && [ ! -s "$CASE/error" ] \
    && [ -z "$(ls -A "$CASE/tmp")" ]; then
    pass=$((pass + 1)); printf 'ok - %s\n' "$1"
  else
    fail=$((fail + 1)); printf 'not ok - %s (status %s)\n' "$1" "$status"
  fi
}
# $1 stdout, $2 stderr: a Bash tool response.
response() { jq -nc --arg o "$1" --arg e "$2" '{stdout:$o,stderr:$e,interrupted:false}' >"$CASE/input"; }
records() { : >"$CASE/expected"; for r do printf '"%s"\n' "$r" >>"$CASE/expected"; done; }

seed=$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')
jw1="eyJ${seed}a.eyJ${seed}b.${seed}c" jw2="eyJ-${seed}_x.eyJ${seed}y.z${seed}"
br1="Zq${seed}" br2="Rw/${seed}+=" br3="Tx~${seed}.9"

response "id=${jw1} done" "retry ${jw2}"
records "$jw1" "$jw2"
check 'JWT-only output gives each JWT in order' 0

response "Authorization: Bearer ${br1}
x-auth: BEARER ${br2}" "bearer   ${br3} and Bearer short7"
records "$br1" "$br2" "$br3"
check 'bearer-only output gives each long bearer token in order, any case' 0

tab=$(printf '\t')
response "Authorization: Bearer${tab}${br1}
x-auth: bearer ${tab}${br2}" "BEARER${tab}${tab}${br3} and Bearer${tab}short7"
records "$br1" "$br2" "$br3"
check 'a tab, alone or after a space, separates bearer from its token too' 0

response "bearert${seed} bearer\\${seed} Bearer\\t${br1}" ''
records
check 'a t or a backslash after bearer is no separator' 0

response "Bearer ${br1}
id=${jw1}" "Authorization: Bearer ${jw2}"
records "$jw1" "$jw2" "$br1" "$jw2"
check 'both: every JWT record comes before every bearer record' 0

response 'total 0
drwxr-xr-x  2 user  staff  64 a bearer of news' ''
records
check 'neither gives no record' 0

printf '{"stdout":"Bearer %s' "$br1" >"$CASE/input"
records
check 'malformed response JSON fails with no record' 1

printf '{"stdout":"Bearer %s \377\376 id=%s","stderr":"\\u00e9 Bearer %s"}' "$br1" "$jw1" "$br2" >"$CASE/input"
records "$jw1" "$br1" "$br2"
check 'invalid bytes around the tokens leave the same records' 0

jq -nc --arg s "$seed" '[range(0; 2000) | "line \(.) Bearer Zq\($s)n\(.)" + (if . % 3 == 0 then " eyJ\($s)a.eyJ\($s)b.n\(.)" else "" end)] as $l
  | {stdout: ($l[0:1000] | join("\n")), stderr: ($l[1000:] | join("\n")), interrupted: false}' >"$CASE/input"
awk -v s="$seed" 'BEGIN {
  for (i = 0; i < 2000; i += 3) printf "\"eyJ%sa.eyJ%sb.n%d\"\n", s, s, i
  for (i = 0; i < 2000; i++) printf "\"Zq%sn%d\"\n", s, i
}' >"$CASE/expected"
check 'large output keeps every record in order' 0

printf 'passed: %s; failed: %s\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
