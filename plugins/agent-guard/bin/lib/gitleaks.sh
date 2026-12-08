# shellcheck shell=sh
# A code module of bin/agent-guard, which sources it before dispatch: the
# gitleaks integration: resolving and probing the binary, the probe and
# clean-verdict caches, the warm helper, and the scan call. Sourcing it defines
# functions only (tests/lib-files.sh). The last line names its release.

resolve_gitleaks() {
  # A configured or private candidate is authoritative even when broken. A
  # silent fallback would make the active default rules depend on PATH again.
  if [ -n "${AGENT_GUARD_GITLEAKS_BIN:-}" ]; then
    ag_gl_candidate=$AGENT_GUARD_GITLEAKS_BIN
  elif [ -e "$GITLEAKS_PRIVATE_BIN_DIR/gitleaks" ] \
       || [ -L "$GITLEAKS_PRIVATE_BIN_DIR/gitleaks" ]; then
    ag_gl_candidate=$GITLEAKS_PRIVATE_BIN_DIR/gitleaks
  elif command -v gitleaks >/dev/null 2>&1; then
    ag_gl_candidate=$(command -v gitleaks) || return 1
  else
    return 1
  fi
  if [ -x "$ag_gl_candidate" ]; then
    ag_gl_dir=${ag_gl_candidate%/*}
    ag_gl_name=${ag_gl_candidate##*/}
    if [ "$ag_gl_dir" = "$ag_gl_candidate" ]; then
      ag_gl_dir=.
    elif [ -z "$ag_gl_dir" ]; then
      ag_gl_dir=/
    fi
    ag_gl_dir=$(CDPATH= cd -- "$ag_gl_dir" 2>/dev/null && pwd -P) \
      || return 1
    printf '%s/%s\n' "$ag_gl_dir" "$ag_gl_name"
    return 0
  fi
  printf '%s\n' "$ag_gl_candidate"
}

mktemp_gitleaks_probe_file() {
  ag_gl_temp_kind=$1
  GITLEAKS_PROBE_FILE=$(mktemp_file 2>/dev/null) && return 0

  # Version output is not secret-bearing hook data. Keep the readiness probe
  # available when mktemp itself is unavailable. Atomically acquire a private
  # directory first, so a pre-existing FIFO or symlink can only occupy one
  # candidate directory name and is never opened as a file.
  if [ -z "$GITLEAKS_PROBE_FALLBACK_DIR" ]; then
    GITLEAKS_PROBE_MKDIR_BIN=$(command -v mkdir 2>/dev/null) || {
      GITLEAKS_PROBE_DETAIL=temp-helper-unavailable
      return 1
    }
    GITLEAKS_PROBE_RMDIR_BIN=$(command -v rmdir 2>/dev/null) || {
      GITLEAKS_PROBE_DETAIL=temp-helper-unavailable
      return 1
    }
    ag_gl_temp_attempt=0
    while [ "$ag_gl_temp_attempt" -lt 10 ]; do
      ag_gl_temp_dir="$GITLEAKS_PROBE_FALLBACK_BASE/agent-guard-version-$$-$ag_gl_temp_attempt.d"
      if (umask 077; "$GITLEAKS_PROBE_MKDIR_BIN" "$ag_gl_temp_dir") 2>/dev/null; then
        GITLEAKS_PROBE_FALLBACK_DIR=$ag_gl_temp_dir
        break
      fi
      ag_gl_temp_attempt=$((ag_gl_temp_attempt + 1))
    done
    [ -n "$GITLEAKS_PROBE_FALLBACK_DIR" ] || return 1
  fi
  GITLEAKS_PROBE_FILE="$GITLEAKS_PROBE_FALLBACK_DIR/$ag_gl_temp_kind"
  (umask 077; : >"$GITLEAKS_PROBE_FILE") 2>/dev/null || return 1
  case "$ag_gl_temp_kind" in
    output) GITLEAKS_PROBE_FALLBACK_OUTPUT=$GITLEAKS_PROBE_FILE ;;
    timeout) GITLEAKS_PROBE_FALLBACK_TIMEOUT=$GITLEAKS_PROBE_FILE ;;
  esac
  return 0
}

release_gitleaks_probe_fallback_dir() {
  [ -z "$GITLEAKS_PROBE_FALLBACK_OUTPUT" ] || return 0
  [ -z "$GITLEAKS_PROBE_FALLBACK_TIMEOUT" ] || return 0
  [ -n "$GITLEAKS_PROBE_FALLBACK_DIR" ] || return 0
  if [ -d "$GITLEAKS_PROBE_FALLBACK_DIR" ] \
      && [ ! -L "$GITLEAKS_PROBE_FALLBACK_DIR" ] \
      && "$GITLEAKS_PROBE_RMDIR_BIN" \
        "$GITLEAKS_PROBE_FALLBACK_DIR" 2>/dev/null; then
    GITLEAKS_PROBE_FALLBACK_DIR=
  fi
  return 0
}

remove_gitleaks_probe_file() {
  ag_gl_remove_kind=$1
  ag_gl_remove_path=$2
  rm -f "$ag_gl_remove_path" || return 1
  case "$ag_gl_remove_kind" in
    output)
      if [ "$GITLEAKS_PROBE_FALLBACK_OUTPUT" = "$ag_gl_remove_path" ]; then
        GITLEAKS_PROBE_FALLBACK_OUTPUT=
      fi
      ;;
    timeout)
      if [ "$GITLEAKS_PROBE_FALLBACK_TIMEOUT" = "$ag_gl_remove_path" ]; then
        GITLEAKS_PROBE_FALLBACK_TIMEOUT=
      fi
      ;;
  esac
  release_gitleaks_probe_fallback_dir
  return 0
}

select_gitleaks_probe_launcher() {
  if ag_gl_launcher=$(command -v setsid 2>/dev/null) \
      && [ -n "$ag_gl_launcher" ]; then
    GITLEAKS_PROBE_LAUNCHER=setsid
    GITLEAKS_PROBE_LAUNCHER_BIN=$ag_gl_launcher
    return 0
  fi
  if ag_gl_launcher=$(command -v perl 2>/dev/null) \
      && [ -n "$ag_gl_launcher" ]; then
    GITLEAKS_PROBE_LAUNCHER=perl
    GITLEAKS_PROBE_LAUNCHER_BIN=$ag_gl_launcher
    return 0
  fi
  GITLEAKS_PROBE_LAUNCHER=
  GITLEAKS_PROBE_LAUNCHER_BIN=
  return 1
}

