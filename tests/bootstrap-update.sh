#!/usr/bin/env sh
# Offline integration: only curl downloads are substituted; checksum, payload
# validation, installation, CLI update, shell setup and version execute for real.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
# Exit before the cleanup trap exists: an empty CASE_ROOT would make
# `cd -- ""` resolve to the current directory, which the trap then removes.
CASE_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-update-test.XXXXXX") || exit 1
[ -n "$CASE_ROOT" ] || exit 1
CASE_ROOT=$(CDPATH= cd -- "$CASE_ROOT" && pwd -P) || exit 1
trap 'rm -rf "$CASE_ROOT"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
mkdir -p "$CASE_ROOT/download/bin" "$CASE_ROOT/home"
"$ROOT/scripts/build-release-tarball.sh" 2.0.0 "$CASE_ROOT/download/agent-guard-2.0.0.tar.gz"
(cd "$CASE_ROOT/download" && shasum -a 256 agent-guard-2.0.0.tar.gz >agent-guard-2.0.0.tar.gz.sha256)
QA_REAL_GITLEAKS=$(command -v gitleaks 2>/dev/null || :)
cat >"$CASE_ROOT/download/bin/curl" <<'STUB'
#!/bin/sh
out=
while [ "$#" -gt 0 ]; do
  case "$1" in -o) shift; out=${1:-} ;; esac
  shift
done
case "$out" in
  */bootstrap.sh) cp "$QA_SOURCE/bootstrap.sh" "$out" ;;
  *.tar.gz) cp "$QA_DOWNLOAD/agent-guard-2.0.0.tar.gz" "$out" ;;
  *.tar.gz.sha256) cp "$QA_DOWNLOAD/agent-guard-2.0.0.tar.gz.sha256" "$out" ;;
  *) exit 2 ;;
esac
STUB
chmod +x "$CASE_ROOT/download/bin/curl"
export QA_SOURCE="$ROOT" QA_DOWNLOAD="$CASE_ROOT/download"
# All install and shell state belongs to this one temporary test environment.
export HOME="$CASE_ROOT/home" SHELL=/bin/zsh AGENT_GUARD_VERSION=2.0.0
export PATH="$CASE_ROOT/download/bin:/usr/bin:/bin"
if [ -n "$QA_REAL_GITLEAKS" ]; then
  PATH="$CASE_ROOT/download/bin:$(dirname "$QA_REAL_GITLEAKS"):/usr/bin:/bin"
  export PATH
fi
export AGENT_GUARD_HOME="$CASE_ROOT/payload"
check() { printf 'ok - %s\n' "$1"; }
healthy() {
  [ ! -L "$AGENT_GUARD_HOME/bin/agent-guard" ]
  "$1" version >"$CASE_ROOT/version"
  grep -q agent-guard "$CASE_ROOT/version"
  for readme in README.md README.ko.md README.ja.md; do
    cmp -s "$ROOT/$readme" "$AGENT_GUARD_HOME/$readme" || return 1
  done
}
installed_state_unchanged() {
  [ "$payload_before" = "$(shasum -a 256 "$AGENT_GUARD_HOME/bin/agent-guard")" ]
  [ "$public_target_before" = "$(readlink "$CASE_ROOT/custom bin/agent-guard")" ]
  grep -q 'keep user data' "$AGENT_GUARD_HOME/local-note"
  healthy "$CASE_ROOT/custom bin/agent-guard"
}
real_runtime_qa() {
  [ -n "$QA_REAL_GITLEAKS" ] || return 0
  run "$1" version
  run "$1" doctor
  run "$1" check
  run "$1" smoke-test
}
run() { "$@" >"$CASE_ROOT/out" 2>"$CASE_ROOT/err" || { cat "$CASE_ROOT/err" >&2; return 1; }; }
AGENT_GUARD_BIN_DIR="$CASE_ROOT/custom bin" run sh "$ROOT/bootstrap.sh"
healthy "$CASE_ROOT/custom bin/agent-guard"
real_runtime_qa "$CASE_ROOT/custom bin/agent-guard"
printf 'keep user data\n' >"$AGENT_GUARD_HOME/local-note"
run "$CASE_ROOT/custom bin/agent-guard" update
healthy "$CASE_ROOT/custom bin/agent-guard"
real_runtime_qa "$CASE_ROOT/custom bin/agent-guard"
[ "$(readlink "$CASE_ROOT/custom bin/agent-guard")" = "$AGENT_GUARD_HOME/bin/agent-guard" ]
grep -q 'keep user data' "$AGENT_GUARD_HOME/local-note"
check 'standalone update preserves custom public link and unrelated files'
if [ -n "$QA_REAL_GITLEAKS" ]; then
  check 'real gitleaks version, doctor, check and smoke pass before and after update'
