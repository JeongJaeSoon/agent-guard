#!/usr/bin/env sh
# bin/lib: the files bin/agent-guard sources (#195). Checks the list and the
# form of the data files, runs the CLI as installed (release tarball, a
# symlinked command, a plugin cache through the hook manifest and its current
# link), then with each kind of unusable lib file for every hook and policy,
# and with files planted where only a cwd, PATH or environment would find them.
set -u

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
PLUGIN="$ROOT/plugins/agent-guard"
BIN="$PLUGIN/bin/agent-guard"
LIB="$PLUGIN/bin/lib"
CASE=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-lib-files.XXXXXX") || exit 1
CASE=$(CDPATH= cd -- "$CASE" && pwd -P) || exit 1
trap 'chmod -R u+rwx "$CASE" 2>/dev/null; rm -rf "$CASE"' EXIT HUP INT TERM
OUT="$CASE/out"
ERR="$CASE/err"
unset AGENT_GUARD_SESSION_ID AGENT_GUARD_INFRA_FAILURE_MODE AGENT_GUARD_WARNING_DIR AGENT_GUARD_HOOK_HOST AG_LIB_DIR
export AGENT_GUARD_LOG_MODE=off AGENT_GUARD_RELEASE_CHECK=off
mkdir "$CASE/scanner"
cp "$ROOT/tests/fixtures/mock-gitleaks" "$CASE/scanner/gitleaks" && chmod 755 "$CASE/scanner/gitleaks" || exit 1
PATH="$CASE/scanner:$PATH"
export PATH

pass=0
fail=0
ok() { pass=$((pass + 1)); printf 'ok - %s\n' "$1"; }
bad() {
  fail=$((fail + 1))
  printf 'not ok - %s\n' "$1"
  [ ! -s "$OUT" ] || sed 's/^/  stdout: /' "$OUT"
  [ ! -s "$ERR" ] || sed 's/^/  stderr: /' "$ERR"
}

VERSION=$(sed -n 's/^VERSION=//p' "$BIN")
LIST=$(awk '/^VERSION=/ { getline; print; exit }' "$BIN")
case "$LIST" in
  "AG_LIB_FILES='"*"'") LIST=${LIST#AG_LIB_FILES=\'}; LIST=${LIST%\'} ;;
  *) LIST= ;;
esac

# --- The list and the files ----------------------------------------------

if [ -n "$LIST" ]; then
  ok "AG_LIB_FILES is the line right after VERSION"
else
  bad "AG_LIB_FILES is the line right after VERSION"
fi
listed=$(printf '%s\n' $LIST | LC_ALL=C sort)
present=$(cd "$LIB" && for f in * .[!.]*; do [ -e "$f" ] && printf '%s\n' "$f"; done | LC_ALL=C sort)
if [ -n "$listed" ] && [ "$listed" = "$present" ]; then
  ok "bin/lib holds exactly the listed files"
else
  bad "bin/lib holds exactly the listed files (listed: $listed; present: $present)"
fi
seen_code=0
order_ok=yes
for name in $LIST; do
  case "$name" in
    data-*) [ "$seen_code" -eq 0 ] || order_ok=no ;;
    *) seen_code=1 ;;
  esac
  case "$name" in *[!a-z0-9.-]*|[!a-z]*) order_ok=no ;; esac
  case "$name" in *.sh) ;; *) order_ok=no ;; esac
done
if [ "$order_ok" = yes ]; then
  ok "lib names are lowercase .sh files and the data files come first"
else
  bad "lib names are lowercase .sh files and the data files come first ($LIST)"
fi
for name in $LIST; do
  f="$LIB/$name"
  if [ -f "$f" ] && [ ! -L "$f" ] && [ "$(tail -n 1 "$f")" = "AG_LIB_VERSION=$VERSION" ] && sh -n "$f"; then
    ok "$name is a regular file that parses and ends with AG_LIB_VERSION=$VERSION"
  else
    bad "$name is a regular file that parses and ends with AG_LIB_VERSION=$VERSION"
  fi
done