probe_gitleaks() {
  ag_gl_probe_bin=$1
  GITLEAKS_PROBE_STATE=missing
  GITLEAKS_PROBE_VERSION=
  GITLEAKS_PROBE_DETAIL=
  [ -x "$ag_gl_probe_bin" ] || return 1
  GITLEAKS_PROBE_STATE=runtime-failure
  command -v sleep >/dev/null 2>&1 || {
    GITLEAKS_PROBE_DETAIL=timer-unavailable
    return 1
  }
  select_gitleaks_probe_launcher || {
    GITLEAKS_PROBE_DETAIL=launcher-unavailable
    return 1
  }
  GITLEAKS_PROBE_FALLBACK_BASE=${TMPDIR:-/tmp}
  case "$GITLEAKS_PROBE_FALLBACK_BASE" in
    /*) ;;
    *) GITLEAKS_PROBE_FALLBACK_BASE=/tmp ;;
  esac
  [ -d "$GITLEAKS_PROBE_FALLBACK_BASE" ] \
    && [ ! -L "$GITLEAKS_PROBE_FALLBACK_BASE" ] \
    || GITLEAKS_PROBE_FALLBACK_BASE=/tmp
  mktemp_gitleaks_probe_file output || {
    [ -n "$GITLEAKS_PROBE_DETAIL" ] \
      || GITLEAKS_PROBE_DETAIL=temp-unavailable
    return 1
  }
  ag_gl_probe_output=$GITLEAKS_PROBE_FILE
  mktemp_gitleaks_probe_file timeout || {
    remove_gitleaks_probe_file output "$ag_gl_probe_output" || :
    [ -n "$GITLEAKS_PROBE_DETAIL" ] \
      || GITLEAKS_PROBE_DETAIL=temp-unavailable
    return 1
  }
  ag_gl_probe_timeout=$GITLEAKS_PROBE_FILE
  (
    # POSIX ulimit -f uses 512-byte blocks (macOS bash 3.2 as sh counts 1024,
    # so dash is the one that holds this to 8 KiB). Bounding the regular output file
    # prevents a broken version command from filling memory before parsing.
    ulimit -f 16 >/dev/null 2>&1 || exit 125
    exec_in_new_session "$ag_gl_probe_bin" version
  ) >"$ag_gl_probe_output" 2>&1 &
  AG_GITLEAKS_PROBE_PID=$!
  AG_GITLEAKS_PROBE_GROUP=$AG_GITLEAKS_PROBE_PID
  (
    ag_gl_watch_sleep_pid=
    # Reap the timer before exiting. Killing it alone orphans a zombie when
    # the host's PID 1 does not reap adopted children (common in containers).
    trap 'trap "" TERM INT
      if [ -n "$ag_gl_watch_sleep_pid" ]; then
        kill -TERM "$ag_gl_watch_sleep_pid" 2>/dev/null || :
        kill -KILL "$ag_gl_watch_sleep_pid" 2>/dev/null || :
        wait "$ag_gl_watch_sleep_pid" 2>/dev/null || :
      fi
      exit 0' TERM INT
    sleep "$GITLEAKS_PROBE_TIMEOUT_SECONDS" &
    ag_gl_watch_sleep_pid=$!
    wait "$ag_gl_watch_sleep_pid" 2>/dev/null || exit 0
    ag_gl_watch_sleep_pid=
    # The parent may have reaped a completed probe and then been descheduled
    # before cancelling this watchdog. Do not turn its completed exit status
    # into a timeout, or signal a group whose leader no longer exists.
    kill -0 "$AG_GITLEAKS_PROBE_PID" 2>/dev/null || exit 0
    # A completed child can still exist as a zombie while its parent is
    # descheduled. It has no running code to time out; preserve wait's status.
    # Use the system utility: a PATH shim must not stall the watchdog.
    # Missing/failed ps keeps the conservative original deadline behavior.
    ag_gl_deadline_state=$(/bin/ps -o stat= -p "$AG_GITLEAKS_PROBE_PID" 2>/dev/null) || ag_gl_deadline_state=
    case "$ag_gl_deadline_state" in *Z*) exit 0 ;; esac
    printf 'timeout\n' >"$ag_gl_probe_timeout"
    kill_gitleaks_probe_group TERM
    kill -TERM "$AG_GITLEAKS_PROBE_PID" 2>/dev/null || :
    sleep 1 &
    ag_gl_watch_sleep_pid=$!
    wait "$ag_gl_watch_sleep_pid" 2>/dev/null || exit 0
    ag_gl_watch_sleep_pid=
    kill_gitleaks_probe_group KILL
    kill -KILL "$AG_GITLEAKS_PROBE_PID" 2>/dev/null || :
  ) &
  AG_GITLEAKS_WATCHDOG_PID=$!
  wait "$AG_GITLEAKS_PROBE_PID" 2>/dev/null
  ag_gl_probe_status=$?
  AG_GITLEAKS_PROBE_PID=
  # A version wrapper may fork and exit before its child. The isolated group is
  # probe-private, so always clear any remaining descendants before returning.
  kill_gitleaks_probe_group TERM
  kill_gitleaks_probe_group KILL
  kill -TERM "$AG_GITLEAKS_WATCHDOG_PID" 2>/dev/null || :
  wait "$AG_GITLEAKS_WATCHDOG_PID" 2>/dev/null || :
  AG_GITLEAKS_WATCHDOG_PID=
  AG_GITLEAKS_PROBE_GROUP=
  ag_gl_probe_bytes=$(LC_ALL=C wc -c <"$ag_gl_probe_output" 2>/dev/null \
    | tr -d '[:space:]')
  if [ -s "$ag_gl_probe_timeout" ]; then
    GITLEAKS_PROBE_DETAIL=timeout
  else
    case "$ag_gl_probe_bytes" in
      ''|*[!0-9]*) GITLEAKS_PROBE_DETAIL=output-unavailable ;;
      *)
        if [ "$ag_gl_probe_bytes" -ge "$GITLEAKS_PROBE_MAX_BYTES" ]; then
          GITLEAKS_PROBE_DETAIL=output-limit
        fi
        ;;
    esac
  fi
  remove_gitleaks_probe_file timeout "$ag_gl_probe_timeout" || :
  if [ "$ag_gl_probe_status" -ne 0 ]; then
    [ -n "$GITLEAKS_PROBE_DETAIL" ] \
      || GITLEAKS_PROBE_DETAIL=command-failed
    remove_gitleaks_probe_file output "$ag_gl_probe_output" || :
    return 1
  fi
  if [ -n "$GITLEAKS_PROBE_DETAIL" ]; then
    remove_gitleaks_probe_file output "$ag_gl_probe_output" || :
    return 1
  fi
  GITLEAKS_PROBE_VERSION=$(awk '
      {
        line = $0
        if (match(line, /[vV]?[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*/)) {
          version = substr(line, RSTART, RLENGTH)
          sub(/^[vV]/, "", version)
          print version
          exit
        }
      }
    ' "$ag_gl_probe_output")
  ag_gl_probe_status=$?
  remove_gitleaks_probe_file output "$ag_gl_probe_output" || :
  if [ "$ag_gl_probe_status" -ne 0 ] || [ -z "$GITLEAKS_PROBE_VERSION" ]; then
    GITLEAKS_PROBE_STATE=unparseable
    return 1
  fi
  if ! semver_at_least "$GITLEAKS_PROBE_VERSION" "$GITLEAKS_MIN_VERSION"; then
    GITLEAKS_PROBE_STATE=unsupported
    return 1
  fi
  GITLEAKS_PROBE_STATE=ready
  return 0
}

gitleaks_probe_error() {
  ag_gl_error_bin=$1
  case "$GITLEAKS_PROBE_STATE" in
    missing)
      printf 'selected gitleaks is not executable: %s' "$ag_gl_error_bin"
      ;;
    runtime-failure)
      gitleaks_probe_detail_message "$GITLEAKS_PROBE_DETAIL" "$ag_gl_error_bin" \
        || printf 'gitleaks version command failed: %s' "$ag_gl_error_bin"
      ;;
    unparseable)
      printf 'could not parse gitleaks version from %s (required >= %s)' \
        "$ag_gl_error_bin" "$GITLEAKS_MIN_VERSION"
      ;;
    unsupported)
      printf 'gitleaks %s is incompatible; required >= %s (%s)' \
        "$GITLEAKS_PROBE_VERSION" "$GITLEAKS_MIN_VERSION" "$ag_gl_error_bin"
      ;;
    *)
      printf 'gitleaks readiness probe failed: %s' "$ag_gl_error_bin"
      ;;
  esac
}

gitleaks_probe_cache_lookup() {
  GITLEAKS_PROBE_CACHE_KEY=
  GITLEAKS_PROBE_CACHE_EXPIRED_VERSION=
  state_cache_ready || return 1
  ag_gl_cache_bin=$1
  case "$ag_gl_cache_bin" in /*) ;; *) return 1 ;; esac
  case "$ag_gl_cache_bin" in *[[:cntrl:]]*) return 1 ;; esac
  # A version manager's shim (an asdf script, or a mise link to its own
  # binary) runs whichever gitleaks the cwd or environment selects behind one
  # unchanged file. Refuse the shapes that can be seen: a link chain ending in
  # another name, and a #! script. A native multiplexer copied under the name
  # gitleaks still passes; the TTL bounds it.
  ag_gl_cache_real=$ag_gl_cache_bin
  ag_gl_cache_hops=0
  while [ -L "$ag_gl_cache_real" ]; do
    ag_gl_cache_hops=$((ag_gl_cache_hops + 1))
    [ "$ag_gl_cache_hops" -le 8 ] || return 1
    ag_gl_cache_link=$(readlink -- "$ag_gl_cache_real" 2>/dev/null) || return 1
    case "$ag_gl_cache_link" in
      /*) ag_gl_cache_real=$ag_gl_cache_link ;;
      *) ag_gl_cache_real=${ag_gl_cache_real%/*}/$ag_gl_cache_link ;;
    esac
  done
  [ "${ag_gl_cache_real##*/}" = gitleaks ] && [ -f "$ag_gl_cache_real" ] || return 1
  ag_gl_cache_head=
  IFS= read -r ag_gl_cache_head <"$ag_gl_cache_real" 2>/dev/null || :
  case "$ag_gl_cache_head" in '#!'*) return 1 ;; esac
  ag_gl_cache_id=$(file_stat identity -L "$ag_gl_cache_bin") || return 1
  [ -n "$ag_gl_cache_id" ] || return 1
  GITLEAKS_PROBE_CACHE_KEY="1 $GITLEAKS_MIN_VERSION $ag_gl_cache_id $ag_gl_cache_bin"
  ag_gl_cache_file="$AG_STATE_DIR/gitleaks-probe"
  [ -f "$ag_gl_cache_file" ] && [ ! -L "$ag_gl_cache_file" ] || return 1
  { IFS= read -r ag_gl_cached_key && IFS= read -r ag_gl_cached_time \
      && IFS= read -r ag_gl_cached_version; } <"$ag_gl_cache_file" 2>/dev/null \
    || return 1
  [ "$ag_gl_cached_key" = "$GITLEAKS_PROBE_CACHE_KEY" ] || return 1
  case "$ag_gl_cached_version" in ''|*[!0-9.]*) return 1 ;; esac
  semver_at_least "$ag_gl_cached_version" "$GITLEAKS_MIN_VERSION" || return 1
  if ! state_cache_fresh "$ag_gl_cached_time"; then
    # Expired by less than one more TTL: long enough to outlast a stall, and
    # short enough that a gitleaks which really hangs is reported again.
    case "$ag_gl_cached_time" in ''|0*|*[!0-9]*|?????????????*) return 1 ;; esac
    ag_gl_cached_age=$((AG_AUDIT_START - ag_gl_cached_time))
    [ "$ag_gl_cached_age" -ge 0 ] \
      && [ "$ag_gl_cached_age" -lt $((STATE_CACHE_TTL_SECONDS * 2)) ] || return 1
    GITLEAKS_PROBE_CACHE_EXPIRED_VERSION=$ag_gl_cached_version
    return 1
  fi
  GITLEAKS_PROBE_STATE=ready
  GITLEAKS_PROBE_VERSION=$ag_gl_cached_version
  GITLEAKS_PROBE_DETAIL=
}