else
  printf 'skip - real gitleaks unavailable; runtime update QA not run\n'
fi

(cd "$CASE_ROOT" && run './custom bin/agent-guard' update)
healthy "$CASE_ROOT/custom bin/agent-guard"
check 'relative symlink invocation updates without a self-link'

PATH="$CASE_ROOT/custom bin:$PATH" run agent-guard update
healthy "$CASE_ROOT/custom bin/agent-guard"
check 'PATH invocation updates without a self-link'

run "$AGENT_GUARD_HOME/bin/agent-guard" update
healthy "$AGENT_GUARD_HOME/bin/agent-guard"
healthy "$CASE_ROOT/custom bin/agent-guard"
check 'direct payload invocation skips a redundant symlink'

AGENT_GUARD_BIN_DIR="$CASE_ROOT/override" run "$CASE_ROOT/custom bin/agent-guard" update
healthy "$CASE_ROOT/override/agent-guard"
check 'explicit update link-directory override is honored'

# A gitleaks beside the link. A bootstrap run with AGENT_GUARD_BIN_DIR exported
# reports what the CLI selects in that environment: the deprecated reading as
# the gitleaks directory, with its notice. update picks the link directory
# itself, so it passes the gitleaks directory in use and the setup that the new
# bootstrap runs does not read the link directory as one.
mkdir -p "$CASE_ROOT/link-gl"
printf '#!/bin/sh\nexit 0\n' >"$CASE_ROOT/link-gl/gitleaks"
chmod +x "$CASE_ROOT/link-gl/gitleaks"
# tests/run.sh exports a gitleaks selection of its own, which wins over it.
(unset AGENT_GUARD_GITLEAKS_BIN_DIR AGENT_GUARD_GITLEAKS_BIN
  AGENT_GUARD_BIN_DIR="$CASE_ROOT/link-gl" run sh "$ROOT/bootstrap.sh")
grep -qF "$CASE_ROOT/link-gl/gitleaks" "$CASE_ROOT/err"
grep -qF 'AGENT_GUARD_BIN_DIR is deprecated' "$CASE_ROOT/err"
check 'bootstrap with the link directory exported reports the gitleaks the CLI selects, with the notice'
# An assignment before a function call can outlive it in sh; unset it here.
(unset AGENT_GUARD_BIN_DIR AGENT_GUARD_GITLEAKS_BIN_DIR AGENT_GUARD_GITLEAKS_BIN
  run "$CASE_ROOT/link-gl/agent-guard" update)
if grep -F -e "$CASE_ROOT/link-gl/gitleaks" -e 'AGENT_GUARD_BIN_DIR is deprecated' "$CASE_ROOT/err"; then exit 1; fi
check 'update does not make its own link directory the gitleaks directory'

# Formula-owned payloads must not invoke the standalone updater. Shadow curl
# so these checks prove refusal happens before a download or any install write.
mkdir -p "$CASE_ROOT/no-curl-bin"
cat >"$CASE_ROOT/no-curl-bin/curl" <<EOF
#!/bin/sh
: >"$CASE_ROOT/curl-called"
exit 99
EOF
chmod +x "$CASE_ROOT/no-curl-bin/curl"
printf 'homebrew\n' >"$AGENT_GUARD_HOME/.agent-guard-homebrew"
if PATH="$CASE_ROOT/no-curl-bin:$PATH" "$CASE_ROOT/custom bin/agent-guard" update >"$CASE_ROOT/out" 2>"$CASE_ROOT/err"; then exit 1; fi
grep -q 'update is unavailable for Homebrew installs' "$CASE_ROOT/err"
[ ! -e "$CASE_ROOT/curl-called" ]
rm "$AGENT_GUARD_HOME/.agent-guard-homebrew"
check 'Homebrew ownership marker refuses standalone updater before download'