# A data file holds comments and quoted assignments only: NAME='...', joined
# to further quoted parts by a backslash at the end of a line, and the last
# line AG_LIB_VERSION=X.Y.Z. Nothing outside the quotes can expand or run.
data_form() {
  awk '
    function fail(why) { print FILENAME ":" FNR ": " why; bad = 1; exit 1 }
    {
      line = $0
      if (state == "S") {
        if (line ~ /^[ \t]*(#.*)?$/) next
        if (line ~ /^AG_LIB_VERSION=[0-9]+\.[0-9]+\.[0-9]+$/) { last = FNR; next }
        if (!match(line, /^[A-Z_][A-Z0-9_]*=\047/)) fail("not a quoted assignment")
        line = substr(line, RLENGTH + 1); state = "Q"
      } else if (state == "C") {
        if (substr(line, 1, 1) != "\047") fail("a continuation does not open a quote")
        line = substr(line, 2); state = "Q"
      }
      while (state == "Q") {
        p = index(line, "\047")
        if (!p) next
        line = substr(line, p + 1)
        if (line == "") state = "S"
        else if (line == "\\") state = "C"
        else fail("text after a closing quote")
      }
    }
    END {
      if (bad) exit 1
      if (state != "S") { print FILENAME ": ends inside an assignment"; exit 1 }
      if (!last || last != FNR) { print FILENAME ": the last line is not AG_LIB_VERSION"; exit 1 }
    }
  ' state=S "$1"
}

for name in $LIST; do
  case "$name" in data-*) ;; *) continue ;; esac
  if data_form "$LIB/$name" >"$OUT" 2>"$ERR"; then
    ok "$name holds only comments and quoted assignments"
  else
    bad "$name holds only comments and quoted assignments"
  fi
done
# Controls for the form check: one accepted shape, five refused ones.
printf '%s\n' '# c' "A='x'" "B='y'\\" "'z'" "C='multi" "line'" 'AG_LIB_VERSION=1.2.3' >"$CASE/form-good"
printf '%s\n' "A='x'" 'touch planted' 'AG_LIB_VERSION=1.2.3' >"$CASE/form-command"
printf '%s\n' "A='x'\$(touch planted)" 'AG_LIB_VERSION=1.2.3' >"$CASE/form-subst"
printf '%s\n' 'A=$HOME' 'AG_LIB_VERSION=1.2.3' >"$CASE/form-unquoted"
printf '%s\n' "A='x" 'AG_LIB_VERSION=1.2.3' >"$CASE/form-open"
printf '%s\n' "A='x'" 'AG_LIB_VERSION=1.2.3' "B='y'" >"$CASE/form-late-version"
if data_form "$CASE/form-good" >"$OUT" 2>"$ERR"; then
  ok "the form check accepts comments, quoted and continued assignments"
else
  bad "the form check accepts comments, quoted and continued assignments"
fi
for shape in command subst unquoted open late-version; do
  if data_form "$CASE/form-$shape" >"$OUT" 2>"$ERR"; then
    bad "the form check refuses a data file with $shape"
  else
    ok "the form check refuses a data file with $shape"
  fi
done

