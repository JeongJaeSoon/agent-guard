# shellcheck shell=sh
# A code module of bin/agent-guard, which sources it before dispatch: the
# setup and setup-shell commands. Sourcing it defines functions and sets their
# initial state only (tests/lib-files.sh). The last line names its release.

setup_status_line() {
  name=$1
  if command -v "$name" >/dev/null 2>&1; then
    # stdin closed: `awk version` is an awk program that would read the terminal.
    ver=$($name --version </dev/null 2>/dev/null | head -1)
    if [ -z "$ver" ]; then
      ver=$($name version </dev/null 2>/dev/null | head -1)
    fi
    info "$PROGRAM: $name  ok  (${ver:-installed})"
    return 0
  fi
  info "$PROGRAM: $name  missing"
  return 1
}

setup_gitleaks_status_line() {
  if gl=$(resolve_gitleaks); then
    if probe_gitleaks "$gl"; then
      info "$PROGRAM: gitleaks  ok  ($GITLEAKS_PROBE_VERSION; $gl)"
      return 0
    fi
    case "$GITLEAKS_PROBE_STATE" in
      missing)
        info "$PROGRAM: gitleaks  missing  (selected path is not executable: $gl)"
        ;;
      runtime-failure)
        probe_detail=$(gitleaks_probe_error "$gl")
        info "$PROGRAM: gitleaks  runtime failure  ($probe_detail)"
        ;;
      unparseable)
        info "$PROGRAM: gitleaks  unparseable  (required >= $GITLEAKS_MIN_VERSION; $gl)"
        ;;
      unsupported)
        info "$PROGRAM: gitleaks  unsupported  ($GITLEAKS_PROBE_VERSION; required >= $GITLEAKS_MIN_VERSION; $gl)"
        ;;
      *) info "$PROGRAM: gitleaks  unavailable  ($gl)" ;;
    esac
    return 1
  fi
  if [ -n "${AGENT_GUARD_GITLEAKS_BIN:-}" ]; then
    info "$PROGRAM: gitleaks  missing (AGENT_GUARD_GITLEAKS_BIN is not executable: $AGENT_GUARD_GITLEAKS_BIN)"
  else
    info "$PROGRAM: gitleaks  missing"
  fi
  return 1
}

setup_jq_lookbehind_status_line() {
  if jq_lookbehind_supported; then
    info "$PROGRAM: jq regex lookbehind  supported"
  else
    info "$PROGRAM: jq regex lookbehind  unavailable (PostToolUse uses the conservative shape-preserving fallback)"
  fi
  return 0
}

# $1 is the package name and $2 the download page when no known package
# manager is available.
setup_suggest_pkg_install() {
  if command -v brew >/dev/null 2>&1; then
    info "  brew install $1"
  elif command -v apt-get >/dev/null 2>&1; then
    info "  sudo apt-get install -y $1"
  elif command -v dnf >/dev/null 2>&1; then
    info "  sudo dnf install -y $1"
  else
    info "  $2"
  fi
}

setup_suggest_gitleaks_runtime_repair() {
  cli_ref_init
  case "$GITLEAKS_PROBE_DETAIL" in
    launcher-unavailable)
      info "$PROGRAM: install a gitleaks process-isolation helper:"
      if command -v brew >/dev/null 2>&1; then
        info "  brew install perl"
      elif command -v apt-get >/dev/null 2>&1; then
        info "  sudo apt-get install -y util-linux"
      elif command -v dnf >/dev/null 2>&1; then
        info "  sudo dnf install -y util-linux"
      else
        info "  install setsid (util-linux) or Perl, then rerun $AG_CLI_REF doctor"
      fi
      return 0
      ;;
    timer-unavailable)
      info "$PROGRAM: install the POSIX sleep utility, then rerun $AG_CLI_REF doctor"
      return 0
      ;;
    temp-helper-unavailable)
      info "$PROGRAM: install the POSIX mkdir and rmdir utilities, then rerun $AG_CLI_REF doctor"
      return 0
      ;;
  esac
  return 1
}

# Only a write needs the directory, so a setup that installs nothing still runs.
SETUP_INSTALL_DIR_NOTICED=0
setup_require_install_dir() {
  [ "$GITLEAKS_BIN_DIR_LEGACY" != 3 ] \
    || die "setup: no gitleaks install directory: HOME is unset and AGENT_GUARD_BIN_DIR no longer selects one; set AGENT_GUARD_GITLEAKS_BIN_DIR"
  [ "$GITLEAKS_BIN_DIR_LEGACY" = 2 ] && [ "$SETUP_INSTALL_DIR_NOTICED" = 0 ] || return 0
  SETUP_INSTALL_DIR_NOTICED=1
  gitleaks_bin_dir_notice install >&2
}

# $3, when set, installs into a staging directory and prints nothing about
# the install directory.
setup_install_gitleaks() {
  setup_require_install_dir
  version=$1
  checksum=$2
  if [ -z "$checksum" ]; then
    die "setup: --gitleaks-checksum is required when using --install. Get the published value from https://github.com/gitleaks/gitleaks/releases/download/v${version}/gitleaks_${version}_checksums.txt"
  fi

  os=$(uname -s | tr '[:upper:]' '[:lower:]')
  arch=$(uname -m)
  case "$arch" in
    x86_64|amd64) arch=x64 ;;
    arm64|aarch64) arch=arm64 ;;
    *) die "setup: unsupported architecture: $arch" ;;
  esac
  case "$os" in
    darwin|linux) ;;
    *) die "setup: unsupported os: $os" ;;
  esac

  need_cmd curl
  need_cmd shasum
  need_cmd tar

  archive="gitleaks_${version}_${os}_${arch}.tar.gz"
  url="https://github.com/gitleaks/gitleaks/releases/download/v${version}/${archive}"

  tmp=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-setup.XXXXXX") || die "setup: failed to create temp dir"
  AG_EXIT_TMP_DIR=$tmp

  info "$PROGRAM: downloading $archive"
  curl -fsSL "$url" -o "$tmp/$archive" || die "setup: download failed: $url"

  info "$PROGRAM: verifying sha256"
  printf '%s  %s\n' "$checksum" "$tmp/$archive" | shasum -a 256 -c - >&2 \
    || die "setup: checksum verification failed for $archive"

  info "$PROGRAM: extracting"
  tar -xzf "$tmp/$archive" -C "$tmp" || die "setup: extraction failed"

  # chmod follows a symbolic link: never give a link's target the x bit.
  [ -f "$tmp/gitleaks" ] && [ ! -L "$tmp/gitleaks" ] || die "setup: the downloaded gitleaks is not a regular file"
  mkdir -p "$SETUP_INSTALL_DIR" || die "setup: cannot create install dir: $SETUP_INSTALL_DIR"
  mv "$tmp/gitleaks" "$SETUP_INSTALL_DIR/gitleaks" || die "setup: failed to install gitleaks binary"
  chmod +x "$SETUP_INSTALL_DIR/gitleaks"

  [ -z "${3:-}" ] || return 0
  info "$PROGRAM: installed gitleaks v${version} at $SETUP_INSTALL_DIR/gitleaks"
  # Hooks and scans select the private gitleaks before PATH, so no rc line is
  # needed; the resolver file setup-shell writes adds the directory to PATH.
  case ":$PATH:" in
    *":$SETUP_INSTALL_DIR:"*) ;;
    *) info "$PROGRAM: agent-guard uses this gitleaks without PATH; the shell integration (setup-shell) adds $SETUP_INSTALL_DIR to PATH in new shells" ;;
  esac
}