legacy_cellar="$CASE_ROOT/homebrew/Cellar/agent-guard/3.1.1"
legacy_libexec="$legacy_cellar/libexec"
mkdir -p "$legacy_libexec"
cp -R "$AGENT_GUARD_HOME/." "$legacy_libexec/"
cat >"$legacy_cellar/INSTALL_RECEIPT.json" <<'EOF'
{"source":{"tap":"jeongjaesoon/tap"}}
EOF
if PATH="$CASE_ROOT/no-curl-bin:$PATH" "$legacy_libexec/bin/agent-guard" update >"$CASE_ROOT/out" 2>"$CASE_ROOT/err"; then exit 1; fi
grep -q 'update is unavailable for Homebrew installs' "$CASE_ROOT/err"
[ ! -e "$CASE_ROOT/curl-called" ]
check 'legacy Homebrew Cellar receipt refuses standalone updater before download'

plugin_root="$CASE_ROOT/plugin-cache/2.0.0"
mkdir -p "$plugin_root/bin"
cp "$AGENT_GUARD_HOME/bin/agent-guard" "$plugin_root/bin/agent-guard"
cp -R "$AGENT_GUARD_HOME/bin/lib" "$plugin_root/bin/lib"
chmod +x "$plugin_root/bin/agent-guard"
if PATH="$CASE_ROOT/no-curl-bin:$PATH" "$plugin_root/bin/agent-guard" update >"$CASE_ROOT/out" 2>"$CASE_ROOT/err"; then exit 1; fi
grep -q 'update is unavailable for plugin installs' "$CASE_ROOT/err"
grep -q 'plugin update' "$CASE_ROOT/err"
! grep -q setup-shell "$CASE_ROOT/err"
[ ! -e "$CASE_ROOT/curl-called" ]
check 'plugin cache still refuses standalone updater before download'

ln -s "$AGENT_GUARD_HOME/bin" "$CASE_ROOT/bin-alias"
AGENT_GUARD_BIN_DIR="$CASE_ROOT/bin-alias" run sh "$ROOT/bootstrap.sh"
healthy "$CASE_ROOT/bin-alias/agent-guard"
check 'physical directory aliases cannot create executable self-links'

# A legacy layout may have made the payload bin itself a symlink to the public
# bin directory. macOS tar replaces that symlink with the archive's real bin
# directory, so the post-extraction paths must control whether a public link is
# needed.
legacy_empty_home="$CASE_ROOT/legacy-empty-home"
legacy_empty_public="$CASE_ROOT/legacy-empty-public"
mkdir -p "$legacy_empty_home" "$legacy_empty_public"
printf 'preserve empty public data\n' >"$legacy_empty_public/user-note"
ln -s "$legacy_empty_public" "$legacy_empty_home/bin"
(AGENT_GUARD_HOME="$legacy_empty_home" AGENT_GUARD_BIN_DIR="$legacy_empty_public" \
  run sh "$ROOT/bootstrap.sh")
[ -d "$legacy_empty_home/bin" ] && [ ! -L "$legacy_empty_home/bin" ]
[ -f "$legacy_empty_home/bin/agent-guard" ] && [ ! -L "$legacy_empty_home/bin/agent-guard" ]
run "$legacy_empty_public/agent-guard" version
[ "$(readlink "$legacy_empty_public/agent-guard")" = "$legacy_empty_home/bin/agent-guard" ]
grep -q 'preserve empty public data' "$legacy_empty_public/user-note"
check 'replaced payload-bin alias creates the missing public executable link'

legacy_stale_home="$CASE_ROOT/legacy-stale-home"
legacy_stale_public="$CASE_ROOT/legacy-stale-public"
legacy_external="$CASE_ROOT/legacy-external-agent-guard"
mkdir -p "$legacy_stale_home" "$legacy_stale_public"
printf '#!/bin/sh\nprintf stale-external\\n\n' >"$legacy_external"
chmod +x "$legacy_external"
legacy_external_before=$(shasum -a 256 "$legacy_external")
ln -s "$legacy_external" "$legacy_stale_public/agent-guard"
ln -s "$legacy_stale_public" "$legacy_stale_home/bin"
if AGENT_GUARD_HOME="$legacy_stale_home" AGENT_GUARD_BIN_DIR="$legacy_stale_public" \
  sh "$ROOT/bootstrap.sh" >"$CASE_ROOT/out" 2>"$CASE_ROOT/err"; then exit 1; fi