# A code module defines functions and sets plain initial values only. Outside
# a function body, from a column-0 "name() {" or "name() (" line to the
# column-0 line that closes it, a line is blank, a comment, NAME=digits,
# NAME='text' or the last line AG_LIB_VERSION=X.Y.Z: sourcing it runs nothing.
# It prints the names of those assignments, in order.
code_form() {
  awk '
    function fail(why) { print FILENAME ":" FNR ": " why; bad = 1; exit 1 }
    want != "" {
      if (want == "}" && $0 ~ /^}[ \t]*(#.*)?$/) want = ""
      else if (want == ")" && $0 ~ /^\)[ \t]*(#.*)?$/) want = ""
      next
    }
    /^[ \t]*(#.*)?$/ { next }
    /^AG_LIB_VERSION=[0-9]+\.[0-9]+\.[0-9]+$/ { last = FNR; print "AG_LIB_VERSION"; next }
    /^[A-Za-z_][A-Za-z0-9_]*\(\) *\{[ \t]*(#.*)?$/ { want = "}"; next }
    /^[A-Za-z_][A-Za-z0-9_]*\(\) *\([ \t]*(#.*)?$/ { want = ")"; next }
    /^[A-Z_][A-Z0-9_]*=([0-9]+|\047[^\047]*\047)$/ { sub(/=.*/, ""); print; next }
    { fail("not a function, a plain assignment or a comment") }
    END {
      if (bad) exit 1
      if (want != "") { print FILENAME ": ends inside a function"; exit 1 }
      if (!last || last != FNR) { print FILENAME ": the last line is not AG_LIB_VERSION"; exit 1 }
    }
  ' "$1"
}

# The form check reads lines, so a function that closes with an indented brace
# hides the top-level lines after it. Sourcing the module with no command on
# PATH and the trace on then shows what runs: besides the source command and
# set +x of the trace itself, the traced lines must be exactly the assignments
# the form check read ($2), in order. bash traces no line for a redirection
# alone, and dash traces an empty one; sourcing must also leave no new file.
code_runs_nothing() {
  for cr_sh in sh dash; do
    command -v "$cr_sh" >/dev/null 2>&1 || continue
    rm -rf "$CASE/code-run"
    mkdir -p "$CASE/code-run/empty" && cp "$1" "$CASE/code-run/module.sh" || return 1
    # A fixed relative name: a shell may quote a path with spaces in the trace.
    (cd "$CASE/code-run" && env -i HOME="$CASE/code-run" PATH="$CASE/code-run/empty" \
      "$(command -v "$cr_sh")" -c 'set -x; . ./module.sh; set +x') >"$CASE/code-run/trace" 2>&1
    awk -v src="+ . ./module.sh" '
      NR == FNR { want[++n] = $0; next }
      $0 == src && !seen_src { seen_src = 1; next }
      $0 == "+ set +x" && !seen_end { seen_end = 1; next }
      /^\++ [A-Z_][A-Z0-9_]*=/ {
        name = $0; sub(/^\++ /, "", name); sub(/=.*/, "", name)
        if (want[++k] == name) next
      }
      { print "runs when sourced: " $0; bad = 1 }
      END { exit bad || k != n || !seen_src || !seen_end }
    ' "$2" "$CASE/code-run/trace" || return 1
    [ "$(cd "$CASE/code-run" && ls -A | LC_ALL=C sort | tr '\n' ' ')" = "empty module.sh trace " ] \
      && [ -z "$(ls -A "$CASE/code-run/empty")" ] || { echo "sourcing it left a file"; return 1; }
  done
}
code_module() {
  code_form "$1" >"$CASE/code-names" && code_runs_nothing "$1" "$CASE/code-names"
}

for name in $LIST; do
  case "$name" in data-*) continue ;; esac
  if code_module "$LIB/$name" >"$OUT" 2>"$ERR"; then
    ok "$name defines functions and plain initial values only"
  else
    bad "$name defines functions and plain initial values only"
  fi
done
# Controls for the module check: one accepted shape, nine refused ones.
printf '%s\n' '# c' 'A=0' "B='x y'" 'f() {  # f' '  touch inside' '}' 'g() (' '  : ' ')' 'AG_LIB_VERSION=1.2.3' >"$CASE/code-good"
printf '%s\n' 'f() {' '}' 'touch planted' 'AG_LIB_VERSION=1.2.3' >"$CASE/code-command"
printf '%s\n' 'A=$(touch planted)' 'AG_LIB_VERSION=1.2.3' >"$CASE/code-subst"
printf '%s\n' 'A=$HOME' 'AG_LIB_VERSION=1.2.3' >"$CASE/code-unquoted"
printf '%s\n' 'f() { :; }; touch planted' 'AG_LIB_VERSION=1.2.3' >"$CASE/code-oneline"
printf '%s\n' 'f() {' '  :' 'AG_LIB_VERSION=1.2.3' >"$CASE/code-open"
printf '%s\n' 'A=0' 'AG_LIB_VERSION=1.2.3' 'B=1' >"$CASE/code-late-version"
printf '%s\n' 'f() {' '  :' '  }' 'echo planted' 'g() {' '  :' '}' 'AG_LIB_VERSION=1.2.3' >"$CASE/code-indented-close"
# This one writes outside the directory it is sourced in.
printf '%s\n' 'f() {' '  :' '  }' "A=1 >'$CASE/code-planted'" 'g() {' '  :' '}' 'AG_LIB_VERSION=1.2.3' >"$CASE/code-hidden-redirect"
printf '%s\n' 'f() {' '  :' '  }' '>planted' 'g() {' '  :' '}' 'AG_LIB_VERSION=1.2.3' >"$CASE/code-hidden-bare"
if code_module "$CASE/code-good" >"$OUT" 2>"$ERR"; then
  ok "the module check accepts functions, plain assignments and comments"
else
  bad "the module check accepts functions, plain assignments and comments"
fi
for shape in command subst unquoted oneline open late-version indented-close hidden-redirect hidden-bare; do
  if code_module "$CASE/code-$shape" >"$OUT" 2>"$ERR"; then
    bad "the module check refuses a code module with $shape"
  else
    ok "the module check refuses a code module with $shape"
  fi
done

# --- Installed forms -------------------------------------------------------

# hook_rows LABEL BIN: a denied read blocks and a plain command passes.
hook_rows() {
  jq -nc --arg c 'cat .env' --arg d "$CASE" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}' \
    | AGENT_GUARD_HOOK_HOST=claude "$2" hook-pre-tool >"$OUT" 2>"$ERR"
  s1=$?
  jq -nc --arg c 'ls' --arg d "$CASE" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}' \
    | AGENT_GUARD_HOOK_HOST=claude "$2" hook-pre-tool >"$OUT" 2>"$ERR"
  s2=$?
  "$2" version >"$OUT" 2>"$ERR"
  s3=$?
  if [ "$s1" -eq 2 ] && [ "$s2" -eq 0 ] && [ "$s3" -eq 0 ] && [ "$(cat "$OUT")" = "agent-guard $VERSION" ]; then
    ok "$1: a denied read blocks, a plain command passes and version runs"
  else
    bad "$1: a denied read blocks, a plain command passes and version runs ($s1 $s2 $s3)"
  fi
}

hook_rows "the checkout" "$BIN"
sh "$ROOT/scripts/build-release-tarball.sh" "$VERSION" "$CASE/release.tar.gz" >"$OUT" 2>"$ERR" \
  && mkdir "$CASE/tar" && tar -xzf "$CASE/release.tar.gz" -C "$CASE/tar" || bad "build and extract the release tarball"
for name in $LIST; do
  cmp -s "$LIB/$name" "$CASE/tar/bin/lib/$name" || bad "the release tarball carries bin/lib/$name"
done
hook_rows "the release tarball" "$CASE/tar/bin/agent-guard"
mkdir "$CASE/public-bin"
ln -s "$CASE/tar/bin/agent-guard" "$CASE/public-bin/agent-guard"
hook_rows "a symlinked command (bootstrap layout)" "$CASE/public-bin/agent-guard"

# A plugin cache: the host runs the manifest command with the selected root.
claude_command() {
  jq -r --arg e "$1" '.hooks[$e][0].hooks[0].command' "$PLUGIN/hooks/hooks.json"
}
pre_tool_command=$(claude_command PreToolUse)
manifest_pre_tool() { # ROOT COMMAND-TEXT
  jq -nc --arg c "$2" --arg d "$CASE" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}' \
    | env CLAUDE_PLUGIN_ROOT="$1" sh -c "$pre_tool_command" >"$OUT" 2>"$ERR"
}
P="$CASE/cache/agent-guard/agent-guard"
mkdir -p "$P"
cp -R "$PLUGIN" "$P/$VERSION"
manifest_pre_tool "$P/$VERSION" 'cat .env'; s1=$?
manifest_pre_tool "$P/$VERSION" 'ls'; s2=$?
if [ "$s1" -eq 2 ] && [ "$s2" -eq 0 ] && [ "$(readlink "$P/current" 2>/dev/null)" = "$VERSION" ]; then
  ok "plugin cache: the manifest command runs the hooks and the CLI links current"
else
  bad "plugin cache: the manifest command runs the hooks and the CLI links current ($s1 $s2)"
fi
manifest_pre_tool "$P/0.0.1" 'cat .env'; s1=$?
manifest_pre_tool "$P/0.0.1" 'ls'; s2=$?
if [ "$s1" -eq 2 ] && [ "$s2" -eq 0 ]; then
  ok "plugin cache: a deleted root runs through current"
else
  bad "plugin cache: a deleted root runs through current ($s1 $s2)"
fi
P2="$CASE/cache2/agent-guard/agent-guard"
mkdir -p "$P2"
cp -R "$PLUGIN" "$P2/$VERSION"
set -- $LIST
rm "$P2/$VERSION/bin/lib/$1"
# The launcher runs the host-selected root's CLI, which gives the reason in
# the host's own response.
manifest_pre_tool "$P2/$VERSION" 'ls'; s1=$?
if [ "$s1" -eq 2 ] && grep -Fq "protection is DEGRADED because bin/lib/$1 is missing, so no check ran" "$ERR"; then
  ok "plugin cache: a host-selected root missing a lib file blocks PreToolUse with the reason"
else
  bad "plugin cache: a host-selected root missing a lib file blocks PreToolUse with the reason ($s1)"
fi
stop_command=$(claude_command Stop)
printf '{"session_id":"lib-manifest-stop"}' \
  | env -u AGENT_GUARD_INFRA_FAILURE_MODE AGENT_GUARD_WARNING_DIR="$CASE/warn-manifest" CLAUDE_PLUGIN_ROOT="$P2/$VERSION" \
    sh -c "$stop_command" >"$OUT" 2>"$ERR"
s1=$?
if [ "$s1" -eq 0 ] && jq -e --arg n "$1" '.systemMessage | contains("bin/lib/" + $n + " is missing")' "$OUT" >/dev/null 2>&1; then
  ok "plugin cache: Stop through the launcher continues and shows the reason to Claude"
else
  bad "plugin cache: Stop through the launcher continues and shows the reason to Claude ($s1)"
fi
printf '{"session_id":"lib-codex"}' \
  | env AGENT_GUARD_INFRA_FAILURE_MODE=open AGENT_GUARD_WARNING_DIR="$CASE/warn-codex" \
    sh "$P2/$VERSION/hooks/launch.sh" codex hook-pre-tool "$P2/$VERSION" >"$OUT" 2>"$ERR"
s1=$?
if [ "$s1" -eq 0 ] && jq -e --arg n "$1" '.hookSpecificOutput.additionalContext | contains("bin/lib/" + $n + " is missing")' "$OUT" >/dev/null 2>&1; then
  ok "plugin cache: Codex PreToolUse in the open mode continues and gives the reason as context"
else
  bad "plugin cache: Codex PreToolUse in the open mode continues and gives the reason as context ($s1)"
fi
"$P2/$VERSION/bin/agent-guard" version >"$OUT" 2>"$ERR"; s1=$?
if [ "$s1" -eq 2 ] && [ ! -e "$P2/current" ] && [ ! -L "$P2/current" ]; then
  ok "plugin cache: a root missing a lib file never becomes current"
else
  bad "plugin cache: a root missing a lib file never becomes current ($s1)"
fi
# A newer cached root that current names, as a stale process left it: it keeps
# current only while complete.
P3="$CASE/cache3/agent-guard/agent-guard"
mkdir -p "$P3"
cp -R "$PLUGIN" "$P3/$VERSION"
cp -R "$PLUGIN" "$P3/99.0.0"
sed 's/^VERSION=.*/VERSION=99.0.0/' "$BIN" >"$P3/99.0.0/bin/agent-guard"
for name in $LIST; do
  sed 's/^AG_LIB_VERSION=.*/AG_LIB_VERSION=99.0.0/' "$LIB/$name" >"$P3/99.0.0/bin/lib/$name"
done
ln -s 99.0.0 "$P3/current"
"$P3/$VERSION/bin/agent-guard" version >"$OUT" 2>"$ERR"; s1=$?
if [ "$s1" -eq 0 ] && [ "$(readlink "$P3/current")" = 99.0.0 ]; then
  ok "plugin cache: a complete newer root keeps current"
else
  bad "plugin cache: a complete newer root keeps current ($s1 $(readlink "$P3/current"))"
fi
set -- $LIST
rm "$P3/99.0.0/bin/lib/$1"
"$P3/$VERSION/bin/agent-guard" version >"$OUT" 2>"$ERR"; s1=$?
if [ "$s1" -eq 0 ] && [ "$(readlink "$P3/current")" = "$VERSION" ]; then
  ok "plugin cache: a newer root missing a lib file loses current to the root that runs"
else
  bad "plugin cache: a newer root missing a lib file loses current to the root that runs ($s1 $(readlink "$P3/current"))"
fi
cp "$LIB/$1" "$P3/99.0.0/bin/lib/$1"
ln -sfn 99.0.0 "$P3/current"
"$P3/$VERSION/bin/agent-guard" version >"$OUT" 2>"$ERR"; s1=$?
if [ "$s1" -eq 0 ] && [ "$(readlink "$P3/current")" = "$VERSION" ]; then
  ok "plugin cache: a newer root whose lib file ends with another release loses current"
else
  bad "plugin cache: a newer root whose lib file ends with another release loses current ($s1 $(readlink "$P3/current"))"
fi

# --- Unusable lib files: every hook, every policy -----------------------------

F="$CASE/fail"
cp -R "$PLUGIN" "$F"
FB="$F/bin/agent-guard"
set -- $LIST
VICTIM=$1
VPATH="$F/bin/lib/$VICTIM"
restore() {
  chmod -R u+rwx "$F/bin" 2>/dev/null
  rm -rf "$F/bin/lib"
  cp -R "$LIB" "$F/bin/lib"
}
# break_lib KIND: leave the victim (or the directory) in that state; fails
# when this system cannot show the kind (an unreadable file a root user reads).
break_lib() {
  restore
  case "$1" in
    missing) rm "$VPATH" ;;
    unreadable) chmod 000 "$VPATH"; [ ! -r "$VPATH" ] || return 1 ;;
    symlink) rm "$VPATH" && ln -s "$LIB/$VICTIM" "$VPATH" ;;
    version) sed 's/^AG_LIB_VERSION=.*/AG_LIB_VERSION=0.0.1/' "$LIB/$VICTIM" >"$VPATH" ;;
    truncated) sed '$d' "$LIB/$VICTIM" >"$VPATH" ;;
    directory) mv "$F/bin/lib" "$CASE/lib-elsewhere" && ln -s "$CASE/lib-elsewhere" "$F/bin/lib" ;;
  esac
}
why_for() {
  case "$1" in
    missing) printf '%s\n' "bin/lib/$VICTIM is missing" ;;
    unreadable) printf '%s\n' "bin/lib/$VICTIM is not readable" ;;
    symlink) printf '%s\n' "bin/lib/$VICTIM is not a regular file" ;;
    version) printf '%s\n' "bin/lib/$VICTIM is from another release" ;;
    truncated) printf '%s\n' "bin/lib/$VICTIM did not load to its end" ;;
    directory) printf '%s\n' "bin/lib is missing or not a plain directory" ;;
  esac
}
HOOKS='hook-pre-tool hook-user-prompt hook-post-tool hook-post-tool-failure hook-stop hook-session-start'
row=0
for kind in missing unreadable symlink version truncated directory; do
  if ! break_lib "$kind"; then
    ok "skipped, this user reads a mode-000 file: the $kind rows"
    continue
  fi
  why=$(why_for "$kind")
  for hook in $HOOKS; do
    case "$hook" in
      hook-stop|hook-session-start) text=0 ;;
      *) text=1 ;;
    esac
    for mode in unset open closed; do
      row=$((row + 1))
      case "$mode:$text" in
        open:*) want=0; how='continuing because AGENT_GUARD_INFRA_FAILURE_MODE=open.' ;;
        closed:*) want=2; how='Blocking because AGENT_GUARD_INFRA_FAILURE_MODE=closed.' ;;
        unset:1) want=2; how='Blocking because the secret scan did not run' ;;
        unset:0) want=0; how='continuing because AGENT_GUARD_INFRA_FAILURE_MODE=open (the default for this check).' ;;
      esac
      # A failed tool result cannot be blocked: the model is told instead,
      # on every call unless the policy is open.
      field=.systemMessage
      if [ "$hook" = hook-post-tool-failure ]; then
        want=0 field=.hookSpecificOutput.additionalContext
        [ "$mode" = open ] || how='the failed tool output was NOT checked for secret-like values and was not masked'
      fi
      if [ "$mode" = unset ]; then
        printf '{"session_id":"lib-row-%s"}' "$row" \
          | env -u AGENT_GUARD_INFRA_FAILURE_MODE AGENT_GUARD_SESSION_ID="lib-row-$row" AGENT_GUARD_WARNING_DIR="$CASE/warn" AGENT_GUARD_HOOK_HOST=claude \
            "$FB" "$hook" >"$OUT" 2>"$ERR"
      else
        printf '{"session_id":"lib-row-%s"}' "$row" \
          | env AGENT_GUARD_INFRA_FAILURE_MODE="$mode" AGENT_GUARD_SESSION_ID="lib-row-$row" AGENT_GUARD_WARNING_DIR="$CASE/warn" AGENT_GUARD_HOOK_HOST=claude \
            "$FB" "$hook" >"$OUT" 2>"$ERR"
      fi
      status=$?
      # Claude shows a continuing hook's notice only from stdout JSON. A
      # blocking hook's reason is its stderr, which a Claude host new enough
      # (AI_AGENT) also gets as the block's JSON reason.
      shown=yes
      if [ "$want" -eq 0 ]; then
        jq -e --arg why "$why" --arg how "$how" \
          "$field"' | contains("protection is DEGRADED because " + $why + ", so no check ran") and contains($how)' \
          "$OUT" >/dev/null 2>&1 || shown=no
      elif [ -s "$OUT" ]; then
        jq -e --arg why "$why" \
          '[.. | strings] | any(contains("protection is DEGRADED because " + $why + ", so no check ran"))' \
          "$OUT" >/dev/null 2>&1 || shown=no
      fi
      if [ "$status" -eq "$want" ] && [ "$shown" = yes ] \
         && grep -Fq "agent-guard: protection is DEGRADED because $why, so no check ran" "$ERR" \
         && grep -Fq "$how" "$ERR"; then
        ok "$kind lib file, $hook, mode $mode: exit $want with the reason"
      else
        bad "$kind lib file, $hook, mode $mode: exit $want with the reason (got $status)"
      fi
    done
  done
  for command in version 'scan-path .'; do
    for mode in unset open; do
      # shellcheck disable=SC2086 # the command and its operand
      (cd "$CASE" && env AGENT_GUARD_INFRA_FAILURE_MODE="$mode" "$FB" $command) >"$OUT" 2>"$ERR" </dev/null
      status=$?
      if [ "$status" -eq 2 ] && grep -Fq "agent-guard: $why; the command did not run; reinstall or update agent-guard ($FB)" "$ERR"; then
        ok "$kind lib file, $command, mode $mode: exit 2 with the reason"
      else
        bad "$kind lib file, $command, mode $mode: exit 2 with the reason (got $status)"
      fi
    done
  done
