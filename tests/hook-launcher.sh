#!/usr/bin/env sh
# Direct contract for plugins/agent-guard/hooks/launch.sh, the v1 hook
# launcher every plugin manifest command delegates to. It drives
# `sh launch.sh <host> <hook-subcommand> <host-selected-root>` for both hosts
# over a fake plugin cache, so it proves root selection, recovery and the
# infrastructure-failure policy without the CLI. It cannot prove that a real
# host runs the manifest command or shows its stderr.
# Kept out of tests/run.sh: the monolith is already near ShellCheck's memory
# limit in CI, so each added line there risks the Lint job.
set -u

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
LAUNCHER="$ROOT/plugins/agent-guard/hooks/launch.sh"
GUARD="$ROOT/plugins/agent-guard/bin/agent-guard"
CASE=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-hook-launcher.XXXXXX") || exit 1
[ -n "$CASE" ] || exit 1
CASE=$(CDPATH= cd -- "$CASE" && pwd -P) || exit 1
trap 'chmod -R u+w "$CASE" 2>/dev/null; rm -rf "$CASE"' EXIT HUP INT TERM
# The launcher takes AGENT_GUARD_INFRA_FAILURE_MODE=open only from the personal
# settings file: each launcher call runs through the shim, which writes the
# policy a call sets there under this HOME, and removes the file for one that
# sets none.
export HOME="$CASE/home" AG_TEST_HOME_ROOT="$CASE"
mkdir -p "$HOME"
PERSONAL="$ROOT/tests/helpers/agent-guard-personal"
OUT="$CASE/out"
ERR="$CASE/err"
unset AGENT_GUARD_SESSION_ID AGENT_GUARD_INFRA_FAILURE_MODE AGENT_GUARD_WARNING_DIR AGENT_GUARD_HOOK_TIMING \
  AGENT_GUARD_NATIVE_HOOKS

pass=0
fail=0
ok() { pass=$((pass + 1)); printf 'ok - %s\n' "$1"; }
bad() {
  fail=$((fail + 1))
  printf 'not ok - %s\n' "$1"
  [ ! -s "$OUT" ] || sed 's/^/  stdout: /' "$OUT"
  [ ! -s "$ERR" ] || sed 's/^/  stderr: /' "$ERR"
}

# fake_version CACHE VERSION [EMBEDDED_VERSION [complete|binary-only [BODY]]]
fake_version() {
  fv_dir="$1/$2"
  mkdir -p "$fv_dir/bin" "$fv_dir/hooks"
  # shellcheck disable=SC2016 # expanded by the fake binary, not here
  fv_default='printf "selected-%s host=%s argc=%s args=%s\n" "$FV" "${AGENT_GUARD_HOOK_HOST-}" "$#" "$*"'
  {
    printf '#!/usr/bin/env sh\nVERSION=%s\nFV=%s\n' "${3:-$2}" "$2"
    printf '%s\n' "${5:-$fv_default}"
  } >"$fv_dir/bin/agent-guard"
  chmod +x "$fv_dir/bin/agent-guard"
  cp "$LAUNCHER" "$fv_dir/hooks/launch.sh"
  if [ "${4:-complete}" = complete ]; then
    mkdir -p "$fv_dir/config"
    : >"$fv_dir/config/gitleaks.toml"
    : >"$fv_dir/config/deny-read-paths.txt"
    : >"$fv_dir/config/deny-bash-patterns.txt"
  fi
}

# The matrix: two complete semver versions, a complete non-semver directory
# that sorts highest, a higher binary-only (interrupted) version, and a
# complete directory whose binary embeds a different version.
make_cache() {
  rm -rf "$1"
  mkdir -p "$1"
  fake_version "$1" 3.0.9
  fake_version "$1" 3.0.10
  fake_version "$1" 99.0.0beta
  fake_version "$1" 4.0.0 4.0.0 binary-only
  fake_version "$1" 5.0.0 5.0.1
}

count() { # count PATTERN FILE
  c=$(grep -c "$1" "$2" 2>/dev/null) || c=0
  printf '%s\n' "$c"
}

if grep -Fq 'interface v1 (frozen)' "$LAUNCHER" && [ -f "$LAUNCHER" ] && [ ! -L "$LAUNCHER" ]; then
  ok "launcher is a regular file that declares the frozen v1 interface"
else
  bad "launcher is a regular file that declares the frozen v1 interface"
fi

DEFAULT_BLOCK='blocking because the secret scan did not run (the default when AGENT_GUARD_INFRA_FAILURE_MODE is unset)'
TEXT_SUBS='hook-pre-tool hook-user-prompt hook-post-tool hook-post-tool-failure'
# A stand-in binary that records its PID, then waits until a TERM arrives.
term_body=$(cat <<'EOF'
trap 'echo stopped >"$0.term"; kill "$nap" 2>/dev/null; exit 143' TERM
echo "$$" >"$0.pid"
sleep 30 &
nap=$!
wait "$nap"
EOF
)

shells=sh
for candidate in dash bash; do
  command -v "$candidate" >/dev/null 2>&1 && shells="$shells $candidate"
done

NO_JQ_PATH="$CASE/no-jq-path"
mkdir -p "$NO_JQ_PATH"
for utility in sh dash bash awk sort tail cut cksum mkdir readlink id env; do
  utility_path=$(command -v "$utility" 2>/dev/null) || continue
  ln -s "$utility_path" "$NO_JQ_PATH/$utility"
done
if [ -e "$NO_JQ_PATH/jq" ] || PATH="$NO_JQ_PATH" command -v jq >/dev/null 2>&1; then
  printf 'Bail out! no-jq PATH still finds jq\n'
  exit 1
fi

