#!/usr/bin/env sh
# agent-guard hook launcher, interface v1 (frozen).
#
#   sh <root>/hooks/launch.sh <host> <hook-subcommand> <host-selected-root>
#
# Every plugin hook manifest command delegates here. That command may run a
# launcher from an older or newer sibling version directory, so this
# interface never changes: exactly three arguments, <host> is claude or codex,
# <hook-subcommand> matches hook-[a-z-]*. Anything else gets the
# infrastructure-failure policy below and nothing is executed.
#
# Invariants (the manifest resolver's, moved here unchanged):
# - A complete host-selected root is authoritative: its bin/agent-guard is
#   executable, its three policy files are readable, and the VERSION embedded
#   in the binary equals the directory name when that name is semver. The
#   binary checks its own bin/lib and reports a file it cannot use in the
#   host's response, which this launcher cannot shape.
# - Only when that root no longer exists (a plugin update deleted it
#   mid-session) is `current` used, if it names a complete semver version,
#   else the highest complete semver sibling. Such a root is complete only
#   when every file of bin/lib that its binary names on the line after
#   VERSION (AG_LIB_FILES) is a readable regular file in a plain bin/lib
#   directory whose last line sets AG_LIB_VERSION to the binary's VERSION.
# - A root that exists but is incomplete is never replaced by a sibling: an
#   interrupted update can leave a higher directory holding only the binary.
# - The hooks whose event carries text to or from the agent (hook-pre-tool,
#   hook-user-prompt, hook-post-tool, hook-post-tool-failure) block when the
#   check cannot run and AGENT_GUARD_INFRA_FAILURE_MODE is unset; the other
#   hooks continue. open and closed apply to every hook, and any other value
#   is read as unset.
# - With no binary, a block exits 2 with the reason every time; continuing
#   warns once per host, session and mode and exits 0. The session comes from
#   AGENT_GUARD_SESSION_ID, else the payload's session_id (jq, or a
#   compact-JSON parse without jq), else the parent PID. A marker that cannot
#   be written still warns. The output of a tool that already ran cannot be
#   withheld here: only the binary knows the shape each tool's output takes.
# - The binary runs with AGENT_GUARD_HOOK_HOST pinned and stdin untouched. For
#   a hook that continues it replaces this shell (exec). For a hook that
#   blocks, this shell stays as its parent: 0 and 2 pass through, any other
#   status is a check that did not finish and becomes exit 2 with the reason,
#   and a TERM, INT or HUP sent to this shell is passed on to the binary.
#
# The whole body is one brace group, so the shell parses the entire file
# before running any of it: a truncated or half-replaced launcher fails as a
# syntax error instead of running a prefix of the policy.
{
# AGENT_GUARD_HOOK_TIMING=on appends one tab-separated record to a
# hook-timing day file in the agent-guard state directory for each call of a hook
# that blocks when its check cannot run (this shell stays to see it end); a
# hook handed over with exec is not timed. The record is format 2: end time
# in Unix seconds, host, hook subcommand, the path that ran (shell, native, or
# none when no binary ran), the exit status the host sees, wall milliseconds
# from the policy decision below, and the tool name. Format 1 had no tool
# name. This shell reads the input only for the native core (see
# AGENT_GUARD_NATIVE_HOOKS below), so the tool is named only for a call whose
# input it saved for that core, and is - for every other call.
# With AGENT_GUARD_NATIVE_HOOKS=ab every record is format 3, which adds two
# fields: the arm (n when the core ran, s when the call was picked to skip
# it, - when no arm was picked) and the core's answer from the first 64 bytes
# of its trace: the first line that is not helper (allow, or defer and a
# reason code), after "helper " when helper lines came before it (the
# gitleaks helper ran), keeping only a-z, 0-9, space and -. On arm s a
# PreToolUse Bash call has the core run once more after the end sample (see
# timing_shadow), so its record carries the reason too. The reason is - when
# the core did not run, wrote nothing, or AGENT_GUARD_NATIVE_TRACE was
# already set.
# Nothing else from the payload, and nothing from the command line or the
# plugin root, is written.
# Records go to one file per UTC day, hook-timing-YYYY-MM-DD.log, whose first
# line is W, the time the file started, and the time since which no record
# has been removed (see timing_start). A day takes at most 16 MiB; past that
# it ends with one X line and the time. A background writer appends the
# record, so the exit never waits for it; writing is best effort and never
# changes the exit status. Any other value turns it off.
now_ms() {
  n=$(date +%s%N 2>/dev/null) || n=
  case "$n" in
    ""|*[!0-9]*) ;;
    *) [ "${#n}" -lt 16 ] || { printf '%s\n' "${n%??????}"; return 0; } ;;
  esac
  perl -MTime::HiRes=time -e 'printf "%d\n", time * 1000' 2>/dev/null
}
timing=0
t0=
ti=
narm=
ntf=
nti=
case "${AGENT_GUARD_HOOK_TIMING:-}" in
  on) timing=1 ;;