done

# A hook that continues warns on a session's first call, and again only after
# the interval every infrastructure notice keeps.
break_lib missing
for attempt in first second; do
  printf '{"session_id":"lib-once"}' | AGENT_GUARD_WARNING_DIR="$CASE/warn-once" AGENT_GUARD_HOOK_HOST=claude \
    "$FB" hook-stop >"$OUT" 2>"$ERR"
  status=$?
  case "$attempt" in
    first) [ "$status" -eq 0 ] && [ -s "$ERR" ] && [ -s "$OUT" ] && r=yes || r=no ;;
    second) [ "$status" -eq 0 ] && [ ! -s "$ERR" ] && [ ! -s "$OUT" ] && r=yes || r=no ;;
  esac
  if [ "$r" = yes ]; then
    ok "a continuing hook warns on the first call of a session, not the next ($attempt call)"
  else
    bad "a continuing hook warns on the first call of a session, not the next ($attempt call, status $status)"
  fi
done
# A closed Stop blocks once; the retry the host sends after it continues.
break_lib missing
for active in false true; do
  printf '{"session_id":"lib-retry","stop_hook_active":%s}' "$active" \
    | env AGENT_GUARD_INFRA_FAILURE_MODE=closed AGENT_GUARD_HOOK_HOST=claude "$FB" hook-stop >"$OUT" 2>"$ERR"
  status=$?
  case "$active" in false) want=2 ;; true) want=0 ;; esac
  if [ "$status" -eq "$want" ] && grep -Fq "protection is DEGRADED because $(why_for missing), so no check ran" "$ERR"; then
    ok "a closed Stop with stop_hook_active=$active exits $want with the reason"
  else
    bad "a closed Stop with stop_hook_active=$active exits $want with the reason (got $status)"
  fi