gitleaks_probe_cache_store() {
  [ -n "$GITLEAKS_PROBE_CACHE_KEY" ] && [ "$GITLEAKS_PROBE_STATE" = ready ] || return 0
  ag_gl_cache_file="$AG_STATE_DIR/gitleaks-probe"
  [ ! -d "$ag_gl_cache_file" ] || return 0
  ag_gl_cache_tmp=$(umask 077; mktemp "$ag_gl_cache_file.XXXXXX" 2>/dev/null) || return 0
  if ! { printf '%s\n%s\n%s\n' "$GITLEAKS_PROBE_CACHE_KEY" "$AG_AUDIT_START" \
        "$GITLEAKS_PROBE_VERSION" >"$ag_gl_cache_tmp" \
      && mv -f "$ag_gl_cache_tmp" "$ag_gl_cache_file"; } 2>/dev/null; then
    rm -f "$ag_gl_cache_tmp" 2>/dev/null || :
  fi
  return 0
}

# $1 is the scanned text, fed as printf '%s\n'. Sets GITLEAKS_CLEAN_CACHE_FILE
# and GITLEAKS_CLEAN_CACHE_CONFIG_SUM, or fails when the scan must not be cached.
gitleaks_clean_cache_key() {
  GITLEAKS_CLEAN_CACHE_FILE=
  GITLEAKS_CLEAN_CACHE_CONFIG_SUM=
  [ "${AGENT_GUARD_SCAN_CACHE:-on}" = on ] || return 1
  state_cache_ready || return 1
  # The probe cache's identity of a native executable; a script shim has none.
  [ -n "$GITLEAKS_PROBE_CACHE_KEY" ] && [ "$GITLEAKS_PROBE_STATE" = ready ] \
    && [ -n "$GITLEAKS_READY_BIN" ] || return 1
  case "$GITLEAKS_PROBE_CACHE_KEY" in *" $GITLEAKS_READY_BIN") ;; *) return 1 ;; esac
  case "$GITLEAKS_PROBE_VERSION" in ''|*[!0-9.]*) return 1 ;; esac
  # The scan this verdict stands for runs where no ignore file is.
  gitleaks_hook_scan_dir || return 1
  [ -f "$GITLEAKS_CONFIG" ] || return 1
  gitleaks_clean_cache_hasher || return 1
  # Length-prefixed fields; the scanned bytes come last, exactly as fed. The
  # shell builds the key text and writes it itself: a forked writer that died
  # part way would leave the key of a shorter text.
  ag_glc_text="agent-guard gitleaks clean $GITLEAKS_CLEAN_CACHE_FORMAT
"
  for ag_glc_field in "$VERSION" "$GITLEAKS_STDIN_SCAN_FLAGS" \
      "$GITLEAKS_PROBE_CACHE_KEY" "$GITLEAKS_PROBE_VERSION" \
      "${GITLEAKS_CONFIG+set}:${GITLEAKS_CONFIG:-}" \
      "${GITLEAKS_CONFIG_TOML+set}:${GITLEAKS_CONFIG_TOML:-}"; do
    ag_glc_text="$ag_glc_text${#ag_glc_field}:$ag_glc_field
"
  done
  # The text ends in a newline, as it always has, so stored keys still match.
  ag_glc_sums=$(private_input "$ag_glc_text$1
" gitleaks_clean_cache_hash - "$GITLEAKS_CONFIG" /dev/null 2>/dev/null) \
    || return 1
  ag_glc_text=
  gitleaks_clean_cache_sums "$ag_glc_sums" 3 || return 1
  GITLEAKS_CLEAN_CACHE_FILE="$AG_STATE_DIR/gitleaks-clean/$ag_glc_sum1"
  GITLEAKS_CLEAN_CACHE_CONFIG_SUM=$ag_glc_sum2
}

# The arguments override the candidates for tests only.
gitleaks_clean_cache_hasher() {
  GITLEAKS_CLEAN_CACHE_HASHER=
  [ "$#" -gt 0 ] || set -- /usr/bin/sha256sum /bin/sha256sum /usr/bin/shasum
  for ag_glc_cand in "$@"; do
    case "$ag_glc_cand" in /*/sha256sum|/*/shasum) ;; *) continue ;; esac
    [ -f "$ag_glc_cand" ] && [ ! -L "$ag_glc_cand" ] && [ -x "$ag_glc_cand" ] || continue
    [ -d "${ag_glc_cand%/*}" ] && [ ! -L "${ag_glc_cand%/*}" ] || continue
    GITLEAKS_CLEAN_CACHE_HASHER=$ag_glc_cand
    return 0
  done
  return 1
}

# shasum is a perl script (on macOS the only candidate), and perl takes code
# from the environment; run it without those variables.
gitleaks_clean_cache_hash() {
  case "$GITLEAKS_CLEAN_CACHE_HASHER" in
    /*/sha256sum) LC_ALL=C "$GITLEAKS_CLEAN_CACHE_HASHER" "$@" ;;
    /*/shasum)
      (unset PERL5OPT PERL5LIB PERLLIB PERL5DB PERL5DB_THREADED PERLIO PERL_UNICODE
       LC_ALL=C exec "$GITLEAKS_CLEAN_CACHE_HASHER" -a 256 "$@") ;;
    *) return 1 ;;
  esac
}

# $1 holds four stat lines: the hash tool, its directory, the cache directory,
# and then the entry ($3 = hit) or the config ($3 = store); $2 is this user's
# uid. The tool and its directory: root's and writable by nobody else. The
# cache directory: this user's, 0700. The entry: this user's, writable by
# nobody else, one link (a hard link could make another file's content an
# entry). The config's ctime is left in ag_glc_config_ctime.
gitleaks_clean_cache_modes_ok() {
  ag_glc_rest=$1
  ag_glc_nl='
'
  ag_glc_i=0
  ag_glc_config_ctime=
  while [ -n "$ag_glc_rest" ]; do
    ag_glc_i=$((ag_glc_i + 1))
    ag_glc_line=${ag_glc_rest%%"$ag_glc_nl"*}
    case "$ag_glc_rest" in
      *"$ag_glc_nl"*) ag_glc_rest=${ag_glc_rest#*"$ag_glc_nl"} ;;
      *) ag_glc_rest= ;;
    esac
    case "$ag_glc_line" in *:*:*:*:*) return 1 ;; *:*:*:*) ;; *) return 1 ;; esac
    case "$ag_glc_line" in *[!0-9:]*|*::*|:*|*:) return 1 ;; esac
    ag_glc_owner=${ag_glc_line%%:*}
    ag_glc_line=${ag_glc_line#*:}
    ag_glc_mode=${ag_glc_line%%:*}
    ag_glc_line=${ag_glc_line#*:}
    ag_glc_links=${ag_glc_line%%:*}
    ag_glc_ctime=${ag_glc_line#*:}
    case "$ag_glc_mode" in [0-7][0-7][0-7]|[0-7][0-7][0-7][0-7]) ;; *) return 1 ;; esac
    case "$ag_glc_i:$3" in
      1:*|2:*) [ "$ag_glc_owner" = 0 ] || return 1
           case "$ag_glc_mode" in *[0145][0145]) ;; *) return 1 ;; esac ;;
      3:*) [ "$ag_glc_owner" = "$2" ] && [ "$ag_glc_mode" = 700 ] || return 1 ;;
      4:hit) [ "$ag_glc_owner" = "$2" ] && [ "$ag_glc_links" = 1 ] || return 1
         case "$ag_glc_mode" in *[0145][0145]) ;; *) return 1 ;; esac ;;
      4:store) ag_glc_config_ctime=$ag_glc_ctime ;;
      *) return 1 ;;
    esac
  done
  [ "$ag_glc_i" -eq 4 ]
}