esac
# timing_log PATH STATUS. The directory checks are the ones the CLI applies to
# its caches: absolute, no control character, reached without a symlink, and
# a 0700 directory the current user owns.
timing_log() {
  [ "$timing" -eq 1 ] || return 0
  # Nothing here runs a command: a slow clock or a stalled state directory
  # cannot hold up a verdict already made. The writer takes the end sample as
  # its first step, so the duration includes its own start (about a fork).
  timing_write "$1" "$2" </dev/null >/dev/null 2>&1 &
}
timing_write() {
  t1=$(now_ms)
  [ "$narm" != s ] || [ -z "$nti" ] || timing_shadow
  tp=$1
  ts=$2
  tt=
  [ -z "$ti" ] || tt=$(timing_tool)
  [ -n "$tt" ] || tt=-
  tq=
  [ -z "$nti" ] || tq=$(timing_reason)
  [ -n "$tq" ] || tq=-
  # Both samples come from the real-time clock (sh has no monotonic one); a
  # clock stepped back during the call leaves the duration unknown.
  tw=-
  case "$t0:$t1" in
    :*|*:|*[!0-9:]*) ;;
    *) [ "$t1" -lt "$t0" ] || tw=$((t1 - t0)) ;;
  esac
  case "$t1" in
    ""|*[!0-9]*) te=$(date +%s 2>/dev/null) ;;
    *) te=${t1%???} ;;
  esac
  case "$te" in
    ""|*[!0-9]*) return 0 ;;
  esac
  # The CLI's plain_absolute_path, before anything is created: absolute, no
  # control character, no empty, . or .. component, and no symlink on the way.
  tg=${XDG_STATE_HOME:-${HOME:-}/.local/state}/agent-guard
  case "$tg" in
    /*) ;;
    *) return 0 ;;
  esac
  case "$tg" in *[[:cntrl:]]*) return 0 ;; esac
  ta=
  tr=${tg#/}
  while [ -n "$tr" ]; do
    tc=${tr%%/*}
    case "$tc" in ''|.|..) return 0 ;; esac
    ta=$ta/$tc
    [ ! -L "$ta" ] || return 0
    case "$tr" in
      */*) tr=${tr#*/} ;;
      *) tr= ;;
    esac
  done
  [ -d "$tg" ] || (umask 077; mkdir -p "$tg") 2>/dev/null || return 0
  # Check and write from inside the directory, so the writes stay in the
  # directory that passed the checks even if an ancestor is renamed after.
  (
    cd -P "$tg" 2>/dev/null || exit 0
    # test -O is in dash, bash, ksh and busybox; a shell without it writes
    # nothing.
    # shellcheck disable=SC3067
    [ "$(pwd -P)" = "$tg" ] && [ -O . ] || exit 0
    timing_ls . || exit 0
    case "$tm" in
      drwx------|drwx------[@.]) ;;
      *) exit 0 ;;
    esac
    # One writer at a time: the lock covers the file checks, the retention and
    # the append. A writer waits about three seconds for it, then drops its
    # record. A lock older than a minute was left by a killed writer.
    tn=0
    until mkdir hook-timing.lock 2>/dev/null; do
      tn=$((tn + 1))
      if [ "$tn" -ge 60 ]; then
        # Breaking takes a second lock and looks at the age again inside it,
        # so two writers that both saw a stale lock cannot remove a new one.
        # A breaker killed while it held the second lock left it behind.
        if [ -n "$(find hook-timing.break -prune -mmin +1 2>/dev/null)" ]; then
          rmdir hook-timing.break
        fi
        mkdir hook-timing.break 2>/dev/null || exit 0
        if [ -n "$(find hook-timing.lock -prune -mmin +1 2>/dev/null)" ]; then
          rmdir hook-timing.lock
        fi
        rmdir hook-timing.break
        mkdir hook-timing.lock 2>/dev/null && break
        exit 0
      fi
      sleep 0.05 || sleep 1
    done
    trap 'rmdir hook-timing.lock' EXIT
    umask 077
    timing_day $((te / 86400))
    tf=hook-timing-$tdate.log
    if [ ! -e "$tf" ] && [ ! -L "$tf" ]; then
      timing_start "$tf" || exit 0
    fi
    timing_file_ok "$tf" || exit 0
    # A record is under 200 bytes (the host, hook, tool and reason are
    # bounded), so the day stays within 16 MiB with its X line.
    if [ "$tz" -lt 16776192 ] && [ -n "$narm" ]; then
      printf '3\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$te" "$host" "$sub" "$tp" "$ts" "$tw" "$tt" "$narm" "$tq" >>"$tf"
    elif [ "$tz" -lt 16776192 ]; then
      printf '2\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$te" "$host" "$sub" "$tp" "$ts" "$tw" "$tt" >>"$tf"
    else
      case $(tail -n 1 "$tf") in
        X"	"*) ;;
        *) printf 'X\t%s\n' "$te" >>"$tf" ;;
      esac
    fi
  ) 2>/dev/null || :
}
# timing_day DAYS: sets tdate (YYYY-MM-DD) and tymd (YYYYMMDD) for a count of
# days since 1970-01-01, in shell arithmetic so a record starts no process
# for it (civil_from_days, after Howard Hinnant).
timing_day() {
  t_z=$(($1 + 719468))
  t_e=$((t_z / 146097))
  t_o=$((t_z - t_e * 146097))
  t_y=$(((t_o - t_o / 1460 + t_o / 36524 - t_o / 146096) / 365))
  t_o=$((t_o - (365 * t_y + t_y / 4 - t_y / 100)))
  t_p=$(((5 * t_o + 2) / 153))
  t_d=$((t_o - (153 * t_p + 2) / 5 + 1))
  t_m=$((t_p < 10 ? t_p + 3 : t_p - 9))
  t_y=$((t_y + t_e * 400 + (t_m <= 2)))
  [ "$t_m" -ge 10 ] || t_m=0$t_m
  [ "$t_d" -ge 10 ] || t_d=0$t_d
  tdate=$t_y-$t_m-$t_d
  tymd=$t_y$t_m$t_d
}
# timing_start FILE (inside the state directory, under the lock, for a day
# file that does not exist yet): removes the day files older than the 13 days
# before this one, then the oldest others while they hold over 48 MiB, so
# 14 days of at most 16 MiB each stay within 64 MiB. Files are removed only
# here, when a day starts. The new file's W line holds the time this record
# ends (te) and the time since which every record is kept: carried from the
# newest earlier day when nothing was removed, otherwise the start of the
# oldest day that remains (te when none does, or a W line cannot be read).
timing_start() {
  t_t=$1
  timing_day $((te / 86400 - 13))
  t_cut=$tymd
  t_del=0
  t_all=0
  t_kept=
  for t_f in hook-timing-[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9].log; do
    [ -f "$t_f" ] && [ ! -L "$t_f" ] || continue
    t_n=${t_f#hook-timing-}
    t_n=${t_n%.log}
    t_n=${t_n%%-*}${t_n#*-}
    t_n=${t_n%%-*}${t_n#*-}
    if [ "$t_n" -lt "$t_cut" ]; then
      rm -f "$t_f" && t_del=1
      continue
    fi
    # shellcheck disable=SC2046 # BSD wc pads the count with blanks
    set -- $(wc -c <"$t_f")
    case ${1:-} in ""|*[!0-9]*) return 1 ;; esac
    t_all=$((t_all + $1))
    t_kept="$t_kept $1:$t_f"
  done
  for t_f in $t_kept; do
    [ "$t_all" -gt 50331648 ] || break
    rm -f "${t_f#*:}" || return 1
    t_del=1
    t_all=$((t_all - ${t_f%%:*}))
    t_kept=${t_kept#* "$t_f"}
  done
  t_since=$te
  # shellcheck disable=SC2086 # one word per kept file
  set -- $t_kept
  if [ "$#" -gt 0 ]; then
    if [ "$t_del" -eq 1 ]; then
      t_f=${1#*:}
    else
      # The loop leaves t_f at the last, newest, word.
      for t_f do :; done
      t_f=${t_f#*:}
    fi
    t_w='' t_s='' t_k='' t_x=''
    IFS='	' read -r t_w t_s t_k t_x <"$t_f" || :
    case $t_w:$t_s:$t_k:$t_x in
      W:[0-9]*:[0-9]*:)
        case $t_s$t_k in *[!0-9]*) ;; *)
          if [ "$t_del" -eq 1 ]; then t_since=$t_s; else t_since=$t_k; fi
          [ "$t_since" -le "$te" ] || t_since=$te
          ;;
        esac
        ;;
    esac
  fi
  timing_ready "$t_t" || return 1
  printf 'W\t%s\t%s\n' "$te" "$t_since" >>"$t_t"
}
# timing_tool: prints the tool the saved input names, which native_run left
# open on fd 6: the first "tool_name" in its first 4096 bytes, when the whole
# value is there and is a plain name of at most 64 bytes, as in the compact
# JSON the host writes. Prints nothing otherwise. The writer calls it in a
# command substitution, so the locale is set there alone.
timing_tool() {
  LC_ALL=C
  export LC_ALL
  th=$(dd bs=4096 count=1 <&6 2>/dev/null) || return 0
  case "$th" in
    *\"tool_name\":\"*\"*) ;;
    *) return 0 ;;
  esac
  th=${th#*\"tool_name\":\"}
  th=${th%%\"*}
  case "$th" in
    ""|*[!A-Za-z0-9_.-]*) return 0 ;;
  esac
  [ "${#th}" -gt 64 ] || printf %s "$th"
}
# timing_reason: prints the core's answer from the trace file native_run left
# open on fd 7, as the header describes. The core writes a helper line when the
# gitleaks helper ran, before its answer.
timing_reason() {
  LC_ALL=C
  export LC_ALL
  tq=$(dd bs=64 count=1 <&7 2>/dev/null) || return 0
  tk=
  while :; do
    case "$tq" in
      helper"
"*) tq=${tq#helper?}; tk=helper ;;
      *) break ;;
    esac
  done
  tl=${tq%%"
"*}
  printf %s "$tk${tk:+${tl:+ }}$tl" | tr -cd 'a-z0-9 -'
}
# timing_shadow (the writer, arm s): runs the core on the unread copy of the
# input that native_run left open on fd 4, with the trace file, after the end
# sample, so the record carries the core's reason while the call's duration,
# answer and exit do not wait for it. The call is a Bash one the core never
# answers, which it defers before it reads or changes any state; its output
# and status are dropped, and it is killed at the launcher's 3-second deadline.
timing_shadow() {
  AGENT_GUARD_NATIVE_TRACE=$ntf "$nb" "$nr" "$host" "$sub" <&4 4<&- 6<&- 7<&- &
  tx=$!
  (sleep 3 && kill -KILL "$tx") 4<&- 6<&- 7<&- &
  ty=$!
  wait "$tx"
  kill "$ty"
  rm -f "$ntf"
}
# timing_ready FILE (inside the state directory, under the lock): creates
# FILE as a private file and sets tz to its size. It is created with an
# explicit 0600, since a default ACL on the directory can widen a new file past
# the umask (chmod also closes the ACL mask).
timing_ready() {
  (set -C; : >"$1") || return 1
  chmod 600 "$1" || return 1
  timing_file_ok "$1"
}
# timing_file_ok FILE: a regular 0600 file with one link that the current
# user owns; sets tz to its size in bytes (wc, since GNU ls scales its size
# column by LS_BLOCK_SIZE).
timing_file_ok() {
  timing_ls "$1" || return 1
  case "$tm:$tn" in
    -rw-------:1|-rw-------[@.]:1) ;;
    *) return 1 ;;
  esac
  # shellcheck disable=SC3067
  [ -O "$1" ] || return 1
  # shellcheck disable=SC2046 # BSD wc pads the count with blanks
  set -- $(wc -c <"$1" 2>/dev/null)
  case "${1:-}" in
    ""|*[!0-9]*) return 1 ;;
  esac
  tz=$1
}
# timing_ls PATH: sets tm (mode) and tn (links), and fails on an ACL, which
# can open a private mode to others. BSD ls -e lists ACL entries on extra
# lines (and shows @ over +); GNU and busybox ls have no -e, and GNU marks an
# ACL with +, which no accepted mode has.
timing_ls() {
  tv=$(ls -lnde "$1" 2>/dev/null) || tv=$(ls -lnd "$1" 2>/dev/null) || return 1
  case "$tv" in
    *"
"*) return 1 ;;
  esac
  # shellcheck disable=SC2086 # split the line into its fields
  set -- $tv
  tm=${1:-}
  tn=${2:-}
}
host=${1-}
sub=${2-}
r=${3-}
args_ok=1
[ "$#" -eq 3 ] || args_ok=0
root_var=
case "$host" in
  claude) root_var=CLAUDE_PLUGIN_ROOT ;;
  codex) root_var=PLUGIN_ROOT ;;
  *) args_ok=0 ;;