for shell in $shells; do
  for host in claude codex; do
    case "$host" in
      claude) root_var=CLAUDE_PLUGIN_ROOT ;;
      *) root_var=PLUGIN_ROOT ;;
    esac
    T="$shell/$host"
    C="$CASE/cache-$shell-$host"
    W="$CASE/warn-$shell-$host"
    make_cache "$C"
    L="$C/3.0.9/hooks/launch.sh"

    # 1. A complete host-selected root is authoritative over higher siblings.
    printf '{}' | "$PERSONAL" --run "$shell" "$L" "$host" hook-pre-tool "$C/3.0.9" >"$OUT" 2>"$ERR"
    status=$?
    if [ "$status" -eq 0 ] && [ "$(cat "$OUT")" = "selected-3.0.9 host=$host argc=1 args=hook-pre-tool" ] \
       && [ ! -s "$ERR" ] && [ ! -e "$C/current" ]; then
      ok "$T: the complete host-selected root is authoritative"
    else
      bad "$T: the complete host-selected root is authoritative (status $status)"
    fi

    # 2. Deleted root, no current: the highest complete semver sibling. The
    # non-semver, binary-only and version-mismatched directories never win.
    printf '{}' | "$PERSONAL" --run "$shell" "$L" "$host" hook-stop "$C/3.0.0" >"$OUT" 2>"$ERR"
    status=$?
    if [ "$status" -eq 0 ] && [ "$(cat "$OUT")" = "selected-3.0.10 host=$host argc=1 args=hook-stop" ]; then
      ok "$T: a deleted root recovers the highest complete semver sibling"
    else
      bad "$T: a deleted root recovers the highest complete semver sibling (status $status)"
    fi

    # 3. Deleted root with a complete `current`: current wins over siblings.
    ln -s 3.0.9 "$C/current"
    printf '{}' | "$PERSONAL" --run "$shell" "$L" "$host" hook-stop "$C/3.0.0" >"$OUT" 2>"$ERR"
    status=$?
    if [ "$status" -eq 0 ] && [ "$(cat "$OUT")" = "selected-3.0.9 host=$host argc=1 args=hook-stop" ]; then
      ok "$T: a deleted root recovers through a complete current"
    else
      bad "$T: a deleted root recovers through a complete current (status $status)"
    fi

    # 4. Dangling current: the highest complete semver sibling.
    rm -f "$C/current"
    ln -s 2.0.0 "$C/current"
    printf '{}' | "$PERSONAL" --run "$shell" "$L" "$host" hook-stop "$C/3.0.0" >"$OUT" 2>"$ERR"
    status=$?
    if [ "$status" -eq 0 ] && [ "$(cat "$OUT")" = "selected-3.0.10 host=$host argc=1 args=hook-stop" ]; then
      ok "$T: a dangling current falls back to the highest complete semver sibling"
    else
      bad "$T: a dangling current falls back to the highest complete semver sibling (status $status)"
    fi
    rm -f "$C/current"

    # 5. An existing but incomplete root is refused with no substitution, in
    # both policies, even though complete siblings exist.
    for incomplete in 4.0.0 5.0.0; do
      printf '{"session_id":"incomplete-%s"}' "$incomplete" \
        | AGENT_GUARD_WARNING_DIR="$W-incomplete-$incomplete" AGENT_GUARD_INFRA_FAILURE_MODE=open \
          "$PERSONAL" --run "$shell" "$L" "$host" hook-pre-tool "$C/$incomplete" >"$OUT" 2>"$ERR"
      status=$?
      if [ "$status" -eq 0 ] && [ ! -s "$OUT" ] \
         && grep -Fq "agent-guard: $root_var env not set, selected root was incomplete, or no installed binary was found; continuing because AGENT_GUARD_INFRA_FAILURE_MODE=open" "$ERR"; then
        ok "$T: an existing incomplete root $incomplete is refused without sibling substitution (open)"
      else
        bad "$T: an existing incomplete root $incomplete is refused without sibling substitution (open, status $status)"
      fi
      printf '{"session_id":"incomplete-%s"}' "$incomplete" \
        | AGENT_GUARD_WARNING_DIR="$W-incomplete-$incomplete" AGENT_GUARD_INFRA_FAILURE_MODE=closed \
          "$PERSONAL" --run "$shell" "$L" "$host" hook-pre-tool "$C/$incomplete" >"$OUT" 2>"$ERR"
      status=$?
      if [ "$status" -eq 2 ] && [ ! -s "$OUT" ] \
         && grep -Fq 'selected root was incomplete' "$ERR" \
         && grep -Fq 'blocking because AGENT_GUARD_INFRA_FAILURE_MODE=closed' "$ERR"; then
        ok "$T: an existing incomplete root $incomplete is refused without sibling substitution (closed)"
      else
        bad "$T: an existing incomplete root $incomplete is refused without sibling substitution (closed, status $status)"
      fi
    done

    # 6. Closed mode explains every block, including repeats in one session
    # and an unrecognised mode value is read as unset.
    for attempt in first second; do
      printf '{"session_id":"closed-repeat"}' \
        | AGENT_GUARD_WARNING_DIR="$W-closed" AGENT_GUARD_INFRA_FAILURE_MODE=closed \
          "$PERSONAL" --run "$shell" "$L" "$host" hook-pre-tool "$CASE/missing/0.0.0" >"$OUT" 2>"$ERR"
      status=$?
      if [ "$status" -eq 2 ] && grep -Fq 'blocking because AGENT_GUARD_INFRA_FAILURE_MODE=closed' "$ERR"; then
        ok "$T: closed mode explains the $attempt block in a session"
      else
        bad "$T: closed mode explains the $attempt block in a session (status $status)"
      fi
    done
    printf '{"session_id":"odd-mode"}' \
      | AGENT_GUARD_WARNING_DIR="$W-odd" AGENT_GUARD_INFRA_FAILURE_MODE=sometimes \
        "$PERSONAL" --run "$shell" "$L" "$host" hook-stop "$CASE/missing/0.0.0" >"$OUT" 2>"$ERR"
    status=$?
    if [ "$status" -eq 0 ] && grep -Fq 'continuing because AGENT_GUARD_INFRA_FAILURE_MODE=open' "$ERR"; then
      ok "$T: an unrecognised policy value is read as unset (Stop continues)"
    else
      bad "$T: an unrecognised policy value is read as unset (Stop continues, status $status)"
    fi
    printf '{"session_id":"odd-mode"}' \
      | AGENT_GUARD_WARNING_DIR="$W-odd" AGENT_GUARD_INFRA_FAILURE_MODE=sometimes \
        "$PERSONAL" --run "$shell" "$L" "$host" hook-pre-tool "$CASE/missing/0.0.0" >"$OUT" 2>"$ERR"
    status=$?
    if [ "$status" -eq 2 ] && grep -Fq "$DEFAULT_BLOCK" "$ERR"; then
      ok "$T: an unrecognised policy value is read as unset (PreToolUse blocks)"
    else
      bad "$T: an unrecognised policy value is read as unset (PreToolUse blocks, status $status)"
    fi

    # 7. Open mode warns once per session across changing parents (Linux
    # starts each hook under a different parent), keyed by session_id.
    : >"$ERR"
    for sub in hook-pre-tool hook-post-tool hook-stop hook-session-start; do
      printf '{"session_id":"open-once"}' \
        | AGENT_GUARD_WARNING_DIR="$W-once" AGENT_GUARD_INFRA_FAILURE_MODE=open \
          "$PERSONAL" --run "$shell" -c '"$0" "$1" "$2" "$3" "$4"; :' "$shell" "$L" "$host" "$sub" "$CASE/missing/0.0.0" \
          >"$OUT" 2>>"$ERR"
    done
    if [ "$(count 'no installed binary was found' "$ERR")" -eq 1 ] \
       && grep -Fq 'continuing because AGENT_GUARD_INFRA_FAILURE_MODE=open' "$ERR"; then
      ok "$T: the open warning is deduplicated by session across changing parents"
    else
      bad "$T: the open warning is deduplicated by session across changing parents (count $(count 'no installed binary was found' "$ERR"))"
    fi
    # A different session in the same directory warns again.
    printf '{"session_id":"open-twice"}' \
      | AGENT_GUARD_WARNING_DIR="$W-once" \
        "$PERSONAL" --run "$shell" "$L" "$host" hook-stop "$CASE/missing/0.0.0" >"$OUT" 2>"$ERR"
    if [ "$(count 'no installed binary was found' "$ERR")" -eq 1 ]; then
      ok "$T: a new session gets its own open warning"
    else
      bad "$T: a new session gets its own open warning"
    fi

    # 8. AGENT_GUARD_SESSION_ID overrides the payload's session_id.
    : >"$ERR"
    for sub in hook-pre-tool hook-post-tool; do
      printf '{"session_id":"payload-%s"}' "$sub" \
        | AGENT_GUARD_SESSION_ID=launcher-override AGENT_GUARD_WARNING_DIR="$W-override" \
          AGENT_GUARD_INFRA_FAILURE_MODE=open \
          "$PERSONAL" --run "$shell" "$L" "$host" "$sub" "$CASE/missing/0.0.0" >"$OUT" 2>>"$ERR"
    done
    if [ "$(count 'no installed binary was found' "$ERR")" -eq 1 ]; then
      ok "$T: AGENT_GUARD_SESSION_ID overrides the payload session"
    else
      bad "$T: AGENT_GUARD_SESSION_ID overrides the payload session (count $(count 'no installed binary was found' "$ERR"))"
    fi

    # 9. Without jq the compact session_id is parsed by the shell. Same id
    # across parents warns once; two ids under ONE parent warn twice, which
    # a parent-PID fallback could not produce.
    : >"$ERR"
    for sub in hook-pre-tool hook-post-tool hook-stop; do
      printf '{"session_id":"no-jq"}' \
        | PATH="$NO_JQ_PATH" AGENT_GUARD_WARNING_DIR="$W-nojq" AGENT_GUARD_INFRA_FAILURE_MODE=open \
          "$PERSONAL" --run "$shell" -c '"$0" "$1" "$2" "$3" "$4"; :' "$shell" "$L" "$host" "$sub" "$CASE/missing/0.0.0" \
          >"$OUT" 2>>"$ERR"
    done
    if [ "$(count 'no installed binary was found' "$ERR")" -eq 1 ]; then
      ok "$T: without jq the compact session_id deduplicates across parents"
    else
      bad "$T: without jq the compact session_id deduplicates across parents (count $(count 'no installed binary was found' "$ERR"))"
    fi
    printf '{"tool_name":"Bash","session_id":"no-jq-a"}' >"$CASE/payload-a"
    printf '{"tool_name":"Bash","session_id":"no-jq-b"}' >"$CASE/payload-b"
    PATH="$NO_JQ_PATH" AGENT_GUARD_WARNING_DIR="$W-nojq-two" \
      "$PERSONAL" --run "$shell" -c '"$0" "$1" "$2" "$3" "$4" <"$5"; "$0" "$1" "$2" "$3" "$4" <"$6"; :' \
      "$shell" "$L" "$host" hook-stop "$CASE/missing/0.0.0" "$CASE/payload-a" "$CASE/payload-b" \
      >"$OUT" 2>"$ERR"
    if [ "$(count 'no installed binary was found' "$ERR")" -eq 2 ]; then
      ok "$T: without jq distinct session ids under one parent warn separately"
    else
      bad "$T: without jq distinct session ids under one parent warn separately (count $(count 'no installed binary was found' "$ERR"))"
    fi

    # 10. No session at all: the parent PID keys the marker.
    "$PERSONAL" --run "$shell" -c 'printf "{}" | "$0" "$1" "$2" "$3" "$4"; printf "{}" | "$0" "$1" "$2" "$3" "$4"; :' \
      "$shell" "$L" "$host" hook-stop "$CASE/missing/0.0.0" >"$OUT" 2>"$ERR" \
      </dev/null
    one_parent=$(count 'no installed binary was found' "$ERR")
    : >"$ERR"
    for attempt in 1 2; do
      printf '{}' | AGENT_GUARD_WARNING_DIR="$W-ppid" \
        "$PERSONAL" --run "$shell" -c '"$0" "$1" "$2" "$3" "$4"; :' "$shell" "$L" "$host" hook-stop "$CASE/missing/0.0.0" \
        >"$OUT" 2>>"$ERR"
    done
    if [ "$one_parent" -eq 1 ] && [ "$(count 'no installed binary was found' "$ERR")" -eq 2 ]; then
      ok "$T: without a session id the parent PID keys the open warning"
    else
      bad "$T: without a session id the parent PID keys the open warning (one parent $one_parent, two parents $(count 'no installed binary was found' "$ERR"))"
    fi

    # 11. A marker that cannot be written is not proof of an earlier warning.
    : >"$CASE/not-a-dir"
    : >"$ERR"
    for attempt in 1 2; do
      printf '{"session_id":"unwritable"}' \
        | AGENT_GUARD_WARNING_DIR="$CASE/not-a-dir/warnings" \
          "$PERSONAL" --run "$shell" "$L" "$host" hook-stop "$CASE/missing/0.0.0" >"$OUT" 2>>"$ERR"
      status=$?
      [ "$status" -eq 0 ] || break
    done
    if [ "$status" -eq 0 ] && [ "$(count 'continuing because AGENT_GUARD_INFRA_FAILURE_MODE=open' "$ERR")" -eq 2 ]; then
      ok "$T: an uncreatable warning dir still warns on every call"
    else
      bad "$T: an uncreatable warning dir still warns on every call (status $status)"
    fi
    if [ "$(id -u)" -ne 0 ]; then
      mkdir -p "$W-readonly"
      chmod 0500 "$W-readonly"
      printf '{"session_id":"readonly"}' \
        | AGENT_GUARD_WARNING_DIR="$W-readonly" \
          "$PERSONAL" --run "$shell" "$L" "$host" hook-stop "$CASE/missing/0.0.0" >"$OUT" 2>"$ERR"
      status=$?
      chmod 0700 "$W-readonly"
      if [ "$status" -eq 0 ] && grep -Fq 'continuing because AGENT_GUARD_INFRA_FAILURE_MODE=open' "$ERR"; then
        ok "$T: a read-only warning dir still warns"
      else
        bad "$T: a read-only warning dir still warns (status $status)"
      fi
    fi

    # 12. stdin reaches the binary byte for byte.
    S="$CASE/stdin-$shell-$host"
    rm -rf "$S"
    mkdir -p "$S"
    fake_version "$S" 3.0.10 3.0.10 complete 'cat'
    printf '{"session_id":"stdin",\n"tool_input":{"command":"printf \\"a\\tb\\""}}\n\n  trailing' >"$CASE/stdin-payload"
    "$PERSONAL" --run "$shell" "$S/3.0.10/hooks/launch.sh" "$host" hook-pre-tool "$S/3.0.10" \
      <"$CASE/stdin-payload" >"$OUT" 2>"$ERR"
    status=$?
    if [ "$status" -eq 0 ] && cmp -s "$CASE/stdin-payload" "$OUT"; then
      ok "$T: stdin reaches the selected binary intact"
    else
      bad "$T: stdin reaches the selected binary intact (status $status)"
    fi
    "$PERSONAL" --run "$shell" "$S/3.0.10/hooks/launch.sh" "$host" hook-pre-tool "$S/3.0.0" \
      <"$CASE/stdin-payload" >"$OUT" 2>"$ERR"
    if cmp -s "$CASE/stdin-payload" "$OUT"; then
      ok "$T: stdin reaches a recovered sibling binary intact"
    else
      bad "$T: stdin reaches a recovered sibling binary intact"
    fi

    # 13. The host pin overrides an inherited AGENT_GUARD_HOOK_HOST, and the
    # binary replaces the launcher process for a hook that continues (Stop
    # here; a hook that carries text under an explicit open, just below).
    P="$CASE/pid-$shell-$host"
    rm -rf "$P"
    mkdir -p "$P"
    # shellcheck disable=SC2016 # expanded by the fake binary, not here
    fake_version "$P" 3.0.9 3.0.9 complete \
      'printf "%s %s\n" "$$" "${AGENT_GUARD_HOOK_HOST-}"'
    printf '{}' | AGENT_GUARD_HOOK_HOST=bogus \
      "$PERSONAL" --run "$shell" -c 'echo "$$" >"$0.pid"; exec "$0" "$1" "$2" "$3" "$4"' \
      "$shell" "$P/3.0.9/hooks/launch.sh" "$host" hook-stop "$P/3.0.9" >"$OUT" 2>"$ERR"
    if [ "$(cat "$OUT")" = "$(cat "$shell.pid" 2>/dev/null) $host" ]; then
      ok "$T: the binary replaces the launcher process with the host pinned"
    else
      bad "$T: the binary replaces the launcher process with the host pinned (wrapper pid $(cat "$shell.pid" 2>/dev/null))"
    fi
    rm -f "$shell.pid"
    printf '{}' | AGENT_GUARD_INFRA_FAILURE_MODE=open \
      "$PERSONAL" --run "$shell" -c 'echo "$$" >"$0.pid"; exec "$0" "$1" "$2" "$3" "$4"' \
      "$shell" "$P/3.0.9/hooks/launch.sh" "$host" hook-pre-tool "$P/3.0.9" >"$OUT" 2>"$ERR"
    if [ "$(cat "$OUT")" = "$(cat "$shell.pid" 2>/dev/null) $host" ]; then
      ok "$T: an explicit open keeps the exec for a hook that carries text"
    else
      bad "$T: an explicit open keeps the exec for a hook that carries text"
    fi
    rm -f "$shell.pid"

    # The hooks whose event carries text to or from the agent block by
    # default when no binary can run, and say why on every call. Stop and
    # SessionStart keep the open default.
    NX="$CASE/noexec-$shell-$host"
    rm -rf "$NX"
    mkdir -p "$NX"
    fake_version "$NX" 3.0.9
    chmod -x "$NX/3.0.9/bin/agent-guard"
    for sub in $TEXT_SUBS; do
      for broken in "missing:$CASE/missing/0.0.0" "not-executable:$NX/3.0.9" "incomplete:$C/4.0.0"; do
        default_ok=yes
        for attempt in first second; do
          printf '{"session_id":"default-block"}' \
            | AGENT_GUARD_WARNING_DIR="$W-default" \
              "$PERSONAL" --run "$shell" "$L" "$host" "$sub" "${broken#*:}" >"$OUT" 2>"$ERR"
          status=$?
          [ "$status" -eq 2 ] && [ ! -s "$OUT" ] && grep -Fq "$DEFAULT_BLOCK" "$ERR" \
            && grep -Fq 'reinstall or update the agent-guard plugin' "$ERR" \
            && ! grep -Fq '=open' "$ERR" || default_ok=no
          case "$sub" in
            hook-post-tool*)
              grep -Fq 'the tool output was not checked and could not be withheld' "$ERR" || default_ok=no ;;
            *) ! grep -Fq 'could not be withheld' "$ERR" || default_ok=no ;;
          esac
        done
        if [ "$default_ok" = yes ]; then
          ok "$T: $sub blocks by default when the binary is ${broken%%:*}"
        else
          bad "$T: $sub blocks by default when the binary is ${broken%%:*} (status $status)"
        fi
      done
    done
    for sub in hook-stop hook-session-start; do
      printf '{"session_id":"default-open"}' \
        | AGENT_GUARD_WARNING_DIR="$W-default-$sub" \
          "$PERSONAL" --run "$shell" "$L" "$host" "$sub" "$CASE/missing/0.0.0" >"$OUT" 2>"$ERR"
      status=$?
      if [ "$status" -eq 0 ] && grep -Fq 'continuing because AGENT_GUARD_INFRA_FAILURE_MODE=open' "$ERR"; then
        ok "$T: $sub keeps the open default with no binary"
      else
        bad "$T: $sub keeps the open default with no binary (status $status)"
      fi
    done
    printf '{"session_id":"explicit-open"}' \
      | AGENT_GUARD_WARNING_DIR="$W-explicit-open" AGENT_GUARD_INFRA_FAILURE_MODE=open \
        "$PERSONAL" --run "$shell" "$L" "$host" hook-user-prompt "$CASE/missing/0.0.0" >"$OUT" 2>"$ERR"
    status=$?
    if [ "$status" -eq 0 ] && grep -Fq 'continuing because AGENT_GUARD_INFRA_FAILURE_MODE=open' "$ERR"; then
      ok "$T: an explicit open lets a hook that carries text continue with no binary"
    else
      bad "$T: an explicit open lets a hook that carries text continue with no binary (status $status)"
    fi

    # A binary that starts and ends with a status other than 0 or 2 did not
    # finish its check: for the hooks that carry text that is a block with the
    # reason. 0 and 2 pass through untouched, and so does everything under an
    # explicit open or for the other hooks.
    K="$CASE/crash-$shell-$host"
    rm -rf "$K"
    mkdir -p "$K"
    fake_version "$K" 1.0.0 1.0.0 complete 'cat >/dev/null; echo fine; exit 0'
    fake_version "$K" 1.0.1 1.0.1 complete 'cat >/dev/null; echo partial; exit 1'
    fake_version "$K" 1.0.2 1.0.2 complete 'cat >/dev/null; echo verdict; echo reason >&2; exit 2'
    # shellcheck disable=SC2016 # expanded by the fake binary, not here
    fake_version "$K" 1.0.9 1.0.9 complete 'cat >/dev/null; kill -KILL "$$"'
    for sub in $TEXT_SUBS; do
      crash_ok=yes
      printf '{}' | "$PERSONAL" --run "$shell" "$K/1.0.1/hooks/launch.sh" "$host" "$sub" "$K/1.0.1" >"$OUT" 2>"$ERR"
      status=$?
      [ "$status" -eq 2 ] && grep -Fq 'ended with status 1 before it finished its check' "$ERR" \
        && grep -Fq "$DEFAULT_BLOCK" "$ERR" || crash_ok=no
      printf '{}' | "$PERSONAL" --run "$shell" "$K/1.0.9/hooks/launch.sh" "$host" "$sub" "$K/1.0.9" >"$OUT" 2>"$ERR"
      status=$?
      [ "$status" -eq 2 ] && grep -Fq 'ended with status 137 before it finished its check' "$ERR" || crash_ok=no
      if [ "$crash_ok" = yes ]; then
        ok "$T: $sub turns a binary that exits 1 or dies of a signal into a block with the reason"
      else
        bad "$T: $sub turns a binary that exits 1 or dies of a signal into a block with the reason (status $status)"
      fi
      printf '{}' | "$PERSONAL" --run "$shell" "$K/1.0.0/hooks/launch.sh" "$host" "$sub" "$K/1.0.0" >"$OUT" 2>"$ERR"
      status=$?
      pass_ok=yes
      [ "$status" -eq 0 ] && [ "$(cat "$OUT")" = fine ] && [ ! -s "$ERR" ] || pass_ok=no
      printf '{}' | "$PERSONAL" --run "$shell" "$K/1.0.2/hooks/launch.sh" "$host" "$sub" "$K/1.0.2" >"$OUT" 2>"$ERR"
      status=$?
      [ "$status" -eq 2 ] && [ "$(cat "$OUT")" = verdict ] && [ "$(cat "$ERR")" = reason ] || pass_ok=no
      if [ "$pass_ok" = yes ]; then
        ok "$T: $sub passes the binary's 0 and 2 through with its output untouched"
      else
        bad "$T: $sub passes the binary's 0 and 2 through with its output untouched (status $status)"
      fi
    done
    printf '{}' | AGENT_GUARD_INFRA_FAILURE_MODE=open \
      "$PERSONAL" --run "$shell" "$K/1.0.1/hooks/launch.sh" "$host" hook-pre-tool "$K/1.0.1" >"$OUT" 2>"$ERR"
    status=$?
    if [ "$status" -eq 1 ] && [ "$(cat "$OUT")" = partial ] && [ ! -s "$ERR" ]; then
      ok "$T: an explicit open passes a crashed binary's status through as before"
    else
      bad "$T: an explicit open passes a crashed binary's status through as before (status $status)"
    fi
    printf '{}' | AGENT_GUARD_INFRA_FAILURE_MODE=closed \
      "$PERSONAL" --run "$shell" "$K/1.0.1/hooks/launch.sh" "$host" hook-post-tool "$K/1.0.1" >"$OUT" 2>"$ERR"
    status=$?
    if [ "$status" -eq 2 ] && grep -Fq 'blocking because AGENT_GUARD_INFRA_FAILURE_MODE=closed' "$ERR" \
       && grep -Fq 'the tool output was not checked and could not be withheld' "$ERR"; then
      ok "$T: closed mode blocks a crashed PostToolUse binary and says the output was not withheld"
    else
      bad "$T: closed mode blocks a crashed PostToolUse binary and says the output was not withheld (status $status)"
    fi
    stop_ok=yes
    for stop_mode in '' closed; do
      printf '{}' | AGENT_GUARD_INFRA_FAILURE_MODE="$stop_mode" \
        "$PERSONAL" --run "$shell" "$K/1.0.1/hooks/launch.sh" "$host" hook-stop "$K/1.0.1" >"$OUT" 2>"$ERR"
      [ "$?" -eq 1 ] && [ ! -s "$ERR" ] || stop_ok=no
    done
    if [ "$stop_ok" = yes ]; then
      ok "$T: hook-stop still hands a crashed binary's status to the host"
    else
      bad "$T: hook-stop still hands a crashed binary's status to the host"
    fi

    # A TERM that reaches the launcher goes on to the binary, and the launcher
    # collects it before it leaves: nothing keeps running.
    G="$CASE/term-$shell-$host"
    rm -rf "$G"
    mkdir -p "$G"
    fake_version "$G" 2.0.0 2.0.0 complete "$term_body"
    printf '{}' >"$CASE/term-input"
    "$PERSONAL" --run "$shell" "$G/2.0.0/hooks/launch.sh" "$host" hook-pre-tool "$G/2.0.0" \
      <"$CASE/term-input" >"$OUT" 2>"$ERR" &
    launcher_pid=$!
    tries=0
    while [ ! -s "$G/2.0.0/bin/agent-guard.pid" ] && [ "$tries" -lt 100 ]; do
      sleep 0.1
      tries=$((tries + 1))
    done
    child_pid=$(cat "$G/2.0.0/bin/agent-guard.pid" 2>/dev/null)
    kill -TERM "$launcher_pid" 2>/dev/null
    wait "$launcher_pid"
    status=$?
    if [ -n "$child_pid" ] && [ "$child_pid" != "$launcher_pid" ] && [ "$status" -eq 2 ] \
       && [ -s "$G/2.0.0/bin/agent-guard.term" ] && ! kill -0 "$child_pid" 2>/dev/null \
       && grep -Fq 'before it finished its check' "$ERR"; then
      ok "$T: a TERM sent to the launcher reaches the binary and leaves nothing running"
    else
      bad "$T: a TERM sent to the launcher reaches the binary and leaves nothing running (status $status, child ${child_pid:-none})"
      [ -z "$child_pid" ] || kill -KILL "$child_pid" 2>/dev/null
    fi

    # 14. Invalid arguments never reach a binary and get the policy.
    for args in "gemini hook-pre-tool" ":empty: hook-pre-tool" "$host scan-staged" \
      "$host hook-Pre-tool" "$host hook-pre-tool;id" "$host hook-pre/../tool"; do
      a_host=${args%% *}
      a_sub=${args#* }
      [ "$a_host" = :empty: ] && a_host=
      printf '{"session_id":"invalid"}' \
        | AGENT_GUARD_WARNING_DIR="$W-invalid" \
          "$PERSONAL" --run "$shell" "$L" "$a_host" "$a_sub" "$C/3.0.9" >"$OUT" 2>"$ERR"
      status=$?
      if [ "$status" -eq 0 ] && [ ! -s "$OUT" ] \
         && grep -Fq 'unsupported host or hook subcommand; continuing because AGENT_GUARD_INFRA_FAILURE_MODE=open' "$ERR"; then
        ok "$T: invalid arguments '$args' get the open policy without executing"
      else
        bad "$T: invalid arguments '$args' get the open policy without executing (status $status)"
      fi
    done
    printf '{}' | AGENT_GUARD_INFRA_FAILURE_MODE=closed \
      "$PERSONAL" --run "$shell" "$L" "$host" scan-staged "$C/3.0.9" >"$OUT" 2>"$ERR"
    status=$?
    if [ "$status" -eq 2 ] && [ ! -s "$OUT" ] \
       && grep -Fq 'unsupported host or hook subcommand; blocking because AGENT_GUARD_INFRA_FAILURE_MODE=closed' "$ERR"; then
      ok "$T: an invalid subcommand is blocked with a reason in closed mode"
    else
      bad "$T: an invalid subcommand is blocked with a reason in closed mode (status $status)"
    fi
    for argc in 2 4; do
      if [ "$argc" -eq 2 ]; then
        printf '{}' | "$PERSONAL" --run "$shell" "$L" "$host" hook-pre-tool >"$OUT" 2>"$ERR"
      else
        printf '{}' | "$PERSONAL" --run "$shell" "$L" "$host" hook-pre-tool "$C/3.0.9" extra >"$OUT" 2>"$ERR"
      fi
      status=$?
      if [ "$status" -eq 0 ] && [ ! -s "$OUT" ] && grep -Fq 'unsupported host or hook subcommand' "$ERR"; then
        ok "$T: $argc arguments are refused without executing"
      else
        bad "$T: $argc arguments are refused without executing (status $status)"
      fi
    done
  done

  # 15. The marker key includes the host: one session warns once per host.
  : >"$ERR"
  for host in claude codex claude codex; do
    printf '{"session_id":"per-host"}' \
      | AGENT_GUARD_WARNING_DIR="$CASE/warn-$shell-per-host" \
        "$PERSONAL" --run "$shell" "$LAUNCHER" "$host" hook-stop "$CASE/missing/0.0.0" >"$OUT" 2>>"$ERR"
  done
  if [ "$(count 'no installed binary was found' "$ERR")" -eq 2 ] \
     && [ "$(count 'agent-guard: CLAUDE_PLUGIN_ROOT env not set' "$ERR")" -eq 1 ] \
     && [ "$(count 'agent-guard: PLUGIN_ROOT env not set' "$ERR")" -eq 1 ]; then
    ok "$shell: the open warning is once per host and names each host's root variable"
  else
    bad "$shell: the open warning is once per host and names each host's root variable"
  fi

  # 16. The default warning dir is the CLI's warning_root, created private,
  # and the marker keeps the manifest-<host>-<cksum>-<mode> name.
  TD="$CASE/tmpdir-$shell"
  mkdir -p "$TD"
  printf '{"session_id":"default-dir"}' \
    | env -u AGENT_GUARD_WARNING_DIR TMPDIR="$TD" \
      "$PERSONAL" --run "$shell" "$LAUNCHER" claude hook-stop "$CASE/missing/0.0.0" >"$OUT" 2>"$ERR"
  sh "$ROOT/tests/helpers/extract-functions.sh" "$GUARD" "$CASE" warning_root >/dev/null 2>&1
  cli_root=$(env -u AGENT_GUARD_WARNING_DIR TMPDIR="$TD" \
    "$shell" -c '. "$0"; warning_root' "$CASE/warning_root.sh" 2>/dev/null)
  marker_sum=$(printf %s default-dir | cksum)
  if [ -n "$cli_root" ] && [ "$cli_root" = "$TD/agent-guard-warnings-$(id -u)" ] \
     && [ -f "$cli_root/manifest-claude-$marker_sum-open" ] \
     && case $(ls -ld "$cli_root") in drwx------*) true ;; *) false ;; esac; then
    ok "$shell: the default warning dir matches the CLI warning_root and is private"
  else
    bad "$shell: the default warning dir matches the CLI warning_root and is private (cli: $cli_root)"
    ls -la "$TD" | sed 's/^/  tmpdir: /'
  fi