[ -L "$legacy_stale_home/bin" ]
[ "$(readlink "$legacy_stale_home/bin")" = "$legacy_stale_public" ]
[ "$(readlink "$legacy_stale_public/agent-guard")" = "$legacy_external" ]
[ "$legacy_external_before" = "$(shasum -a 256 "$legacy_external")" ]
check 'stale public link is rejected without touching its external target or payload alias'

mv "$AGENT_GUARD_HOME/install.sh" "$CASE_ROOT/external-installer"
external_before=$(shasum -a 256 "$CASE_ROOT/external-installer")
ln -s "$CASE_ROOT/external-installer" "$AGENT_GUARD_HOME/install.sh"
run "$CASE_ROOT/custom bin/agent-guard" update
healthy "$CASE_ROOT/custom bin/agent-guard"
[ ! -L "$AGENT_GUARD_HOME/install.sh" ]
[ -x "$AGENT_GUARD_HOME/install.sh" ]
[ "$external_before" = "$(shasum -a 256 "$CASE_ROOT/external-installer")" ]
check 'update replaces an installer symlink without modifying its external target'

payload_before=$(shasum -a 256 "$AGENT_GUARD_HOME/bin/agent-guard")
public_target_before=$(readlink "$CASE_ROOT/custom bin/agent-guard")
mkdir -p "$CASE_ROOT/invalid/bin"
printf '#!/bin/sh\nexit 0\n' >"$CASE_ROOT/invalid/bin/agent-guard"
chmod +x "$CASE_ROOT/invalid/bin/agent-guard"
cp "$CASE_ROOT/download/agent-guard-2.0.0.tar.gz" "$CASE_ROOT/valid.tar.gz"
tar -C "$CASE_ROOT/invalid" -czf "$CASE_ROOT/download/agent-guard-2.0.0.tar.gz" .
(cd "$CASE_ROOT/download" && shasum -a 256 agent-guard-2.0.0.tar.gz >agent-guard-2.0.0.tar.gz.sha256)
if AGENT_GUARD_BIN_DIR="$CASE_ROOT/custom bin" sh "$ROOT/bootstrap.sh" >"$CASE_ROOT/out" 2>"$CASE_ROOT/err"; then exit 1; fi
installed_state_unchanged
check 'checksum-valid incomplete archive leaves working executable untouched'

mkdir -p "$CASE_ROOT/invalid-policy"
tar -xzf "$CASE_ROOT/valid.tar.gz" -C "$CASE_ROOT/invalid-policy"
mv "$CASE_ROOT/invalid-policy/config/gitleaks.toml" "$CASE_ROOT/invalid-policy/config/gitleaks.toml.original"
mkdir "$CASE_ROOT/invalid-policy/config/gitleaks.toml"
tar -C "$CASE_ROOT/invalid-policy" -czf "$CASE_ROOT/download/agent-guard-2.0.0.tar.gz" .
(cd "$CASE_ROOT/download" && shasum -a 256 agent-guard-2.0.0.tar.gz >agent-guard-2.0.0.tar.gz.sha256)
if AGENT_GUARD_BIN_DIR="$CASE_ROOT/custom bin" sh "$ROOT/bootstrap.sh" >"$CASE_ROOT/out" 2>"$CASE_ROOT/err"; then exit 1; fi
installed_state_unchanged
check 'checksum-valid non-regular policy leaves working installation untouched'

