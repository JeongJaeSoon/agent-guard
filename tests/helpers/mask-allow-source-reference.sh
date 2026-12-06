#!/bin/sh
# Test-only reference for tests/mask-allow-source.sh: mask_allow_source and
# mask_allow_acl as they were before mask_allow_source read each node with one
# ls. They ran an ACL subshell, uname, ls and stat for every node. The
# differential test compares the verdicts of both. The CLI never sources this.
# The caller defines file_stat and resolve_path.
ref_mask_allow_acl() (
  case "$(uname -s)" in
    Darwin)
      ma_ls=$(LC_ALL=C ls -lde -- "$1" 2>/dev/null) || exit 2
      case $ma_ls in *'
'*' allow '*) exit 1 ;; esac
      ;;
    *)
      ma_ls=$(LC_ALL=C ls -ld -- "$1" 2>/dev/null) || exit 2
      case ${ma_ls%% *} in ??????????+*) exit 1 ;; esac
      ;;
  esac
  exit 0
)

mask_allow_source_reference() (
  ma_label=${3:-mask-allow-keys.txt}
  ma_unchecked="$ma_label could not be checked"
  # Returns 0 when $1 or a directory above it holds a .git entry.
  ma_git_above() {
    ma_up=$1
    while :; do
      if [ -e "$ma_up/.git" ] || [ -L "$ma_up/.git" ]; then
        return 0
      fi
      [ -n "$ma_up" ] && [ "$ma_up" != / ] || return 1
      ma_up=${ma_up%/*}
    done
  }
  # Sets ma_owner and ma_mode for node $1 after its ACL check, or prints the
  # reason and returns 1. The owner and mode policy stays with each caller.
  ma_node_facts() {
    ref_mask_allow_acl "$1"
    case $? in
      0) ;;
      1) printf '%s' "$ma_acl"; return 1 ;;
      *) printf '%s' "$ma_unchecked"; return 1 ;;
    esac
    ma_stat=$(file_stat access -P "$1")
    ma_owner=${ma_stat%%:*}
    ma_mode=${ma_stat#*:}
    case $ma_owner:$ma_mode in
      :*|*:|*[!0-9:]*|*:*:*) printf '%s' "$ma_unchecked"; return 1 ;;
    esac
  }
  ma_real=$(resolve_path "$1")
  # resolve_path falls back to the name it was given; check that the path is
  # the physical one.
  ma_dir=${ma_real%/*}
  case $ma_real in /*) ;; *) printf '%s' "$ma_unchecked"; exit 1 ;; esac
  ma_dir=$(CDPATH= cd -P -- "${ma_dir:-/}" 2>/dev/null && pwd -P) \
    || { printf '%s' "$ma_unchecked"; exit 1; }
  if [ "${ma_dir%/}/${ma_real##*/}" != "$ma_real" ] || [ -L "$ma_real" ] || [ ! -f "$ma_real" ]; then
    printf '%s' "$ma_unchecked"
    exit 1
  fi
  ma_inside="$ma_label is inside the repository or the working directory"
  # The agent can run a tool from any directory, so the workdir alone cannot
  # tell a HOME that a project setting moved into a repository.
  if ma_git_above "$ma_dir"; then
    printf '%s' "$ma_inside"
    exit 1
  fi
  ma_work=${2:-.}
  ma_work=$(CDPATH= cd -P -- "$ma_work" 2>/dev/null && pwd -P) \
    || { printf '%s' "$ma_unchecked"; exit 1; }
  # Git variables are dropped so the work tree is the one on disk. When git
  # cannot answer inside what looks like a work tree, it is not guessed.
  ma_top=$(cd -- "$ma_work" && unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_CEILING_DIRECTORIES \
    GIT_DISCOVERY_ACROSS_FILESYSTEM && git rev-parse --show-toplevel 2>/dev/null) || ma_top=
  if [ -n "$ma_top" ]; then
    ma_top=$(CDPATH= cd -P -- "$ma_top" 2>/dev/null && pwd -P) \
      || { printf '%s' "$ma_unchecked"; exit 1; }
  elif ma_git_above "$ma_work"; then
    printf '%s' "$ma_unchecked"
    exit 1
  fi
  [ "${4:-}" != tree-only ] || ma_work=
  for ma_root in ${ma_work:+"$ma_work"} ${ma_top:+"$ma_top"}; do
    case $ma_real in
      "${ma_root%/}"/*)
        printf '%s' "$ma_inside"
        exit 1
        ;;
    esac
  done
  ma_uid=$(id -u 2>/dev/null) || { printf '%s' "$ma_unchecked"; exit 1; }
  ma_acl="an access control list on $ma_label or a directory above it lets others write"
  for ma_node in "$ma_real" "$ma_dir"; do
    ma_node_facts "$ma_node" || exit 1
    [ "$ma_owner" = "$ma_uid" ] || {
      printf '%s or its directory is not owned by the current user' "$ma_label"
      exit 1
    }
    case $ma_mode in
      ''|*[!0-7]*) printf '%s' "$ma_unchecked"; exit 1 ;;
      *[2367]|*[2367]?)
        printf '%s or its directory is writable by group or others' "$ma_label"
        exit 1
        ;;
    esac
  done
  # Whoever can rename a directory above could swap the file after this
  # check, so each one belongs to the user or root, and one that others can
  # write is sticky.
  ma_up=$ma_dir
  while [ -n "$ma_up" ] && [ "$ma_up" != / ]; do
    ma_up=${ma_up%/*}
    ma_node=${ma_up:-/}
    ma_node_facts "$ma_node" || exit 1
    if [ "$ma_owner" != "$ma_uid" ] && [ "$ma_owner" != 0 ]; then
      printf 'a directory above %s belongs to another user' "$ma_label"
      exit 1
    fi
    case $ma_mode in
      *[2367]|*[2367]?)
        if [ ! -k "$ma_node" ]; then
          printf 'a directory above %s is writable by group or others' "$ma_label"
          exit 1
        fi
        ;;
    esac
  done
  printf '%s' "$ma_real"
)