done
# SessionStart tells every start, as its own check does, and Codex's model
# gets the notice too.
break_lib missing
for attempt in first second; do
  env -u AGENT_GUARD_INFRA_FAILURE_MODE -u AGENT_GUARD_SESSION_ID AGENT_GUARD_WARNING_DIR="$CASE/warn-start" AGENT_GUARD_HOOK_HOST=claude \
    "$FB" hook-session-start </dev/null >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 0 ] && jq -e --arg why "$(why_for missing)" '.systemMessage | contains($why)' "$OUT" >/dev/null 2>&1; then
    ok "SessionStart shows the reason on every start ($attempt start)"
  else
    bad "SessionStart shows the reason on every start ($attempt start, status $status)"
  fi
done
env -u AGENT_GUARD_INFRA_FAILURE_MODE AGENT_GUARD_WARNING_DIR="$CASE/warn-start" AGENT_GUARD_HOOK_HOST=codex \
  "$FB" hook-session-start </dev/null >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 0 ] && jq -e --arg why "$(why_for missing)" \
     '(.systemMessage | contains($why)) and (.hookSpecificOutput.hookEventName == "SessionStart") and (.hookSpecificOutput.additionalContext | contains($why))' \
     "$OUT" >/dev/null 2>&1; then
  ok "Codex SessionStart gives the reason to the user and the model"
