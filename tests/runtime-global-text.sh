#!/bin/sh
# Source text that merely names a runtime environment object (`process.env.X`,
# `import.meta.env`, `Bun.env`, `Deno.env`), a jq field (`"\(.key)"`) or a jq env
# member (`env.HOME`) is not a protected-file read. The hook-only checks are never executed. Controls: a file
# that really has the runtime-global name, a path-shaped name and the plain
# protected files must stay blocked, and the leak control proves the harness can
# see a canary when the same text is a file operand.
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
BIN=${AGENT_GUARD_TEST_BINARY:-$ROOT/plugins/agent-guard/bin/agent-guard}
CASE=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-runtime-global.XXXXXX") || exit 1
trap 'rm -rf "$CASE"' 0 HUP INT TERM
export AGENT_GUARD_LOG_MODE=off AGENT_GUARD_RELEASE_CHECK=off
export AGENT_GUARD_GITLEAKS_BIN="$ROOT/tests/fixtures/mock-gitleaks"
# A looser setting reaches agent-facing commands only from the personal
# settings file; the shim writes each call's settings under this HOME.
export HOME="$CASE/home"
mkdir -p "$HOME"
export AG_TEST_CLI="$BIN" AG_TEST_HOME_ROOT="$CASE"
BIN="$ROOT/tests/helpers/agent-guard-personal"
canary=agcanary$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')

# W holds no runtime-global-named file; X holds one of each name; Y has them
# one directory down.
W="$CASE/w" X="$CASE/x" Y="$CASE/y"
mkdir -p "$W" "$X" "$Y/sub"
printf 'VALUE=%s\n' "$canary" >"$W/.env"
printf '{"key":"%s"}\n' "$canary" >"$W/server.key"
for f in process.env process.env.local import.meta.env Bun.env Deno.env; do
  printf 'VALUE=%s\n' "$canary" >"$X/$f"
  printf 'VALUE=%s\n' "$canary" >"$Y/sub/$f"
done
printf '{"a":1}\n' >"$W/data.json"