done

# The manifest command answers by itself when no launcher exists anywhere. It
# follows the same defaults, and an unrecognised value is read as unset. It
# reads no settings file, so open, from the environment or the file the shim
# writes, leaves each event at its default.
for host in claude codex; do
  case "$host" in
    claude) manifest="$ROOT/plugins/agent-guard/hooks/hooks.json"; root_var=CLAUDE_PLUGIN_ROOT ;;
    *) manifest="$ROOT/plugins/agent-guard/hooks.json"; root_var=PLUGIN_ROOT ;;
  esac
  for event in $(jq -r '.hooks | keys[]' "$manifest"); do
    command=$(jq -r --arg e "$event" '.hooks[$e][0].hooks[0].command' "$manifest")
    case "$event" in
      Stop|SessionStart) want=0; why='continuing because AGENT_GUARD_INFRA_FAILURE_MODE=open' ;;
      *) want=2; why='blocking because AGENT_GUARD_INFRA_FAILURE_MODE=unset' ;;
    esac
    line_ok=yes
    for value in '' sometimes; do
      printf '{}' | env "$root_var=$CASE/no-plugin/0.0.0" AGENT_GUARD_INFRA_FAILURE_MODE="$value" \
        "$PERSONAL" --run sh -c "$command" >"$OUT" 2>"$ERR"
      status=$?
      [ "$status" -eq "$want" ] && [ ! -s "$OUT" ] && grep -Fq "$why" "$ERR" || line_ok=no
      [ "$want" -eq 0 ] || ! grep -Fq '=open' "$ERR" || line_ok=no
    done
    printf '{}' | env "$root_var=$CASE/no-plugin/0.0.0" AGENT_GUARD_INFRA_FAILURE_MODE=open \
      "$PERSONAL" --run sh -c "$command" >"$OUT" 2>"$ERR"
    [ "$?" -eq "$want" ] && grep -Fq "$why" "$ERR" || line_ok=no
    printf '{}' | env "$root_var=$CASE/no-plugin/0.0.0" AGENT_GUARD_INFRA_FAILURE_MODE=closed \
      "$PERSONAL" --run sh -c "$command" >"$OUT" 2>"$ERR"
    [ "$?" -eq 2 ] && grep -Fq 'blocking because AGENT_GUARD_INFRA_FAILURE_MODE=closed' "$ERR" || line_ok=no
    if [ "$line_ok" = yes ]; then
      ok "$host $event: the manifest command's own fallback has the event's default (status $want unset)"
    else
      bad "$host $event: the manifest command's own fallback has the event's default (want $want unset)"
    fi
  done
done

# 16b. bin/lib: a fallback root whose binary names lib files on the line after
# VERSION is complete only when each of them is a readable regular file in a
# plain bin/lib directory whose last line names the binary's release; a release
# from before bin/lib names none (3.0.9 above). The host-selected root runs its
# binary, which checks its own lib.
fake_lib() { # VERSION-DIR STATE
  fl_bin="$1/bin/agent-guard"
  { sed -n '1,2p' "$fl_bin"; printf '%s\n' "AG_LIB_FILES='data-a.sh core.sh'"; sed '1,2d' "$fl_bin"; } >"$fl_bin.new" \
    && mv "$fl_bin.new" "$fl_bin" && chmod +x "$fl_bin"
  mkdir -p "$1/bin/lib"
  printf 'AG_LIB_VERSION=%s\n' "${1##*/}" >"$1/bin/lib/data-a.sh"
  printf 'x=1\nAG_LIB_VERSION=%s\n' "${1##*/}" >"$1/bin/lib/core.sh"
  case "$2" in
    release) printf 'x=1\nAG_LIB_VERSION=0.0.1\n' >"$1/bin/lib/core.sh" ;;
    first-release) printf 'AG_LIB_VERSION=0.0.1\n' >"$1/bin/lib/data-a.sh" ;;
    empty) : >"$1/bin/lib/core.sh" ;;
    missing) rm "$1/bin/lib/core.sh" ;;
    symlink) rm "$1/bin/lib/core.sh" && ln -s data-a.sh "$1/bin/lib/core.sh" ;;
    directory) mv "$1/bin/lib" "$1/bin/lib-real" && ln -s lib-real "$1/bin/lib" ;;
    glob) sed "s/^AG_LIB_FILES=.*/AG_LIB_FILES='data-a.sh *'/" "$fl_bin" >"$fl_bin.new" \
      && mv "$fl_bin.new" "$fl_bin" && chmod +x "$fl_bin" && : >"$1/bin/lib/x" ;;
  esac
}
for state in complete missing symlink directory glob release first-release empty; do
  LC="$CASE/lib-cache-$state"
  mkdir -p "$LC"
  fake_version "$LC" 6.0.0
  fake_lib "$LC/6.0.0" complete
  fake_version "$LC" 7.0.0
  fake_lib "$LC/7.0.0" "$state"
  printf '{}' | "$PERSONAL" --run sh "$LC/6.0.0/hooks/launch.sh" claude hook-stop "$LC/0.0.1" >"$OUT" 2>"$ERR"
  status=$?
  case "$state" in complete) want=selected-7.0.0 ;; *) want=selected-6.0.0 ;; esac
  if [ "$status" -eq 0 ] && [ "$(cat "$OUT")" = "$want host=claude argc=1 args=hook-stop" ]; then
    ok "bin/lib $state: a deleted root recovers $want"
  else
    bad "bin/lib $state: a deleted root recovers $want (status $status)"
  fi
  printf '{}' | AGENT_GUARD_INFRA_FAILURE_MODE=closed "$PERSONAL" --run sh "$LC/7.0.0/hooks/launch.sh" claude hook-pre-tool "$LC/7.0.0" >"$OUT" 2>"$ERR"
  status=$?
  if [ "$status" -eq 0 ] && [ "$(cat "$OUT")" = "selected-7.0.0 host=claude argc=1 args=hook-pre-tool" ]; then
    ok "bin/lib $state: the host-selected root runs its own binary"
  else
    bad "bin/lib $state: the host-selected root runs its own binary (status $status)"
  fi
done

# 18. AGENT_GUARD_HOOK_TIMING=on: one metadata record per call in the state
# directory; off (unset or any other value) writes nothing and changes nothing.
# shellcheck disable=SC2016 # expanded by the fake binary, not here
timing_body='p=$(cat); printf "got=%s\n" "$p"; sleep "${FAKE_SLEEP:-0}"; exit "${FAKE_STATUS:-0}"'
# timing_last FILE HOST HOOK PATH STATUS [TOOL]: the last record is format 2
# with these fields, a Unix time and a millisecond count, and nothing else.
# Without TOOL the record names no tool (-).
# Without a millisecond clock (no date +%N and no perl) the duration is -.
have_ms=0
case $(date +%s%N 2>/dev/null) in
  ""|*[!0-9]*) ;;
  ????????????????*) have_ms=1 ;;
esac
command -v perl >/dev/null 2>&1 && have_ms=1
timing_last() {
  [ -f "$1" ] && awk -F '\t' -v h="$2" -v k="$3" -v p="$4" -v s="$5" -v t="${6:--}" -v m="$have_ms" '
    { n = NF; a = $1; b = $2; c = $3; d = $4; e = $5; f = $6; g = $7; i = $8 }
    END { exit !(n == 8 && a == "2" && b ~ /^[0-9]+$/ && c == h && d == k \
      && e == p && f == s && (g ~ /^[0-9]+$/ || (m == 0 && g == "-")) && i == t) }' "$1"
}
# timing_last3 FILE HOST HOOK PATH STATUS TOOL ARM REASON: the same for a
# format 3 record (AGENT_GUARD_NATIVE_HOOKS=ab).
timing_last3() {
  [ -f "$1" ] && awk -F '\t' -v h="$2" -v k="$3" -v p="$4" -v s="$5" -v t="$6" -v r="$7" -v q="$8" -v m="$have_ms" '
    { n = NF; a = $1; b = $2; c = $3; d = $4; e = $5; f = $6; g = $7; i = $8; j = $9; l = $10 }
    END { exit !(n == 10 && a == "3" && b ~ /^[0-9]+$/ && c == h && d == k \
      && e == p && f == s && (g ~ /^[0-9]+$/ || (m == 0 && g == "-")) && i == t && j == r && l == q) }' "$1"
}
# timed CMD...: runs a launcher with stdout and stderr in OUT and ERR, and
# returns its status only once a timing writer it left in the background has
# exited: the writer inherits fd 9, the write end of the pipe cat reads.
timed() {
  ( "$@" 9>&1 >"$OUT" 2>"$ERR"; echo "$?" >"$CASE/timed-status" ) | cat >/dev/null
  return "$(cat "$CASE/timed-status")"
}
lines_of() { # lines_of FILE
  if [ -f "$1" ]; then wc -l <"$1" | tr -d ' '; else echo 0; fi
}
# A fixed clock: with FAKE_NOW set, date answers it for +%s and +%s%N (the
# launcher's samples), so every record lands in one known day file; without
# it the real date runs. FAKE_MS (three digits) sets the millisecond.
CK="$CASE/timing-clock"
mkdir -p "$CK"
{
  printf '#!/bin/sh\nreal=%s\n' "$(command -v date)"
  cat <<'EOF'
[ -n "${FAKE_NOW:-}" ] || exec "$real" "$@"
case "$*" in
  *%N*) printf '%s%s000000\n' "$FAKE_NOW" "${FAKE_MS:-000}" ;;
  *%s*) printf '%s\n' "$FAKE_NOW" ;;
  *) exec "$real" "$@" ;;