esac
case "$sub" in
  hook-*)
    case "${sub#hook-}" in
      *[!abcdefghijklmnopqrstuvwxyz-]*) args_ok=0 ;;
    esac
    ;;
  *) args_ok=0 ;;
esac

# Text crosses the agent boundary in these events, so they block unless the
# mode says open. An unrecognised mode is read as unset.
text=0
case "$sub" in
  hook-pre-tool|hook-user-prompt|hook-post-tool|hook-post-tool-failure) text=$args_ok ;;
esac
# The open policy counts only when the user's own settings file names it (the
# binary's personal_settings_apply): a repository's project settings can set
# the environment. closed from either one stands.
ifm=${AGENT_GUARD_INFRA_FAILURE_MODE:-}
case $ifm in
  closed) ;;
  *)
    ifm=
    s=${HOME:+$HOME/.config/agent-guard/settings}
    if [ -n "$s" ] && [ -f "$s" ] && [ -O "$s" ] && [ -r "$s" ]; then
      while IFS= read -r l || [ -n "$l" ]; do
        case $l in
          AGENT_GUARD_INFRA_FAILURE_MODE=open) ifm=open ;;
          AGENT_GUARD_INFRA_FAILURE_MODE=closed) ifm=closed; break ;;
        esac
      done <"$s"
    fi
    ;;