# Install the released warm gitleaks helper for this platform (#569). Both
# binaries must match the checksums this CLI pins in
# config/gitleaks-helper.sha256 before anything is installed, so a release
# asset that was replaced is refused. They go beside the private gitleaks,
# where gitleaks_helper_installed finds them. Any failure leaves an earlier
# installed helper as it was.
setup_install_gitleaks_helper() {
  setup_require_install_dir
  gitleaks_helper_target \
    || die "setup: no warm gitleaks helper is released for this platform ($(uname -s) $(uname -m))"
  need_cmd curl
  need_cmd shasum
  need_cmd tar
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/agent-guard-setup.XXXXXX") || die "setup: failed to create temp dir"
  AG_EXIT_TMP_DIR=$tmp
  # The two pinned sums as a shasum list, helper first: the order
  # gitleaks_helper_installed reads back.
  awk -v target="$helper_target" '
    NF == 2 && length($1) == 64 && $1 !~ /[^0-9a-f]/ {
      if ($2 == target "/agent-guard-gitleaks-helper") helper = $1
      if ($2 == target "/agent-guard-scan") client = $1
    }
    END {
      if (helper == "" || client == "") exit 1
      print helper "  agent-guard-gitleaks-helper"
      print client "  agent-guard-scan"
    }' "$ROOT_DIR/config/gitleaks-helper.sha256" >"$tmp/SHA256SUMS" 2>/dev/null \
    || die "setup: this Agent Guard version pins no warm gitleaks helper for $helper_target"
  helper_asset=agent-guard-gitleaks-helper-$helper_target.tar.gz
  helper_url=$AG_REPO_URL/releases/download/v$VERSION/$helper_asset
  info "$PROGRAM: downloading $helper_asset"
  curl -fsSL "$helper_url" -o "$tmp/$helper_asset" || die "setup: download failed: $helper_url"
  # Only the two named members leave the archive, and each must be a regular
  # file: a link could stand in for a file the sums were never taken from.
  mkdir "$tmp/helper" || die "setup: failed to create temp dir"
  tar -xzf "$tmp/$helper_asset" -C "$tmp/helper" agent-guard-gitleaks-helper agent-guard-scan \
    || die "setup: extraction failed for $helper_asset"
  for helper_file in agent-guard-gitleaks-helper agent-guard-scan; do
    [ -f "$tmp/helper/$helper_file" ] && [ ! -L "$tmp/helper/$helper_file" ] \
      || die "setup: $helper_asset holds no regular file $helper_file"
  done
  info "$PROGRAM: verifying sha256 against the checksums built into this version"
  (CDPATH='' cd -- "$tmp/helper" && shasum -a 256 -c ../SHA256SUMS >&2) \
    || die "setup: checksum verification failed for $helper_asset; nothing was installed"
  helper_dir=$SETUP_INSTALL_DIR/gitleaks-helper
  [ ! -L "$helper_dir" ] || die "setup: $helper_dir is a symlink; remove it and run this again"
  mkdir -p "$SETUP_INSTALL_DIR" || die "setup: cannot create install dir: $SETUP_INSTALL_DIR"
  # mktemp -d makes the directory private (0700). Stage beside the final
  # place so the renames stay on one filesystem.
  helper_stage=$(mktemp -d "$SETUP_INSTALL_DIR/.gitleaks-helper.XXXXXX") \
    || die "setup: cannot stage the helper in $SETUP_INSTALL_DIR"
  if ! { chmod 755 "$tmp/helper/agent-guard-gitleaks-helper" "$tmp/helper/agent-guard-scan" \
      && mv "$tmp/helper/agent-guard-gitleaks-helper" "$tmp/helper/agent-guard-scan" "$helper_stage/" \
      && cp "$tmp/SHA256SUMS" "$helper_stage/SHA256SUMS"; }; then
    rm -rf "$helper_stage"
    die "setup: failed to stage the helper"
  fi
  # A hook that runs between the two renames finds no helper and runs
  # gitleaks itself; a helper process started from the replaced binary serves
  # no new request (its key names the old file) and ends when idle.
  rm -rf "$helper_dir.previous"
  if [ -e "$helper_dir" ] && ! mv "$helper_dir" "$helper_dir.previous"; then
    rm -rf "$helper_stage"
    die "setup: cannot replace $helper_dir"
  fi
  if ! mv "$helper_stage" "$helper_dir"; then
    [ ! -e "$helper_dir.previous" ] || mv "$helper_dir.previous" "$helper_dir"
    rm -rf "$helper_stage"
    die "setup: cannot install the helper at $helper_dir"
  fi
  rm -rf "$helper_dir.previous" "$tmp"
  AG_EXIT_TMP_DIR=
  unset AG_GITLEAKS_HELPER_INSTALLED
  info "$PROGRAM: installed the warm gitleaks helper at $helper_dir"
  info "$PROGRAM: scans use it from now on; AGENT_GUARD_GITLEAKS_HELPER=off turns it off"
}

# Whether setup --install (version $1, checksum $2) installs the official
# gitleaks in the private directory although a gitleaks runs: only when the
# one selected comes from PATH and the helper would not answer it, the helper
# is wanted and released here, and the user gave the checksum for the version
# the helper links, and the helper could run here (logging on, a pin for this
# platform and a hash tool to check the download against it, a usable state
# directory, no installed helper that cannot run, and no helper path the
# helper installer refuses). It never runs through doctor, and never replaces a gitleaks
# already in the private directory: that is selected before PATH, so the new
# one is used from the next scan, and removing it goes back.
setup_replaces_path_gitleaks() {
  [ "$SETUP_VIA_DOCTOR" = 0 ] && [ -n "$2" ] && [ "$1" = "$GITLEAKS_DEFAULT_VERSION" ] \
    && [ -z "${AGENT_GUARD_GITLEAKS_BIN:-}" ] && [ -z "${AGENT_GUARD_GITLEAKS_HELPER:-}" ] \
    && ! gitleaks_helper_log_blocks && gitleaks_official_pin && gitleaks_clean_cache_hasher \
    && gitleaks_helper_state_usable \
    && if gitleaks_helper_installed; then ! gitleaks_helper_unrunnable; else [ -z "$AG_GITLEAKS_HELPER_FOREIGN" ]; fi \
    && [ ! -L "$GITLEAKS_PRIVATE_BIN_DIR/gitleaks-helper" ] \
    && { [ ! -e "$GITLEAKS_PRIVATE_BIN_DIR/gitleaks-helper" ] || [ -d "$GITLEAKS_PRIVATE_BIN_DIR/gitleaks-helper" ]; } \
    && [ ! -e "$GITLEAKS_PRIVATE_BIN_DIR/gitleaks" ] && [ ! -L "$GITLEAKS_PRIVATE_BIN_DIR/gitleaks" ] \
    && gitleaks_helper_blocker "${gl:-}" && [ -n "$helper_blocker" ]
}