else
  bad "Codex SessionStart gives the reason to the user and the model (status $status)"
fi
# A blocked PostToolUse withholds the output it could not check, as every
# infrastructure failure does; Codex takes no replacement.
break_lib missing
shown_text="lib-files-output-$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')"
for host in claude codex; do
  jq -nc --arg t "$shown_text" '{session_id:"lib-withhold",tool_name:"Bash",tool_input:{command:"ls"},tool_response:{stdout:$t,stderr:"",interrupted:false,isImage:false}}' \
    | env -u AGENT_GUARD_INFRA_FAILURE_MODE AGENT_GUARD_HOOK_HOST="$host" "$FB" hook-post-tool >"$OUT" 2>"$ERR"
  status=$?
  case "$host" in
    claude) [ -s "$OUT" ] && jq -e . "$OUT" >/dev/null 2>&1 && ! grep -Fq "$shown_text" "$OUT" \
      && grep -Fq 'withheld the tool output' "$ERR" && r=yes || r=no ;;
    codex) [ ! -s "$OUT" ] && r=yes || r=no ;;
  esac
  if [ "$status" -eq 2 ] && [ "$r" = yes ]; then
    ok "a blocked $host PostToolUse withholds what a Claude host can replace"
  else
    bad "a blocked $host PostToolUse withholds what a Claude host can replace (status $status)"
  fi