esac
case $ifm in
  open|closed)
    mode=$ifm
    because="AGENT_GUARD_INFRA_FAILURE_MODE=$mode"
    ;;
  *)
    if [ "$text" -eq 1 ]; then
      mode=closed
      because='the secret scan did not run (the default when AGENT_GUARD_INFRA_FAILURE_MODE is unset)'
    else
      mode=open
      because='AGENT_GUARD_INFRA_FAILURE_MODE=open'
    fi
    ;;
esac
unchecked=
case "$mode" in
  closed)
    action=blocking
    case "$sub" in
      hook-post-tool|hook-post-tool-failure)
        unchecked='; the tool output was not checked and could not be withheld' ;;
    esac
    ;;
  *) action=continuing ;;
esac
# Only a call this shell stays to see end is timed: a hook that blocks when
# its check cannot run. Every other call reads no clock and runs as without
# timing.
if [ "$timing" -eq 1 ] && [ "$mode" = closed ] && [ "$text" -eq 1 ]; then
  t0=$(now_ms)
  [ "${AGENT_GUARD_NATIVE_HOOKS:-}" != ab ] || narm=-
else
  timing=0
fi

semver() {
  case ${1:-} in ""|*[!0-9.]*) return 1 ;; esac
  o=$IFS
  IFS=.
  # shellcheck disable=SC2086 # split on IFS=. into major, minor, patch
  set -- $1
  IFS=$o
  [ "$#" -eq 3 ] && [ -n "$1" ] && [ -n "$2" ] && [ -n "$3" ]
}