# Install the official gitleaks $1 (checksum $2) beside a working PATH build
# (setup_replaces_path_gitleaks). It is downloaded into a staging directory
# inside the private one, and moved to the private gitleaks only once it runs
# and is the official build (its bytes are checked before it first runs), so
# no hook ever selects one that is not. In a
# subshell: its fatal errors and signals end only this step, and its own
# temporary and staging directories go with it.
setup_install_official_gitleaks() (
  AG_EXIT_TMP_DIR=
  ag_iog_stage=
  trap 'clear_gitleaks_probe_processes; [ -z "$AG_EXIT_TMP_DIR" ] || rm -rf "$AG_EXIT_TMP_DIR"; [ -z "$ag_iog_stage" ] || rm -rf "$ag_iog_stage"' 0
  trap 'exit 130' INT
  trap 'exit 143' TERM
  trap 'exit 129' HUP
  setup_require_install_dir
  mkdir -p "$GITLEAKS_PRIVATE_BIN_DIR" || die "setup: cannot create install dir: $GITLEAKS_PRIVATE_BIN_DIR"
  ag_iog_stage=$(mktemp -d "$GITLEAKS_PRIVATE_BIN_DIR/.gitleaks.XXXXXX") \
    || die "setup: cannot stage gitleaks in $GITLEAKS_PRIVATE_BIN_DIR"
  SETUP_INSTALL_DIR=$ag_iog_stage
  setup_install_gitleaks "$1" "$2" staged
  if [ ! -f "$ag_iog_stage/gitleaks" ] || [ -L "$ag_iog_stage/gitleaks" ]; then
    info "$PROGRAM: the downloaded gitleaks is not a regular file"
    exit 1
  fi
  if ! gitleaks_official_bytes "$ag_iog_stage/gitleaks"; then
    info "$PROGRAM: the downloaded gitleaks is not the official gitleaks $GITLEAKS_DEFAULT_VERSION release build"
    exit 1
  fi
  if ! probe_gitleaks "$ag_iog_stage/gitleaks"; then
    info "$PROGRAM: the downloaded gitleaks does not run"
    exit 1
  fi
  if ! gitleaks_helper_blocker "$ag_iog_stage/gitleaks" || [ -n "$helper_blocker" ]; then
    info "$PROGRAM: the downloaded gitleaks is not the official gitleaks $GITLEAKS_DEFAULT_VERSION release build"
    exit 1
  fi
  # A hard link never replaces a name another install created meanwhile.
  # Linked into the directory under its own name, so an entry of any kind at
  # that name, a directory included, makes it fail.
  ln "$ag_iog_stage/gitleaks" "$GITLEAKS_PRIVATE_BIN_DIR" 2>/dev/null \
    || die "setup: failed to install gitleaks at $GITLEAKS_PRIVATE_BIN_DIR/gitleaks (it exists, or the link failed)"
  info "$PROGRAM: installed gitleaks v$1 at $GITLEAKS_PRIVATE_BIN_DIR/gitleaks"
)

# `setup --install` installs the helper as well, when the gitleaks scans run
# is the official build the helper answers, from the private directory or
# PATH. The helper answers for no other scanner, so any other, or one this
# cannot check, gets one line saying why nothing was downloaded. It is skipped without a word where the status
# line has already said it: turned off or replaced by the user's own client
# (AGENT_GUARD_GITLEAKS_HELPER set), no helper released for this platform, or
# this version's helper already installed; a reason the status line printed
# is not repeated. The helper is optional: a failed
# download or checksum is a warning and never fails the gitleaks install.
# Call it after setup_gitleaks_status_line found a ready scanner; it reads
# that probe's version and runs no probe of its own.
setup_install_gitleaks_helper_with_gitleaks() {
  [ -z "${AGENT_GUARD_GITLEAKS_HELPER:-}" ] || return 0
  gitleaks_helper_target || return 0
  ! gitleaks_helper_installed || return 0
  [ -z "$AG_GITLEAKS_HELPER_FOREIGN" ] || return 0
  cli_ref_init
  if [ -n "${AGENT_GUARD_GITLEAKS_BIN:-}" ]; then
    helper_reason=$HELPER_GITLEAKS_BIN_REASON
  elif gitleaks_helper_log_blocks; then
    helper_reason=$helper_log_why
  elif ! gitleaks_helper_state_usable; then
    helper_reason=$helper_state_why
  elif gitleaks_helper_blocker "${gl:-}"; then
    helper_reason=$helper_blocker
  else
    helper_reason="could not tell whether the selected gitleaks ${gl:-} is the official gitleaks $GITLEAKS_DEFAULT_VERSION release build that the helper answers; to install the helper anyway: $AG_CLI_REF setup --install-gitleaks-helper"
  fi
  if [ -n "$helper_reason" ]; then
    [ "$helper_reason" = "${helper_status_said:-}" ] \
      || info "$PROGRAM: gitleaks helper  not installed  ($helper_reason)"
    return 0
  fi
  # In a subshell, so that the installer's fatal errors end only this step.
  # A subshell starts with this shell's traps reset: it removes its own
  # temporary directory, also when a signal ends it (without the two signal
  # traps dash would die there and skip the EXIT trap), and leaves this
  # shell's directory alone.
  if (
    AG_EXIT_TMP_DIR=
    trap '[ -z "$AG_EXIT_TMP_DIR" ] || rm -rf "$AG_EXIT_TMP_DIR"' 0
    trap 'exit 130' INT
    trap 'exit 143' TERM
    setup_install_gitleaks_helper
  ); then
    unset AG_GITLEAKS_HELPER_INSTALLED
  else
    info "$PROGRAM: warning: the warm gitleaks helper was not installed; scans run gitleaks directly, as without it. To try again: $AG_CLI_REF setup --install-gitleaks-helper"
  fi
  return 0
}

HELPER_GITLEAKS_BIN_REASON='AGENT_GUARD_GITLEAKS_BIN selects the scanner, which the helper never serves; unset it to use the helper'

# Succeeds when the installed helper (gitleaks_helper_installed) cannot run,
# with why and what to do in helper_parts_why: a file is not executable (hooks
# run only an executable client, gitleaks_helper_selected, and the client
# starts the helper beside it).
gitleaks_helper_unrunnable() {
  helper_parts_why=
  for ag_ghu_part in "$GITLEAKS_PRIVATE_BIN_DIR/gitleaks-helper/agent-guard-scan" \
    "$GITLEAKS_PRIVATE_BIN_DIR/gitleaks-helper/agent-guard-gitleaks-helper"; do
    [ ! -f "$ag_ghu_part" ] || [ ! -x "$ag_ghu_part" ] || continue
    cli_ref_init
    case "$ag_ghu_part" in
      */agent-guard-scan) helper_parts_why="its client $ag_ghu_part" ;;
      *) helper_parts_why="its helper $ag_ghu_part" ;;
    esac
    helper_parts_why="$helper_parts_why is not executable; reinstall it: $AG_CLI_REF setup --install-gitleaks-helper"
    return 0
  done
  return 1
}