esac
EOF
} >"$CK/date"
chmod 755 "$CK/date"
timing_path=$PATH
PATH="$CK:$PATH"
FAKE_NOW=1796558400 # 2026-12-06 12:00:00 UTC
export FAKE_NOW
TDAY=2026-12-06
# timing_fill FILE SIZE START KEPT: a sparse private day file of SIZE bytes
# whose W line holds START and KEPT and whose last line is short.
timing_fill() {
  printf 'W\t%s\t%s\n' "$3" "$4" >"$1" && chmod 600 "$1" \
    && printf '\n-\n' | dd of="$1" bs=1 seek=$(($2 - 3)) conv=notrunc 2>/dev/null
}
timing_w() { # timing_w FILE START KEPT: the file starts with that W line
  [ "$(sed -n 1p "$1" 2>/dev/null)" = "$(printf 'W\t%s\t%s' "$2" "$3")" ]
}
timing_newest() { # timing_newest STATE: the newest day file, on the real clock
  for tn_f in "$1"/agent-guard/hook-timing-*.log; do :; done
  printf '%s' "$tn_f"
}
for shell in $shells; do
  TC="$CASE/timing-cache-$shell-unique-root-word"
  make_cache "$TC"
  fake_version "$TC" 3.0.9 3.0.9 complete "$timing_body"
  TL="$TC/3.0.9/hooks/launch.sh"
  payload='{"session_id":"timing-session-word","tool_name":"Bash","tool_input":{"command":"echo timing-command-word","file_path":"/timing/path/word"},"prompt":"timing-prompt-word"}'

  # Off by default, and for values other than on: no state directory appears.
  for value in unset '' 1 ON yes; do
    S="$CASE/timing-off-$shell-$value"
    if [ "$value" = unset ]; then
      printf '%s' "$payload" | timed env -u AGENT_GUARD_HOOK_TIMING XDG_STATE_HOME="$S" \
        "$PERSONAL" --run "$shell" "$TL" claude hook-pre-tool "$TC/3.0.9"
    else
      printf '%s' "$payload" | timed env AGENT_GUARD_HOOK_TIMING="$value" XDG_STATE_HOME="$S" \
        "$PERSONAL" --run "$shell" "$TL" claude hook-pre-tool "$TC/3.0.9"
    fi
    status=$?
    if [ "$status" -eq 0 ] && [ "$(cat "$OUT")" = "got=$payload" ] && [ ! -s "$ERR" ] && [ ! -e "$S" ]; then
      ok "$shell: timing $value is off and writes nothing"
    else
      bad "$shell: timing $value is off and writes nothing (status $status)"
    fi
  done

  # Off, the launcher runs none of the commands timing uses, for a hook that
  # stays its parent and one handed over with exec. Each shim on PATH logs its
  # name and runs the real command; on is the control that the shims are used.
  SH="$CASE/timing-shims-$shell"
  mkdir -p "$SH"
  for n in date perl ls find wc chmod mv rmdir mkdir; do
    real=$(command -v "$n") || continue
    printf '#!/bin/sh\necho %s >>"$SHIM_LOG"\nexec %s "$@"\n' "$n" "$real" >"$SH/$n"
    chmod 755 "$SH/$n"
  done
  shims_ok=yes
  for sub in hook-pre-tool hook-stop; do
    rm -f "$CASE/timing-shims.log"
    printf '{}' | timed env -u AGENT_GUARD_HOOK_TIMING SHIM_LOG="$CASE/timing-shims.log" PATH="$SH:$PATH" \
      XDG_STATE_HOME="$CASE/timing-shim-state-$shell" "$PERSONAL" --run "$shell" "$TL" claude "$sub" "$TC/3.0.9"
    [ "$?" -eq 0 ] && [ ! -e "$CASE/timing-shims.log" ] || shims_ok="no ($sub: $(tr '\n' ' ' <"$CASE/timing-shims.log" 2>/dev/null))"
  done
  rm -f "$CASE/timing-shims.log"
  printf '{}' | timed env AGENT_GUARD_HOOK_TIMING=on SHIM_LOG="$CASE/timing-shims.log" PATH="$SH:$PATH" \
    XDG_STATE_HOME="$CASE/timing-shim-state-$shell" "$PERSONAL" --run "$shell" "$TL" claude hook-pre-tool "$TC/3.0.9"
  if [ "$shims_ok" = yes ] && grep -qx mkdir "$CASE/timing-shims.log" 2>/dev/null; then
    ok "$shell: timing off runs no extra command"
  else
    bad "$shell: timing off runs no extra command ($shims_ok)"
  fi

  S="$CASE/timing-on-$shell"
  G="$S/agent-guard"
  F="$G/hook-timing-$TDAY.log"
  # A text hook that passes: stdin reaches the binary and one record is written
  # in a new private directory and day file, after its W line.
  printf '%s' "$payload" | timed env AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$S" \
    "$PERSONAL" --run "$shell" "$TL" claude hook-pre-tool "$TC/3.0.9"
  status=$?
  if [ "$status" -eq 0 ] && [ "$(cat "$OUT")" = "got=$payload" ] && [ ! -s "$ERR" ] \
     && [ "$(lines_of "$F")" -eq 2 ] && timing_w "$F" "$FAKE_NOW" "$FAKE_NOW" \
     && timing_last "$F" claude hook-pre-tool shell 0 \
     && case $(ls -ld "$G") in drwx------*) true ;; *) false ;; esac \
     && case $(ls -l "$F") in -rw-------*) true ;; *) false ;; esac; then
    ok "$shell: timing on writes one private record for a passing hook"
  else
    bad "$shell: timing on writes one private record for a passing hook (status $status)"
    sed 's/^/  record: /' "$F" 2>/dev/null
  fi

  # A hook handed over with exec is not timed and still replaces the
  # launcher: Stop by default, and a text hook under the open policy.
  # shellcheck disable=SC2016 # expanded by the fake binary, not here
  fake_version "$TC" 3.0.11 3.0.11 complete 'cat >/dev/null; echo "$$"; exit 7'
  before=$(lines_of "$F")
  exec_ok=yes
  for hv in hook-stop: hook-pre-tool:open; do
    rm -f "$CASE/timing-exec.pid"
    printf '{}' | timed env P="$CASE/timing-exec.pid" AGENT_GUARD_HOOK_TIMING=on \
      AGENT_GUARD_INFRA_FAILURE_MODE="${hv#*:}" XDG_STATE_HOME="$S" \
      "$PERSONAL" --run "$shell" -c 'echo "$$" >"$P"; exec "$0" "$@"' "$shell" "$TL" codex "${hv%%:*}" "$TC/3.0.11"
    [ "$?" -eq 7 ] && [ "$(cat "$OUT")" = "$(cat "$CASE/timing-exec.pid" 2>/dev/null)" ] || exec_ok=no
  done
  if [ "$exec_ok" = yes ] && [ "$(lines_of "$F")" -eq "$before" ]; then
    ok "$shell: timing on leaves a hook handed over with exec untimed and unchanged"
  else
    bad "$shell: timing on leaves a hook handed over with exec untimed and unchanged"
  fi

  # A text hook that blocks records the 2 the host sees.
  printf '{}' | timed env FAKE_STATUS=7 AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$S" \
    "$PERSONAL" --run "$shell" "$TL" codex hook-user-prompt "$TC/3.0.9"
  status=$?
  if [ "$status" -eq 2 ] && grep -Fq 'the hook ended with status 7 before it finished its check' "$ERR" \
     && timing_last "$F" codex hook-user-prompt shell 2; then
    ok "$shell: timing on keeps the block on an unfinished check and records 2"
  else
    bad "$shell: timing on keeps the block on an unfinished check and records 2 (status $status)"
  fi

  # The wall time is measured, not a constant: on the real clock, in a
  # directory of its own (a run across midnight writes two day files).
  SW="$CASE/timing-wall-$shell"
  printf '{}' | timed env -u FAKE_NOW FAKE_SLEEP=1 AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$SW" \
    "$PERSONAL" --run "$shell" "$TL" claude hook-pre-tool "$TC/3.0.9"
  wall=$(cat "$SW"/agent-guard/hook-timing-*.log 2>/dev/null | tail -n 1 | cut -f 7)
  case "$wall" in ""|*[!0-9]*) wall=0 ;; esac
  if [ "$have_ms" -eq 0 ]; then
    ok "$shell: timing on records wall milliseconds # SKIP no millisecond clock"
  elif [ "$wall" -ge 900 ] && [ "$wall" -lt 10000 ]; then
    ok "$shell: timing on records wall milliseconds"
  else
    bad "$shell: timing on records wall milliseconds (got $wall)"
  fi

  # No binary ran: path none, with the infrastructure policy's status. A
  # call this shell does not stay to see end, a malformed call, and a name
  # that is not a hook read no clock and write nothing.
  printf '{}' | timed env AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$S" AGENT_GUARD_WARNING_DIR="$CASE/timing-warn-$shell" \
    "$PERSONAL" --run "$shell" "$TL" claude hook-pre-tool "$CASE/missing/0.0.0"
  first=$?
  first_ok=no
  timing_last "$F" claude hook-pre-tool none 2 && first_ok=yes
  before=$(lines_of "$F")
  printf '{}' | timed env AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$S" AGENT_GUARD_WARNING_DIR="$CASE/timing-warn-$shell" \
    "$PERSONAL" --run "$shell" "$TL" claude hook-stop "$CASE/missing/0.0.0"
  s1=$?
  printf '{}' | timed env AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$S" \
    "$PERSONAL" --run "$shell" "$TL" claude 'hook-pre-tool;echo' "$TC/3.0.9"
  s2=$?
  printf '{}' | timed env AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$S" AGENT_GUARD_WARNING_DIR="$CASE/timing-warn-$shell" \
    "$PERSONAL" --run "$shell" "$TL" claude hook-timing-example-word "$CASE/missing/0.0.0"
  s3=$?
  if [ "$first" -eq 2 ] && [ "$first_ok" = yes ] && [ "$s1" -eq 0 ] && [ "$s2" -eq 0 ] \
     && [ "$s3" -eq 0 ] && [ ! -s "$OUT" ] && [ "$(lines_of "$F")" -eq "$before" ]; then
    ok "$shell: timing on records path none for a blocking hook and nothing for untimed calls"
  else
    bad "$shell: timing on records path none for a blocking hook and nothing for untimed calls (statuses $first $s1 $s2 $s3)"
  fi

  # Nothing from the payload, command line or plugin root is written.
  if grep -Fq timing- "$F" || grep -Fq unique-root-word "$F" || grep -Fq "$CASE" "$F" \
     || grep -Fq session "$F" || grep -Fq '{' "$F" || grep -Fq example "$F" || [ "$(lines_of "$F")" -ne 4 ]; then
    bad "$shell: timing records hold no input text, path or session"
    sed 's/^/  record: /' "$F"
  else
    ok "$shell: timing records hold no input text, path or session"
  fi

  # A timing file that is not private (mode 0644, or a second hard link) is
  # never written; the hook result is unchanged.
  cp "$F" "$CASE/timing-keep-$shell"
  chmod 644 "$F"
  before=$(lines_of "$F")
  printf '{}' | timed env AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$S" \
    "$PERSONAL" --run "$shell" "$TL" claude hook-pre-tool "$TC/3.0.9"
  open_status=$?
  open_lines=$(lines_of "$F")
  chmod 600 "$F"
  ln "$F" "$CASE/timing-link-$shell"
  printf '{}' | timed env AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$S" \
    "$PERSONAL" --run "$shell" "$TL" claude hook-pre-tool "$TC/3.0.9"
  link_status=$?
  if [ "$open_status" -eq 0 ] && [ "$link_status" -eq 0 ] && [ "$open_lines" -eq "$before" ] \
     && [ "$(lines_of "$F")" -eq "$before" ]; then
    ok "$shell: timing never writes a file that is open to others or hard-linked"
  else
    bad "$shell: timing never writes a file that is open to others or hard-linked ($before $open_lines $(lines_of "$F"))"
  fi
  rm -f "$CASE/timing-link-$shell"

  # The day cap: below 16776192 bytes a record appends; from there the day
  # ends with one X line and the time and takes nothing more, for either
  # host. GNU ls scales its size column by LS_BLOCK_SIZE, so the size is read
  # in bytes.
  timing_fill "$F" 16776191 "$FAKE_NOW" "$FAKE_NOW"
  printf '{}' | timed env LS_BLOCK_SIZE=1K AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$S" \
    "$PERSONAL" --run "$shell" "$TL" claude hook-pre-tool "$TC/3.0.9"
  s1=$?
  below=no
  timing_last "$F" claude hook-pre-tool shell 0 && below=yes
  printf '{}' | timed env LS_BLOCK_SIZE=human-readable AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$S" \
    "$PERSONAL" --run "$shell" "$TL" claude hook-pre-tool "$TC/3.0.9"
  s2=$?
  capped=$(wc -c <"$F" | tr -d ' ')
  printf '{}' | timed env AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$S" \
    "$PERSONAL" --run "$shell" "$TL" codex hook-pre-tool "$TC/3.0.9"
  s3=$?
  if [ "$s1" -eq 0 ] && [ "$s2" -eq 0 ] && [ "$s3" -eq 0 ] && [ "$below" = yes ] \
     && [ "$(tail -n 1 "$F")" = "$(printf 'X\t%s' "$FAKE_NOW")" ] \
     && [ "$(tail -n 2 "$F" | grep -c '^X')" -eq 1 ] \
     && [ "$(wc -c <"$F" | tr -d ' ')" -eq "$capped" ] && [ "$capped" -le 16777216 ]; then
    ok "$shell: a timing day file takes records below 16 MiB, then ends with one X line"
  else
    bad "$shell: a timing day file takes records below 16 MiB, then ends with one X line ($s1 $s2 $s3 $below $capped)"
  fi

  # One writer at a time: while another writer holds a fresh lock this one
  # drops its record after its wait, and a lock older than a minute (left by
  # a killed writer) is broken, as is a second lock a killed breaker left.
  rm -f "$F"
  mkdir "$G/hook-timing.lock"
  printf '{}' | timed env AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$S" \
    "$PERSONAL" --run "$shell" "$TL" claude hook-pre-tool "$TC/3.0.9"
  held_status=$?
  held=$(lines_of "$F")
  mkdir "$G/hook-timing.break"
  touch -t 200001010000 "$G/hook-timing.lock" "$G/hook-timing.break"
  printf '{}' | timed env AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$S" \
    "$PERSONAL" --run "$shell" "$TL" claude hook-pre-tool "$TC/3.0.9"
  if [ "$held_status" -eq 0 ] && [ "$held" -eq 0 ] && [ "$(lines_of "$F")" -eq 2 ] \
     && timing_last "$F" claude hook-pre-tool shell 0 \
     && [ ! -e "$G/hook-timing.lock" ] && [ ! -e "$G/hook-timing.break" ]; then
    ok "$shell: timing writers take turns and break a lock left over a minute"
  else
    bad "$shell: timing writers take turns and break a lock left over a minute ($held $(lines_of "$F"))"
  fi

  # When a day starts, day files older than the 13 days before it go and
  # the W line keeps the start of the oldest day that remains. Files from
  # earlier versions, a directory and a symlink with a day name stay.
  S7="$CASE/timing-age-$shell"
  G7="$S7/agent-guard"
  mkdir -p "$G7"
  chmod 700 "$G7"
  d13=$((FAKE_NOW - 13 * 86400))
  timing_fill "$G7/hook-timing-2026-11-22.log" 4096 $((d13 - 86400)) $((d13 - 86400))
  timing_fill "$G7/hook-timing-2026-11-23.log" 4096 "$d13" "$d13"
  timing_fill "$G7/hook-timing-2026-12-05.log" 4096 $((FAKE_NOW - 86400)) "$d13"
  printf 'old\n' >"$G7/hook-timing.log"
  printf 'old\n' >"$G7/hook-timing.log.1"
  mkdir "$G7/hook-timing-2026-01-01.log"
  : >"$S7/elsewhere"
  ln -s "$S7/elsewhere" "$G7/hook-timing-2026-01-02.log"
  printf '{}' | timed env AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$S7" \
    "$PERSONAL" --run "$shell" "$TL" claude hook-pre-tool "$TC/3.0.9"
  status=$?
  if [ "$status" -eq 0 ] && [ ! -e "$G7/hook-timing-2026-11-22.log" ] \
     && [ -f "$G7/hook-timing-2026-11-23.log" ] && [ -f "$G7/hook-timing-2026-12-05.log" ] \
     && [ -f "$G7/hook-timing.log" ] && [ -f "$G7/hook-timing.log.1" ] \
     && [ -d "$G7/hook-timing-2026-01-01.log" ] && [ -L "$G7/hook-timing-2026-01-02.log" ] \
     && [ -f "$S7/elsewhere" ] && timing_w "$G7/hook-timing-$TDAY.log" "$FAKE_NOW" "$d13" \
     && timing_last "$G7/hook-timing-$TDAY.log" claude hook-pre-tool shell 0; then
    ok "$shell: a new timing day removes day files older than 13 days and records the kept start"
  else
    bad "$shell: a new timing day removes day files older than 13 days and records the kept start (status $status)"
    ls -A "$G7" | sed 's/^/  left: /'
  fi

  # With nothing removed the W line carries the newest earlier day's time.
  S8="$CASE/timing-carry-$shell"
  mkdir -p "$S8/agent-guard"
  chmod 700 "$S8/agent-guard"
  timing_fill "$S8/agent-guard/hook-timing-2026-12-04.log" 4096 $((FAKE_NOW - 2 * 86400)) 1794000000
  timing_fill "$S8/agent-guard/hook-timing-2026-12-05.log" 4096 $((FAKE_NOW - 86400)) 1795000000
  printf '{}' | timed env AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$S8" \
    "$PERSONAL" --run "$shell" "$TL" claude hook-pre-tool "$TC/3.0.9"
  status=$?
  if [ "$status" -eq 0 ] && [ -f "$S8/agent-guard/hook-timing-2026-12-04.log" ] \
     && [ -f "$S8/agent-guard/hook-timing-2026-12-05.log" ] \
     && timing_w "$S8/agent-guard/hook-timing-$TDAY.log" "$FAKE_NOW" 1795000000; then
    ok "$shell: a new timing day with nothing removed carries the kept time"
  else
    bad "$shell: a new timing day with nothing removed carries the kept time (status $status)"
  fi

  # Over 48 MiB in earlier days, the oldest go until they fit: four full
  # days lose one. The W line then holds the oldest remaining day's start.
  S9="$CASE/timing-size-$shell"
  G9="$S9/agent-guard"
  mkdir -p "$G9"
  chmod 700 "$G9"
  for n in 2 3 4 5; do
    timing_fill "$G9/hook-timing-2026-12-0$n.log" 16777216 $((FAKE_NOW - (6 - n) * 86400)) 1795000000
  done
  printf '{}' | timed env AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$S9" \
    "$PERSONAL" --run "$shell" "$TL" claude hook-pre-tool "$TC/3.0.9"
  status=$?
  if [ "$status" -eq 0 ] && [ ! -e "$G9/hook-timing-2026-12-02.log" ] \
     && [ -f "$G9/hook-timing-2026-12-03.log" ] && [ -f "$G9/hook-timing-2026-12-04.log" ] \
     && [ -f "$G9/hook-timing-2026-12-05.log" ] \
     && timing_w "$G9/hook-timing-$TDAY.log" "$FAKE_NOW" $((FAKE_NOW - 3 * 86400)); then
    ok "$shell: a new timing day removes the oldest days past 48 MiB"
  else
    bad "$shell: a new timing day removes the oldest days past 48 MiB (status $status)"
    ls -A "$G9" | sed 's/^/  left: /'
  fi

  # A remaining day whose W line cannot be read leaves only this day's
  # start as the kept time.
  S10="$CASE/timing-badw-$shell"
  mkdir -p "$S10/agent-guard"
  chmod 700 "$S10/agent-guard"
  timing_fill "$S10/agent-guard/hook-timing-2026-11-01.log" 4096 1 1
  printf 'not a W line\n' >"$S10/agent-guard/hook-timing-2026-12-01.log"
  chmod 600 "$S10/agent-guard/hook-timing-2026-12-01.log"
  printf '{}' | timed env AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$S10" \
    "$PERSONAL" --run "$shell" "$TL" claude hook-pre-tool "$TC/3.0.9"
  status=$?
  if [ "$status" -eq 0 ] && [ ! -e "$S10/agent-guard/hook-timing-2026-11-01.log" ] \
     && timing_w "$S10/agent-guard/hook-timing-$TDAY.log" "$FAKE_NOW" "$FAKE_NOW"; then
    ok "$shell: a new timing day keeps only its own start when no W line can be read"
  else
    bad "$shell: a new timing day keeps only its own start when no W line can be read (status $status)"
  fi

  # An ACL can open a 0700 directory or 0600 file to others: nothing is
  # written there.
  S3="$CASE/timing-acl-$shell"
  mkdir -p "$S3/dir/agent-guard" "$S3/file/agent-guard"
  chmod 700 "$S3/dir/agent-guard" "$S3/file/agent-guard"
  (umask 077; : >"$S3/file/agent-guard/hook-timing-$TDAY.log")
  acl=no
  if chmod +a 'everyone allow read' "$S3/dir/agent-guard" 2>/dev/null \
     && chmod +a 'everyone allow read' "$S3/file/agent-guard/hook-timing-$TDAY.log" 2>/dev/null; then
    acl=yes
  elif command -v setfacl >/dev/null 2>&1 && setfacl -m o::r,u:nobody:r "$S3/dir/agent-guard" 2>/dev/null \
     && setfacl -m u:nobody:r "$S3/file/agent-guard/hook-timing-$TDAY.log" 2>/dev/null; then
    acl=yes
  fi
  if [ "$acl" = yes ]; then
    acl_ok=yes
    for place in "$S3/dir" "$S3/file"; do
      printf '{}' | timed env AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$place" \
        "$PERSONAL" --run "$shell" "$TL" claude hook-pre-tool "$TC/3.0.9"
      [ "$?" -eq 0 ] && [ "$(cat "$OUT")" = "got={}" ] || acl_ok=no
    done
    if [ "$acl_ok" = yes ] && [ -z "$(ls -A "$S3/dir/agent-guard")" ] \
       && [ ! -s "$S3/file/agent-guard/hook-timing-$TDAY.log" ]; then
      ok "$shell: timing writes nothing where an ACL opens the directory or file"
    else
      bad "$shell: timing writes nothing where an ACL opens the directory or file"
    fi
  else
    ok "$shell: timing writes nothing where an ACL opens the directory or file # SKIP no ACL tool"
  fi

  # Without a millisecond clock the record keeps every field and the
  # duration is -.
  NC="$CASE/no-clock-path-$shell"
  mkdir -p "$NC"
  for utility in sh dash bash ls mkdir mv rmdir chmod wc cat sleep; do
    utility_path=$(command -v "$utility" 2>/dev/null) || continue
    ln -s "$utility_path" "$NC/$utility"
  done
  real_date=$(command -v date)
  printf '#!/bin/sh\ncase "$*" in *%%N*) printf "%%sN\\n" "$(%s +%%s)" ;; *) exec %s "$@" ;; esac\n' \
    "$real_date" "$real_date" >"$NC/date"
  chmod +x "$NC/date"
  S4="$CASE/timing-no-clock-$shell"
  printf '{}' | timed env PATH="$NC" AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$S4" \
    "$PERSONAL" --run "$shell" "$TL" claude hook-pre-tool "$TC/3.0.9"
  status=$?
  if [ "$status" -eq 0 ] && ! PATH="$NC" command -v perl >/dev/null 2>&1 \
     && awk -F '\t' 'END { exit !(NR == 2 && NF == 8 && $1 == "2" && $2 ~ /^[0-9]+$/ && $4 == "hook-pre-tool" && $7 == "-" && $8 == "-") }' \
       "$S4/agent-guard/hook-timing-$TDAY.log"; then
    ok "$shell: timing without a millisecond clock records the duration as -"
  else
    bad "$shell: timing without a millisecond clock records the duration as - (status $status)"
  fi
  printf '#!/bin/sh\nexit 1\n' >"$NC/date"
  printf '{}' | timed env PATH="$NC" AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$S4" \
    "$PERSONAL" --run "$shell" "$TL" claude hook-pre-tool "$TC/3.0.9"
  status=$?
  if [ "$status" -eq 0 ] && [ "$(lines_of "$S4/agent-guard/hook-timing-$TDAY.log")" -eq 2 ]; then
    ok "$shell: timing without any clock writes no record"
  else
    bad "$shell: timing without any clock writes no record (status $status)"
  fi

  # The verdict does not wait for the record: with a state directory that
  # stalls (its first ls takes two seconds), a block ends before its record
  # is written, and the record still lands.
  SL="$CASE/slow-ls-$shell"
  mkdir -p "$SL"
  printf '#!/bin/sh\n[ -e "%s/slept" ] || { : >"%s/slept"; sleep 2; }\nexec %s "$@"\n' "$SL" "$SL" "$(command -v ls)" >"$SL/ls"
  chmod +x "$SL/ls"
  S6="$CASE/timing-slow-$shell"
  printf '{}' | FAKE_STATUS=2 PATH="$SL:$PATH" AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$S6" \
    "$PERSONAL" --run "$shell" "$TL" claude hook-user-prompt "$TC/3.0.9" >"$OUT" 2>"$ERR"
  status=$?
  early=$(lines_of "$S6/agent-guard/hook-timing-$TDAY.log")
  tries=0
  while [ "$(lines_of "$S6/agent-guard/hook-timing-$TDAY.log")" -lt 2 ] && [ "$tries" -lt 100 ]; do
    sleep 0.1
    tries=$((tries + 1))
  done
  if [ "$status" -eq 2 ] && [ "$early" -eq 0 ] \
     && timing_last "$S6/agent-guard/hook-timing-$TDAY.log" claude hook-user-prompt shell 2; then
    ok "$shell: a stalled timing write does not hold up the verdict"
  else
    bad "$shell: a stalled timing write does not hold up the verdict (status $status, early $early)"
  fi

  # Hooks that start a day together lose no record and write one W line.
  rm -f "$F"
  # The pipe stays open until every launcher and its writer (which inherit
  # fd 9) has exited.
  (
    i=0
    while [ "$i" -lt 20 ]; do
      printf '{}' | AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$S" \
        "$PERSONAL" --run "$shell" "$TL" claude hook-pre-tool "$TC/3.0.9" 9>&1 >/dev/null 2>&1 &
      i=$((i + 1))
    done
    wait
  ) | cat >/dev/null
  records=$(grep -c '^2' "$F" 2>/dev/null) || records=0
  starts=$(grep -c '^W' "$F" 2>/dev/null) || starts=0
  if [ "$records" -eq 20 ] && [ "$starts" -eq 1 ] && timing_w "$F" "$FAKE_NOW" "$FAKE_NOW" \
     && [ ! -e "$G/hook-timing.lock" ]; then
    ok "$shell: timing keeps every record of hooks that start a day together"
  else
    bad "$shell: timing keeps every record of hooks that start a day together ($records of 20, $starts W)"
  fi

  # Unsafe places are skipped and the hook result is unchanged: a symlinked
  # log, a symlinked state directory, and a directory open to others.
  S2="$CASE/timing-unsafe-$shell"
  mkdir -p "$S2/agent-guard" "$S2/elsewhere"
  chmod 700 "$S2/agent-guard"
  : >"$S2/target"
  ln -s "$S2/target" "$S2/agent-guard/hook-timing-$TDAY.log"
  ln -s "$S2/elsewhere" "$S2/linked"
  mkdir -p "$S2/open/agent-guard"
  chmod 755 "$S2/open/agent-guard"
  unsafe_ok=yes
  for place in "$S2" "$S2/linked" "$S2/open"; do
    printf '{}' | timed env AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$place" \
      "$PERSONAL" --run "$shell" "$TL" claude hook-pre-tool "$TC/3.0.9"
    [ "$?" -eq 0 ] && [ "$(cat "$OUT")" = "got={}" ] && [ ! -s "$ERR" ] || unsafe_ok=no
  done
  if [ "$unsafe_ok" = yes ] && [ ! -s "$S2/target" ] && [ -z "$(ls -A "$S2/elsewhere")" ] \
     && [ -z "$(ls -A "$S2/open/agent-guard")" ]; then
    ok "$shell: timing skips a symlinked log or directory and an open directory"
  else
    bad "$shell: timing skips a symlinked log or directory and an open directory"
  fi

  # A state path with a . or .. component is refused before anything is
  # created, as the CLI's plain_absolute_path refuses it.
  S5="$CASE/timing-dots-$shell"
  mkdir -p "$S5"
  dots_ok=yes
  for place in "$S5/missing/../state" "$S5/./state" "$S5//state"; do
    printf '{}' | timed env AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$place" \
      "$PERSONAL" --run "$shell" "$TL" claude hook-pre-tool "$TC/3.0.9"
    [ "$?" -eq 0 ] && [ "$(cat "$OUT")" = "got={}" ] || dots_ok=no
  done
  if [ "$dots_ok" = yes ] && [ -z "$(ls -A "$S5")" ]; then
    ok "$shell: timing creates nothing under a state path with a . or .. component"
  else
    bad "$shell: timing creates nothing under a state path with a . or .. component"
    ls -AR "$S5" | sed 's/^/  created: /'
  fi