root_ok() {
  q=$1
  e=${2:-}
  z="$q/bin/agent-guard"
  [ -x "$z" ] && [ -r "$q/config/gitleaks.toml" ] \
    && [ -r "$q/config/deny-read-paths.txt" ] \
    && [ -r "$q/config/deny-bash-patterns.txt" ] || return 1
  u=
  f=
  while IFS= read -r l; do
    case "$l" in VERSION=*) u=${l#VERSION=}; IFS= read -r f || f=; break ;; esac
  done <"$z"
  [ -n "$u" ] && { [ -z "$e" ] || [ "$u" = "$e" ]; } || return 1
  [ -n "${3:-}" ] || return 0
  case "$f" in AG_LIB_FILES=*) ;; *) return 0 ;; esac
  f=${f#AG_LIB_FILES=}
  f=${f#\'}
  f=${f%\'}
  case "$f" in *[!a-z0-9.\ -]*) return 1 ;; esac
  [ -d "$q/bin/lib" ] && [ ! -L "$q/bin/lib" ] || return 1
  set --
  for n in $f; do
    [ -f "$q/bin/lib/$n" ] && [ ! -L "$q/bin/lib/$n" ] && [ -r "$q/bin/lib/$n" ] && [ -s "$q/bin/lib/$n" ] || return 1
    set -- "$@" "$q/bin/lib/$n"
  done
  [ "$#" -gt 0 ] || return 0
  # Each file's last line names this release, as the CLI requires.
  awk -v w="AG_LIB_VERSION=$u" 'FNR == 1 && NR > 1 && p != w { b = 1; exit } { p = $0 } END { exit b || p != w }' "$@" </dev/null
}

# Policy packs (#744) are read only by the binary. With one installed, or a
# policy directory that cannot be listed, a PreToolUse call that no binary can
# check blocks even under the open policy, and the native core is not offered
# the call. These two directories and this function are the binary's own, line
# for line (tests/policy-packs.sh compares them), and run shell tests only.
AG_POLICY_ORG_DIR_DARWIN='/Library/Application Support/agent-guard/policies'
AG_POLICY_ORG_DIR=/etc/agent-guard/policies
policy_packs_present() {
  for ag_pp_dir in "$AG_POLICY_ORG_DIR_DARWIN" "$AG_POLICY_ORG_DIR" \
      ${HOME:+"$HOME/.config/agent-guard/policies"}; do
    if [ -e "$ag_pp_dir" ] || [ -L "$ag_pp_dir" ]; then
      { [ -d "$ag_pp_dir" ] && [ -r "$ag_pp_dir" ] && [ -x "$ag_pp_dir" ]; } || return 0
      for ag_pp_file in "$ag_pp_dir"/*.json; do
        if [ -e "$ag_pp_file" ] || [ -L "$ag_pp_file" ]; then return 0; fi
      done
    else
      # The nearest directory above that exists must be searchable, or it
      # hides whether the policy directory is there.
      ag_pp_up=${ag_pp_dir%/*}
      while [ -n "$ag_pp_up" ]; do
        if [ -d "$ag_pp_up" ]; then
          [ -x "$ag_pp_up" ] || return 0
          break
        fi
        # A relative path ends at its first name, which %/* would keep.
        case $ag_pp_up in */*) ag_pp_up=${ag_pp_up%/*} ;; *) break ;; esac
      done
    fi
  done
  return 1
}

# The native core reads no personal settings file, so one, or a link where it
# would be, leaves the call to the binary.
settings_file_present() {
  [ -e "${HOME:-/}/.config/agent-guard/settings" ] || [ -L "${HOME:-/}/.config/agent-guard/settings" ]
}

x=
if [ "$args_ok" -eq 1 ] && [ -n "$r" ]; then
  b=${r%/*}
  v=${r##*/}
  semver "$v" || v=
  if root_ok "$r" "$v"; then
    x="$r/bin/agent-guard"
  elif [ ! -e "$r" ]; then
    c="$b/current"
    t=
    [ -L "$c" ] && t=$(readlink "$c" 2>/dev/null) || :
    if semver "$t" && root_ok "$c" "$t" lib; then
      x="$c/bin/agent-guard"
    else
      x=$(for z in "$b"/*/bin/agent-guard; do
        [ -x "$z" ] || continue
        q=${z%/bin/agent-guard}
        v=${q##*/}
        semver "$v" || continue
        root_ok "$q" "$v" lib || continue
        printf '%s\t%s\n' "$v" "$z"
      done | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1 | cut -f 2-)
    fi
  fi