pass=0 fail=0 n=0
ok() { pass=$((pass + 1)); printf 'ok - %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'not ok - %s\n' "$1"; }

gate() { # $1 workdir, $2 command
  n=$((n + 1))
  jq -nc --arg c "$2" --arg d "$1" \
    '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}' \
    | "$BIN" hook-pre-tool >/dev/null 2>"$CASE/err"
}

check() { # $1 expected status, $2 workdir, $3 command
  gate "$2" "$3"
  status=$?
  if [ "$status" -eq "$1" ]; then
    ok "runtime global $n: expected $1"
  else
    bad "runtime global $n: expected $1 got $status: $3"
    sed 's/^/  stderr: /' "$CASE/err"
  fi
}

# Source text in a directory that holds no file of that name.
check 0 "$W" "node -e 'console.log(process.env.HOME)'"
check 0 "$W" 'node -e "console.log(process.env.PORT ?? 3000)"'
check 2 "$W" "node -e 'const {PORT} = process.env; console.log(PORT)'"
check 2 "$W" "node -e 'console.log(process.env)'"
check 2 "$W" "node -e 'console.log(JSON.stringify(process.env))'"
check 2 "$W" "node -e 'console.log({...process.env})'"
check 2 "$W" 'deno eval "console.log(Deno.env.toObject())"'
check 2 "$W" "bun -e 'console.log(Bun.env.valueOf())'"
check 2 "$W" "node -e 'console.log(process.env.valueOf())'"
check 2 "$W" 'echo "a\"b"; cat process.env.A'
check 0 "$W" "node -e 'console.log(process.env.PORT.toString())'"
# An object-level method hands back the whole environment at any chain length,
# and when it is only referenced and called later.
check 2 "$W" "deno eval 'console.log(Deno.env.toObject.call(null))'"
check 2 "$W" "deno eval 'console.log(Deno.env[\"toObject\"].call(null))'"
check 2 "$W" "deno eval 'const f = Deno.env.toObject; console.log(f())'"
check 2 "$W" "node -e 'const f = process.env.valueOf; console.log(f.call(process))'"
check 2 "$W" "bun -e 'console.log(Bun.env.entries.call(null))'"
# A quoted word with no code in it may be a file operand; only the pattern of a
# grep-family command is text.
check 2 "$W" "tar -xOf config.tar 'process.env.PORT'"
check 2 "$W" "tar -xOf config.tar \"process.env.PORT\""
check 2 "$W" "cat 'process.env.PORT'"
check 2 "$W" "grep -f 'process.env.PORT' data.json"
check 2 "$W" "grep -e x 'process.env.PORT'"
check 2 "$W" "grep -n x | tar -xOf config.tar 'process.env.PORT'"
check 0 "$W" "grep -n 'process.env.PORT' data.json"
check 0 "$W" "rg -n \"process.env.PORT\" ."
check 0 "$W" "grep -rn 'import.meta.env.DEV' . | wc -l"
check 0 "$W" "deno eval \"console.log(Deno.env.get('PORT'))\""
check 2 "$W" "cat <<EOF
it's
EOF
cat Bun.env.x"
check 2 "$W" "cat process.env.PORT"
check 2 "$W" "echo process.env.PORT"

# The body of a heredoc that is an interpreter's program is program text.
check 0 "$W" "node <<'EOF'
console.log(process.env.ROUTE)
EOF"
check 0 "$W" "node - <<EOF
const r = process.env.ROUTE ?? 'home';
console.log(r, process.env['PORT'])
EOF"
check 0 "$W" "bun run - <<'EOF'
console.log(Bun.env.PORT, import.meta.env.DEV)
EOF"
check 0 "$W" "deno run - <<-'EOF'
	console.log(Deno.env.get('HOME'))
	EOF
ls"
check 0 "$W" "python3 - <<'EOF'
print(1 if process.env.ROUTE else 0)
EOF"
# Controls: a real file of that name, a quoted or path-shaped name in the body,
# a whole-environment dump, a body that runs a substitution, a heredoc that is
# not the program of an interpreter alone on its line, and any name outside
# the body stay blocked.
check 2 "$X" "node <<'EOF'
console.log(process.env.local)
EOF"
check 2 "$W" "node <<'EOF'
require('fs').readFileSync('process.env.local')
EOF"
check 2 "$W" "node <<'EOF'
require('fs').readFileSync('/tmp/x/ process.env.ROUTE', 'utf8')
EOF"
check 2 "$W" "node <<'EOF'
const p = \`/tmp/x/ process.env.ROUTE\`
EOF"
check 2 "$W" "node <<'EOF'
// it's process.env.ROUTE
EOF"
check 2 "$W" "node <<'EOF'
/\"/; require('fs').readFileSync(\"/tmp/x/ process.env.PORT\"); /\"/
EOF"
check 2 "$W" "node <<'EOF'
require('fs').readFileSync('./process.env.local')
EOF"
check 2 "$W" "node <<'EOF'
console.log(JSON.stringify(process.env))
EOF"
check 2 "$W" "node <<EOF
console.log(process.env.A, \"\$(cat process.env.B)\")
EOF"
check 2 "$W" "node app.js <<'EOF'
process.env.PORT
EOF"
check 2 "$W" "node <<'EOF' > out.js
console.log(process.env.PORT)
EOF"
check 2 "$W" "cat <<'EOF' | sh
cat process.env.PORT
EOF"
check 2 "$W" "node <<'EOF'
console.log(process.env.PORT)
EOF
cat process.env.PORT"
check 2 "$W" "cat process.env.PORT; node <<'EOF'
console.log(process.env.PORT)
EOF"
check 2 "$W" "node <<'EOF'
console.log(process.env.PORT)"
check 0 "$W" "node -e 'console.log(process.env[\"NODE_ENV\"])'"
check 0 "$W" "bun -e 'console.log(Bun.env.PORT)'"
check 0 "$W" "deno eval 'console.log(Deno.env.get(\"HOME\"))'"
check 0 "$W" "node --input-type=module -e 'console.log(import.meta.env.DEV)'"
check 0 "$W" "cd $W && node -e 'console.log(process.env.HOME)'"
check 0 "$W" "node -e 'console.log(process.env.A, process.env.B)' && ls"
check 0 "$W" "echo 'uses process.env.PORT' | wc -l"
check 0 "$W" "python3 -c 'import os; print(\"process.env.PORT\")'"
# A quoted file operand is not text however the word looks; only a command
# known to treat the word as text qualifies.
check 2 "$W" "tar -xOf /dev/stdin 'process.env.PORT '"
check 2 "$W" "tar -xOf /dev/stdin ' process.env.PORT'"
check 2 "$W" "tar -xOf a.tar 'x process.env.PORT y'"
check 2 "$W" "tar -xOf a.tar 'f(process.env.PORT)'"
check 2 "$W" "unzip -p a.zip 'process.env.PORT '"
check 2 "$W" "7z x -so a.7z 'process.env.PORT '"
check 2 "$W" "bsdtar -xOf a.tar 'process.env.PORT '"
check 2 "$W" "node app.js -e 'process.env.PORT '"
# echo and printf output that becomes a file operand is not text.
check 2 "$W" "echo 'process.env.PORT ' | xargs -I{} tar -xOf config.tar '{}'"
check 2 "$W" "printf '%s' 'process.env.PORT ' | xargs tar -xOf config.tar"
check 2 "$W" "echo 'process.env.PORT ' | wc -l | xargs tar -xOf config.tar"
check 2 "$W" "tar -xOf config.tar \"\$(echo 'process.env.PORT ')\""
check 2 "$W" "(echo 'process.env.PORT ') | xargs tar -xOf config.tar"
check 0 "$W" "echo 'process.env.PORT' | sort | uniq -c"
check 0 "$W" "echo 'process.env.PORT' || ls"
check 2 "$W" "env X=1 tar -xOf a.tar 'process.env.PORT '"
check 2 "$W" "command tar -xOf a.tar 'process.env.PORT '"
check 0 "$W" "env NODE_ENV=test node -e 'console.log(process.env.PORT)'"
check 0 "$W" "command node -e 'console.log(process.env.PORT)'"

# A jq field chain inside a string interpolation is program text.
check 0 "$W" "jq -r 'to_entries[] | \"\\(.key) \\(.value)\"' data.json"
check 0 "$W" "jq -c '.[] | \"k=\\(.key)\"' data.json"
check 0 "$W" "jq -r '.a | tostring | \"\\(.) \\(.key)\"' data.json"

# A jq env member names an environment variable. Run each allowed filter next
# to a file of the same name: jq must print the variable, never the file.
E="$CASE/e"
mkdir -p "$E"
printf '%s\n' "$canary" >"$E/env.HOME"
jqe_lines_filter='{m: 1,
  t: env.HOME}'
for f in "env.HOME" "{v: env.HOME}" "\"\\(env.HOME)/x\"" "$jqe_lines_filter"; do
  check 0 "$E" "jq -nc '$f'"
  out=$(cd "$E" && HOME=/agent-guard-home jq -nc "$f" 2>&1)
  case "$out" in
    *"$canary"*) bad "jq env member read the file: $f" ;;
    *agent-guard-home*) ok "jq env member prints the variable: $f" ;;
    *) bad "jq env member output unexpected: $f: $out" ;;
  esac
done
check 2 "$E" "jq -R . env.HOME"
check 2 "$E" "jq -n 'env.HOME' env.HOME"
check 2 "$E" "jq -n --rawfile s env.HOME '\$s'"
# The whole environment stays behind its own deny pattern.
check 2 "$E" "jq -n env"
leak=$(cd "$E" && jq -R . env.HOME 2>/dev/null)
case "$leak" in
  *"$canary"*) ok "leak control: jq reading the env-named file shows the canary" ;;
  *) bad "leak control: jq canary missing" ;;
esac

# The same member in a jq that the field-name rewrite cannot read in full: in
# a command substitution, a function body, after an assignment or a sourced
# script. It passes where no env-named file exists (W), and run next to one
# (E) it still prints the variable, never the file. A filter over several
# lines is read in full now, so it is among the plain filters above.
printf ':\n' >"$E/lib.sh"
jqe_sub='x=$(jq -nc --arg m "$1" '\''{m: $m, t: env.HOME}'\''); printf "%s\n" "$x"'
jqe_dq='x="$(jq -nc '\''env.HOME'\'')"; printf "%s\n" "$x"'
jqe_assign='LC_ALL=C jq -nc '\''env.HOME'\'''
jqe_fn='. ./lib.sh
send() {
  out=$(jq -nc --arg m "$1" '\''{m: $m, t: env.HOME}'\'')
  printf "%s\n" "$out"
}
send a
sleep 0
send b'
jqe_forms='x=$(jq -nc '\''[env["HOME"], $ENV.HOME, $ENV["HOME"], env.HOME]'\''); printf "%s\n" "$x"'
for c in "$jqe_sub" "$jqe_dq" "$jqe_assign" "$jqe_fn" "$jqe_forms"; do
  check 0 "$W" "$c"
  check 2 "$E" "$c"
  out=$(cd "$E" && HOME=/agent-guard-home sh -c "$c" 2>&1)
  case "$out" in
    *"$canary"*) bad "jq env member read the file: $c" ;;
    *agent-guard-home*) ok "jq env member prints the variable: $c" ;;
    *) bad "jq env member output unexpected: $c: $out" ;;
  esac
done
# A file named like the member, in any case, or one where a static cd lands,
# keeps the block; so does a cd the text cannot resolve.
U="$CASE/u" V="$CASE/v"
mkdir -p "$U" "$V/sub" "$V/other"
printf '%s\n' "$canary" >"$U/ENV.Home"
printf '%s\n' "$canary" >"$V/sub/env.HOME"
check 2 "$U" "$jqe_sub"
check 0 "$V" "cd ./other; f() { jq -nc 'env.HOME'; }"
check 2 "$V" "cd ./sub; f() { jq -nc 'env.HOME'; }"
check 2 "$V" "cd \"\$D\"; f() { jq -nc 'env.HOME'; }"
# A real env file as an input operand or an option value, a filter that a
# -f option turns into a file, and the name outside the filter stay blocked
# where no such file exists yet.
for c in \
  'x=$(jq -R . env.HOME)' \
  "x=\$(jq -n 'env.HOME' env.HOME)" \
  "x=\$(jq -n 'env.HOME' < env.HOME)" \
  "x=\$(jq -n --rawfile s env.HOME 'env.HOME')" \
  "x=\$(jq -n --slurpfile s env.HOME 'env.HOME')" \
  "x=\$(jq -n --argfile s env.HOME 'env.HOME')" \
  "x=\$(jq -n -f env.HOME)" \
  "x=\$(jq -n --from-file env.HOME)" \
  "x=\$(jq -n 'env.HOME' -f prog.jq)" \
  "x=\$(jq -nf 'env.HOME')" \
  "x=\$(jq -n 'env.HOME'); cat env.HOME" \
  "f() { jq -n 'env.HOME'; cat 'env.HOME'; }" \
  "x=\$(jq -n 'import \"env.HOME\" as e; e')" \
  "x=\$(jq -n 'x/env.HOME')"; do
  check 2 "$W" "$c"
done
# A word that may put another jq in its place, or move the filter, keeps it.
for c in \
  "jq() { cat \"\$@\"; }; x=\$(jq 'env.HOME')" \
  "alias jq=cat; x=\$(jq 'env.HOME')" \
  "hash -p /bin/cat jq; x=\$(jq 'env.HOME')" \
  "x=\$(PATH=. jq -n 'env.HOME')" \
  "x=\$(./jq -n 'env.HOME')" \
  "x=\$(xargs jq -n 'env.HOME')" \
  "eval \"x=\\\$(jq -n 'env.HOME')\"" \
  "x=\$(jq -n \"\$F\" 'env.HOME')" \
  "x=\$(jq -n \$F 'env.HOME')" \
  "x=\$(jq -n 'env.HOME' \"\$F\")" \
  "x=\$(jq -n 'env.HOME' *)" \
  "x=\$(jq -n \"env.\$N\")"; do
  check 2 "$W" "$c"
done
leak=$(cd "$V/sub" && sh -c 'x=$(jq -R . env.HOME); printf "%s\n" "$x"' 2>/dev/null)
case "$leak" in
  *"$canary"*) ok "leak control: jq in a substitution reading the env-named file shows the canary" ;;
  *) bad "leak control: jq substitution canary missing" ;;
esac

# The same text is a read when it names a file that exists here.
check 2 "$X" "cat process.env"
check 2 "$X" "node -e 'console.log(process.env.HOME)'"
check 2 "$X" "node -e 'console.log(process.env.local)'"
check 2 "$X" "bun -e 'console.log(Bun.env.PORT)'"
check 2 "$X" "deno eval 'console.log(Deno.env.get(1))'"
check 2 "$X" "node --input-type=module -e 'console.log(import.meta.env.DEV)'"
# One cd to a static directory, or several, moves the relative names.
check 2 "$Y" "cd sub && node -e 'console.log(process.env.HOME)'"
check 2 "$Y" "cd ./sub && cat process.env"
check 2 "$Y" "cd sub; cd .. ; node -e 'console.log(process.env.HOME)'"
check 2 "$Y" "git -C sub show HEAD:x; node -e 'console.log(process.env.HOME)'"
check 2 "$Y" "cd \"\$SUB\" && node -e 'console.log(process.env.HOME)'"
# A name with a directory part, an absolute path, or a dotted prefix is a path.
check 2 "$W" "cat ./process.env"
check 2 "$W" "cat sub/process.env"
check 2 "$W" "cat $X/process.env"
check 2 "$W" "cat app.process.env"
check 2 "$W" "cat my-process.env"
check 2 "$W" "node -e 'x' $X/process.env.local"
# The protected files stay protected next to runtime-global text.
check 2 "$W" "cat .env"
check 2 "$W" "node -e 'console.log(process.env.HOME)'; cat .env"
check 2 "$W" "node -e 'console.log(process.env.HOME)' < .env"
check 2 "$W" "cat server.key"
check 2 "$W" "jq -r '\"\\(.key)\"' server.key"
check 2 "$W" "jq -r '\"\\(\"server.key\")\"' data.json"
check 2 "$W" "jq -r 'include \"server.key\"; .' data.json"
check 2 "$W" "jq -r '\"\\(.key)\" ' -f server.key"
check 2 "$W" "jq -r '\"\\(.key)\"' < server.key"

# Leak control: the canary reaches the output when the file is read, so the
# blocked cases above are not blocked on a harness that cannot see a leak.
leak=$(cd "$X" && cat process.env 2>/dev/null)
case "$leak" in
  *"$canary"*) ok "leak control: reading the real file shows the canary" ;;
  *) bad "leak control: canary missing" ;;
esac

printf '# pass=%s fail=%s\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