# Why AGENT_GUARD_LOG_MODE keeps the helper from answering, in helper_log_why;
# fails, leaving it empty, when the mode is on.
gitleaks_helper_log_blocks() {
  case "${AGENT_GUARD_LOG_MODE:-on}" in
    on) helper_log_why= ; return 1 ;;
    off) helper_log_why='AGENT_GUARD_LOG_MODE=off leaves it no state directory for its socket; unset it to use the helper' ;;
    *) helper_log_why='AGENT_GUARD_LOG_MODE is neither on nor off, so hooks keep no state directory for its socket; unset it to use the helper' ;;
  esac
}

# One line on the warm gitleaks helper, from files, variables and the bytes of
# the gitleaks setup selected. It never runs the client: a status line must
# not start a resident process, and a client that fails or hangs must not
# stall setup or doctor. It says why an installed helper will not answer, and
# what to do, for the causes it can see (gitleaks_helper_blocker, the socket
# path, the variables); the client still decides per scan and runs the real
# gitleaks otherwise. The helper is optional, so this never fails setup.
setup_gitleaks_helper_status_line() {
  helper_client=
  helper_status_said=
  case "${AGENT_GUARD_GITLEAKS_HELPER:-}" in
    /*)
      if [ -f "$AGENT_GUARD_GITLEAKS_HELPER" ] && [ -x "$AGENT_GUARD_GITLEAKS_HELPER" ]; then
        helper_client=$AGENT_GUARD_GITLEAKS_HELPER
      else
        info "$PROGRAM: gitleaks helper  missing  (AGENT_GUARD_GITLEAKS_HELPER is not an executable file: $AGENT_GUARD_GITLEAKS_HELPER)"
        return 0
      fi
      ;;
    '')
      if gitleaks_helper_installed; then
        helper_client=$AG_GITLEAKS_HELPER_CLIENT
        if gitleaks_helper_unrunnable; then
          info "$PROGRAM: gitleaks helper  not used  ($helper_parts_why)"
          return 0
        fi
      else
        cli_ref_init
        if [ -n "$AG_GITLEAKS_HELPER_FOREIGN" ]; then
          info "$PROGRAM: gitleaks helper  not used  (installed for another platform, $AG_GITLEAKS_HELPER_FOREIGN; scans here run gitleaks directly)"
        elif [ -e "$GITLEAKS_PRIVATE_BIN_DIR/gitleaks-helper" ] && ! gitleaks_helper_target; then
          info "$PROGRAM: gitleaks helper  not used  (no warm gitleaks helper is released for this platform, so scans run gitleaks directly)"
        elif [ -e "$GITLEAKS_PRIVATE_BIN_DIR/gitleaks-helper" ]; then
          info "$PROGRAM: gitleaks helper  not used  (installed for another Agent Guard version or platform; run: $AG_CLI_REF setup --install-gitleaks-helper)"
        elif [ -n "${AGENT_GUARD_GITLEAKS_BIN:-}" ]; then
          helper_status_said=$HELPER_GITLEAKS_BIN_REASON
          info "$PROGRAM: gitleaks helper  not installed  ($HELPER_GITLEAKS_BIN_REASON)"
        elif gitleaks_helper_log_blocks; then
          helper_status_said=$helper_log_why
          info "$PROGRAM: gitleaks helper  not installed  (it would not answer: $helper_log_why)"
        elif ! gitleaks_helper_state_usable; then
          helper_status_said=$helper_state_why
          info "$PROGRAM: gitleaks helper  not installed  (it would not answer: $helper_state_why)"
        elif gitleaks_helper_blocker "${gl:-}" && [ -n "$helper_blocker" ]; then
          helper_status_said=$helper_blocker
          info "$PROGRAM: gitleaks helper  not installed  (it would not answer: $helper_blocker)"
        else
          info "$PROGRAM: gitleaks helper  not installed  (optional; keeps gitleaks loaded between scans: $AG_CLI_REF setup --install-gitleaks-helper)"
        fi
        return 0
      fi
      ;;
    *)
      info "$PROGRAM: gitleaks helper  off  (AGENT_GUARD_GITLEAKS_HELPER is not an absolute path)"
      return 0
      ;;
  esac
  if [ -n "${AGENT_GUARD_GITLEAKS_BIN:-}" ]; then
    info "$PROGRAM: gitleaks helper  not used  ($HELPER_GITLEAKS_BIN_REASON)"
    return 0
  fi
  if gitleaks_helper_log_blocks; then
    info "$PROGRAM: gitleaks helper  not used  ($helper_log_why)"
    return 0
  fi
  if ! gitleaks_helper_state_usable; then
    info "$PROGRAM: gitleaks helper  not used  ($helper_state_why)"
    return 0
  fi
  if [ -n "${AGENT_GUARD_GITLEAKS_HELPER:-}" ]; then
    info "$PROGRAM: gitleaks helper  selected  (AGENT_GUARD_GITLEAKS_HELPER: $helper_client)"
  elif ! gitleaks_helper_blocker "${gl:-}"; then
    info "$PROGRAM: gitleaks helper  installed  ($helper_client; it answers when the selected gitleaks is the official gitleaks $GITLEAKS_DEFAULT_VERSION release build, and gitleaks runs itself otherwise)"
  elif [ -n "$helper_blocker" ]; then
    info "$PROGRAM: gitleaks helper  not used  ($helper_blocker)"
  else
    info "$PROGRAM: gitleaks helper  installed  (it can serve the selected gitleaks $gl, the official gitleaks $GITLEAKS_DEFAULT_VERSION release build; a scan it cannot serve, such as one with a .gitleaksignore, runs gitleaks itself)"
  fi
  return 0
}

# Install arguments reach setup through doctor only during their deprecation.
# Warned once, as setup's parser reads the first one, so an argument it never
# reads (after --help or an unknown one) is not; the warning names no value.
SETUP_VIA_DOCTOR=0
SETUP_HELP_SHOWN=0
setup_doctor_install_arg() {
  [ "$SETUP_VIA_DOCTOR" = 1 ] || return 0
  SETUP_VIA_DOCTOR=2
  cli_ref_init
  info "$PROGRAM: install arguments to doctor are deprecated: doctor still passes them to setup now, but a later release refuses them in doctor. To install, run $AG_CLI_REF setup with --install or --install-gitleaks-helper."
}

do_setup() {
  install=0
  helper_install=0
  version=$GITLEAKS_DEFAULT_VERSION
  checksum=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --install) install=1; setup_doctor_install_arg ;;
      --gitleaks-version)
        setup_doctor_install_arg
        shift
        [ $# -gt 0 ] || die "setup: --gitleaks-version requires a value"
        version=$1
        ;;
      --gitleaks-version=*) setup_doctor_install_arg; version=${1#--gitleaks-version=} ;;
      --gitleaks-checksum)
        setup_doctor_install_arg
        shift
        [ $# -gt 0 ] || die "setup: --gitleaks-checksum requires a value"
        checksum=$1
        ;;
      --gitleaks-checksum=*) setup_doctor_install_arg; checksum=${1#--gitleaks-checksum=} ;;
      --install-gitleaks-helper) helper_install=1; setup_doctor_install_arg ;;
      -h|--help)
        cat >&2 <<'EOF'
Usage:
  agent-guard setup
  agent-guard setup --install --gitleaks-checksum SHA [--gitleaks-version X.Y.Z]
  agent-guard setup --install-gitleaks-helper

Default behavior is opt-in: setup only reports the dependency status.
Pass --install to download gitleaks. The checksum is required and must
match the published value at:
  https://github.com/gitleaks/gitleaks/releases/download/vX.Y.Z/gitleaks_X.Y.Z_checksums.txt

--install also installs the warm gitleaks helper, which keeps gitleaks
loaded between scans, when the gitleaks in use is the one --install puts in
the private directory. A helper that cannot be downloaded or does not match
is a warning only. AGENT_GUARD_GITLEAKS_HELPER=off skips it.

--install writes no shell rc line for gitleaks. Where ~/.zshrc or ~/.bashrc
already has the agent-guard block, --install reruns setup-shell for it when
the block or the file it sources is an older form, or the gitleaks PATH
lines earlier releases advised are there (a backup of the rc is kept and
named).

Pass --install-gitleaks-helper to download this version's warm gitleaks
helper for this platform from the Agent Guard release. It is installed only
when it matches the checksums built into this CLI, and scans then use it
without further setup. AGENT_GUARD_GITLEAKS_HELPER=off turns it off.
EOF
        SETUP_HELP_SHOWN=1
        return 0
        ;;
      *) die "setup: unknown argument: $1" ;;
    esac
    shift
  done

  gitleaks_bin_dir_notice >&2 || :
  jq_ok=1; awk_ok=1; git_ok=1; gitleaks_ok=1
  setup_status_line jq       || jq_ok=0
  [ "$jq_ok" -eq 0 ] || setup_jq_lookbehind_status_line
  setup_status_line awk      || awk_ok=0
  setup_status_line git      || git_ok=0
  setup_gitleaks_status_line || gitleaks_ok=0
  # setup and doctor can establish only local dependencies.
  # A host must still dispatch one of its hook commands before runtime
  # protection can be observed; never imply that this CLI has inspected that
  # boundary or authenticated a host decision.
  info "$PROGRAM: host hook protection: unverified (dependency checks do not observe tool dispatch)"
  [ "$helper_install" -eq 0 ] || setup_install_gitleaks_helper
  setup_gitleaks_helper_status_line

  if [ "$install" -eq 1 ]; then
    gitleaks_runtime_ok=1
    if [ "$gitleaks_ok" -eq 1 ] && setup_replaces_path_gitleaks "$version" "$checksum"; then
      setup_path_gitleaks=$gl
      if setup_install_official_gitleaks "$version" "$checksum"; then
        GITLEAKS_READY_BIN=
        if setup_gitleaks_status_line; then
          setup_back_new=$gl setup_back_old=$setup_path_gitleaks
          case "$setup_back_new" in *[!A-Za-z0-9_./:@%+,-]*) setup_back_new=$(sh_squote "$setup_back_new") ;; esac
          case "$setup_back_old" in *[!A-Za-z0-9_./:@%+,-]*) setup_back_old=$(sh_squote "$setup_back_old") ;; esac
          info "$PROGRAM: hook scans now use the official gitleaks $GITLEAKS_DEFAULT_VERSION in $gl instead of $setup_path_gitleaks; to go back, remove $setup_back_new or set AGENT_GUARD_GITLEAKS_BIN=$setup_back_old"
        else
          gitleaks_runtime_ok=0
          setup_suggest_gitleaks_runtime_repair || :
        fi
      else
        GITLEAKS_READY_BIN=
        if setup_gitleaks_status_line && [ "$gl" != "$setup_path_gitleaks" ]; then
          info "$PROGRAM: the official gitleaks was not installed; hook scans use $gl"
        elif [ "${gl:-}" = "$setup_path_gitleaks" ]; then
          info "$PROGRAM: the official gitleaks was not installed; hook scans keep using $setup_path_gitleaks"
        fi
        gitleaks_runtime_ok=0
      fi
    elif [ "$gitleaks_ok" -eq 1 ]; then
      info "$PROGRAM: gitleaks already available; skipping --install"
    elif setup_suggest_gitleaks_runtime_repair; then
      gitleaks_runtime_ok=0
    elif ! select_gitleaks_probe_launcher; then
      GITLEAKS_PROBE_DETAIL=launcher-unavailable
      setup_suggest_gitleaks_runtime_repair
      gitleaks_runtime_ok=0
    else
      setup_install_gitleaks "$version" "$checksum"
      GITLEAKS_READY_BIN=
      if ! setup_gitleaks_status_line; then
        gitleaks_runtime_ok=0
        setup_suggest_gitleaks_runtime_repair || :
      fi
    fi
    [ "$gitleaks_runtime_ok" -eq 0 ] || setup_install_gitleaks_helper_with_gitleaks
    setup_rc_ok=1
    setup_shell_migrate || setup_rc_ok=0
    if [ "$jq_ok" -eq 0 ]; then
      info "$PROGRAM: jq is not auto-installed; use your system package manager:"
      setup_suggest_pkg_install jq https://stedolan.github.io/jq/download/
    fi
    if [ "$awk_ok" -eq 0 ]; then
      info "$PROGRAM: awk is not auto-installed; use your system package manager:"
      setup_suggest_pkg_install gawk https://www.gnu.org/software/gawk/
    fi
    if [ "$git_ok" -eq 0 ]; then
      info "$PROGRAM: git is not auto-installed; use your system package manager:"
      setup_suggest_pkg_install git https://git-scm.com/downloads
    fi
    [ "$jq_ok" -eq 1 ] && [ "$awk_ok" -eq 1 ] && [ "$git_ok" -eq 1 ] \
      && [ "$gitleaks_runtime_ok" -eq 1 ] && [ "$setup_rc_ok" -eq 1 ]
    return $?
  fi

  if [ "$jq_ok" -eq 0 ] || [ "$awk_ok" -eq 0 ] || [ "$git_ok" -eq 0 ] \
      || [ "$gitleaks_ok" -eq 0 ]; then
    info ""
    if [ "$jq_ok" -eq 0 ]; then
      info "$PROGRAM: install jq with your package manager:"
      setup_suggest_pkg_install jq https://stedolan.github.io/jq/download/
    fi
    if [ "$awk_ok" -eq 0 ]; then
      info "$PROGRAM: install awk with your package manager:"
      setup_suggest_pkg_install gawk https://www.gnu.org/software/gawk/
    fi
    if [ "$git_ok" -eq 0 ]; then
      info "$PROGRAM: install git with your package manager:"
      setup_suggest_pkg_install git https://git-scm.com/downloads
    fi
    if [ "$gitleaks_ok" -eq 0 ]; then
      if ! setup_suggest_gitleaks_runtime_repair; then
        cli_ref_init
        info "$PROGRAM: install gitleaks (rerun with --install to opt in):"
        info "  $AG_CLI_REF setup --install \\"
        info "    --gitleaks-version $GITLEAKS_DEFAULT_VERSION \\"
        info "    --gitleaks-checksum <sha256-from-published-checksums.txt>"
        info ""
        info "$PROGRAM: get the checksum from"
        info "  https://github.com/gitleaks/gitleaks/releases/download/v$GITLEAKS_DEFAULT_VERSION/gitleaks_${GITLEAKS_DEFAULT_VERSION}_checksums.txt"
      fi
    fi
    return 1
  fi

  info "$PROGRAM: setup ok (dependencies only)"
  return 0
}

# Write (or replace in place) the managed block in ONE rc file. Split out of
# do_setup_shell so a fish login shell can install into both POSIX rc files.
setup_shell_write_rc() {  # $1 = rc path, $2 = the line to manage
  rc=$1 line=$2
  begin=$SHELL_INIT_BLOCK_BEGIN
  end=$SHELL_INIT_BLOCK_END

  # If the rc is a symlink (e.g. into a dotfiles repo), edit the file it points
  # at rather than replacing the link with a regular file. Walk the chain by hand
  # (BSD readlink lacks -f), matching script_path() above.
  rc_real=$rc hops=0
  while [ -L "$rc_real" ]; do
    hops=$((hops + 1)); [ "$hops" -le 40 ] || die "setup-shell: too many symlink hops resolving $rc"
    t=$(readlink -- "$rc_real")
    case "$t" in /*) rc_real=$t ;; *) rc_real=$(dirname -- "$rc_real")/$t ;; esac
  done
  rc_dir=$(dirname -- "$rc_real")
  [ -d "$rc_dir" ] || die "setup-shell: directory does not exist: $rc_dir"

  # Build the new content in a temp file in the SAME directory as the target, so
  # the final `mv` is an atomic same-filesystem rename: the rc is never left
  # half-written, even if this process is killed mid-run.
  tmp=$(mktemp "$rc_dir/.agent-guard-rc.XXXXXX" 2>/dev/null) \
    || die "setup-shell: failed to create temp file in $rc_dir"
  rc_block="$begin
$line
$end"
  rc_backup=
  if [ -f "$rc_real" ]; then
    # Seed perms/owner from the existing rc (a plain `>` below keeps the inode's
    # mode while rewriting content); a brand-new rc keeps mktemp's private 0600.
    cp -p "$rc_real" "$tmp" 2>/dev/null || :
    # Replace the first managed block where it stands (so rc lines after it keep
    # their order), drop any later copies, and append when there is none. REFUSE
    # on a begin marker with no matching end (`exit skip`): silently dropping
    # everything after an unbalanced marker would eat unrelated rc content. The
    # block travels through ENVIRON because `awk -v` rewrites backslashes.
    # Outside a block, the exact gitleaks note + PATH pair is dropped; a note
    # not followed by that line is printed unchanged.
    if ! AGENT_GUARD_RC_BLOCK=$rc_block AGENT_GUARD_RC_NOTE=$SHELL_INIT_GITLEAKS_NOTE \
        AGENT_GUARD_RC_PATH=$(shell_init_gitleaks_path_line) awk -v b="$begin" -v e="$end" '
      held { held=0; if ($0 == ENVIRON["AGENT_GUARD_RC_PATH"] && $0 != "") next; print ENVIRON["AGENT_GUARD_RC_NOTE"] }
      $0==b { skip=1; if (!done) { print ENVIRON["AGENT_GUARD_RC_BLOCK"]; done=1 } }
      skip==0 && $0 == ENVIRON["AGENT_GUARD_RC_NOTE"] { held=1; next }
      skip==0 { print }
      $0==e { skip=0 }
      END { if (held) print ENVIRON["AGENT_GUARD_RC_NOTE"]; if (skip) exit 1; if (!done) print ENVIRON["AGENT_GUARD_RC_BLOCK"] }
    ' "$rc_real" >"$tmp"; then
      rm -f "$tmp"
      die "setup-shell: $rc_real has '$begin' with no matching '$end'; refusing to overwrite. Fix or remove that block, then re-run."
    fi
    if cmp -s "$tmp" "$rc_real"; then
      rm -f "$tmp"
      info "$PROGRAM: shell integration in $rc_real is already current"
      return 0
    fi
    # Undo is restoring this copy. mktemp never reuses a name; cp -p then gives
    # it the rc's mode.
    rc_backup=$(mktemp "$rc_real.agent-guard-backup-$(date +%Y%m%d%H%M%S).XXXXXX" 2>/dev/null) \
      && cp -p "$rc_real" "$rc_backup" \
      || { rm -f "$tmp" ${rc_backup:+"$rc_backup"}; die "setup-shell: failed to back up $rc_real; nothing was changed"; }
  else
    printf '%s\n' "$rc_block" >"$tmp"
  fi
  mv "$tmp" "$rc_real" || { rm -f "$tmp"; die "setup-shell: failed to write $rc_real"; }

  info "$PROGRAM: shell integration written to $rc_real"
  [ -z "$rc_backup" ] \
    || info "$PROGRAM: the previous $rc_real is saved as $rc_backup; to undo, restore that file or delete the agent-guard block"
}

setup_shell_write_bootstrap() {  # $1 = bootstrap path, $2 = file content
  bootstrap_dir=${1%/*}
  # `mv` onto a directory (or a link to one) would move the file inside it.
  [ ! -d "$1" ] || die "setup-shell: $1 is a directory; remove it, then re-run."
  (umask 077; mkdir -p -- "$bootstrap_dir") 2>/dev/null \
    || die "setup-shell: failed to create $bootstrap_dir"
  bootstrap_tmp=$(mktemp "$bootstrap_dir/.shell-init.XXXXXX" 2>/dev/null) \
    || die "setup-shell: failed to create temp file in $bootstrap_dir"
  printf '%s\n' "$2" >"$bootstrap_tmp" \
    && mv "$bootstrap_tmp" "$1" \
    || { rm -f "$bootstrap_tmp"; die "setup-shell: failed to write $1"; }
  info "$PROGRAM: shell resolver written to $1"
}

# The setup skill itself runs through an agent Bash tool, where $SHELL can name
# the bash/zsh snapshot instead of the user's account login shell. Query the
# account database as a second signal: getent covers NSS-backed Linux systems,
# while dscl covers macOS. This lookup is best-effort and never makes setup fail.
setup_shell_account_shell() (
  set -f
  account_user=$(id -un 2>/dev/null) || account_user=
  [ -n "$account_user" ] || return 1

  account_shell=
  if command -v getent >/dev/null 2>&1; then
    account_record=$(getent passwd "$account_user" 2>/dev/null) || account_record=
    if [ -n "$account_record" ]; then
      account_old_ifs=$IFS
      IFS=:
      # getent was queried for exactly one account. Field 7 is its login shell.
      # shellcheck disable=SC2086
      set -- $account_record
      IFS=$account_old_ifs
      [ "$#" -ge 7 ] && account_shell=$7
    fi
  fi

  if [ -z "$account_shell" ] && command -v dscl >/dev/null 2>&1; then
    account_record=$(dscl . -read "/Users/$account_user" UserShell 2>/dev/null) \
      || account_record=
    case "$account_record" in
      UserShell:*) account_shell=${account_record#UserShell:}
        account_shell=${account_shell#"${account_shell%%[![:space:]]*}"} ;;
    esac
  fi

  case "$account_shell" in
    /*) printf '%s\n' "$account_shell" ;;
    *) return 1 ;;
  esac
)

# Prints the command-wrapping choice an earlier setup-shell recorded, for the
# rc files given ($@: the files a bare setup-shell would write). The managed
# block is the record: it sources shell-init-no-wrapping.sh (or, before v3.9,
# carries `shell-init --no-command-wrapping` inline) only for an opt-out. Prints
# `off` when every balanced block found is an opt-out, `on` when any block loads
# wrapping. With no block in those files (setup-shell ran with --rc, or the
# block was removed), an opt-out resolver file with no default one beside it
# still reads as `off`. Everything else is the default, `on`. Writes nothing.
setup_shell_recorded_wrapping() {
  srw_states=
  for srw_rc do
    [ -f "$srw_rc" ] && [ -r "$srw_rc" ] || continue
    srw_states="$srw_states $(awk -v b="$SHELL_INIT_BLOCK_BEGIN" -v e="$SHELL_INIT_BLOCK_END" '
      $0 == b { inb = 1; off = on = 0; next }
      $0 == e && inb { if (off) printf " off"; else if (on) printf " on"; inb = 0; next }
      inb && (index($0, "shell-init-no-wrapping.sh") || index($0, "shell-init --no-command-wrapping")) { off = 1; next }
      inb && index($0, "shell-init") { on = 1 }
    ' "$srw_rc" 2>/dev/null)"
  done
  case "$srw_states " in
    *" on "*) printf '%s\n' on; return 0 ;;
    *" off "*) printf '%s\n' off; return 0 ;;
  esac
  if [ -f "$HOME/.agent-guard/shell-init-no-wrapping.sh" ] \
     && [ ! -e "$HOME/.agent-guard/shell-init.sh" ]; then
    printf '%s\n' off
  else
    printf '%s\n' on
  fi
}

# `setup-shell` — write ~/.agent-guard/shell-init.sh (the validating resolver
# that evals `shell-init`) and a managed rc block that only sources it, so the
# wrappers load in every new shell (hence every Claude Code shell snapshot).
# This is the one manual step a plugin-only install needs: a plugin cannot edit
# your rc, so run this once (by absolute path if agent-guard is not yet on
# $PATH). Idempotent — re-running rewrites the file and replaces the managed
# block in place, including an older inline block.
do_setup_shell() {
  sh_target= rc= wrapping= want_help=0 print_wrapping=0
  # Parse every argument before acting on --help, matching shell-init: a
  # rejected option must fail even when --help precedes it, so no invocation
  # carrying a removed/unknown flag can exit 0.
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --bash) sh_target=bash ;;
      --zsh) sh_target=zsh ;;
      --rc) shift; rc=${1:-}; [ -n "$rc" ] || die "setup-shell: --rc requires a path" ;;
      --no-command-wrapping) wrapping=' --no-command-wrapping' ;;
      --print-command-wrapping) print_wrapping=1 ;;
      -h|--help) want_help=1 ;;
      *) cli_ref_init; die "setup-shell: unknown option: $1 (see: $AG_CLI_REF setup-shell --help)" ;;
    esac
    shift
  done
  if [ "$print_wrapping" -eq 1 ] && [ -n "$wrapping" ]; then
    die "setup-shell: --print-command-wrapping writes nothing and cannot be combined with --no-command-wrapping"
  fi
  if [ "$want_help" -eq 1 ]; then
    {
      printf '%s\n' "Usage: $PROGRAM setup-shell [--bash|--zsh|--rc FILE] [--no-command-wrapping]"
      printf '%s\n' "       $PROGRAM setup-shell [--bash|--zsh|--rc FILE] --print-command-wrapping"
      printf '%s\n' "Adds one line to your shell rc that sources ~/.agent-guard/shell-init.sh,"
      printf '%s\n' "and writes that file (idempotent; an older inline block is replaced)."
      printf '%s\n' "That file also puts the private gitleaks directory on PATH, so the two"
      printf '%s\n' "gitleaks PATH lines earlier releases advised are removed from the rc."
      printf '%s\n' "A changed rc is first copied to <rc>.agent-guard-backup-<time>.<random>."
      printf '%s\n' "Restart your shell and any sessions launched from it afterwards to apply."
      printf '%s\n' "If the process or account login shell is fish, setup writes both ~/.bashrc"
      printf '%s\n' "and ~/.zshrc: fish cannot eval the POSIX snippet, and agent shell snapshots"
      printf '%s\n' "run one of those two. Account lookup is best-effort (getent on Linux, dscl"
      printf '%s\n' "on macOS); if it fails, setup falls back to the process SHELL."
      printf '%s\n' "Command wrapping is enabled by default. Use --no-command-wrapping for"
      printf '%s\n' "a persistent opt-out, or AGENT_GUARD_COMMAND_WRAPPING=off at runtime."
      printf '%s\n' "--print-command-wrapping prints on or off: the choice recorded in the rc"
      printf '%s\n' "files this command would write. It writes nothing; update keeps that choice."
    } >&2
    return 0
  fi

  # Pick the rc file: explicit --rc wins, else derive from the chosen/detected
  # shell. Fish in either the process environment or account login record is the
  # one case with no single answer. The setup skill runs inside an agent Bash
  # tool, whose $SHELL may describe its bash/zsh snapshot rather than the account
  # login shell, so relying on that variable alone misses real fish users.
  # `shell-init` emits POSIX shell code that fish cannot eval, so there is no fish
  # rc to install into, and Claude Code builds its `!`/Bash snapshot from bash or
  # zsh without telling us which. Install into both so the wrapping loads either
  # way. Explicit --bash / --zsh / --rc always wins. If lookup fails, retain the
  # old process-SHELL behavior; an unknown process and account shell falls back
  # to zsh rather than widening the write set.
  if [ -z "$rc" ]; then
    if [ -z "$sh_target" ]; then
      process_shell=${SHELL:-}
      account_shell=$(setup_shell_account_shell) || account_shell=
      process_kind= account_kind=
      case "${process_shell##*/}" in
        bash) process_kind=bash ;;
        zsh) process_kind=zsh ;;
        fish) process_kind=fish ;;
      esac
      case "${account_shell##*/}" in
        bash) account_kind=bash ;;
        zsh) account_kind=zsh ;;
        fish) account_kind=fish ;;
      esac
      case "$process_kind:$account_kind" in
        fish:*|*:fish) sh_target=fish ;;
        bash:*|zsh:*) sh_target=$process_kind ;;
        *:bash|*:zsh) sh_target=$account_kind ;;
        *) sh_target=zsh ;;
      esac
    fi
    case "$sh_target" in bash) rc=$HOME/.bashrc ;; fish) rc= ;; *) rc=$HOME/.zshrc ;; esac
  fi

  # Read the record from exactly the rc files the write below would replace.
  if [ "$print_wrapping" -eq 1 ]; then
    [ -n "${HOME:-}" ] || die "setup-shell: HOME is not set"
    if [ "$sh_target" = fish ]; then
      setup_shell_recorded_wrapping "$HOME/.bashrc" "$HOME/.zshrc"
    else
      setup_shell_recorded_wrapping "$rc"
    fi
    return 0
  fi

  # Bootstrap through the same validated resolver as a loaded shell. A healthy
  # current wins; only an unavailable current permits complete-cache recovery.
  stable=$(sh_squote "$STABLE_BIN")
  cache_base=$(sh_squote "$PLUGIN_CACHE_BASE")
  resolver=$(sh_squote "$(shell_init_resolver)")
  line="eval \"\$(