fi

if [ ! -x "$x" ]; then
  p=
  while IFS= read -r line || [ -n "$line" ]; do p=$p$line; done
  if [ "$args_ok" -ne 1 ]; then
    # No trustworthy host to key a marker on: say why on every call.
    echo "agent-guard: hook launcher was called with an unsupported host or hook subcommand; $action because $because" >&2
    [ "$mode" = closed ] && { timing_log none 2; exit 2; }
    timing_log none 0
    exit 0
  fi
  if [ "$mode" = open ] && [ "$sub" = hook-pre-tool ] && policy_packs_present; then
    echo "agent-guard: $root_var env not set, selected root was incomplete, or no installed binary was found; blocking because a policy pack is installed; reinstall or update the agent-guard plugin, then restart the host" >&2
    exit 2
  fi
  # Same default as the CLI's warning_root: sh has no UID variable.
  d=${AGENT_GUARD_WARNING_DIR:-${TMPDIR:-/tmp}/agent-guard-warnings-$(id -u 2>/dev/null || echo user)}
  i=${AGENT_GUARD_SESSION_ID:-}
  if [ -z "$i" ] && command -v jq >/dev/null 2>&1; then
    i=$(printf %s "$p" | jq -r ".session_id // empty" 2>/dev/null)
  fi
  if [ -z "$i" ]; then
    case "$p" in
      *\"session_id\":\"*)
        i=${p#*\"session_id\":\"}
        i=${i%%\"*}
        case "$i" in ""|*[!A-Za-z0-9._:-]*) i= ;; esac
        ;;
    esac
  fi
  if [ -n "$i" ]; then
    i=$(printf %s "$i" | cksum)
  else
    i=ppid-${PPID:-0}
  fi
  k="$d/manifest-$host-$i-$mode"
  warn=1
  # Nothing is executed after this point, so the private umask stays local.
  umask 077
  if [ "$mode" = open ] && mkdir -p "$d" 2>/dev/null; then
    # Only an existing marker proves this session already warned.
    (set -C; : >"$k") 2>/dev/null || { [ -e "$k" ] && warn=0; }
  fi
  [ "$warn" -eq 0 ] || echo "agent-guard: $root_var env not set, selected root was incomplete, or no installed binary was found$unchecked; $action because $because; reinstall or update the agent-guard plugin, then restart the host" >&2
  [ "$mode" = closed ] && { timing_log none 2; exit 2; }
  timing_log none 0
  exit 0
fi

AGENT_GUARD_HOOK_HOST=$host
export AGENT_GUARD_HOOK_HOST
# A hook handed over with exec is not timed, so timing never changes how a
# hook ends.
# With a policy pack installed, an open PreToolUse call is watched too: a
# binary that does not start or ends without an answer must not let it pass.
if [ "$mode" = open ] && [ "$sub" = hook-pre-tool ] && policy_packs_present; then
  because='a policy pack is installed'
else
  [ "$mode" = closed ] && [ "$text" -eq 1 ] || exec "$x" "$sub"
fi

# This shell stays to see how the binary ends. A background command reads
# /dev/null unless its input is another descriptor, hence 3.
got=
child=
trap 'got=1; [ -z "$child" ] || kill -TERM "$child" 2>/dev/null' TERM INT HUP
exec 3<&0
# AGENT_GUARD_NATIVE_HOOKS unset, empty or on first offers the call to the
# native core packaged beside the binary, on macOS arm64 when its shipped
# checksum matches. The core answers only an allow it can prove the binary
# would give; for anything else it exits 3 without output or state change,
# and the binary runs as usual. The input is saved once in a private run directory (mktemp
# -d, mode 700, a 600 file created with noclobber), opened twice, and removed
# before the core starts, so the binary reads its own unread copy; a leftover
# is removed by the CLI's run-directory reaping, and one that cannot be
# removed at once is reported and the binary answers. Input that cannot be saved
# before any of it is read leaves the call to the binary; a save that fails
# partway blocks, since the input is gone. A core that crashes, or has not
# ended within 3 seconds, is stopped and the binary runs. A PreToolUse call
# the core never answers goes to the binary once its input is saved, without
# starting the core. off, or any value but on and ab, runs no extra command.
# AGENT_GUARD_NATIVE_HOOKS=ab is on, except that a timed call (see
# AGENT_GUARD_HOOK_TIMING) whose start millisecond is odd skips the core once
# its input is saved, as a deferral would, so each record compares the two
# paths on the same kind of call. Under ab a PreToolUse Bash call, which the
# core always defers, is offered to it too. A timed call that runs the core passes it a
# private trace file (mktemp, removed once the core ends) as
# AGENT_GUARD_NATIVE_TRACE, unless that is already set, for the record's
# reason.
native_run() {
  # Only macOS arm64 has a core, but a release tag carries it to every
  # platform, so elsewhere the binary answers before any input is saved. A
  # core that still cannot start is a failed core, and the binary runs.
  nr=${x%/bin/agent-guard}
  nb="$nr/libexec/agent-guard-hook"
  [ -f "$nb" ] && [ ! -L "$nb" ] && [ -x "$nb" ] \
    && [ -f "$nb.sha256" ] && [ ! -L "$nb.sha256" ] || return 0
  case $(uname -sm 2>/dev/null) in
    'Darwin arm64') ;;
    *) return 0 ;;
  esac
  ne=
  IFS= read -r ne <"$nb.sha256" || return 0
  na=$(cd "$nr/libexec" 2>/dev/null && { sha256sum agent-guard-hook || shasum -a 256 agent-guard-hook; } 2>/dev/null) || return 0
  [ -n "$ne" ] && [ "$na" = "$ne" ] || return 0
  # The binary reads its input without cat; without one, stdin stays unread.
  command -v cat >/dev/null 2>&1 || return 0
  nd=$(umask 077; mktemp -d "${TMPDIR:-/tmp}/agent-guard-run.$$.XXXXXX" 2>/dev/null) || return 0
  case "$nd" in
    /*) [ -d "$nd" ] && [ ! -L "$nd" ] || return 0 ;;
    *) rmdir "$nd" 2>/dev/null; return 0 ;;
  esac
  # A file that cannot be created leaves stdin unread for the binary; once cat
  # has read from it, only the saved copy can replay it, so a failure blocks.
  # In the background, as child, so a stop before the host closes stdin ends
  # the copy instead of waiting for it.
  (umask 077; set -C; { command : >"$nd/input"; } 2>/dev/null || exit 125; exec cat >>"$nd/input") <&3 2>/dev/null &
  child=$!
  [ -z "$got" ] || kill -TERM "$child" 2>/dev/null
  wait "$child" 2>/dev/null
  ns=$?
  [ -z "$got" ] || { wait "$child" 2>/dev/null; ns=143; }
  child=
  if [ -n "$got" ]; then
    rm -f "$nd/input" 2>/dev/null
    rmdir "$nd" 2>/dev/null
    [ ! -e "$nd/input" ] || echo "agent-guard: the hook input saved for the native check could not be removed from $nd; delete that directory, and set AGENT_GUARD_NATIVE_HOOKS=off if this repeats" >&2
    echo "agent-guard: the hook was stopped before it finished its check$unchecked; blocking because $because" >&2
    timing_log native 2
    exit 2
  fi
  if [ "$ns" -eq 125 ]; then
    rm -f "$nd/input" 2>/dev/null
    rmdir "$nd" 2>/dev/null
    return 0
  fi
  if [ "$ns" -ne 0 ] || [ ! -f "$nd/input" ] || [ -L "$nd/input" ] \
      || ! { command exec 4<"$nd/input" 5<"$nd/input"; } 2>/dev/null; then
    rm -f "$nd/input" 2>/dev/null
    rmdir "$nd" 2>/dev/null
    [ ! -e "$nd/input" ] || echo "agent-guard: the hook input saved for the native check could not be removed from $nd; delete that directory, and set AGENT_GUARD_NATIVE_HOOKS=off if this repeats" >&2
    echo "agent-guard: the hook input could not be saved for the native check$unchecked; blocking because $because; retry the call, or set AGENT_GUARD_NATIVE_HOOKS=off if it keeps failing" >&2
    timing_log native 2
    exit 2
  fi
  # The core answers a PreToolUse call only for Read, Write and Edit
  # (parse_call in native/hook-core/src/main.rs) and leaves every other tool,
  # Bash included, to the binary. A JSON parser reads one of those names only
  # from "Read", "Write" or "Edit" as written or from a string with a \u00
  # escape, so input without any of them skips the core. A grep that fails or
  # is missing leaves the call to the core. Under ab such a call is still
  # offered, for the record's reason (nq), when it holds "tool_name":"Bash" as
  # the host's compact JSON writes it: the core defers it before it reads or
  # changes any state.
  nk=
  nq=
  if [ "$sub" = hook-pre-tool ]; then
    LC_ALL=C grep -F -q -e '"Read"' -e '"Write"' -e '"Edit"' -e '\u00' "$nd/input" 2>/dev/null
    [ "$?" -ne 1 ] || nk=1
    if [ -n "$nk" ] && [ "${AGENT_GUARD_NATIVE_HOOKS:-}" = ab ] \
        && LC_ALL=C grep -F -q -e '"tool_name":"Bash"' "$nd/input" 2>/dev/null; then
      nk=
      nq=1
    fi
  fi
  # A third reader, for the timing writer alone: every command this shell
  # starts closes it.
  if [ "$timing" -eq 1 ] && { command exec 6<"$nd/input"; } 2>/dev/null; then ti=1; fi
  rm -f -d "$nd/input" "$nd" 2>/dev/null
  if [ -e "$nd/input" ] || [ -L "$nd/input" ]; then
    # The input stays on disk: no native answer, and the user is told.
    exec 4<&- 3<&5 5<&-
    echo "agent-guard: the hook input saved for the native check could not be removed from $nd; delete that directory, and set AGENT_GUARD_NATIVE_HOOKS=off if this repeats" >&2
    return 0
  fi
  # Under ab such a call picks no arm: it is not offered to the core.
  if [ -n "$nk" ]; then
    exec 4<&- 3<&5 5<&-
    return 0
  fi
  if [ "$narm" = - ]; then
    narm=n
    case "$t0" in *[13579]) narm=s ;; esac
    if [ "$narm" = s ] && [ -z "$nq" ]; then
      exec 4<&- 3<&5 5<&-
      return 0
    fi
    if [ -z "${AGENT_GUARD_NATIVE_TRACE+set}" ]; then
      ntf=$(mktemp "${TMPDIR:-/tmp}/agent-guard-trace.XXXXXX" 2>/dev/null) || ntf=
      case "$ntf" in
        /*) [ -f "$ntf" ] && [ ! -L "$ntf" ] && { command exec 7<"$ntf"; } 2>/dev/null && nti=1 ;;
      esac
      if [ -z "$nti" ] && [ -n "$ntf" ]; then
        rm -f "$ntf" 2>/dev/null
        ntf=
      fi
    fi
    # Arm s leaves fd 4, an unread copy, for timing_shadow in the writer.
    if [ "$narm" = s ]; then
      if [ -n "$nti" ]; then exec 3<&5 5<&-; else exec 4<&- 3<&5 5<&-; fi
      return 0
    fi
  fi
  if [ -n "$nti" ]; then
    AGENT_GUARD_NATIVE_TRACE=$ntf "$nb" "$nr" "$host" "$sub" <&4 3<&- 4<&- 5<&- 6<&- 7<&- &
  else
    "$nb" "$nr" "$host" "$sub" <&4 3<&- 4<&- 5<&- 6<&- &
  fi
  child=$!
  # KILL: a core that inherited an ignored TERM still stops at the deadline.
  (sleep 3 && kill -KILL "$child") >/dev/null 2>&1 </dev/null 3<&- 4<&- 5<&- 6<&- 7<&- &
  nw=$!
  [ -z "$got" ] || kill -KILL "$child" 2>/dev/null
  # The shell's report of a core that died by a signal is not for the host.
  wait "$child" 2>/dev/null
  s=$?
  [ -z "$got" ] || { wait "$child" 2>/dev/null; s=143; }
  kill "$nw" 2>/dev/null
  # The timing writer reads the trace from fd 7.
  [ -z "$nti" ] || rm -f "$ntf" 7<&- 2>/dev/null
  child=
  exec 4<&-
  if [ -n "$got" ]; then
    exec 5<&-
    echo "agent-guard: the hook was stopped before it finished its check$unchecked; blocking because $because" >&2
    timing_log native 2
    exit 2
  fi
  case "$s" in 0|2) timing_log native "$s"; exit "$s" ;; esac
  exec 3<&5 5<&-
}
case "${AGENT_GUARD_NATIVE_HOOKS:-on}:$host:$sub" in
  on:claude:hook-pre-tool|ab:claude:hook-pre-tool) policy_packs_present || settings_file_present || native_run ;;
  # A pack decides PreToolUse alone; after a tool it adds exceptions only for
  # the file a file tool wrote, which the core leaves to the binary.
  on:claude:hook-user-prompt|on:codex:hook-user-prompt|on:claude:hook-post-tool) settings_file_present || native_run ;;
  ab:claude:hook-user-prompt|ab:codex:hook-user-prompt|ab:claude:hook-post-tool) settings_file_present || native_run ;;
esac
"$x" "$sub" <&3 3<&- 4<&- 6<&- 7<&- &
child=$!
exec 3<&-
[ -z "$got" ] || kill -TERM "$child" 2>/dev/null
wait "$child"
s=$?
# A trapped signal ends that wait early; this one collects the binary.
[ -z "$got" ] || { wait "$child" 2>/dev/null; s=143; }
case "$s" in 0|2) timing_log shell "$s"; exit "$s" ;; esac
echo "agent-guard: the hook ended with status $s before it finished its check$unchecked; blocking because $because; retry the call, and reinstall or update the agent-guard plugin if it keeps failing" >&2
timing_log shell 2
exit 2
}