done
PATH=$timing_path
unset FAKE_NOW

# 19. AGENT_GUARD_NATIVE_HOOKS unset, empty or on offers a Claude PreToolUse
# or PostToolUse call, or a prompt from either host, to the native core in
# libexec on macOS arm64 when its .sha256 matches; the core's 0 or 2 is the
# answer, and anything else (3, a crash, a hang) runs the binary on an unread
# copy of the same input. A PreToolUse call the core never answers (any tool
# but Read, Write and Edit) skips the core. Off, nothing changes and no extra
# command runs. uname answers macOS arm64 unless FAKE_UNAME says otherwise,
# so this runs on any runner.
NU="$CASE/native-uname"
mkdir -p "$NU"
{
  printf '#!/bin/sh\nreal=%s\n' "$(command -v uname)"
  cat <<'EOF'
[ "$*" = -sm ] || exec "$real" "$@"
printf '%s\n' "${FAKE_UNAME-Darwin arm64}"
EOF
} >"$NU/uname"
chmod 755 "$NU/uname"
PATH="$NU:$PATH"
# The launcher skips the core for a PreToolUse call that cannot name Read,
# Write or Edit, so the core must answer no other tool: parse_call takes only
# those and Bash, and run defers every Bash call once its caches are checked.
# A change there fails here until the launcher's list follows it.
parse_call=$(sed -n '/^fn parse_call(/,/^}/p' "$ROOT/native/hook-core/src/main.rs")
core_run=$(sed -n '/^fn run(/,/^}/p' "$ROOT/native/hook-core/src/main.rs")
case $parse_call in
  *'if !matches!(tool, Some("Read" | "Write" | "Edit" | "Bash")) {'*'return Err("tool");'*'if tool == Some("Bash") {'*'return bash_call(obj, tool_input);'*)
    case $core_run in
      *'if let Call::Bash { text, workdir } = &call {'*'bash_patterns_clear('*'state_dir_ok('*'Call::Bash { text, .. } => {'*'clean_cache_hit('*'return Err("bash-proven");'*'commit('*)
        ok "the core answers a PreToolUse call only for Read, Write and Edit, the launcher's list" ;;
      *) bad "the core answers a PreToolUse call only for Read, Write and Edit, the launcher's list" ;;
    esac
    ;;
  *) bad "the core answers a PreToolUse call only for Read, Write and Edit, the launcher's list" ;;