done
restore
hook_rows "the restored copy (control)" "$FB"

# --- Planted files -----------------------------------------------------------

# A script that sources the CLI leaves $0 naming itself; a complete lib set
# beside it is not the CLI's own.
WRAP="$CASE/wrap"
mkdir -p "$WRAP"
cp -R "$LIB" "$WRAP/lib"
printf '. "%s" version\n' "$FB" >"$WRAP/wrapper"
(cd "$CASE" && /bin/sh "$WRAP/wrapper") >"$OUT" 2>"$ERR" </dev/null
status=$?
if [ "$status" -eq 2 ] && grep -Fq 'agent-guard: it cannot tell which file runs (run agent-guard by its path); the command did not run' "$ERR"; then
  ok "a script that sources the CLI from another directory is refused"
else
  bad "a script that sources the CLI from another directory is refused (status $status)"
fi

PLANT="$CASE/plant"
mkdir -p "$PLANT/lib"
for name in $LIST; do
  { printf 'touch %s\n' "$CASE/planted-ran"; cat "$LIB/$name"; } >"$PLANT/lib/$name"
done
printf 'touch %s\n' "$CASE/planted-ran" >"$F/bin/lib/zz-unlisted.sh"
(cd "$PLANT" && AG_LIB_DIR="$PLANT/lib" "$FB" version) >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -eq 0 ] && [ ! -e "$CASE/planted-ran" ]; then
  ok "neither the working directory, AG_LIB_DIR nor an unlisted file in bin/lib is sourced"