_agbin=$stable
_agbase=$cache_base
__agentguard_bin=\$_agbin
__agentguard_plugin_base=\$_agbase
eval $resolver
_agi=
_agresolved=\$(__agentguard_exe) || _agresolved=
if [ -n \"\$_agresolved\" ]; then
  _agi=\$(\"\$_agresolved\" shell-init${wrapping} 2>/dev/null) || _agi=
fi
if [ -z \"\$_agi\" ]; then
  _agfallback=\$(__agentguard_path_bin) || _agfallback=
  if [ -n \"\$_agfallback\" ] && [ \"\$_agfallback\" != \"\$_agresolved\" ]; then
    _agi=\$(\"\$_agfallback\" shell-init${wrapping} 2>/dev/null) || _agi=
  fi
fi
[ -n \"\$_agi\" ] && printf '%s\\n' \"\$_agi\"
)\""
  path_line=
  if [ -n "$PLUGIN_CACHE_BASE" ]; then
    stable_dir=$(sh_squote "$PLUGIN_CACHE_BASE/current/bin")
    path_line="case :\$PATH: in *:$stable_dir:*) ;; *) PATH=$stable_dir\${PATH:+:\$PATH} ;; esac; export PATH"
  fi
  # The private gitleaks directory, once a gitleaks is in it, replaces the PATH
  # lines `setup --install` used to advise. A relative directory never goes on PATH.
  case "$GITLEAKS_PRIVATE_BIN_DIR" in
    /*)
      gitleaks_dir=$(sh_squote "$GITLEAKS_PRIVATE_BIN_DIR")
      path_line="${path_line:+$path_line
}case :\$PATH: in *:$gitleaks_dir:*) ;; *) [ ! -x $gitleaks_dir/gitleaks ] || PATH=$gitleaks_dir\${PATH:+:\$PATH} ;; esac; export PATH"
      ;;
  esac
  [ -n "${HOME:-}" ] || die "setup-shell: HOME is not set"
  # One file per wrapping choice, so an opt-out rc and a default rc on the same
  # account do not overwrite each other's resolver.
  bootstrap_rel=.agent-guard/shell-init${wrapping:+-no-wrapping}.sh
  bootstrap=$HOME/$bootstrap_rel
  # Clear an inherited marker first: shell-init re-exports it only when it
  # loads, so a missing binary must not look protected to SessionStart.
  setup_shell_write_bootstrap "$bootstrap" "$SHELL_INIT_BOOTSTRAP_STAMP
unset AGENT_GUARD_SHELL_INIT_VERSION
${path_line:+$path_line
}$line"
  # `~` keeps the rc line free of quoting; `[ ! -r ] ||` (not `[ -r ] &&`) ends
  # with status 0 when the file is missing, so a `set -e` caller sourcing the rc
  # survives and the first prompt's $? stays 0.
  line="[ ! -r ~/$bootstrap_rel ] || . ~/$bootstrap_rel"

  if [ "$sh_target" = fish ]; then
    setup_shell_write_rc "$HOME/.bashrc" "$line"
    setup_shell_write_rc "$HOME/.zshrc" "$line"
    fish_exec=$STABLE_BIN
    [ -x "$fish_exec" ] || fish_exec=$SELF_BIN
    info "$PROGRAM: fish shell detected. The integration is POSIX shell code, so it cannot load in fish itself: no automatic agx and no nudge at your fish prompt."
    info "$PROGRAM: agent shell snapshots run bash or zsh, which do read the files above, so command wrapping still applies to agent-run commands."
    info "$PROGRAM: a plugin-only install may not put agent-guard on fish's PATH; use the PATH-safe agx function in docs/operations.md (fish), or this executable with 'exec -- <cmd>':"
    info "$PROGRAM: fish executable: $fish_exec"
  else
    setup_shell_write_rc "$rc" "$line"
  fi
  info "$PROGRAM: restart your shell and any sessions launched from it to apply"
}

# `setup --install` reruns setup-shell, keeping the recorded wrapping choice,
# for ~/.zshrc or ~/.bashrc when its managed block is the inline form, the
# file the block sources is missing or older, or the gitleaks PATH pair is
# there. An rc without a managed block only gets a hint: adding one turns
# on command wrapping, which only setup-shell does. Doctor never writes an rc.
setup_shell_migrate() {
  [ "$SETUP_VIA_DOCTOR" = 0 ] && [ -n "${HOME:-}" ] || return 0
  sm_status=0
  for sm_sh in zsh bash; do
    sm_rc=$HOME/.${sm_sh}rc
    sm_lines=0
    shell_init_rc_gitleaks_lines "$sm_rc" && sm_lines=1
    if ! shell_init_rc_has_block "$sm_rc"; then
      [ "$sm_lines" = 0 ] || info "$PROGRAM: $sm_rc has the two gitleaks PATH lines an earlier setup --install advised; agent-guard does not need them. Delete them, or run setup-shell (it also turns on command wrapping) to replace them with the managed block."
      continue
    fi
    sm_flag= sm_init=$HOME/.agent-guard/shell-init.sh
    if [ "$(setup_shell_recorded_wrapping "$sm_rc")" = off ]; then
      sm_flag=--no-command-wrapping sm_init=$HOME/.agent-guard/shell-init-no-wrapping.sh
    fi
    if [ "$sm_lines" = 0 ] && ! shell_init_rc_inline_block "$sm_rc" >/dev/null \
       && [ -f "$sm_init" ] && [ -r "$sm_init" ] && shell_init_bootstrap_current "$sm_init"; then
      continue
    fi
    # A subshell: setup-shell's fatal errors end only this rc's update.
    (do_setup_shell --rc "$sm_rc" ${sm_flag:+"$sm_flag"}) || sm_status=1
  done
  return "$sm_status"
}

AG_LIB_VERSION=3.19.0