esac
# shellcheck disable=SC2016 # expanded by the fake binary, not here
native_bin='IFS= read -r p || :; if (: <&4) 2>/dev/null; then echo fd4-open; fi; if (: <&6) 2>/dev/null; then echo fd6-open; fi; if (: <&7) 2>/dev/null; then echo fd7-open; fi; printf "got=%s\n" "$p"'
# Leading parentheses keep each case pattern balanced inside $(...) for bash 3.2.
native_core=$(cat <<'EOF'
#!/bin/sh
IFS= read -r p || :
if (: <&6) 2>/dev/null; then echo fd6-open >>"$CORE_LOG"; fi
if (: <&7) 2>/dev/null; then echo fd7-open >>"$CORE_LOG"; fi
printf '%s|%s\n' "$*" "$p" >>"$CORE_LOG"
if [ -n "${AGENT_GUARD_NATIVE_TRACE+set}" ]; then
  printf '%s\n' "$AGENT_GUARD_NATIVE_TRACE" >"$CORE_LOG.trace-name"
  ls -l "$AGENT_GUARD_NATIVE_TRACE" >"$CORE_LOG.trace-mode" 2>/dev/null
  case "${CORE_MODE:-defer}" in
    (allow) printf "${CORE_TRACE:-allow\n}" >>"$AGENT_GUARD_NATIVE_TRACE" ;;
    (defer|slow) printf "${CORE_TRACE:-defer test-reason\n}" >>"$AGENT_GUARD_NATIVE_TRACE" ;;
  esac
fi
case "${CORE_MODE:-defer}" in
  (allow) exit 0 ;;
  (block) echo '{"decision":"block"}'; exit 2 ;;
  (slow) sleep 1 ;;
  (gone) exec "$CORE_LOG.no-such-program" ;;
  (crash) kill -SEGV "$$" ;;
  (hang) exec sleep 30 ;;
  (stubborn) trap '' TERM; exec sleep 30 ;;
esac
exit 3
EOF
)
if ! command -v sha256sum >/dev/null 2>&1; then
  printf 'ok - native core tests # SKIP no sha256sum\n'
  shells=