# $1 is the output of one hash call whose last operand was /dev/null, $2 the
# number of operands. Sets ag_glc_sum1, ag_glc_sum2, ... in operand order.
gitleaks_clean_cache_sums() {
  ag_glc_rest=$1
  ag_glc_nl='
'
  ag_glc_i=0
  ag_glc_seen=
  while [ "$ag_glc_i" -lt "$2" ]; do
    ag_glc_i=$((ag_glc_i + 1))
    [ -n "$ag_glc_rest" ] || return 1
    ag_glc_line=${ag_glc_rest%%"$ag_glc_nl"*}
    case "$ag_glc_rest" in
      *"$ag_glc_nl"*) ag_glc_rest=${ag_glc_rest#*"$ag_glc_nl"} ;;
      *) ag_glc_rest= ;;
    esac
    ag_glc_sum=${ag_glc_line%% *}
    case "$ag_glc_sum" in ''|*[!0123456789abcdef]*) return 1 ;; esac
    [ "${#ag_glc_sum}" -eq 64 ] || return 1
    case " $ag_glc_seen " in *" $ag_glc_sum "*) return 1 ;; esac
    ag_glc_seen="$ag_glc_seen $ag_glc_sum"
    eval "ag_glc_sum$ag_glc_i=\$ag_glc_sum"
  done
  [ -z "$ag_glc_rest" ] && [ "$ag_glc_sum" = "$GITLEAKS_CLEAN_CACHE_EMPTY_SUM" ]
}