# The installation already holds the file, so only a check of the archive
# itself sees that it is missing.
mkdir -p "$CASE_ROOT/invalid-lib"
tar -xzf "$CASE_ROOT/valid.tar.gz" -C "$CASE_ROOT/invalid-lib"
lib_victim=$(cd "$CASE_ROOT/invalid-lib/bin/lib" && ls | head -n 1)
rm "$CASE_ROOT/invalid-lib/bin/lib/$lib_victim"
[ -f "$AGENT_GUARD_HOME/bin/lib/$lib_victim" ]
tar -C "$CASE_ROOT/invalid-lib" -czf "$CASE_ROOT/download/agent-guard-2.0.0.tar.gz" .
(cd "$CASE_ROOT/download" && shasum -a 256 agent-guard-2.0.0.tar.gz >agent-guard-2.0.0.tar.gz.sha256)
if AGENT_GUARD_BIN_DIR="$CASE_ROOT/custom bin" sh "$ROOT/bootstrap.sh" >"$CASE_ROOT/out" 2>"$CASE_ROOT/err"; then exit 1; fi
grep -Fq "archive has no complete bin/lib/$lib_victim" "$CASE_ROOT/err"
installed_state_unchanged
check 'checksum-valid archive missing a bin/lib file the installation has leaves it untouched'

# A valid checksum alone must not authorize an archive to carry links or
# unknown top-level entries into an existing installation. Both cases are
# rejected while still in the private staging directory.
rm -rf "$CASE_ROOT/invalid-policy"
mkdir "$CASE_ROOT/invalid-policy"
tar -xzf "$CASE_ROOT/valid.tar.gz" -C "$CASE_ROOT/invalid-policy"
ln -s "$CASE_ROOT/legacy-external-agent-guard" "$CASE_ROOT/invalid-policy/unexpected-link"
tar -C "$CASE_ROOT/invalid-policy" -czf "$CASE_ROOT/download/agent-guard-2.0.0.tar.gz" .
(cd "$CASE_ROOT/download" && shasum -a 256 agent-guard-2.0.0.tar.gz >agent-guard-2.0.0.tar.gz.sha256)
if AGENT_GUARD_BIN_DIR="$CASE_ROOT/custom bin" sh "$ROOT/bootstrap.sh" >"$CASE_ROOT/out" 2>"$CASE_ROOT/err"; then exit 1; fi
installed_state_unchanged
grep -q 'symlink or special file' "$CASE_ROOT/err"
check 'checksum-valid archive link leaves working installation untouched'

rm -f "$CASE_ROOT/invalid-policy/unexpected-link"
printf 'unexpected\n' >"$CASE_ROOT/invalid-policy/unexpected-file"
tar -C "$CASE_ROOT/invalid-policy" -czf "$CASE_ROOT/download/agent-guard-2.0.0.tar.gz" .
(cd "$CASE_ROOT/download" && shasum -a 256 agent-guard-2.0.0.tar.gz >agent-guard-2.0.0.tar.gz.sha256)
if AGENT_GUARD_BIN_DIR="$CASE_ROOT/custom bin" sh "$ROOT/bootstrap.sh" >"$CASE_ROOT/out" 2>"$CASE_ROOT/err"; then exit 1; fi
installed_state_unchanged
grep -q 'unexpected top-level entry' "$CASE_ROOT/err"
check 'checksum-valid unexpected archive entry leaves working installation untouched'

rm "$CASE_ROOT/invalid-policy/unexpected-file"
printf 'unexpected\n' >"$CASE_ROOT/invalid-policy/README.unreviewed.md"
tar -C "$CASE_ROOT/invalid-policy" -czf "$CASE_ROOT/download/agent-guard-2.0.0.tar.gz" .
(cd "$CASE_ROOT/download" && shasum -a 256 agent-guard-2.0.0.tar.gz >agent-guard-2.0.0.tar.gz.sha256)
if AGENT_GUARD_BIN_DIR="$CASE_ROOT/custom bin" sh "$ROOT/bootstrap.sh" >"$CASE_ROOT/out" 2>"$CASE_ROOT/err"; then exit 1; fi
installed_state_unchanged
grep -q 'unexpected top-level entry: README.unreviewed.md' "$CASE_ROOT/err"
check 'checksum-valid unreviewed README leaves working installation untouched'

cp "$CASE_ROOT/valid.tar.gz" "$CASE_ROOT/download/agent-guard-2.0.0.tar.gz"
if AGENT_GUARD_BIN_DIR="$CASE_ROOT/custom bin" sh "$ROOT/bootstrap.sh" >"$CASE_ROOT/out" 2>"$CASE_ROOT/err"; then exit 1; fi
installed_state_unchanged
check 'checksum failure preserves the installed executable'
(cd "$CASE_ROOT/download" && shasum -a 256 agent-guard-2.0.0.tar.gz >agent-guard-2.0.0.tar.gz.sha256)