else
  bad "neither the working directory, AG_LIB_DIR nor an unlisted file in bin/lib is sourced (status $status)"
fi
rm -f "$F/bin/lib/zz-unlisted.sh" "$CASE/planted-ran"
# bash runs a bare script name from PATH when the working directory has no
# such file, and $0 is then that bare name.
if command -v bash >/dev/null 2>&1; then
  (cd "$PLANT" && PATH="$F/bin:$PATH" bash agent-guard version) >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 2 ] && [ ! -e "$CASE/planted-ran" ] && grep -Fq 'cannot tell which file runs' "$ERR"; then
    ok "bash agent-guard found through PATH refuses to read lib from the working directory"
  else
    bad "bash agent-guard found through PATH refuses to read lib from the working directory (status $status)"
  fi
  rm -f "$CASE/planted-ran"
  (cd "$PLANT" && bash "$FB" version) >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 0 ] && [ ! -e "$CASE/planted-ran" ]; then
    ok "bash with the path to agent-guard runs it from the same working directory (control)"
  else
    bad "bash with the path to agent-guard runs it from the same working directory (control, status $status)"
  fi
else
  ok "skipped, no bash: the bare-name PATH rows"
fi
rm -f "$CASE/planted-ran"

printf 'passed: %s\nfailed: %s\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