fi
for shell in $shells; do
  NC="$CASE/native-cache-$shell"
  make_cache "$NC"
  fake_version "$NC" 3.0.9 3.0.9 complete "$native_bin"
  NL="$NC/3.0.9/hooks/launch.sh"
  NX="$NC/3.0.9/libexec"
  mkdir -p "$NX"
  printf '%s\n' "$native_core" >"$NX/agent-guard-hook"
  chmod 755 "$NX/agent-guard-hook"
  (cd "$NX" && sha256sum agent-guard-hook >agent-guard-hook.sha256)
  NT="$CASE/native-tmp-$shell"
  mkdir -p "$NT"
  CL="$CASE/native-core-$shell.log"
  payload='{"session_id":"native-session-word","tool_name":"Read","tool_input":{"file_path":"/native/path/word"}}'
  # native MODE VALUE HOST SUB [ENV...]: one launcher call. VALUE unset runs
  # it without AGENT_GUARD_NATIVE_HOOKS.
  native() {
    na_mode=$1 na_value=$2 na_host=$3 na_sub=$4
    shift 4
    rm -f "$CL" "$CL.trace-name" "$CL.trace-mode"
    if [ "$na_value" = unset ]; then
      set -- -u AGENT_GUARD_NATIVE_HOOKS TMPDIR="$NT" CORE_LOG="$CL" CORE_MODE="$na_mode" "$@"
    else
      set -- TMPDIR="$NT" CORE_LOG="$CL" CORE_MODE="$na_mode" AGENT_GUARD_NATIVE_HOOKS="$na_value" "$@"
    fi
    printf '%s' "$payload" | timed env "$@" \
      "$PERSONAL" --run "$shell" "$NL" "$na_host" "$na_sub" "$NC/3.0.9"
  }
  no_leftover() { [ -z "$(ls -A "$NT")" ]; }

  off_ok=yes
  for value in off 1 ON yes AB 'ab ' OFF; do
    native allow "$value" claude hook-pre-tool
    [ "$?" -eq 0 ] && [ "$(cat "$OUT")" = "got=$payload" ] && [ ! -e "$CL" ] || off_ok="no ($value)"
  done
  if [ "$off_ok" = yes ]; then
    ok "$shell: native hooks off leaves the call to the binary"
  else
    bad "$shell: native hooks off leaves the call to the binary: $off_ok"
  fi

  # Unset and empty are on: the core's allow is the answer.
  default_ok=yes
  for value in unset '' on; do
    native allow "$value" claude hook-pre-tool
    [ "$?" -eq 0 ] && [ ! -s "$OUT" ] && [ ! -s "$ERR" ] \
      && [ "$(cat "$CL")" = "$NC/3.0.9 claude hook-pre-tool|$payload" ] && no_leftover || default_ok="no (${value:-empty})"
  done
  if [ "$default_ok" = yes ]; then
    ok "$shell: native hooks unset or empty offer the call to the core, as on does"
  else
    bad "$shell: native hooks unset or empty offer the call to the core, as on does: $default_ok"
  fi

  # Off, the launcher runs none of the commands the native path uses; the
  # default is the control that the shims are used.
  NS="$CASE/native-shims-$shell"
  mkdir -p "$NS"
  for n in uname sha256sum mktemp cat grep rm sleep; do
    real=$(command -v "$n") || continue
    printf '#!/bin/sh\necho %s >>"$SHIM_LOG"\nexec %s "$@"\n' "$n" "$real" >"$NS/$n"
    chmod 755 "$NS/$n"
  done
  # shim_log VALUE [ENV...]: one deferred call through the shims; sets
  # shim_status and shim_ran, the commands it ran on one line.
  shim_log() {
    rm -f "$CASE/native-shims.log"
    sl_value=$1
    shift
    native defer "$sl_value" claude hook-pre-tool SHIM_LOG="$CASE/native-shims.log" PATH="$NS:$PATH" "$@"
    shim_status=$?
    shim_ran=$(tr '\n' ' ' 2>/dev/null <"$CASE/native-shims.log")
  }
  shim_log off
  off_status=$shim_status off_log=$shim_ran
  shim_log unset
  if [ "$off_status" -eq 0 ] && [ -z "$off_log" ] \
      && grep -qx uname "$CASE/native-shims.log" \
      && grep -qx sha256sum "$CASE/native-shims.log" \
      && grep -qx mktemp "$CASE/native-shims.log" \
      && grep -qx grep "$CASE/native-shims.log"; then
    ok "$shell: native hooks off runs no extra command"
  else
    bad "$shell: native hooks off runs no extra command (off: $off_log)"
  fi

  # By default the binary answers, with no extra command, when the core is
  # missing; before the input is saved on another platform or with a core
  # that does not match its pin. Each case runs on as well.
  absent_ok=yes
  for value in unset on; do
    mv "$NX/agent-guard-hook" "$CASE/native-core-away"
    shim_log "$value"
    mv "$CASE/native-core-away" "$NX/agent-guard-hook"
    [ "$shim_status" -eq 0 ] && [ "$(cat "$OUT")" = "got=$payload" ] && [ ! -e "$CL" ] \
      && [ -z "$shim_ran" ] || absent_ok="no ($value: missing core: $shim_ran)"
    for platform in 'Linux x86_64' 'Linux aarch64' 'Darwin x86_64' ''; do
      shim_log "$value" FAKE_UNAME="$platform"
      [ "$shim_status" -eq 0 ] && [ "$(cat "$OUT")" = "got=$payload" ] && [ ! -e "$CL" ] \
        && [ "$shim_ran" = 'uname ' ] && no_leftover || absent_ok="no ($value: '$platform': $shim_ran)"
    done
    cp "$NX/agent-guard-hook.sha256" "$CASE/native-pin"
    printf '%064d  agent-guard-hook\n' 0 >"$NX/agent-guard-hook.sha256"
    shim_log "$value"
    cp "$CASE/native-pin" "$NX/agent-guard-hook.sha256"
    [ "$shim_status" -eq 0 ] && [ "$(cat "$OUT")" = "got=$payload" ] && [ ! -e "$CL" ] \
      && [ "$shim_ran" = 'uname sha256sum ' ] && no_leftover || absent_ok="no ($value: pin: $shim_ran)"
  done
  if [ "$absent_ok" = yes ]; then
    ok "$shell: a missing core, another platform or a pin mismatch leaves the call to the binary"
  else
    bad "$shell: a missing core, another platform or a pin mismatch leaves the call to the binary: $absent_ok"
  fi

  # The core answers a PreToolUse call only for Read, Write and Edit
  # (parse_call in native/hook-core/src/main.rs); every other tool, Bash
  # included, gets the binary on the saved input without the core, also on
  # the real host's compact JSON with the name's quotes escaped inside a
  # string. Whatever could name one of the three still starts it: an exact
  # "Read" anywhere, a \u00 escape, or a grep that fails. The core here
  # allows, so a call it was offered has no output.
  skip_bad=
  # skip_case LABEL RAN PAYLOAD [ENV...]: RAN is core or binary.
  skip_case() {
    sc_label=$1 sc_ran=$2 sc_keep=$payload
    payload=$3
    shift 3
    native allow unset claude hook-pre-tool "$@"
    sc_status=$?
    case $sc_ran in
      core) [ "$sc_status" -eq 0 ] && [ ! -s "$OUT" ] && [ "$(cat "$CL")" = "$NC/3.0.9 claude hook-pre-tool|$payload" ] ;;
      *) [ "$sc_status" -eq 0 ] && [ "$(cat "$OUT")" = "got=$payload" ] && [ ! -e "$CL" ] ;;
    esac && [ ! -s "$ERR" ] && no_leftover || skip_bad="$skip_bad ($sc_label)"
    payload=$sc_keep
  }
  skip_case bash binary '{"session_id":"s","tool_name":"Bash","tool_input":{"command":"grep \"Read\" a","description":"Read a"}}'
  for tool in Grep Glob Agent Task WebFetch MultiEdit NotebookEdit mcp__notes__read read Readme; do
    skip_case "$tool" binary "{\"tool_name\":\"$tool\",\"tool_input\":{\"path\":\"Write.md\",\"pattern\":\"Edit Read\"}}"
  done
  skip_case 'no name' binary '{"tool_input":{}}'
  skip_case 'not JSON' binary 'Read Write Edit'
  for tool in Read Write Edit; do
    skip_case "$tool" core "{\"tool_name\":\"$tool\",\"tool_input\":{}}"
    skip_case "spaced $tool" core "{\"tool_name\" : \"$tool\",\"tool_input\":{}}"
  done
  # The escape is built here: an editor that reads JSON escapes would turn a
  # written one into its letter.
  ue=$(printf '%s%s' '\' u)
  skip_case 'escaped name' core "{\"tool_name\":\"R${ue}0065ad\",\"tool_input\":{}}"
  skip_case 'escaped upper' core "{\"tool_name\":\"${ue}0052ead\",\"tool_input\":{}}"
  skip_case 'later name' core '{"tool_name":"Bash","tool_input":{},"tool_name":"Write"}'
  skip_case 'exact value' core '{"tool_name":"Bash","tool_input":{"description":"Edit"}}'
  skip_case 'control escape' core '{"tool_name":"Bash","tool_input":{"command":"printf \u001b"}}'
  NG="$CASE/native-grep-$shell"
  mkdir -p "$NG"
  printf '#!/bin/sh\nexit 2\n' >"$NG/grep"
  chmod 755 "$NG/grep"
  skip_case 'grep fails' core '{"tool_name":"Bash","tool_input":{"command":"ls"}}' PATH="$NG:$PATH"
  printf '#!/bin/sh\nexit 127\n' >"$NG/grep"
  skip_case 'grep missing' core '{"tool_name":"Bash","tool_input":{"command":"ls"}}' PATH="$NG:$PATH"
  # After the tool ran the core is offered every tool's output.
  payload_keep=$payload
  payload='{"tool_name":"Bash","tool_input":{"command":"ls"},"tool_response":{"stdout":"a"}}'
  native allow unset claude hook-post-tool
  [ "$?" -eq 0 ] && [ ! -s "$OUT" ] && [ "$(cat "$CL")" = "$NC/3.0.9 claude hook-post-tool|$payload" ] \
    && no_leftover || skip_bad="$skip_bad (PostToolUse Bash)"
  # A skipped call is timed as the binary's, with its tool. Under ab a
  # Glob call still picks no arm, on either millisecond.
  SK="$CASE/native-skip-$shell"
  payload='{"tool_name":"Bash","tool_input":{"command":"ls"}}'
  native allow on claude hook-pre-tool AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$SK"
  [ "$?" -eq 0 ] && [ "$(cat "$OUT")" = "got=$payload" ] && [ ! -e "$CL" ] && no_leftover \
    && timing_last "$(timing_newest "$SK")" claude hook-pre-tool shell 0 Bash || skip_bad="$skip_bad (timed)"
  payload='{"tool_name":"Glob","tool_input":{"pattern":"Bash"}}'
  for ms in 000 001; do
    native allow ab claude hook-pre-tool AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$SK-ab" \
      PATH="$CK:$PATH" FAKE_NOW=1796558400 FAKE_MS="$ms"
    [ "$?" -eq 0 ] && [ "$(cat "$OUT")" = "got=$payload" ] && [ ! -e "$CL" ] && [ ! -e "$CL.trace-name" ] \
      && no_leftover && timing_last3 "$(timing_newest "$SK-ab")" claude hook-pre-tool shell 0 Glob - - \
      || skip_bad="$skip_bad (ab $ms)"
  done
  payload=$payload_keep
  if [ -z "$skip_bad" ]; then
    ok "$shell: a PreToolUse call the core never answers skips it, and one it may answer does not"
  else
    bad "$shell: a PreToolUse call the core never answers skips it, and one it may answer does not:$skip_bad"
  fi

  # The core's allow is the answer: the binary does not run, the core read
  # the whole input with the root, host and hook, and no input file is left.
  S="$CASE/native-state-$shell"
  native allow on claude hook-pre-tool AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$S"
  status=$?
  if [ "$status" -eq 0 ] && [ ! -s "$OUT" ] && [ ! -s "$ERR" ] \
      && [ "$(cat "$CL")" = "$NC/3.0.9 claude hook-pre-tool|$payload" ] && no_leftover \
      && timing_last "$(timing_newest "$S")" claude hook-pre-tool native 0 Read; then
    ok "$shell: a native allow answers without the binary and leaves no input file"
  else
    bad "$shell: a native allow answers without the binary and leaves no input file (status $status)"
  fi

  # The timing record names the tool of a call offered to the core, whether
  # the core or the binary answered, from the first 4096 bytes of the input
  # alone; a name it cannot read whole and plain is -. Neither the core nor
  # the binary inherits the writer's reader (fd 6): both stand-ins report one.
  # PostToolUse, since PreToolUse offers the core only a call that may name
  # a tool it answers.
  # tool_case EXPECTED MODE PAYLOAD
  tool_case() {
    tc_keep=$payload
    payload=$3
    native "$2" on claude hook-post-tool AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$S"
    tc_status=$?
    tc_core=$(cat "$CL" 2>/dev/null)
    payload=$tc_keep
    case $2 in
      allow) tc_path=native; [ ! -s "$OUT" ] || return 1 ;;
      *) tc_path=shell; [ "$(cat "$OUT")" = "got=$3" ] || return 1 ;;
    esac
    [ "$tc_status" -eq 0 ] && [ "$tc_core" = "$NC/3.0.9 claude hook-post-tool|$3" ] \
      && timing_last "$(timing_newest "$S")" claude hook-post-tool "$tc_path" 0 "$1"
  }
  name64=$(printf '%064d' 0)
  pad=$(printf '%04070d' 0)
  tool_bad=
  tool_case Read defer "$payload" || tool_bad=" (deferred call)"
  tool_case mcp__server-a__tool.b allow '{"tool_name":"mcp__server-a__tool.b","tool_input":{}}' || tool_bad="$tool_bad (mcp name)"
  tool_case "$name64" allow "{\"tool_name\":\"$name64\"}" || tool_bad="$tool_bad (64 bytes)"
  tool_case Outer defer '{"tool_name":"Outer","tool_input":{"tool_name":"Inner"}}' || tool_bad="$tool_bad (first name)"
  tool_case Read allow '{"cwd":"a\"tool_name\":\"Quoted\"","tool_name":"Read"}' || tool_bad="$tool_bad (escaped lookalike)"
  tool_case - allow "{\"tool_name\":\"${name64}0\"}" || tool_bad="$tool_bad (65 bytes)"
  tool_case - allow '{"tool_name":"two words"}' || tool_bad="$tool_bad (space)"
  tool_case - defer '{"tool_name":"tab\tname"}' || tool_bad="$tool_bad (escape)"
  tool_case - allow '{"tool_name":""}' || tool_bad="$tool_bad (empty)"
  tool_case - allow '{"tool_name": "Read"}' || tool_bad="$tool_bad (spaced JSON)"
  tool_case - defer '{"tool_input":{}}' || tool_bad="$tool_bad (no name)"
  tool_case - allow "{\"cwd\":\"$pad\",\"tool_name\":\"Read\"}" || tool_bad="$tool_bad (name cut at 4096 bytes)"
  tool_case - defer "{\"cwd\":\"$pad$pad\",\"tool_name\":\"Read\"}" || tool_bad="$tool_bad (name past 4096 bytes)"
  fd_control=$(printf '{}' | CORE_LOG="$CASE/fd-control.log" "$shell" "$NX/agent-guard-hook" 6</dev/null 7</dev/null; cat "$CASE/fd-control.log")
  bin_control=$(printf '{}' | "$shell" "$NC/3.0.9/bin/agent-guard" 6</dev/null 7</dev/null)
  rm -f "$CASE/fd-control.log"
  case "$fd_control:$bin_control" in
    fd6-open*fd7-open*:fd6-open*fd7-open*) ;;
    *) tool_bad="$tool_bad (the stand-ins do not report an open fd 6)" ;;
  esac
  if [ -z "$tool_bad" ]; then
    ok "$shell: the timing record names the tool of a call offered to the core, and only a plain whole name"
  else
    bad "$shell: the timing record names the tool of a call offered to the core, and only a plain whole name:$tool_bad"
    sed 's/^/  record: /' "$(timing_newest "$S")" 2>/dev/null
  fi

  # AGENT_GUARD_NATIVE_HOOKS=ab: a timed call whose start millisecond is even
  # runs the core, an odd one skips it as a deferral would. Each record is
  # format 3 with the arm and the core's answer, read from a private trace
  # file that only the core is given and that is gone when the call ends.
  SA="$CASE/native-ab-$shell"
  ab_bad=
  # ab_case LABEL MS MODE PATH STATUS ARM REASON [ENV...]
  ab_case() {
    ac_label=$1 ac_ms=$2 ac_mode=$3 ac_path=$4 ac_status=$5 ac_arm=$6 ac_reason=$7
    shift 7
    native "$ac_mode" ab claude hook-pre-tool AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$SA" \
      PATH="$CK:$PATH" FAKE_NOW=1796558400 FAKE_MS="$ac_ms" "$@"
    ac_got=$?
    case $ac_path:$ac_status in
      native:0) ac_out= ;;
      native:2) ac_out='{"decision":"block"}' ;;
      *) ac_out="got=$payload" ;;
    esac
    # The core inherits neither the writer's fd 6 nor its fd 7.
    case $ac_arm in
      n) [ "$(cat "$CL" 2>/dev/null)" = "$NC/3.0.9 claude hook-pre-tool|$payload" ] ;;
      *) [ ! -e "$CL" ] ;;
    esac || { ab_bad="$ab_bad ($ac_label: core)"; return 0; }
    [ "$ac_got" -eq "$ac_status" ] && [ "$(cat "$OUT")" = "$ac_out" ] && [ ! -s "$ERR" ] && no_leftover \
      && timing_last3 "$(timing_newest "$SA")" claude hook-pre-tool "$ac_path" "$ac_status" Read "$ac_arm" "$ac_reason" \
      || ab_bad="$ab_bad ($ac_label)"
  }
  ab_case 'even allow' 000 allow native 0 n allow
  case $(cat "$CL.trace-name" 2>/dev/null) in
    "$NT"/agent-guard-trace.*) ;;
    *) ab_bad="$ab_bad (trace path)" ;;
  esac
  case $(cat "$CL.trace-mode" 2>/dev/null) in
    -rw-------*) ;;
    *) ab_bad="$ab_bad (trace mode)" ;;
  esac
  ab_case 'odd allow' 001 allow shell 0 s -
  ab_case 'even defer' 002 defer shell 0 n 'defer test-reason'
  ab_case 'odd defer' 997 defer shell 0 s -
  ab_case 'even block' 998 block native 2 n -
  ab_case 'crash' 004 crash shell 0 n -
  ab_case 'filter' 006 defer shell 0 n 'efer canimeoutx-1' CORE_TRACE='Defer: Scan_Timeout!\tx-1\n'
  ab_case 'helper lines' 008 allow native 0 n 'helper defer scan-finding' CORE_TRACE='helper\nhelper\ndefer scan-finding\nallow\n'
  ab_case 'helper allow' 018 allow native 0 n 'helper allow' CORE_TRACE='helper\nallow\n'
  ab_case 'helper alone' 020 allow native 0 n helper CORE_TRACE='helper\n'
  # A tab never reaches the record, whether it comes first or after helper.
  ab_case 'tab' 022 allow native 0 n 'helper deferab' CORE_TRACE='helper\n\tdefer\ta\tb\t\n'
  awk -F '\t' '$1 == "3" && NF != 10 { b = 1 } END { exit b }' "$(timing_newest "$SA")" \
    || ab_bad="$ab_bad (a record without 10 fields)"
  ab_case 'second line' 010 allow native 0 n allow CORE_TRACE='allow\ndefer late\n'
  ab_case '64 bytes' 012 allow native 0 n "$(printf '%064d' 0)" CORE_TRACE="$(printf '%070d' 0)\n"
  # A trace the user set is left alone: the core writes there, and the record
  # has no reason.
  : >"$CASE/native-user-trace-$shell"
  ab_case 'user trace' 014 allow native 0 n - AGENT_GUARD_NATIVE_TRACE="$CASE/native-user-trace-$shell"
  [ "$(cat "$CL.trace-name" 2>/dev/null)" = "$CASE/native-user-trace-$shell" ] \
    && [ "$(cat "$CASE/native-user-trace-$shell")" = allow ] || ab_bad="$ab_bad (user trace kept)"
  # A call the core is not offered picks no arm.
  native allow ab codex hook-pre-tool AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$SA" PATH="$CK:$PATH" FAKE_NOW=1796558400 FAKE_MS=016
  [ "$?" -eq 0 ] && [ "$(cat "$OUT")" = "got=$payload" ] && [ ! -e "$CL" ] \
    && timing_last3 "$(timing_newest "$SA")" codex hook-pre-tool shell 0 - - - || ab_bad="$ab_bad (not offered)"
  # The records hold no payload text.
  ! grep -q 'native-session-word\|/native/path/word' "$(timing_newest "$SA")" || ab_bad="$ab_bad (payload text)"
  if [ -z "$ab_bad" ]; then
    ok "$shell: ab picks the arm from the start millisecond and records it with the core's filtered answer"
  else
    bad "$shell: ab picks the arm from the start millisecond and records it with the core's filtered answer:$ab_bad"
    sed 's/^/  record: /' "$(timing_newest "$SA")" 2>/dev/null
  fi

  # Under ab a PreToolUse Bash call, which the core always defers, is offered
  # to it: arm n runs the core before the binary, and arm s runs it once more
  # from the timing writer after the binary answered, so both records carry
  # its reason. Whatever that second run does, the binary's answer stands; a
  # run that writes no trace leaves -.
  SB="$CASE/native-ab-bash-$shell"
  bash_bad=
  payload_keep=$payload
  payload='{"session_id":"s","tool_name":"Bash","tool_input":{"command":"ls"}}'
  # bash_case LABEL MS MODE ARM REASON [ENV...]
  bash_case() {
    bc_label=$1 bc_ms=$2 bc_mode=$3 bc_arm=$4 bc_reason=$5
    shift 5
    native "$bc_mode" ab claude hook-pre-tool AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$SB" \
      PATH="$CK:$PATH" FAKE_NOW=1796558400 FAKE_MS="$bc_ms" "$@"
    [ "$?" -eq 0 ] && [ "$(cat "$OUT")" = "got=$payload" ] && [ ! -s "$ERR" ] && no_leftover \
      && [ "$(cat "$CL" 2>/dev/null)" = "$NC/3.0.9 claude hook-pre-tool|$payload" ] \
      && timing_last3 "$(timing_newest "$SB")" claude hook-pre-tool shell 0 Bash "$bc_arm" "$bc_reason" \
      || bash_bad="$bash_bad ($bc_label)"
  }
  bash_case 'n defer' 000 defer n 'defer test-reason'
  bash_case 's defer' 001 defer s 'defer test-reason'
  case $(cat "$CL.trace-name" 2>/dev/null) in
    "$NT"/agent-guard-trace.*) ;;
    *) bash_bad="$bash_bad (s trace path)" ;;
  esac
  bash_case 's allow' 003 allow s allow
  bash_case 's block' 005 block s -
  bash_case 's crash' 007 crash s -
  bash_case 's gone' 009 gone s -
  bash_case 's helper' 011 defer s 'helper defer bash-c' CORE_TRACE='helper\ndefer bash-c\n'
  # A trace the user set gets no second run on arm s; on and off never offer
  # Bash, and with no usable core the call picks no arm.
  native defer ab claude hook-pre-tool AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$SB" PATH="$CK:$PATH" \
    FAKE_NOW=1796558400 FAKE_MS=013 AGENT_GUARD_NATIVE_TRACE="$CASE/native-user-trace-$shell"
  [ "$?" -eq 0 ] && [ "$(cat "$OUT")" = "got=$payload" ] && [ ! -e "$CL" ] && no_leftover \
    && timing_last3 "$(timing_newest "$SB")" claude hook-pre-tool shell 0 Bash s - || bash_bad="$bash_bad (s user trace)"
  for value in on:Bash off:-; do
    native defer "${value%:*}" claude hook-pre-tool AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$SB-${value%:*}" \
      PATH="$CK:$PATH" FAKE_NOW=1796558400 FAKE_MS=001
    [ "$?" -eq 0 ] && [ "$(cat "$OUT")" = "got=$payload" ] && [ ! -e "$CL" ] && no_leftover \
      && timing_last "$(timing_newest "$SB-${value%:*}")" claude hook-pre-tool shell 0 "${value#*:}" \
      || bash_bad="$bash_bad ($value)"
  done
  for ms in 000 001; do
    native defer ab claude hook-pre-tool AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$SB" PATH="$CK:$PATH" \
      FAKE_NOW=1796558400 FAKE_MS="$ms" FAKE_UNAME='Linux x86_64'
    [ "$?" -eq 0 ] && [ "$(cat "$OUT")" = "got=$payload" ] && [ ! -e "$CL" ] && no_leftover \
      && timing_last3 "$(timing_newest "$SB")" claude hook-pre-tool shell 0 - - - || bash_bad="$bash_bad (no core $ms)"
  done
  # Untimed, ab still offers Bash to the core.
  native defer ab claude hook-pre-tool
  [ "$?" -eq 0 ] && [ "$(cat "$OUT")" = "got=$payload" ] && [ -s "$CL" ] && [ ! -e "$CL.trace-name" ] \
    && no_leftover || bash_bad="$bash_bad (untimed)"
  # On the real clock a core that takes a second counts in arm n's duration
  # and not in arm s's.
  if [ "$have_ms" -eq 1 ]; then
    bs_n= bs_s= bs_i=0
    while [ "$bs_i" -lt 16 ] && { [ -z "$bs_n" ] || [ -z "$bs_s" ]; }; do
      bs_i=$((bs_i + 1))
      native slow ab claude hook-pre-tool AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$SB-real" FAKE_NOW=
      bs_rec=$(tail -n 1 "$(timing_newest "$SB-real")" 2>/dev/null)
      case $(printf '%s\n' "$bs_rec" | cut -f 9,10) in
        "n	defer test-reason") bs_n=$(printf '%s\n' "$bs_rec" | cut -f 7) ;;
        "s	defer test-reason") bs_s=$(printf '%s\n' "$bs_rec" | cut -f 7) ;;
      esac
    done
    [ -n "$bs_n" ] && [ -n "$bs_s" ] && [ "$bs_n" -ge 1000 ] && [ "$bs_s" -lt 1000 ] \
      || bash_bad="$bash_bad (real clock: n=${bs_n:-none} s=${bs_s:-none} ms in $bs_i calls)"
  fi
  payload=$payload_keep
  if [ -z "$bash_bad" ]; then
    ok "$shell: ab offers PreToolUse Bash to the core and records its reason on both arms without changing the answer"
  else
    bad "$shell: ab offers PreToolUse Bash to the core and records its reason on both arms without changing the answer:$bash_bad"
    sed 's/^/  record: /' "$(timing_newest "$SB")" 2>/dev/null
  fi

  # On the real clock both arms occur (40 calls all on one arm: 2^-39).
  SR="$CASE/native-ab-real-$shell"
  ab_n=0 ab_s=0 ab_i=0
  while [ "$ab_i" -lt 40 ] && { [ "$ab_n" -eq 0 ] || [ "$ab_s" -eq 0 ]; }; do
    ab_i=$((ab_i + 1))
    native allow ab claude hook-pre-tool AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$SR" FAKE_NOW=
    case $(tail -n 1 "$(timing_newest "$SR")" 2>/dev/null | cut -f 9) in
      n) ab_n=$((ab_n + 1)) ;;
      s) ab_s=$((ab_s + 1)) ;;
    esac
  done
  if [ "$ab_n" -gt 0 ] && [ "$ab_s" -gt 0 ] && no_leftover; then
    ok "$shell: ab runs both arms on the real clock ($ab_n n, $ab_s s in $ab_i calls)"
  else
    bad "$shell: ab runs both arms on the real clock ($ab_n n, $ab_s s in $ab_i calls)"
  fi

  # Untimed, ab is on: an odd millisecond still runs the core, no trace is
  # made, and nothing is recorded. Timed, on keeps format 2 and no trace.
  ab_off=
  native allow ab claude hook-pre-tool XDG_STATE_HOME="$CASE/native-ab-off-$shell" PATH="$CK:$PATH" FAKE_NOW=1796558400 FAKE_MS=001
  [ "$?" -eq 0 ] && [ ! -s "$OUT" ] && [ -s "$CL" ] && [ ! -e "$CL.trace-name" ] && no_leftover \
    && [ ! -e "$CASE/native-ab-off-$shell" ] || ab_off="$ab_off (ab untimed)"
  native defer ab claude hook-pre-tool XDG_STATE_HOME="$CASE/native-ab-off-$shell" PATH="$CK:$PATH" FAKE_NOW=1796558400 FAKE_MS=001
  [ "$?" -eq 0 ] && [ "$(cat "$OUT")" = "got=$payload" ] && [ -s "$CL" ] && no_leftover \
    || ab_off="$ab_off (ab untimed defer)"
  SO="$CASE/native-on-timed-$shell"
  native allow on claude hook-pre-tool AGENT_GUARD_HOOK_TIMING=on XDG_STATE_HOME="$SO" PATH="$CK:$PATH" FAKE_NOW=1796558400 FAKE_MS=001
  [ "$?" -eq 0 ] && [ ! -s "$OUT" ] && [ ! -e "$CL.trace-name" ] && no_leftover \
    && timing_last "$(timing_newest "$SO")" claude hook-pre-tool native 0 Read || ab_off="$ab_off (on timed)"
  if [ -z "$ab_off" ]; then
    ok "$shell: untimed ab is on, and on keeps its record and makes no trace"
  else
    bad "$shell: untimed ab is on, and on keeps its record and makes no trace:$ab_off"
  fi

  native block on claude hook-pre-tool
  status=$?
  if [ "$status" -eq 2 ] && [ "$(cat "$OUT")" = '{"decision":"block"}' ] && no_leftover; then
    ok "$shell: a native block is the answer"
  else
    bad "$shell: a native block is the answer (status $status)"
  fi

  # A deferral, a crash and a hang (stopped after 3 seconds) each run the
  # binary on the same input.
  for mode in defer crash hang stubborn; do
    native "$mode" on claude hook-pre-tool
    status=$?
    if [ "$status" -eq 0 ] && [ "$(cat "$OUT")" = "got=$payload" ] && [ ! -s "$ERR" ] \
        && [ "$(cat "$CL")" = "$NC/3.0.9 claude hook-pre-tool|$payload" ] && no_leftover; then
      ok "$shell: a native $mode runs the binary on an unread copy of the input"
    else
      bad "$shell: a native $mode runs the binary on an unread copy of the input (status $status)"
    fi
  done

  # A prompt from either host is offered too, with the host and hook as
  # arguments, unless a personal settings file is there (the shim writes
  # one for a setting the file takes, here the default policy).
  prompt_ok=yes
  for h in claude codex; do
    native allow on "$h" hook-user-prompt
    [ "$?" -eq 0 ] && [ ! -s "$OUT" ] && [ "$(cat "$CL")" = "$NC/3.0.9 $h hook-user-prompt|$payload" ] \
      && no_leftover && [ ! -e "$HOME/.config/agent-guard/settings" ] || prompt_ok="no ($h)"
    native allow on "$h" hook-user-prompt AGENT_GUARD_INFRA_FAILURE_MODE=closed
    [ "$?" -eq 0 ] && [ "$(cat "$OUT")" = "got=$payload" ] && [ ! -e "$CL" ] \
      && [ -f "$HOME/.config/agent-guard/settings" ] || prompt_ok="no ($h settings)"
  done
  if [ "$prompt_ok" = yes ]; then
    ok "$shell: the native core is offered a prompt from either host, but not beside a settings file"
  else
    bad "$shell: the native core is offered a prompt from either host, but not beside a settings file: $prompt_ok"
  fi

  # A Claude PostToolUse call too, but not Codex's or a failed tool's.
  post_ok=yes
  native allow on claude hook-post-tool
  [ "$?" -eq 0 ] && [ ! -s "$OUT" ] && [ "$(cat "$CL")" = "$NC/3.0.9 claude hook-post-tool|$payload" ] \
    && no_leftover || post_ok="no (claude)"
  native allow on claude hook-post-tool AGENT_GUARD_INFRA_FAILURE_MODE=closed
  [ "$?" -eq 0 ] && [ "$(cat "$OUT")" = "got=$payload" ] && [ ! -e "$CL" ] \
    && [ -f "$HOME/.config/agent-guard/settings" ] || post_ok="no (claude settings)"
  for k in codex:hook-post-tool claude:hook-post-tool-failure; do
    native allow on "${k%%:*}" "${k#*:}"
    [ "$?" -eq 0 ] && [ "$(cat "$OUT")" = "got=$payload" ] && [ ! -e "$CL" ] || post_ok="no ($k)"
  done
  if [ "$post_ok" = yes ]; then
    ok "$shell: the native core is offered a Claude PostToolUse call alone, but not beside a settings file"
  else
    bad "$shell: the native core is offered a Claude PostToolUse call alone, but not beside a settings file: $post_ok"
  fi

  # The core is not offered the call: another host or hook, the open policy,
  # or a core that does not match its checksum.
  skip_ok=yes
  for c in codex:hook-pre-tool:closed claude:hook-post-tool:closed codex:hook-post-tool:closed \
      claude:hook-pre-tool:open codex:hook-user-prompt:open; do
    IFS=: read -r h k m <<EOF