# Only configurations whose loaded files the key hashes are cached. gitleaks
# reads its config through viper, which ignores key case, and TOML spells a key
# bare, quoted, dotted, as an inline table, or with escapes in a basic string.
# So the word extend may appear only once per line, as a lone [extend] header
# whose body sets nothing but useDefault and a one-line disabledRules list, and
# no key or table header may start with a basic (double-quoted) string, where
# an escape can hide a name. This line view holds only outside multiline
# strings, so the header may appear once, after no multiline delimiter (three
# single or three double quotes), and no delimiter may appear in its body: one
# there can turn a line that looks like a table header into string content
# while the real table goes on. Anything else, a comment naming extend
# included, is not cached.
gitleaks_clean_cache_config_cacheable() {
  LC_ALL=C awk '
    { l = tolower($0); delim = index($0, "\047\047\047") || index($0, "\"\"\"") }
    {
      c = l
      n = gsub(/extend/, "", c)
      if (n) {
        if (n == 1 && !headers++ && !delim_seen \
            && l ~ /^[ \t]*\[[ \t]*extend[ \t]*\][ \t]*(#.*)?$/) { ext = 1; next }
        bad = 1; exit
      }
    }
    ext && delim { bad = 1; exit }
    delim { delim_seen = 1 }
    /^[ \t]*\[/ { ext = 0; if (index($0, "\"")) { bad = 1; exit }; next }
    /^[ \t]*"/ { bad = 1; exit }
    ext {
      if (l ~ /^[ \t]*(#.*)?$/) next
      if (l ~ /^[ \t]*usedefault[ \t]*=[ \t]*(true|false)[ \t]*(#.*)?$/) next
      if (l ~ /^[ \t]*disabledrules[ \t]*=[ \t]*\[.*\][ \t]*(#.*)?$/ && !index(l, "\\")) next
      bad = 1; exit
    }
    END { exit bad }
  ' "$GITLEAKS_CONFIG" 2>/dev/null
}

# Succeed only for a fresh entry of this exact key. Any other state misses.
gitleaks_clean_cache_hit() {
  [ -n "$GITLEAKS_CLEAN_CACHE_FILE" ] || return 1
  ag_glc_dir="$AG_STATE_DIR/gitleaks-clean"
  [ -d "$ag_glc_dir" ] && [ ! -L "$ag_glc_dir" ] || return 1
  [ -f "$GITLEAKS_CLEAN_CACHE_FILE" ] && [ ! -L "$GITLEAKS_CLEAN_CACHE_FILE" ] || return 1
  # The tool that named the entry, the directory as the store left it, and an
  # entry nobody else could write, in one stat.
  ag_glc_modes=$(file_stat entry -P "$GITLEAKS_CLEAN_CACHE_HASHER" \
    "${GITLEAKS_CLEAN_CACHE_HASHER%/*}" "$ag_glc_dir" "$GITLEAKS_CLEAN_CACHE_FILE") || return 1
  gitleaks_clean_cache_modes_ok "$ag_glc_modes" "${AG_UID:-$(id -u)}" hit || return 1
  { IFS= read -r ag_glc_format && IFS= read -r ag_glc_config \
      && IFS= read -r ag_glc_time; } <"$GITLEAKS_CLEAN_CACHE_FILE" 2>/dev/null \
    || return 1
  [ "$ag_glc_format" = "$GITLEAKS_CLEAN_CACHE_FORMAT" ] || return 1
  [ "$ag_glc_config" = "$GITLEAKS_CLEAN_CACHE_CONFIG_SUM" ] || return 1
  state_cache_fresh "$ag_glc_time"
}

# Called only after run_gitleaks_stdin returned 0: gitleaks exited 0 and
# printed nothing. Never fails the scan; a store problem only skips the store.
# A miss already paid for gitleaks, so the store keeps to one stat and one mv:
# the config is hashed again only when its ctime is not older than this
# process, the config check runs once per config content (a marker named by
# its hash and holding this version and checker format remembers a pass), and the entry is
# written by the shell under noclobber and umask 077 (an mv only to replace).
gitleaks_clean_cache_store() {
  [ -n "$GITLEAKS_CLEAN_CACHE_FILE" ] || return 0
  # A check whose process died by a signal stores nothing.
  ! producer_signal_seen || return 0
  # An ignore file that appeared there during the scan may have been read by it.
  gitleaks_hook_scan_dir || return 0
  [ -n "$GITLEAKS_CLEAN_CACHE_HASHER" ] || return 0
  ag_glc_dir="$AG_STATE_DIR/gitleaks-clean"
  if [ ! -d "$ag_glc_dir" ] && [ ! -L "$ag_glc_dir" ]; then
    (umask 077; mkdir "$ag_glc_dir") 2>/dev/null || return 0
  fi
  [ -d "$ag_glc_dir" ] && [ ! -L "$ag_glc_dir" ] || return 0
  # -L: the config is read through any link, as gitleaks reads it. The tool and
  # the directories were checked not to be links.
  ag_glc_modes=$(file_stat entry -L "$GITLEAKS_CLEAN_CACHE_HASHER" \
    "${GITLEAKS_CLEAN_CACHE_HASHER%/*}" "$ag_glc_dir" "$GITLEAKS_CONFIG") || return 0
  gitleaks_clean_cache_modes_ok "$ag_glc_modes" "${AG_UID:-$(id -u)}" store || return 0
  # The config gitleaks just read must be the one the key hashed. A ctime from
  # before this process started means no change since the key was taken; any
  # later one (a write, a rename onto it, even one that restores the old bytes)
  # hashes the file again. A link anywhere on the path can be pointed at
  # another, older file without touching that file's ctime, so such a path (or
  # a relative one) is always hashed again.
  case "$ag_glc_config_ctime" in ''|*[!0-9]*|?????????????*) return 0 ;; esac
  ag_glc_config_ctime=${ag_glc_config_ctime#"${ag_glc_config_ctime%%[!0]*}"}
  if [ "${ag_glc_config_ctime:-0}" -ge "$AG_AUDIT_START" ] \
      || ! plain_absolute_path "$GITLEAKS_CONFIG"; then
    ag_glc_sums=$(gitleaks_clean_cache_hash "$GITLEAKS_CONFIG" /dev/null 2>/dev/null) \
      || return 0
    gitleaks_clean_cache_sums "$ag_glc_sums" 2 || return 0
    [ "$ag_glc_sum1" = "$GITLEAKS_CLEAN_CACHE_CONFIG_SUM" ] || return 0
  fi
  ag_glc_marker="$ag_glc_dir/config-$GITLEAKS_CLEAN_CACHE_CONFIG_SUM"
  ag_glc_marked=
  if [ -f "$ag_glc_marker" ] && [ ! -L "$ag_glc_marker" ]; then
    { IFS= read -r ag_glc_marked <"$ag_glc_marker"; } 2>/dev/null || ag_glc_marked=
  fi
  ag_glc_remark=
  if [ "$ag_glc_marked" != "$VERSION:$GITLEAKS_CLEAN_CACHE_CHECKER_FORMAT" ]; then
    gitleaks_clean_cache_config_cacheable || return 0
    ag_glc_remark=1
  fi
  [ ! -d "$GITLEAKS_CLEAN_CACHE_FILE" ] || return 0
  # A new entry is created in place, and a reader that races the single short
  # write sees too few lines, a short hash or a short (so expired) time, all
  # of which miss. Replacing an existing entry goes through a temporary name
  # and one mv.
  private_writes_begin || return 0
  ag_glc_tmp=
  ag_glc_wrote=
  if [ -e "$GITLEAKS_CLEAN_CACHE_FILE" ] || [ -L "$GITLEAKS_CLEAN_CACHE_FILE" ]; then
    ag_glc_tmp="$ag_glc_dir/tmp.$$"
    ag_glc_target=$ag_glc_tmp
  else
    ag_glc_target=$GITLEAKS_CLEAN_CACHE_FILE
  fi
  if [ ! -e "$ag_glc_target" ] && [ ! -L "$ag_glc_target" ] \
      && { printf '%s\n%s\n%s\n' "$GITLEAKS_CLEAN_CACHE_FORMAT" \
        "$GITLEAKS_CLEAN_CACHE_CONFIG_SUM" "$AG_AUDIT_START" >"$ag_glc_target"; } 2>/dev/null; then
    ag_glc_wrote=1
  fi
  # A stale marker (another release or checker) is rewritten after the pass.
  if [ -n "$ag_glc_remark" ] && [ ! -L "$ag_glc_marker" ]; then
    if [ ! -e "$ag_glc_marker" ]; then
      { printf '%s:%s\n' "$VERSION" "$GITLEAKS_CLEAN_CACHE_CHECKER_FORMAT" >"$ag_glc_marker"; } 2>/dev/null || :
    elif [ -f "$ag_glc_marker" ]; then
      { printf '%s:%s\n' "$VERSION" "$GITLEAKS_CLEAN_CACHE_CHECKER_FORMAT" >|"$ag_glc_marker"; } 2>/dev/null || :
    fi
  fi
  private_writes_end
  [ -n "$ag_glc_wrote" ] || return 0
  if [ -n "$ag_glc_tmp" ] && ! mv -f "$ag_glc_tmp" "$GITLEAKS_CLEAN_CACHE_FILE" 2>/dev/null; then
    rm -f "$ag_glc_tmp" 2>/dev/null || :
    return 0
  fi
  # Bound the directory with a builtin count; only past the limit, keep the
  # newest three quarters.
  set -- "$ag_glc_dir"/*
  [ "$#" -gt "$GITLEAKS_CLEAN_CACHE_MAX_ENTRIES" ] || return 0
  ( cd "$ag_glc_dir" 2>/dev/null && ls -t 2>/dev/null ) \
    | tail -n +$((GITLEAKS_CLEAN_CACHE_MAX_ENTRIES * 3 / 4 + 1)) \
    | while IFS= read -r ag_glc_entry; do
        # Only names this cache writes; never a path from elsewhere.
        case "$ag_glc_entry" in
          tmp.*) case "${ag_glc_entry#tmp.}" in ''|*[!0123456789]*) continue ;; esac ;;
          config-*) ag_glc_hex=${ag_glc_entry#config-}
             [ "${#ag_glc_hex}" -eq 64 ] || continue
             case "$ag_glc_hex" in *[!0123456789abcdef]*) continue ;; esac ;;
          *) [ "${#ag_glc_entry}" -eq 64 ] || continue
             case "$ag_glc_entry" in *[!0123456789abcdef]*) continue ;; esac ;;
        esac
        [ -d "$ag_glc_dir/$ag_glc_entry" ] || rm -f "$ag_glc_dir/$ag_glc_entry" 2>/dev/null || :
      done
  return 0
}

prepare_gitleaks() {
  if [ -n "$GITLEAKS_READY_BIN" ]; then
    GITLEAKS_BIN=$GITLEAKS_READY_BIN
    if [ ! -x "$GITLEAKS_BIN" ]; then
      GITLEAKS_PROBE_STATE=missing
      GITLEAKS_PROBE_DETAIL=
      return 1
    fi
    return 0
  fi
  GITLEAKS_BIN=$(resolve_gitleaks) || {
    GITLEAKS_PROBE_STATE=missing
    GITLEAKS_PROBE_DETAIL=no-candidate
    return 1
  }
  if gitleaks_probe_cache_lookup "$GITLEAKS_BIN"; then
    GITLEAKS_READY_BIN=$GITLEAKS_BIN
    return 0
  fi
  if ! probe_gitleaks "$GITLEAKS_BIN"; then
    # A stalled machine holds every process for seconds at a time, so a probe
    # that missed its deadline says nothing about gitleaks, and a second one
    # started at once lands in the same stall (#617). When the expired verdict
    # is for this same file, its version stands in and the scan that follows
    # is the proof that gitleaks runs: a scan that fails is reported as a
    # failed scan. Only a timeout qualifies; a probe that ran and failed, or
    # found another version, is believed. Nothing is stored, so the next
    # process probes again, and the key is dropped so that no cached clean
    # verdict answers in place of that scan.
    [ "$GITLEAKS_PROBE_STATE:$GITLEAKS_PROBE_DETAIL" = runtime-failure:timeout ] \
      && [ -n "$GITLEAKS_PROBE_CACHE_EXPIRED_VERSION" ] || return 1
    GITLEAKS_PROBE_CACHE_KEY=
    GITLEAKS_PROBE_STATE=ready
    GITLEAKS_PROBE_VERSION=$GITLEAKS_PROBE_CACHE_EXPIRED_VERSION
    GITLEAKS_PROBE_DETAIL=
    GITLEAKS_READY_BIN=$GITLEAKS_BIN
    return 0
  fi
  gitleaks_probe_cache_store
  GITLEAKS_READY_BIN=$GITLEAKS_BIN
  return 0
}

need_gitleaks() {
  if ! prepare_gitleaks; then
    if [ -z "${GITLEAKS_BIN:-}" ]; then
      cli_ref_init
      die_with_status "${1:-2}" \
        "required command not found: gitleaks (run: $AG_CLI_REF setup)"
    fi
    probe_detail=$(gitleaks_probe_error "$GITLEAKS_BIN")
    die_with_status "${1:-2}" "$probe_detail"
  fi
  [ -f "$GITLEAKS_CONFIG" ] \
    || die_with_status "${1:-2}" "gitleaks config not found: $GITLEAKS_CONFIG"
}

# Deprecation notice for the CLI meaning of AGENT_GUARD_BIN_DIR. It names the
# settings, never their values: Codex copies SessionStart text into the model
# context. $1 = install also reports state 2, where setup now installs into the
# default directory instead.
gitleaks_bin_dir_notice() {
  case $GITLEAKS_BIN_DIR_LEGACY:${1:-} in
    1:*) printf '%s\n' "agent-guard: AGENT_GUARD_BIN_DIR is deprecated as the gitleaks directory. While AGENT_GUARD_GITLEAKS_BIN_DIR is unset, the gitleaks and warm helper in it are still looked up there and setup --install still installs there, but a later release reads only AGENT_GUARD_GITLEAKS_BIN_DIR (default ~/.agent-guard/bin). Set AGENT_GUARD_GITLEAKS_BIN_DIR to that directory to keep using it." ;;
    2:install) printf '%s\n' "agent-guard: AGENT_GUARD_BIN_DIR no longer selects the gitleaks directory (it stays the installer link directory), so setup --install installs into ~/.agent-guard/bin. Set AGENT_GUARD_GITLEAKS_BIN_DIR to install elsewhere." ;;
    *) return 1 ;;
  esac
}

# The release target of the warm gitleaks helper for this platform, in
# helper_target. Fails where no helper is released.
gitleaks_helper_target() {
  case "${AG_OS:-$(uname -s)}:$(uname -m)" in
    Linux:x86_64|Linux:amd64) helper_target=x86_64-unknown-linux-musl ;;
    Linux:aarch64|Linux:arm64) helper_target=aarch64-unknown-linux-musl ;;
    Darwin:arm64) helper_target=aarch64-apple-darwin ;;
    *) return 1 ;;
  esac
}

# Whether the file $1 holds the bytes of the official gitleaks
# $GITLEAKS_DEFAULT_VERSION release for this platform, as
# config/gitleaks-official.sha256 pins them: 0 when it does, 2 when it does
# not, 1 when this cannot tell (no helper for this platform, no pin, or no
# hash tool). It reads the file and runs nothing.
gitleaks_official_bytes() {
  [ -f "$1" ] && gitleaks_official_pin && gitleaks_clean_cache_hasher || return 1
  # From stdin: a file name holding a backslash would put one before the digest.
  ag_gob_sum=$(gitleaks_clean_cache_hash <"$1" 2>/dev/null) || return 1
  ag_gob_sum=${ag_gob_sum%% *}
  case "$ag_gob_sum" in *[!0-9a-f]*) return 1 ;; esac
  [ "${#ag_gob_sum}" -eq 64 ] || return 1
  [ "$ag_gob_sum" = "$ag_gob_pin" ] || return 2
}

# The pinned SHA-256 of the official gitleaks $GITLEAKS_DEFAULT_VERSION for
# this platform, in ag_gob_pin; fails when this platform has no helper or no
# well-formed pin.
gitleaks_official_pin() {
  ag_gob_pin=
  gitleaks_helper_target && [ -f "$ROOT_DIR/config/gitleaks-official.sha256" ] || return 1
  while IFS= read -r ag_gob_line; do
    case "$ag_gob_line" in
      *"  $GITLEAKS_DEFAULT_VERSION/$helper_target/gitleaks") ag_gob_pin=${ag_gob_line%%  *} ;;
    esac
  done 2>/dev/null <"$ROOT_DIR/config/gitleaks-official.sha256"
  case "$ag_gob_pin" in *[!0-9a-f]*) return 1 ;; esac
  [ "${#ag_gob_pin}" -eq 64 ]
}

# Why the warm helper would not answer the gitleaks at $1, which setup just
# probed, in helper_blocker with what to do; empty when $1 is the official
# gitleaks release build the helper links: that version, with a SHA-256 that
# config/gitleaks-official.sha256 pins for this platform. The client compares
# the builds itself (version, toolchain, regex engine, modules); this reads
# only the bytes, to advise, so a build that matches the release in all of
# those but not byte for byte is called another build here. Fails when it
# cannot tell: no ready gitleaks, no helper for this platform, no pins, or no
# hash tool. It reads files and starts no gitleaks.
gitleaks_helper_blocker() {
  helper_blocker=
  [ "$GITLEAKS_PROBE_STATE" = ready ] && [ -n "${1:-}" ] && gitleaks_helper_target || return 1
  if [ "$GITLEAKS_PROBE_VERSION" = "$GITLEAKS_DEFAULT_VERSION" ]; then
    gitleaks_official_bytes "$1"
    case $? in 0) return 0 ;; 2) ;; *) return 1 ;; esac
    helper_blocker="the selected gitleaks $1 is not the official gitleaks $GITLEAKS_DEFAULT_VERSION release build, such as a Homebrew or go install build"
  else
    helper_blocker="the selected gitleaks $1 is version $GITLEAKS_PROBE_VERSION, and the helper answers only gitleaks $GITLEAKS_DEFAULT_VERSION"
  fi
  cli_ref_init
  # setup --install keeps a private gitleaks that runs, and that one is
  # selected before PATH.
  if [ "$1" -ef "$GITLEAKS_PRIVATE_BIN_DIR/gitleaks" ]; then
    helper_blocker="$helper_blocker; to use the helper, remove $1, then run $AG_CLI_REF checksum and the setup --install command it prints"
  else
    helper_blocker="$helper_blocker; to use the helper, install the official build, which is used before PATH: run $AG_CLI_REF checksum and the setup --install command it prints"
  fi
  return 0
}

# Whether hooks could give the client its state directory, as audit_begin
# would choose it: a plain absolute path, private when it already exists
# (audit_directory refuses it otherwise), as is its gitleaks-helper directory
# (the client's HelperDir), whose socket,
# <state>/gitleaks-helper/<20 hex digits>.sock, fits the shortest sun_path
# (104 bytes with its NUL, macOS), counted in bytes as the client does. Sets
# helper_state, and helper_state_why with what to do when it fails.
gitleaks_helper_state_usable() {
  helper_state=$(audit_location)
  helper_state_why=
  if ! plain_absolute_path "$helper_state"; then
    helper_state_why="the state directory $helper_state is not a plain absolute path (relative, or through a symbolic link); set XDG_STATE_HOME to one"
    return 1
  fi
  if { [ -e "$helper_state" ] || [ -L "$helper_state" ]; } && ! private_dir_ok "$helper_state"; then
    helper_state_why="the state directory $helper_state is not private to you (a 0700 directory you own); fix its owner and mode, or set XDG_STATE_HOME to another directory"
    return 1
  fi
  if [ ! -e "$helper_state" ] && [ ! -L "$helper_state" ]; then
    ag_ghs_up=${helper_state%/*}
    while [ -n "$ag_ghs_up" ] && [ ! -e "$ag_ghs_up" ]; do ag_ghs_up=${ag_ghs_up%/*}; done
    [ -n "$ag_ghs_up" ] || ag_ghs_up=/
    if [ ! -d "$ag_ghs_up" ] || [ ! -w "$ag_ghs_up" ] || [ ! -x "$ag_ghs_up" ]; then
      helper_state_why="the state directory $helper_state cannot be created ($ag_ghs_up is not a directory you can write and search); set XDG_STATE_HOME to one"
      return 1
    fi
  fi
  if [ ! -e "$helper_state/gitleaks-helper" ] && [ ! -L "$helper_state/gitleaks-helper" ]; then
    # The client creates it with mode 0700 less the umask, and then refuses
    # it unless it is exactly 0700.
    ag_ghs_umask=$(umask)
    case "$ag_ghs_umask" in
      *[1-7]??)
        helper_state_why="the umask $ag_ghs_umask would create the helper directory without the owner bits it needs (0700); use a umask such as 022 or 077"
        return 1
        ;;
    esac
  elif ! private_dir_ok "$helper_state/gitleaks-helper"; then
    helper_state_why="the helper directory $helper_state/gitleaks-helper is not private to you (a 0700 directory you own); remove it, and the helper creates it again"
    return 1
  fi
  helper_socket_bytes=$(printf '%s/gitleaks-helper/%020d.sock' "$helper_state" 0 | LC_ALL=C wc -c)
  helper_socket_bytes=$((helper_socket_bytes + 0))
  [ "$helper_socket_bytes" -gt 103 ] || return 0
  helper_state_why="its socket path would be $helper_socket_bytes bytes, over the 103-byte limit, under the state directory $helper_state; set XDG_STATE_HOME to a shorter directory"
  return 1
}

# Hook input (command text, tool output, proposed file content, a file a tool
# wrote, a prompt) is not the repository's content, so its scan must not read
# the repository's .gitleaksignore. An entry there names a rule and a line of
# the scanned text (`:rule:line` for stdin) and nothing of the value, so it
# would apply to any text scanned in that directory. `gitleaks stdin` loads
# the file from its working directory whatever --gitleaks-ignore-path names,
# so such a scan runs from the run directory instead: private (mktemp -d,
# mode 700), this process's own, and checked here to hold no ignore file.
# Scans of the repository's own content (staged and work-tree lines,
# untracked files, scan-path) stay in their directory and keep applying it.
# Sets GITLEAKS_HOOK_CWD, and GITLEAKS_HOOK_CONFIG to the config as it
# resolves from the current directory. With the bundled config it is shell
# tests only, so it costs no process (#407); a custom config is checked
# before each scan (gitleaks_config_extends_no_relative_path).
# Returns 1 when there is no such directory and 2 when the config may extend
# a relative path; the caller then reports a scan that could not run, never a
# clean one.
gitleaks_hook_scan_dir() {
  GITLEAKS_HOOK_CWD=${AGENT_GUARD_RUNDIR:-}
  GITLEAKS_HOOK_CONFIG=$GITLEAKS_CONFIG
  case "$GITLEAKS_HOOK_CWD" in /*) ;; *) return 1 ;; esac
  [ -d "$GITLEAKS_HOOK_CWD" ] && [ ! -L "$GITLEAKS_HOOK_CWD" ] \
    && [ ! -e "$GITLEAKS_HOOK_CWD/.gitleaksignore" ] \
    && [ ! -L "$GITLEAKS_HOOK_CWD/.gitleaksignore" ] || return 1
  case "$GITLEAKS_HOOK_CONFIG" in
    /*) ;;
    *) GITLEAKS_HOOK_CONFIG=$PWD/$GITLEAKS_HOOK_CONFIG ;;
  esac
  # The bundled config extends nothing by path (tests pin it).
  [ -n "${AGENT_GUARD_GITLEAKS_CONFIG:-}" ] || return 0
  # Before each scan: the file, or one it extends, may have changed since the
  # last one, and a relative name is another file once a hook has changed
  # directory.
  gitleaks_config_extends_no_relative_path || return 2
}

# Says why hook input $2 is not scanned: $1 is the status of
# gitleaks_hook_scan_dir.
gitleaks_hook_scan_refusal() {
  case "$1" in
    2) info "$PROGRAM: cannot scan $2: hook input is scanned from a private directory, where a relative [extend] path in the gitleaks config would name another file; write it as an absolute path, to a file that can be read, in a plain [extend] table" ;;
    *) info "$PROGRAM: no private directory to scan $2 from" ;;
  esac
}

# A config may extend another file by path, and gitleaks resolves a relative
# one against its working directory: from the private directory it would name
# another file, or none. Succeeds only when GITLEAKS_CONFIG, and each file it
# extends in turn, provably extends no relative path: it has no extend key, or
# one plain [extend] table whose `path`, if any, is a one-line absolute
# literal. TOML spells a key bare, quoted, dotted or as an inline table, and
# viper ignores key case and reads a dot inside a quoted key as a separator.
# The file is read as TOML statements: each line is read past its strings and
# its comment, and a value left open (a multi-line array, a multiline string)
# continues on the next lines, which are then not taken for keys or table
# headers. The key of a statement is what stands before its first `=`; no
# pattern decides whether that is a key, since awks differ on patterns and a
# line not taken for a key is a line not checked. These fail: a key, or a
# table name up to its first `]`, that holds `extend` in any spelling but the
# plain table header;
# one that holds a backslash, whose escape could spell it; in the table, a key
# that holds `path` but is not the bare word, and a path that is neither empty
# nor a one-line absolute literal. One awk run for each file whose path
# gitleaks opens. The file is opened by redirection: awk reads an operand of the form
# name=value as an assignment and then its standard input, which here is the
# text the scan is about to read.
gitleaks_config_extends_no_relative_path() {
  ag_gc_file=$GITLEAKS_CONFIG
  ag_gc_depth=0
  while [ -n "$ag_gc_file" ]; do
    ag_gc_depth=$((ag_gc_depth + 1))
    # gitleaks opens the file a config extends and the file that one
    # extends, and no further: a path in the third file is not opened.
    [ "$ag_gc_depth" -le 2 ] || return 0
    ag_gc_file=$(LC_ALL=C awk '
      BEGIN { sq = "\047" }
      # Reads a line past its strings and its comment. Brackets left open are
      # counted in depth and a multiline string left open is named in instr,
      # so the lines that continue a value are known. Fails on a one-line
      # string that does not end and on a bracket that closes nothing.
      function scan(line,   i, n, c, d) {
        n = length(line)
        i = 1
        while (i <= n) {
          c = substr(line, i, 1)
          if (instr != "") {
            if (c == "\\" && instr == "\"") i += 2
            else if (substr(line, i, 3) == instr instr instr) {
              # One or two more quotes belong to the end of the string.
              i += 3
              if (substr(line, i, 1) == instr) i++
              if (substr(line, i, 1) == instr) i++
              instr = ""
            } else i++
            continue
          }
          if (c == "#") return 1
          if (c == "\"" || c == sq) {
            if (substr(line, i, 3) == c c c) { instr = c; i += 3; continue }
            for (i++; i <= n; i++) {
              d = substr(line, i, 1)
              if (d == "\\" && c == "\"") i++
              else if (d == c) break
            }
            if (i > n) return 0
          } else if (c == "[" || c == "{") depth++
          else if ((c == "]" || c == "}") && --depth < 0) return 0
          i++
        }
        return 1
      }
      { sub(/\r$/, "") }
      instr != "" || depth > 0 {
        if (!scan($0)) { bad = 1; exit }
        next
      }
      { l = tolower($0) }
      l ~ /^[ \t]*(#.*)?$/ { next }
      l ~ /^[ \t]*\[/ {
        ext = 0
        name = l
        if (index(name, "]")) name = substr(name, 1, index(name, "]"))
        if (index(name, "\\")) { bad = 1; exit }
        if (index(name, "extend")) {
          if (l !~ /^[ \t]*\[[ \t]*extend[ \t]*\][ \t]*(#.*)?$/ || headers++) { bad = 1; exit }
          ext = 1
        }
        next
      }
      {
        eq = index(l, "=")
        key = eq ? substr(l, 1, eq - 1) : ""
        if (index(key, "\\")) { bad = 1; exit }
        if (index(key, "extend")) { bad = 1; exit }
        if (ext && index(key, "path")) {
          value = substr($0, eq + 1)
          sub(/^[ \t]*/, "", value)
          if (key !~ /^[ \t]*path[ \t]*$/) { bad = 1; exit }
          # An empty path extends nothing. Else the quoted value first: a #
          # inside it is part of the path.
          if (value !~ ("^(\"\"|" sq sq ")[ \t]*(#.*)?$")) {
            if (path != "" \
                || !(match(value, /^"\/[^"\\]*"/) || match(value, ("^" sq "/[^" sq "]*" sq))) \
                || substr(value, RLENGTH + 1) !~ /^[ \t]*(#.*)?$/) { bad = 1; exit }
            path = substr(value, 2, RLENGTH - 2)
          }
        }
        if (!scan($0)) { bad = 1; exit }
      }
      END {
        if (bad) exit 1
        if (path != "") print path
      }
    ' 2>/dev/null <"$ag_gc_file") || return 1
  done
}

# $2 = repo marks the repository's own content, scanned in the current
# directory with its .gitleaksignore; anything else is hook input.
run_gitleaks_stdin() {
  [ "$HOOK_SCANNER_UNAVAILABLE" = 0 ] || return "$SCAN_STATUS_UNAVAILABLE"
  need_gitleaks
  if [ "${2:-}" = repo ]; then
    gitleaks_scan "$1" repo-stdin
  else
    gitleaks_scan "$1" stdin
  fi
}

# The warm gitleaks helper that `setup --install-gitleaks-helper` put beside
# the private gitleaks (#569). Sets AG_GITLEAKS_HELPER_CLIENT to its scan
# client when the checksums recorded at install are the ones this CLI pins
# for one platform in config/gitleaks-helper.sha256, so a helper another
# Agent Guard version installed is not run. The binaries were verified against
# those pins when they were installed and are not hashed again for each scan:
# they have the trust of the gitleaks binary in the same directory. Reads two
# small files with no process (#407), once per invocation.
gitleaks_helper_installed() {
  if [ -z "${AG_GITLEAKS_HELPER_INSTALLED+set}" ]; then
    AG_GITLEAKS_HELPER_INSTALLED=
    AG_GITLEAKS_HELPER_FOREIGN=
    ag_gh_dir=$GITLEAKS_PRIVATE_BIN_DIR/gitleaks-helper
    ag_gh_helper=
    ag_gh_client=
    if [ -f "$ag_gh_dir/agent-guard-scan" ] && [ -f "$ag_gh_dir/SHA256SUMS" ] \
        && [ -f "$ROOT_DIR/config/gitleaks-helper.sha256" ] \
        && { IFS= read -r ag_gh_helper && IFS= read -r ag_gh_client; } \
          2>/dev/null <"$ag_gh_dir/SHA256SUMS"; then
      case "$ag_gh_helper" in
        *'  agent-guard-gitleaks-helper') ag_gh_helper=${ag_gh_helper%%  *} ;;
        *) ag_gh_helper= ;;
      esac
      case "$ag_gh_client" in
        *'  agent-guard-scan') ag_gh_client=${ag_gh_client%%  *} ;;
        *) ag_gh_client= ;;
      esac
      ag_gh_target=
      ag_gh_match=
      if [ "${#ag_gh_helper}" -eq 64 ] && [ "${#ag_gh_client}" -eq 64 ]; then
        while IFS= read -r ag_gh_line; do
          case "$ag_gh_line" in
            "$ag_gh_helper  "*/agent-guard-gitleaks-helper)
              ag_gh_target=${ag_gh_line#*  }
              ag_gh_target=${ag_gh_target%/agent-guard-gitleaks-helper}
              ;;
            "$ag_gh_client  $ag_gh_target/agent-guard-scan")
              [ -z "$ag_gh_target" ] || ag_gh_match=$ag_gh_target
              ;;
          esac
        done 2>/dev/null <"$ROOT_DIR/config/gitleaks-helper.sha256"
      fi
      # A private directory shared by two systems can hold the other's
      # helper, which could not execute here but must not be replaced.
      # uname is asked only once a helper matched, so the default path forks nothing.
      if [ -n "$ag_gh_match" ]; then
        if gitleaks_helper_target && [ "$ag_gh_match" = "$helper_target" ]; then
          AG_GITLEAKS_HELPER_INSTALLED=$ag_gh_dir/agent-guard-scan
        else
          AG_GITLEAKS_HELPER_FOREIGN=$ag_gh_match
        fi
      fi
    fi
  fi
  [ -n "$AG_GITLEAKS_HELPER_INSTALLED" ] || return 1
  AG_GITLEAKS_HELPER_CLIENT=$AG_GITLEAKS_HELPER_INSTALLED
}

# Run the prepared gitleaks $2 with the remaining arguments, from directory
# $1 when that is not empty. When a scan
# client is selected, it runs in gitleaks's place. The client is the installed
# helper's (gitleaks_helper_installed) when AGENT_GUARD_GITLEAKS_HELPER is
# unset, the file that variable names when it is an absolute path, and none
# for any other value (`off`). The client answers from the warm helper only when that
# helper runs the probed gitleaks version and these exact config bytes, and
# otherwise execs $1 with the same arguments and input, so a helper failure is
# never a clean scan. An explicit AGENT_GUARD_GITLEAKS_BIN keeps its scanner,
# and AGENT_GUARD_LOG_MODE=off never uses it: without the private state
# directory there is no socket directory, and with one kept only for
# AGENT_GUARD_SCAN_CACHE=on the helper stays off until log-off mode decides
# otherwise (#537, #520). With no helper this costs no process (#407). A caller
# that runs gitleaks as the last command of a subshell tests
# gitleaks_helper_selected outside it and keeps the plain command otherwise,
# so the shell still execs gitleaks without another fork.
gitleaks_helper_selected() {
  case "${AGENT_GUARD_GITLEAKS_HELPER:-}" in /*|'') ;; *) return 1 ;; esac
  [ -z "${AGENT_GUARD_GITLEAKS_BIN:-}" ] && [ -n "$AG_STATE_DIR" ] \
    && [ "${AGENT_GUARD_LOG_MODE:-on}" != off ] \
    && [ -n "${GITLEAKS_PROBE_VERSION:-}" ] || return 1
  if [ -n "${AGENT_GUARD_GITLEAKS_HELPER:-}" ]; then
    AG_GITLEAKS_HELPER_CLIENT=$AGENT_GUARD_GITLEAKS_HELPER
  else
    gitleaks_helper_installed || return 1
  fi
  [ -f "$AG_GITLEAKS_HELPER_CLIENT" ] && [ -x "$AG_GITLEAKS_HELPER_CLIENT" ]
}

gitleaks_exec() {
  ag_gx_dir=$1
  shift
  # The warm helper writes no report.
  if [ -z "${ag_gs_report:-}" ] && gitleaks_helper_selected; then
    ag_gx_bin=$1
    shift
    set -- "$AG_GITLEAKS_HELPER_CLIENT" --gitleaks "$ag_gx_bin" \
      --gitleaks-version "$GITLEAKS_PROBE_VERSION" --state-dir "$AG_STATE_DIR" -- "$@"
  fi
  if [ -z "$ag_gx_dir" ]; then
    "$@"
    return
  fi
  # The caller's redirections are open before the directory changes, and a
  # program named by a relative path (a client under a relative
  # AGENT_GUARD_GITLEAKS_BIN_DIR) is named as it resolves from here. cd -P
  # enters the directory the checks saw, not a logical reading of its path
  # (a TMPDIR with a symlink before a .. part). exec
  # keeps the scan at the one process it cost before (#407). A directory that
  # cannot be entered is a scanner failure (2), never a finding (1).
  ag_gx_program=$1
  shift
  case "$ag_gx_program" in
    /*) ;;
    */*) ag_gx_program=$PWD/$ag_gx_program ;;
  esac
  (
    CDPATH= cd -P -- "$ag_gx_dir" || exit 2
    # Checked again where the scan starts: the directory entered is the one
    # that counts.
    [ -O . ] && [ ! -e .gitleaksignore ] && [ ! -L .gitleaksignore ] || exit 2
    exec "$ag_gx_program" "$@"
  )
}

# $1 labels the scanned input in messages; the rest is the gitleaks
# subcommand and its operands. `stdin` is hook input and runs from the private
# directory of gitleaks_hook_scan_dir; `repo-stdin` is `stdin` over the
# repository's own content and runs here, as `dir` does. Returns 0 clean, 1
# finding, 2 scanner error.
gitleaks_scan() {
  label=$1
  shift
  ag_gs_dir=
  ag_gs_config=$GITLEAKS_CONFIG
  ag_gs_report=
  ag_gs_flags=$GITLEAKS_SCAN_FLAGS
  # A personal exception judges each finding by its rule and exact value, so
  # they come unredacted, in a report in the private run directory.
  if [ -n "${AG_SECRET_EXCEPTIONS:-}" ] && rundir_temp_file >/dev/null; then
    ag_gs_report=$rt_file
    ag_gs_flags=${ag_gs_flags#--redact }
  fi
  case "$1" in
    stdin)
      gitleaks_hook_scan_dir || {
        gitleaks_hook_scan_refusal "$?" "$label"
        return 2
      }
      ag_gs_dir=$GITLEAKS_HOOK_CWD
      ag_gs_config=$GITLEAKS_HOOK_CONFIG
      set -- "$@" "$GITLEAKS_HOOK_INPUT_FLAG"
      ;;
    repo-stdin)
      shift
      set -- stdin "$@"
      ;;
  esac
  ag_gs_ifs=$IFS
  IFS=' '
  set -- "$@" $ag_gs_flags --config "$ag_gs_config" --exit-code 1
  IFS=$ag_gs_ifs
  [ -z "$ag_gs_report" ] || set -- "$@" --report-format json --report-path "$ag_gs_report"
  out=$(mktemp_file) || die "failed to create temp file"
  gitleaks_exec "$ag_gs_dir" "$GITLEAKS_BIN" "$@" >"$out" 2>&1
  status=$?
  if [ -n "$ag_gs_report" ]; then
    ag_gs_covered=1
    [ "$status" -eq 1 ] && personal_secret_covered "$ag_gs_report" && ag_gs_covered=0
    rm -f "$ag_gs_report"
    ag_gs_report=
    if [ "$ag_gs_covered" -eq 0 ]; then
      rm -f "$out"
      return 0
    fi
  fi
  if [ "$status" -eq 0 ]; then
    if [ -s "$out" ]; then
      info "$PROGRAM: gitleaks reported an error while scanning $label"
      sed 's/^/  /' "$out" >&2
      rm -f "$out"
      return 2
    fi
    rm -f "$out"
    return 0
  fi
  if [ "$status" -eq 1 ]; then
    info "$PROGRAM: secret-like value detected in $label"
    sed 's/^/  /' "$out" >&2
    gitleaks_hook_scan_shim_hint "$ag_gs_dir" "$out" finding
    rm -f "$out"
    return 1
  fi
  # A scanner killed by a signal gave no verdict; scan_input_status, which
  # asked for this status, scans the same bytes once more.
  if [ "$status" -gt 128 ] && [ -n "${AG_SCAN_SIGNAL_RETRY:-}" ]; then
    rm -f "$out"
    return "$status"
  fi
  info "$PROGRAM: gitleaks failed while scanning $label"
  sed 's/^/  /' "$out" >&2
  gitleaks_hook_scan_shim_hint "$ag_gs_dir" "$out"
  rm -f "$out"
  return 2
}

# A version manager's shim takes its version from the directory it runs in,
# and hook input is scanned from the private one ($1, empty for a scan of the
# repository). The probe cache gives no key to the shapes of a shim it can
# see. A shim may fail with 1, the status of a finding: the verdict stays a
# finding, and only this line is told apart, by output ($2) that is neither
# empty, as gitleaks leaves it, nor a finding's.
gitleaks_hook_scan_shim_hint() {
  [ -n "$1" ] && [ -z "$GITLEAKS_PROBE_CACHE_KEY" ] || return 0
  if [ "${3:-}" = finding ]; then
    [ -s "$2" ] || return 0
    while IFS= read -r ag_gh_line; do
      case "$ag_gh_line" in Finding:*) return 0 ;; esac
    done <"$2"
  fi
  info "$PROGRAM: hook input is scanned from a private directory, where a gitleaks that takes its version from the project directory (a version manager's shim) finds none; set AGENT_GUARD_GITLEAKS_BIN to the gitleaks executable"
}

AG_LIB_VERSION=3.19.1