mkdir -p "$CASE_ROOT/directory-target/agent-guard"
printf 'preserve\n' >"$CASE_ROOT/directory-target/agent-guard/note"
if AGENT_GUARD_BIN_DIR="$CASE_ROOT/directory-target" sh "$ROOT/bootstrap.sh" >"$CASE_ROOT/out" 2>"$CASE_ROOT/err"; then exit 1; fi
grep -q preserve "$CASE_ROOT/directory-target/agent-guard/note"
installed_state_unchanged
check 'directory link target is rejected without changing existing data'

# Fail at real installation transaction boundaries, after payload validation.
# The old executable, public link and unrelated user file must all survive.
export QA_REAL_TAR QA_REAL_MV
QA_REAL_TAR=$(command -v tar)
QA_REAL_MV=$(command -v mv)
mkdir "$CASE_ROOT/fault-bin"
cat >"$CASE_ROOT/fault-bin/tar" <<'FAULT'
#!/bin/sh
previous= destination=
for arg do
  if [ "$previous" = -C ]; then destination=$arg; fi
  previous=$arg
done
case "$destination:${QA_INSTALL_FAULT:-}" in
  */.agent-guard-update.*/next:extract)
    printf 'broken staged file\n' >"$destination/bin/agent-guard"
    exit 2 ;;
esac
exec "$QA_REAL_TAR" "$@"
FAULT
cat >"$CASE_ROOT/fault-bin/mv" <<'FAULT'
#!/bin/sh
case "$1:${QA_INSTALL_FAULT:-}" in
  */.agent-guard-update.*/next:commit) exit 2 ;;
esac
case "${2:-}:${QA_INSTALL_FAULT:-}" in
  */.agent-guard-link.*/agent-guard:link) exit 2 ;;
esac
"$QA_REAL_MV" "$@" || exit $?
for destination do :; done
case "$destination:${QA_INSTALL_FAULT:-}" in
  */.agent-guard-update.*/previous:interrupt) kill -TERM "$PPID" ;;
  */.agent-guard-update.*/previous:interrupt-int) kill -INT "$PPID" ;;
esac
FAULT
chmod +x "$CASE_ROOT/fault-bin/tar" "$CASE_ROOT/fault-bin/mv"
# CI partitions run as asynchronous children and can inherit SIGINT ignored.
# A POSIX shell cannot restore a signal ignored when it starts. Use the Perl
# already used by the runtime's portable process launcher to give the installer
# a foreground-like signal disposition, including on macOS /bin/sh.
command -v perl >/dev/null 2>&1 || { echo 'signal fault tests require perl' >&2; exit 1; }
for fault in extract commit interrupt interrupt-int link; do
  fault_status=0
  if PATH="$CASE_ROOT/fault-bin:$PATH" QA_INSTALL_FAULT="$fault" \
    AGENT_GUARD_BIN_DIR="$CASE_ROOT/custom bin" \
    perl -e '$SIG{INT} = "DEFAULT"; $SIG{TERM} = "DEFAULT"; exec @ARGV; die "exec installer: $!"' \
      sh "$ROOT/bootstrap.sh" >"$CASE_ROOT/out" 2>"$CASE_ROOT/err"; then
    echo "fault did not fail the installation: $fault" >&2; exit 1
  else
    fault_status=$?
  fi
  case "$fault" in
    interrupt) [ "$fault_status" -eq 143 ] ;;
    interrupt-int) [ "$fault_status" -eq 130 ] ;;
  esac
  installed_state_unchanged
  check "transaction $fault failure restores the working install and public link"
done