$c
EOF
    native allow on "$h" "$k" AGENT_GUARD_INFRA_FAILURE_MODE="$m"
    [ "$?" -eq 0 ] && [ "$(cat "$OUT")" = "got=$payload" ] && [ ! -e "$CL" ] || skip_ok="no ($c)"
  done
  cp "$NX/agent-guard-hook.sha256" "$CASE/native-pin"
  printf '%064d  agent-guard-hook\n' 0 >"$NX/agent-guard-hook.sha256"
  native allow on claude hook-pre-tool
  [ "$?" -eq 0 ] && [ "$(cat "$OUT")" = "got=$payload" ] && [ ! -e "$CL" ] || skip_ok="no (checksum)"
  cp "$CASE/native-pin" "$NX/agent-guard-hook.sha256"
  if [ "$skip_ok" = yes ]; then
    ok "$shell: the native core is offered only a matching Claude tool call or prompt that blocks"
  else
    bad "$shell: the native core is offered only a matching Claude tool call or prompt that blocks: $skip_ok"
  fi

  # A core that cannot start here (another architecture's file) is a failed
  # core: the binary runs on the same input.
  cp "$NX/agent-guard-hook" "$CASE/native-core"
  printf 'not an executable format\n' >"$NX/agent-guard-hook"
  (cd "$NX" && sha256sum agent-guard-hook >agent-guard-hook.sha256)
  native allow on claude hook-pre-tool
  status=$?
  cp "$CASE/native-core" "$NX/agent-guard-hook"
  cp "$CASE/native-pin" "$NX/agent-guard-hook.sha256"
  if [ "$status" -eq 0 ] && [ "$(cat "$OUT")" = "got=$payload" ] && [ ! -e "$CL" ] && no_leftover; then
    ok "$shell: a core that cannot start runs the binary on the same input"
  else
    bad "$shell: a core that cannot start runs the binary on the same input (status $status)"
  fi

  # An input file that cannot be removed is reported, and the binary answers
  # from the same input without the core.
  NR="$CASE/native-rm-$shell"
  mkdir -p "$NR"
  printf '#!/bin/sh\nexit 1\n' >"$NR/rm"
  chmod 755 "$NR/rm"
  native allow on claude hook-pre-tool PATH="$NR:$PATH"
  status=$?
  if [ "$status" -eq 0 ] && [ "$(cat "$OUT")" = "got=$payload" ] && [ ! -e "$CL" ] \
      && grep -q 'could not be removed from' "$ERR"; then
    ok "$shell: an input file that cannot be removed is reported and the binary answers"
  else
    bad "$shell: an input file that cannot be removed is reported and the binary answers (status $status)"
  fi
  for left in "$NT"/agent-guard-run.*; do
    [ ! -e "$left/input" ] || /bin/rm -f "$left/input"
    [ ! -d "$left" ] || rmdir "$left"
  done

  # A stop while the host still holds stdin open ends the copy: the call
  # blocks at once with the stop message and no input file is left.
  # With an rm that fails, the input left on disk is reported as well.
  for ns_path in "$PATH" "$NR:$PATH"; do
  NF="$CASE/native-fifo-$shell"
  rm -f "$NF"
  mkfifo "$NF"
  ns_start=$(date +%s)
  env TMPDIR="$NT" CORE_LOG="$CL" CORE_MODE=allow AGENT_GUARD_NATIVE_HOOKS=on PATH="$ns_path" \
    "$PERSONAL" --run "$shell" "$NL" claude hook-pre-tool "$NC/3.0.9" <"$NF" >"$OUT" 2>"$ERR" &
  ns_pid=$!
  # The writer holds stdin open for 5 seconds; a launcher that waits for EOF
  # takes that long.
  { printf '%s' "$payload"; exec sleep 5; } >"$NF" &
  ns_writer=$!
  sleep 1
  kill -TERM "$ns_pid"
  wait "$ns_pid"
  status=$?
  ns_took=$(( $(date +%s) - ns_start ))
  kill "$ns_writer" 2>/dev/null
  wait "$ns_writer" 2>/dev/null
  rm -f "$NF"
  ns_ok=yes
  if [ "$ns_path" = "$PATH" ]; then
    ns_label="a stop while stdin is still open ends the copy and blocks"
    no_leftover && ! grep -q 'could not be removed' "$ERR" || ns_ok=no
  else
    ns_label="a stop that leaves the input on disk reports it"
    grep -q 'could not be removed from' "$ERR" || ns_ok=no
    for left in "$NT"/agent-guard-run.*; do
      [ ! -e "$left/input" ] || /bin/rm -f "$left/input"
      [ ! -d "$left" ] || rmdir "$left"
    done
  fi
  if [ "$status" -eq 2 ] && [ "$ns_took" -lt 4 ] && [ ! -e "$CL" ] && [ "$ns_ok" = yes ] \
      && grep -q 'stopped before it finished' "$ERR"; then
    ok "$shell: $ns_label"
  else
    bad "$shell: $ns_label (status $status, $ns_took s)"
  fi
  done

  # An input file that cannot be created leaves stdin unread for the binary.
  NM="$CASE/native-create-$shell"
  mkdir -p "$NM"
  printf '#!/bin/sh\nd=$(%s "$@") || exit 1\nchmod 500 "$d"\nprintf "%%s\\n" "$d"\n' "$(command -v mktemp)" >"$NM/mktemp"
  chmod 755 "$NM/mktemp"
  native allow on claude hook-pre-tool PATH="$NM:$PATH"
  status=$?
  if [ "$status" -eq 0 ] && [ "$(cat "$OUT")" = "got=$payload" ] && [ ! -e "$CL" ] && no_leftover; then
    ok "$shell: an input file that cannot be created leaves the call to the binary"
  else
    bad "$shell: an input file that cannot be created leaves the call to the binary (status $status)"
  fi

  # A saved input that cannot be opened again blocks with a message and no
  # leftover, in every shell (dash would otherwise exit on the failed exec).
  NO="$CASE/native-open-$shell"
  mkdir -p "$NO"
  printf '#!/bin/sh\n%s "$@"\nchmod 000 "$TMPDIR"/agent-guard-run.*/input\n' "$(command -v cat)" >"$NO/cat"
  chmod 755 "$NO/cat"
  native allow on claude hook-pre-tool PATH="$NO:$PATH"
  status=$?
  if [ "$status" -eq 2 ] && [ ! -s "$OUT" ] && [ ! -e "$CL" ] && no_leftover \
      && grep -q 'could not be saved for the native check' "$ERR"; then
    ok "$shell: a saved input that cannot be reopened blocks with a message"
  else
    bad "$shell: a saved input that cannot be reopened blocks with a message (status $status)"
  fi

  # Without a working sha256sum, shasum checks the core.
  if command -v shasum >/dev/null 2>&1; then
    NH="$CASE/native-shasum-$shell"
    mkdir -p "$NH"
    printf '#!/bin/sh\nexit 127\n' >"$NH/sha256sum"
    chmod 755 "$NH/sha256sum"
    native allow on claude hook-pre-tool PATH="$NH:$PATH"
    status=$?
    if [ "$status" -eq 0 ] && [ ! -s "$OUT" ] && [ -s "$CL" ] && no_leftover; then
      ok "$shell: shasum checks the core when sha256sum cannot"
    else
      bad "$shell: shasum checks the core when sha256sum cannot (status $status)"
    fi
  fi

  # A PATH without cat, which the binary does not need, leaves the call to it.
  NP="$CASE/native-nocat-$shell"
  mkdir -p "$NP"
  for n in sh "$shell" uname sha256sum shasum mktemp rm rmdir sleep; do
    real=$(command -v "$n") && ln -sf "$real" "$NP/$n"
  done
  native allow on claude hook-pre-tool PATH="$NP"
  status=$?
  if [ "$status" -eq 0 ] && [ "$(cat "$OUT")" = "got=$payload" ] && [ ! -e "$CL" ] && no_leftover; then
    ok "$shell: a PATH without cat leaves the call to the binary"
  else
    bad "$shell: a PATH without cat leaves the call to the binary (status $status)"
  fi

  # A run directory that cannot be made leaves the input unread for the binary.
  native allow on claude hook-pre-tool TMPDIR="$CASE/native-missing-$shell"
  status=$?
  if [ "$status" -eq 0 ] && [ "$(cat "$OUT")" = "got=$payload" ] && [ ! -e "$CL" ]; then
    ok "$shell: no run directory leaves the call and its input to the binary"
  else
    bad "$shell: no run directory leaves the call and its input to the binary (status $status)"
  fi
done

# 17. A truncated launcher (interrupted copy) fails to parse instead of
# running a prefix of the policy or reaching a binary.
T="$CASE/truncated"
make_cache "$T"
lines=$(wc -l <"$LAUNCHER")
head -n "$((lines - 3))" "$LAUNCHER" >"$T/3.0.9/hooks/launch.sh"
printf '{}' | "$PERSONAL" --run sh "$T/3.0.9/hooks/launch.sh" claude hook-stop "$T/3.0.9" >"$OUT" 2>"$ERR"
status=$?
if [ "$status" -ne 0 ] && [ ! -s "$OUT" ]; then
  ok "a truncated launcher fails to parse and executes nothing"
else
  bad "a truncated launcher fails to parse and executes nothing (status $status)"
fi

printf 'passed: %s\nfailed: %s\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