# v3.8.2 was the last release with an Intel macOS helper. Only `uname -m` is
# faked, so a Linux runner proves the notice stays Darwin-only.
mkdir -p "$CASE_ROOT/arch-bin" "$AGENT_GUARD_HOME/libexec"
cat >"$CASE_ROOT/arch-bin/uname" <<'STUB'
#!/bin/sh
[ "${1:-}" = -m ] && { printf '%s\n' "$QA_UNAME_M"; exit 0; }
exec /usr/bin/uname "$@"
STUB
cat >"$CASE_ROOT/fake-helper" <<'STUB'
#!/bin/sh
: >"$QA_HELPER_MARKER"
cat >/dev/null
printf '%s\n' '{"stdout":"native","type":"text"}'
STUB
chmod +x "$CASE_ROOT/arch-bin/uname" "$CASE_ROOT/fake-helper"
install_helper() {
  cp "$CASE_ROOT/fake-helper" "$AGENT_GUARD_HOME/libexec/$1"
  (cd "$AGENT_GUARD_HOME/libexec" && shasum -a 256 "$1" >"$1.sha256")
}
retired_name=agent-guard-redact-x86_64-apple-darwin
retired="$AGENT_GUARD_HOME/libexec/$retired_name"
install_helper "$retired_name"
printf 'keep\n' >"$AGENT_GUARD_HOME/libexec/unrelated-note"
PATH="$CASE_ROOT/arch-bin:$PATH" QA_UNAME_M=arm64 AGENT_GUARD_BIN_DIR="$CASE_ROOT/custom bin" \
  run sh "$ROOT/bootstrap.sh"
[ ! -e "$retired" ]
[ ! -e "$retired.sha256" ]
grep -q keep "$AGENT_GUARD_HOME/libexec/unrelated-note"
if grep -q 'Intel Mac' "$CASE_ROOT/err"; then exit 1; fi
check 'update drops the retired Intel macOS helper and keeps other libexec files'
PATH="$CASE_ROOT/arch-bin:$PATH" QA_UNAME_M=x86_64 AGENT_GUARD_BIN_DIR="$CASE_ROOT/custom bin" \
  run sh "$ROOT/bootstrap.sh"
if [ "$(/usr/bin/uname -s)" = Darwin ]; then
  grep -q 'NOTICE: Intel Mac (x86_64) support ended after v3.8.2' "$CASE_ROOT/err"
  grep -q 'AGENT_GUARD_VERSION=3.8.2 sh' "$CASE_ROOT/err"
  check 'Intel Mac install shows the end-of-support notice'
else
  if grep -q 'Intel Mac' "$CASE_ROOT/err"; then exit 1; fi
  check 'x86_64 Linux install shows no Intel Mac notice'
fi

# A leftover Intel helper with a valid checksum must stay unused; the arm64
# control proves the same fake helper is selected where a target exists. The
# hook takes the mock scanner only from the personal settings file the shim
# writes under HOME.
if [ "$(/usr/bin/uname -s)" = Darwin ]; then
  export QA_HELPER_MARKER="$CASE_ROOT/helper-ran"
  hook_payload='{"tool_name":"Read","tool_input":{},"tool_response":{"stdout":"key AGENT_GUARD_TEST_SECRET_0","type":"text"}}'
  for arch in x86_64 arm64; do
    case "$arch" in
      x86_64) install_helper "$retired_name" ;;
      arm64) install_helper agent-guard-redact-aarch64-apple-darwin ;;
    esac
    rm -f "$QA_HELPER_MARKER"
    printf '%s\n' "$hook_payload" | env PATH="$CASE_ROOT/arch-bin:$PATH" QA_UNAME_M="$arch" \
      AGENT_GUARD_HOOK_HOST=claude AGENT_GUARD_LOG_MODE=off AGENT_GUARD_RELEASE_CHECK=off \
      AGENT_GUARD_PII_HOOK_MODE=off AGENT_GUARD_OUTPUT_REDACT=mask \
      AGENT_GUARD_GITLEAKS_BIN="$ROOT/tests/fixtures/mock-gitleaks" \
      AG_TEST_CLI="$AGENT_GUARD_HOME/bin/agent-guard" AG_TEST_HOME_ROOT="$CASE_ROOT" \
      "$ROOT/tests/helpers/agent-guard-personal" hook-post-tool >"$CASE_ROOT/out"
    case "$arch" in
      x86_64)
        [ ! -e "$QA_HELPER_MARKER" ]
        grep -q REDACTED "$CASE_ROOT/out"
        if grep -q native "$CASE_ROOT/out"; then exit 1; fi ;;
      arm64)
        [ -e "$QA_HELPER_MARKER" ]
        grep -q native "$CASE_ROOT/out" ;;
    esac
  done
  check 'Intel Mac CLI ignores a leftover Intel helper and redacts with shell/jq'
else
  printf 'skip - Intel Mac helper selection needs a Darwin host\n'
fi
