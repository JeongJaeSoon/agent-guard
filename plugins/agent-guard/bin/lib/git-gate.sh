# shellcheck shell=sh
# A code module of bin/agent-guard, which sources it before dispatch: the
# git commit/push gate of a Bash command: reading git through wrappers,
# aliases, config and environment, the fallback scan of what cannot be
# parsed, and the staged scan of what a commit would take. Sourcing it
# defines functions only (tests/lib-files.sh). The last line names its
# release.

# The records of $1 for the commit/push gate: git_command_records in gate
# mode, where the code of each command substitution inside a quoted word, as
# in `echo "$(git commit)"`, runs in a ( ) subshell placed before the command
# that word belongs to. Code that cannot be read back runs as a command only
# run time knows.
git_gate_records() (
  set -f
  gate_records=$(git_gate_code_records "$1") || producer_signal_mark "$?"
  case "$gate_records" in
    *'
3['*) ;;
    *)
      printf '%s\n' "$gate_records"
      exit 0
      ;;
  esac
  # A here-document body in `3[` and `3]` is text unless a command of the
  # line may run what it wrote: a shell, a wrapper, a name only run time
  # knows, or a command whose file name another word of the line also names,
  # as the file a here-document is written to is, whether the command is
  # called by a path or, from a PATH directory, by that name alone. The command is the first word
  # of a segment past any reserved word (`do`, `then`, `if`). Code a shell or
  # a git alias runs (gate_child_code) may follow a script the outer line
  # wrote.
  printf '%s\n' "$gate_records" | LC_ALL=C awk -v runner="${gate_child_code:-0}" "$AWK_RECORD_SEPARATOR"'
    # printf writes a line even for empty records: no line means it died.
    END { if (!NR) exit 200 }
    { rec[++n] = $0 }
    END {
      # File names the line gives as words other than a command name.
      head = 1
      for (k = 1; k <= n; k++) {
        r = rec[k]; t = substr(r, 2)
        if (r == "3[") inbody++
        else if (r == "3]") inbody--
        if (record_separator(r) || r ~ /^3/) { head = 1; continue }
        if (head && r ~ /^0(do|then|else|elif|if|while|until|!)$/) continue
        if (head && t !~ /^[A-Za-z_][A-Za-z0-9_]*=/) { head = 0; continue }
        sub(/^[0-9]*[<>&|]+/, "", t); sub(/.*\//, "", t)
        named[tolower(t)]++
        # The words of the command itself: a body that only mentions a
        # command name is prose.
        if (!inbody) written[tolower(t)]++
      }
      head = 1
      for (k = 1; k <= n && runner == 0; k++) {
        r = rec[k]; kind = substr(r, 1, 1); t = substr(r, 2)
        if (r == "3[") { body++; continue }
        if (r == "3]") { body--; continue }
        if (body) continue
        if (record_separator(r) || kind == "3") { head = 1; continue }
        if (!head || kind ~ /[014]/ && t ~ /^[A-Za-z_][A-Za-z0-9_]*=/) continue
        # A reserved word comes before the command name: `do sh "$f"` runs sh.
        if (r ~ /^0(do|then|else|elif|if|while|until|!)$/) continue
        head = 0
        b = t; sub(/.*\//, "", b)
        # A shell given a script file no other word names runs that file, not
        # what the line wrote.
        # A file system may fold case, and a glob or brace may match it.
        nb = substr(rec[k + 1], 2); sub(/.*\//, "", nb)
        if (b ~ /^(sh|bash|dash|zsh|ksh|mksh|ash|yash|posh|csh|tcsh|fish)$/ \
            && rec[k + 1] ~ /^0[^-;&|<>]/ && nb !~ /[*?[{]/ && named[tolower(nb)] == 1) continue
        if (kind != "0" || t ~ /\// && (named[tolower(b)] || b ~ /[*?[{]/) || t !~ /\// && written[tolower(b)] || b ~ /^(sh|bash|dash|zsh|ksh|mksh|ash|yash|posh|csh|tcsh|fish|eval|source|\.|exec|coproc|trap|alias|env|command|builtin|sudo|doas|su|nice|nohup|time|timeout|xargs|watch|script|parallel)$/) runner = 1
      }
      body = 0
      for (k = 1; k <= n; k++) {
        r = rec[k]
        if (runner && r == "3[") r = "3("
        else if (runner && r == "3]") r = "3)"
        else if (r == "3[") { body++; continue }
        else if (r == "3]") { body--; continue }
        if (!body) print r
      }
    }'
)

# git_gate_records without its here-document decision, which needs the whole
# line.
git_gate_code_records() (
  set -f
  # Code the tokenizer could not read runs as a command only run time knows.
  gate_records=$(git_command_records "$1" gate) || {
    producer_signal_mark "$?"
    printf '3(\n1$\n3)\n'
    exit 0
  }
  case "$gate_records" in
    7*|*'
7'*) ;;
    *)
      printf '%s\n' "$gate_records"
      exit 0
      ;;
  esac
  gate_ifs=$IFS
  IFS='
'
  # shellcheck disable=SC2086
  set -- $gate_records
  IFS=$gate_ifs
  gate_segment=
  gate_code=
  gate_prev=
  gate_flush() {
    if [ -n "$gate_code" ]; then
      gate_sub=$(git_gate_code_records "$gate_code")
      if printf '%s\n' "$gate_sub" \
        | LC_ALL=C awk '$0 == "2" { exit 1 } $0 == "3(" { d++ } $0 == "3)" && --d < 0 { exit 1 } END { if (d) exit 1 }'; then
        printf '%s\n' "$gate_sub"
      else
        printf '3(\n1$\n3)\n'
      fi
    fi
    printf '%s' "$gate_segment"
    gate_segment=
    gate_code=
  }
  while [ "$#" -gt 0 ]; do
    gate_record=$1
    shift
    gate_end=0
    case "$gate_record" in
      7*)
        gate_code="$gate_code$(printf '%s' "${gate_record#7}" | tr '\034' '\n')
"
        continue
        ;;
      0';'|0'&&'|0'||'|0'|'|3'('|3')'|3'['|3']') gate_end=1 ;;
      # Not the `&` of `2>&1` or `&>log`.
      3'&')
        case "$gate_prev:${1-}" in
          *'>:'*|*'<:'*|*:0'>'*|*:0'<'*) ;;
          *) gate_end=1 ;;
        esac
        ;;
    esac
    if [ "$gate_end" -eq 1 ]; then
      gate_flush
      printf '%s\n' "$gate_record"
    else
      gate_segment="$gate_segment$gate_record
"
    fi
    gate_prev=$gate_record
  done
  gate_flush
)

# The options of git itself that take the next word as their value (git
# 2.56). A bare --exec-path takes none: git prints its program directory and
# stops.
git_option_takes_value() {
  case "$1" in
    -c|-C|--git-dir|--work-tree|--namespace|--config-env|--attr-source|--shallow-file) return 0 ;;
    *) return 1 ;;
  esac
}

# Succeed when literal word $1 makes git print and stop: it runs no
# subcommand behind it, and the words that follow are the option's own.
# With git_option_takes_value and git_runs_past_option these are the options
# git lists before its subcommand; behind any other option the next word may
# be a value or the subcommand.
git_stops_at_option() {
  case "$1" in
    -v|--version|-h|--help|--html-path|--man-path|--info-path|--exec-path|--list-cmds=*) return 0 ;;
  esac
  return 1
}

is_assignment_token() {
  case "$1" in
    [A-Za-z_]*=*)
      case "${1%%=*}" in
        *[!A-Za-z0-9_]*) return 1 ;;
        *) return 0 ;;
      esac
      ;;
    *) return 1 ;;
  esac
}

# The variables that decide which configuration files git reads, and so what a
# git alias expands to. GIT_CONFIG itself redirects `git config` alone.
is_git_config_env_name() {
  case "$1" in
    HOME|XDG_CONFIG_HOME|GIT_CONFIG_*|GIT_DIR|GIT_COMMON_DIR|GIT_CEILING_DIRECTORIES|GIT_DISCOVERY_ACROSS_FILESYSTEM) return 0 ;;
    *) return 1 ;;
  esac
}

# Succeed when a word names one of those variables other than in an expansion
# that only reads it, as `export HOME=x`, `unset GIT_DIR`, `read HOME` and
# `${HOME:=x}` do.
mentions_git_config_env() {
  case "$1" in
    *HOME*|*GIT_*) ;;
    *) return 1 ;;
  esac
  mentions_env_name 'HOME|XDG_CONFIG_HOME|GIT_CONFIG_[A-Za-z0-9_]*|GIT_DIR|GIT_COMMON_DIR|GIT_CEILING_DIRECTORIES|GIT_DISCOVERY_ACROSS_FILESYSTEM' "$1"
}

mentions_git_target_env() {
  case "$1" in
    *GIT_DIR*|*GIT_WORK_TREE*) ;;
    *) return 1 ;;
  esac
  mentions_env_name 'GIT_DIR|GIT_WORK_TREE' "$1"
}

# Succeed when word $2 names a variable matching ERE $1 other than in an
# expansion that only reads it.
mentions_env_name() {
  printf '%s\n' "$2" \
    | sed -E 's/\$[A-Za-z_][A-Za-z0-9_]*//g; s/\$\{#?[A-Za-z_][A-Za-z0-9_]*([}#%\/^,?+-]|:[^=])//g' \
    | grep -Eq "(^|[^A-Za-z0-9_])($1)([^A-Za-z0-9_]|\$)"
}

# Git runs a subcommand that has no built-in as an external git-<name>
# program, else as an alias; an alias cannot hide a built-in, except a
# deprecated one. The common built-ins skip spawning git to list them.
git_is_builtin() {
  case "$1" in
    status|log|diff|show|add|stage|rm|mv|rev-parse|config|remote|branch|tag|ls-files|describe|shortlog|blame|grep|fetch|pull|checkout|switch|restore|reset|stash|merge|rebase|cherry-pick|revert|init|clone|worktree|submodule|apply|am|format-patch|ls-tree|ls-remote|cat-file|rev-list|for-each-ref|show-ref|symbolic-ref|reflog|clean|bisect|notes|gc|fsck|version|help|var|merge-base|update-index) return 0 ;;
  esac
  if [ -z "${git_builtin_names+x}" ]; then
    git_builtin_names=$(git --list-cmds=builtins 2>/dev/null) || git_builtin_names=
    git_deprecated_names=$(git --list-cmds=deprecated 2>/dev/null) || git_deprecated_names=
  fi
  case "
$git_deprecated_names
" in
    *"
$1
"*) return 1 ;;
  esac
  case "
$git_builtin_names
" in
    *"
$1
"*) return 0 ;;
  esac
  return 1
}

git_has_external() {
  command -v "git-$1" >/dev/null 2>&1 && return 0
  git_exec_path=$(git --exec-path 2>/dev/null) && [ -x "$git_exec_path/git-$1" ]
}

# Print the alias git expands subcommand $1 to when it runs in directory $2,
# then in each directory on a line of $3, with the git options in $4 (-c,
# --git-dir, --bare) and the variable assignments in $5, one word per line.
# Fail with 1 when $1 names no alias and help.autocorrect runs no guess, with 3
# when autocorrect may run one, and with 2 when the configuration cannot be
# read or the alias is not a plain git command line, one that the tokenizer
# splits the way git does: `!` shell aliases included.
git_alias_lookup() (
  set -f
  alias_name=$1
  CDPATH= cd -- "$2" 2>/dev/null || exit 2
  IFS='
'
  # shellcheck disable=SC2086
  for alias_dir in $3; do
    # A shell cd resolves `..` logically, git -C and env -C physically.
    alias_physical=$(CDPATH= cd -P -- "$alias_dir" 2>/dev/null && pwd -P) || exit 2
    CDPATH= cd -- "$alias_dir" 2>/dev/null || exit 2
    [ "$(pwd -P)" = "$alias_physical" ] || exit 2
  done
  unset GIT_CONFIG
  # shellcheck disable=SC2086
  set -- $5 git $4 config -z --list
  # Each entry is `key<LF>value<NUL>`, or `key<NUL>` for a bare boolean: one
  # line per entry, with \001 after the key and for a newline in the value.
  # The configuration can be empty, so an end line after it tells a list read
  # whole from a pipe whose writer died.
  alias_value=$(
    { env "$@" 2>/dev/null || { producer_signal_mark "$?"; printf '\001failed\0'; }; printf '\001end\0'; } \
      | tr '\0\n' '\n\001' \
      | LC_ALL=C awk -v name="$alias_name" '
        BEGIN { FS = "\001"; name = tolower(name) }
        $0 == "\001end" { ended = 1; next }
        $0 == "\001failed" { failed = 1; next }
        {
          key = tolower($1)
          sep = index($0, FS)
          # Git matches `alias.<name>` case-insensitively and the subsection
          # form `alias.<name>.command` case-sensitively; match both loosely.
          if (key == "alias." name || key == "alias." name ".command") {
            found = 1
            bare = !sep
            value = substr($0, sep + 1)
          } else if (key == "help.autocorrect") {
            autocorrect = sep ? tolower(substr($0, sep + 1)) : "true"
          }
        }
        END {
          if (!ended) exit 200
          if (failed || (found && bare)) exit 2
          if (found) { print value; exit 0 }
          if (autocorrect == "" || autocorrect ~ /^(0|false|off|no|show|never)$/) exit 1
          exit 3
        }
      '
  )
  alias_status=$?
  case "$alias_status:$alias_value" in
    0:|0:!*|0:*[!A-Za-z0-9_./=:,+@%^~?*\'\"\ \	-]*) exit 2 ;;
  esac
  [ "$alias_status" -ne 0 ] || printf '%s\n' "$alias_value"
  exit "$alias_status"
)

# The wrappers the commit/push gate reads through: is_noop_wrapper's, and
# those that run the command after their options and the operands
# git_gate_wrapper_operands counts. is_noop_wrapper also names command heads
# for path policy, so it does not grow with this list.
is_git_gate_wrapper() {
  case "$1" in
    env|command|sudo|nice|nohup|time|xargs) return 0 ;;
    timeout|doas|stdbuf|ionice|setsid|chronic|flock|taskset|chroot|nsenter|caffeinate|unbuffer|exec|busybox) return 0 ;;
    *) return 1 ;;
  esac
}

git_gate_wrapper_operands() {
  case "$1" in
    timeout|flock|taskset|chroot) return 1 ;;
    *) return 0 ;;
  esac
}

# Succeed when option $2 of wrapper $1 consumes the next word as its value.
# wrapper_value_option is then the option that takes a value (a letter, or a
# long name), and wrapper_value_glued its value when $2 itself holds it. An
# option missing here reads as a flag: its value becomes the command name,
# which the gate's fallback reads; a flag read as taking a value would hide
# the command instead.
wrapper_option_takes_value() {
  wrapper_value_option=
  wrapper_value_glued=
  case "$1" in
    env) wov_short=uCSa; wov_long=' --unset --chdir --split-string --argv0 ' ;;
    sudo) wov_short=ugChDprtURTca; wov_long=' --user --group --close-from --host --chdir --prompt --role --type --other-user --chroot --command-timeout --login-class --auth-type ' ;;
    doas) wov_short=aCu; wov_long=' ' ;;
    nice) wov_short=n; wov_long=' --adjustment ' ;;
    time) wov_short=fo; wov_long=' --format --output ' ;;
    xargs) wov_short=nLPsIdEa; wov_long=' --max-args --max-procs --max-chars --delimiter --arg-file --process-slot-var ' ;;
    timeout) wov_short=sk; wov_long=' --signal --kill-after ' ;;
    stdbuf) wov_short=ioe; wov_long=' --input --output --error ' ;;
    ionice) wov_short=cnpPu; wov_long=' --class --classdata --pid --pgid --uid ' ;;
    flock) wov_short=wE; wov_long=' --timeout --wait --conflict-exit-code ' ;;
    chroot) wov_short=; wov_long=' --userspec --groups ' ;;
    nsenter) wov_short=tSGWN; wov_long=' --target --setuid --setgid --wdns --net-socket ' ;;
    caffeinate) wov_short=tw; wov_long=' ' ;;
    exec) wov_short=a; wov_long=' ' ;;
    *) wov_short=; wov_long=' ' ;;
  esac
  case "$2" in
    --*=*)
      case "$wov_long" in
        *" ${2%%=*} "*) wrapper_value_option=${2%%=*}; wrapper_value_glued=${2#*=} ;;
      esac
      return 1
      ;;
    --*)
      case "$wov_long" in
        *" $2 "*) wrapper_value_option=$2; return 0 ;;
      esac
      return 1
      ;;
  esac
  wov_rest=${2#-}
  while [ -n "$wov_rest" ]; do
    wov_letter=${wov_rest%"${wov_rest#?}"}
    wov_rest=${wov_rest#?}
    case "$wov_short" in
      *"$wov_letter"*)
        wrapper_value_option=$wov_letter
        wrapper_value_glued=$wov_rest
        [ -z "$wov_rest" ]
        return
        ;;
    esac
  done
  return 1
}

# Names whose arguments the commit/push gate reads as text, never as a command.
git_gate_inert_head() {
  case "$1" in
    echo|printf|pwd|ls|cat|head|tail|wc|true|false|:|test|'['|'[['|which|type|date|whoami|id|uname|grep|rg|sleep|wait|jq|sort|uniq|diff|stat|basename|dirname|realpath|readlink) return 0 ;;
    # Shell state only; `set -P` is caught when the scan resolves `..`.
    set|export|read|local|declare|typeset|readonly|shift|printenv) return 0 ;;
    *) return 1 ;;
  esac
}

# Documentation readers: their operands name a page, so `man git commit`
# runs no git. Kept apart from git_gate_inert_head, which also decides
# whether a later cd can still be resolved.
git_gate_doc_head() {
  case "$1" in
    man|info|tldr|apropos|whatis|help) return 0 ;;
    *) return 1 ;;
  esac
}

# Succeed when literal command word $1 is one of those names as the gate
# trusts it: bare, which the shell finds on PATH, or in a system directory.
# A file of that name anywhere else may be any program, one that runs its
# arguments included.
git_gate_text_head() {
  case "$1" in
    */*)
      case "${1%/*}" in
        /bin|/usr/bin|/usr/local/bin|/opt/homebrew/bin|/sbin|/usr/sbin) ;;
        *) return 1 ;;
      esac
      ;;
  esac
  git_gate_inert_head "${1##*/}" || git_gate_doc_head "${1##*/}"
}

# Commands that run their arguments, or one of them, as code in a language
# the gate does not parse.
git_gate_code_runner() {
  case "$1" in
    su|script|watch|parallel|fish|nu|pwsh|powershell) return 0 ;;
    *) return 1 ;;
  esac
}

# Set gsc_code to the code that su -c, script -c or watch ($1) hands to a
# shell, from the records of its arguments ($2 on), and succeed only when
# that is certain: every word is literal, every option is one listed here,
# and no word outside the code names git. Otherwise the caller reads all the
# words as code. watch stops at its first operand and joins the rest.
git_gate_sh_runner_code() {
  gsc_code=
  case "$1" in
    su) gsc_flags=lmpfP gsc_values=gGw gsc_long=' --login --preserve-environment --fast --pty ' gsc_vlong=' --group --supp-group --whitelist-environment ' ;;
    script) gsc_flags=aefq gsc_values=EIOBTmo gsc_long=' --append --return --flush --quiet --timing ' gsc_vlong=' --echo --log-in --log-out --log-io --log-timing --logging-format --output-limit ' ;;
    watch) gsc_flags=bcCegprtw gsc_values=nq gsc_long=' --beep --color --no-color --differences --errexit --chgexit --precise --no-rerun --no-title --no-wrap ' gsc_vlong=' --interval --equexit ' ;;
    *) return 1 ;;
  esac
  gsc_runner=$1
  gsc_found=0
  gsc_next=
  gsc_options=1
  gsc_text=
  shift
  while [ "$#" -gt 0 ]; do
    case "$1" in
      0';'|0'&&'|0'||'|0'|'|3*) break ;;
      0*) ;;
      *) return 1 ;;
    esac
    gsc_word=${1#0}
    shift
    gsc_text=
    # The word comes last and may hold ':' itself, so every pattern names the
    # fields before it in full; a '*' there would let the word stand in for
    # them.
    case "$gsc_next:$gsc_options:$gsc_runner:$gsc_word" in
      c:*)
        [ "$gsc_found" -eq 0 ] || return 1
        gsc_code=$gsc_word
        gsc_found=1
        ;;
      v:*) gsc_text=$gsc_word ;;
      :1:"$gsc_runner":--) gsc_options=0 ;;
      :1:su:-) ;;
      :1:su:--command|:1:script:--command) gsc_next=c; continue ;;
      :1:su:--command=*|:1:script:--command=*)
        [ "$gsc_found" -eq 0 ] || return 1
        gsc_code=${gsc_word#--command=}
        gsc_found=1
        ;;
      :1:"$gsc_runner":--*=*)
        case "$gsc_long$gsc_vlong" in
          *" ${gsc_word%%=*} "*) gsc_text=${gsc_word#*=} ;;
          *) return 1 ;;
        esac
        ;;
      :1:"$gsc_runner":--*)
        case "$gsc_vlong" in
          *" $gsc_word "*) gsc_next=v; continue ;;
        esac
        case "$gsc_long" in
          *" $gsc_word "*) ;;
          *) return 1 ;;
        esac
        ;;
      :1:"$gsc_runner":-?*)
        gsc_rest=${gsc_word#-}
        while [ -n "$gsc_rest" ]; do
          gsc_letter=${gsc_rest%"${gsc_rest#?}"}
          gsc_rest=${gsc_rest#?}
          case "$gsc_flags" in
            *"$gsc_letter"*) continue ;;
          esac
          case "$gsc_runner:$gsc_letter" in
            su:c|script:c)
              [ "$gsc_found" -eq 0 ] || return 1
              if [ -n "$gsc_rest" ]; then
                gsc_code=$gsc_rest
                gsc_found=1
              else
                gsc_next=c
              fi
              ;;
            # An optional value is glued to its option.
            watch:d|script:t) gsc_text=$gsc_rest ;;
            *)
              case "$gsc_values" in
                *"$gsc_letter"*) ;;
                *) return 1 ;;
              esac
              gsc_text=$gsc_rest
              [ -n "$gsc_rest" ] || gsc_next=v
              ;;
          esac
          break
        done
        [ "$gsc_next" != c ] || continue
        [ "$gsc_next" != v ] || continue
        ;;
      :[01]:watch:*)
        gsc_options=0
        gsc_code="${gsc_code:+$gsc_code }$gsc_word"
        gsc_found=1
        ;;
      *) gsc_text=$gsc_word ;;
    esac
    gsc_next=
    case "$gsc_text" in
      *[Gg][Ii][Tt]*) gsc_code=; return 1 ;;
    esac
  done
  if [ "$gsc_found" -eq 0 ] || [ -n "$gsc_next" ] || [ -z "$gsc_code" ]; then
    gsc_code=
    return 1
  fi
}

# Succeed when record $2, between records $1 and $3, ends the command whose
# words a loop reads. The `&` of `2>&1`, `>&2` or `&>log` does not: the shell
# takes a redirection off the words, and the words behind it are still the
# command's. A quoted `>` before a background `&` brings a second `&` record.
git_record_ends_command() {
  case "$2" in
    3'&')
      case "$1:$3" in
        *'>:'*|*'<:'*|*:?'>'*|*:?'<'*) return 1 ;;
      esac
      return 0
      ;;
    3*|0';'|0'&&'|0'||'|0'|') return 0 ;;
  esac
  return 1
}

# Succeed when record $1 is a redirection word: an operator, behind an fd
# number or a {name} (`2>`, `{fd}>`), with its target (`>log`, `<<<text`) or
# without, when git_redir_bare is 1 and the target is the next word.
git_redirect_word() {
  git_redir_op=${1#?}
  case "$git_redir_op" in
    '{'*'}'[\<\>]*) git_redir_op=${git_redir_op#*'}'} ;;
    *) git_redir_op=${git_redir_op#"${git_redir_op%%[!0-9]*}"} ;;
  esac
  case "$1:$git_redir_op" in
    3*) return 1 ;;
    *:'>'|*:'>>'|*:'<'|*:'<>'|*:'>|'|*:'<<'|*:'<<-'|*:'<<<') git_redir_bare=1 ;;
    *:'>'*|*:'<'*) git_redir_bare=0 ;;
    *) return 1 ;;
  esac
}

# The number of records at the start of $@ that redirect, in git_redir_n.
git_redirects_ahead() {
  git_redir_n=0
  while [ "$#" -gt 0 ]; do
    # `&>log` and `&>>log` start with their `&`.
    case "$1:${2-}" in
      '3&:'?'>'*|'3&:'?'<'*)
        shift
        git_redir_n=$((git_redir_n + 1))
        ;;
    esac
    git_redirect_word "$1" || return 0
    shift
    git_redir_n=$((git_redir_n + 1))
    [ "$git_redir_bare" -eq 1 ] || continue
    if [ "${1-}" = '3&' ]; then
      shift
      git_redir_n=$((git_redir_n + 1))
    fi
    if [ "$#" -gt 0 ]; then
      shift
      git_redir_n=$((git_redir_n + 1))
    fi
  done
}

# Read $2..., the words after git subcommand $1 up to the end of the command,
# for a flag that disables hooks or signing: git_hooks_off is 1 for one, and
# git_split_hooks for a cluster where only a split -C value made the
# subcommand commit (git_split_c). A redirection word may be a quoted
# argument, so the word behind it is read too; so are the words of a brace
# expansion. Behind a subcommand only run time knows (git_spec), the words up
# to a literal one that may be the subcommand may still be options of git
# itself, as -c is; a redirection there is no word of git. git_arg_record is
# is_git_commit_or_push's.
git_words_skip_hooks() {
  gws_sub=$1
  shift
  gws_prev=
  gws_target=0
  git_skip_state=
  git_cfg_prev=
  while [ "$#" -gt 0 ]; do
    case "$1" in
      3'{'|3'}') ;;
      *)
        git_record_ends_command "$gws_prev" "$1" "${2-}" && return 0
        git_arg_record "$1"
        if [ "$git_spec" -eq 1 ]; then
          if [ "$1" = '3&' ] || git_redirect_word "$git_arg"; then
            [ "$1" = '3&' ] || [ "$git_redir_bare" -eq 0 ] || gws_target=1
          elif [ "$gws_target" -eq 1 ]; then
            gws_target=0
          elif [ -n "$git_cfg_prev" ]; then
            case "$git_cfg_prev" in
              -c|--config-env) git_config_skips_hooks "${git_arg#?}" && git_hooks_off=1 ;;
            esac
            git_cfg_prev=
          else
            case "$git_arg" in
              [04]--config-env=*) git_config_skips_hooks "${git_arg#?--config-env=}" && git_hooks_off=1 ;;
              [04]-*) git_option_takes_value "${git_arg#?}" && git_cfg_prev=${git_arg#?} ;;
              0[A-Za-z]*) git_spec=0 ;;
            esac
          fi
        fi
        if git_skip_flag "$gws_sub" "$git_arg"; then
          case "$git_split_c$git_arg" in
            10-[!-]*) git_split_hooks=1 ;;
            *) git_hooks_off=1 ;;
          esac
        fi
        ;;
    esac
    gws_prev=$1
    shift
  done
}

# Succeed when record $2, a word after git subcommand $1 (commit or push),
# disables hooks or signing. git_skip_state holds what the words before it
# leave: v when an option's value comes next, e past `--`; callers empty it
# at the subcommand. Git takes a unique prefix of a long option, and
# --no-ver is still ambiguous with --no-verbose. Only commit reads -n as
# --no-verify, and in a cluster the rest of the word after -m, -F, -c, -C,
# -t, -S or -u is that option's value.
git_skip_flag() {
  case "$git_skip_state" in
    v) git_skip_state=; return 1 ;;
    e) return 1 ;;
  esac
  # In `-a>/dev/null` the shell takes the redirection off the word.
  case "$2" in
    0*[\<\>]*) set -- "$1" "${2%%[<>]*}" ;;
  esac
  case "$2" in
    0--) git_skip_state=e; return 1 ;;
    0--no-veri|0--no-verif|0--no-verify) return 0 ;;
    0--no-g|0--no-gp|0--no-gpg|0--no-gpg-|0--no-gpg-s|0--no-gpg-si|0--no-gpg-sig|0--no-gpg-sign) return 0 ;;
  esac
  [ "$1" = commit ] || return 1
  case "$2" in
    0--file|0--author|0--date|0--message|0--reedit-message|0--reuse-message|0--fixup|0--squash|0--trailer|0--template|0--cleanup|0--pathspec-from-file)
      git_skip_state=v
      return 1
      ;;
    0-[!-]*) gsf_rest=${2#0-} ;;
    *) return 1 ;;
  esac
  while [ -n "$gsf_rest" ]; do
    gsf_char=${gsf_rest%"${gsf_rest#?}"}
    gsf_rest=${gsf_rest#?}
    case "$gsf_char" in
      n) return 0 ;;
      [mFcCt]) [ -n "$gsf_rest" ] || git_skip_state=v; return 1 ;;
      [Su]) return 1 ;;
    esac
  done
  return 1
}

# Succeed when git configuration $1 (KEY=VALUE, or KEY), given to one git
# command, moves its hooks or turns commit signing off. Keys are
# case-insensitive.
git_config_skips_hooks() {
  case "${1%%=*}" in
    [Cc][Oo][Rr][Ee].[Hh][Oo][Oo][Kk][Ss][Pp][Aa][Tt][Hh]) return 0 ;;
    [Cc][Oo][Mm][Mm][Ii][Tt].[Gg][Pp][Gg][Ss][Ii][Gg][Nn]) ;;
    *) return 1 ;;
  esac
  case "$1" in
    *=*) ;;
    *) return 1 ;;
  esac
  case "${1#*=}" in
    [Tt][Rr][Uu][Ee]|[Yy][Ee][Ss]|[Oo][Nn]|1) return 1 ;;
  esac
  return 0
}

# Succeed when assignment $1 in the environment of a git command switches
# its hooks off: through git configuration, or through the switch that
# turns husky, lefthook or overcommit off as a whole. A variable that skips
# some of their hooks (pre-commit's SKIP, LEFTHOOK_EXCLUDE) leaves the rest.
git_env_skips_hooks() {
  case "$1" in
    HUSKY=0|HUSKY_SKIP_HOOKS=*|LEFTHOOK=0|LEFTHOOK=false|OVERCOMMIT_DISABLE=*) return 0 ;;
    GIT_CONFIG_KEY_*=*) git_config_skips_hooks "${1#*=}" ;;
    GIT_CONFIG_PARAMETERS=*[Hh][Oo][Oo][Kk][Ss][Pp][Aa][Tt][Hh]*) return 0 ;;
    *) return 1 ;;
  esac
}

# Succeed when git config arguments $@, up to the end of the command, set or
# remove core.hooksPath. Reading it, with the key alone, does not.
git_config_sets_hooks() {
  gch_key=0
  gch_unset=0
  while [ "$#" -gt 0 ]; do
    git_redirects_ahead "$@"
    shift "$git_redir_n"
    gch_word=${1-}
    case "$gch_word" in
      ''|3*|0';'|0'&&'|0'||'|0'|') break ;;
    esac
    shift
    [ "$gch_key" -eq 0 ] || return 0
    # In `core.hooksPath>log` the shell takes the redirection off the word.
    gch_word=${gch_word%%[<>]*}
    case "${gch_word#?}" in
      [Cc][Oo][Rr][Ee].[Hh][Oo][Oo][Kk][Ss][Pp][Aa][Tt][Hh]) gch_key=1 ;;
      --unset|--unset-all|unset) gch_unset=1 ;;
    esac
  done
  [ "$gch_key$gch_unset" = 11 ]
}

# The fallback for a command name the gate does not know. Given the records
# of one simple command from its name on ($1 is 1) or of a whole code string
# ($1 is 0), set git_fb_found to 1 when it may run git commit or push: a word
# git followed, past git's own options, by commit, push or a word only run
# time knows, or code that a code runner, or a word after -c or --command,
# runs. A word reads as git when it is git, the zsh word =git, a quoted word
# whose file name is git ("$DIR/git") or a default-value word that runs git
# (git_default_word_is_git); a git-commit or git-push file is git with that
# subcommand. A word only run time knows may be git too, but so may any
# variable among the arguments of an ordinary command: it counts with a
# literal commit or push behind it, past only the options git itself takes
# before a subcommand (git_runs_past_option), and not when it starts as an
# option or as NAME=, which names no program. git_fb_flag is 1 when a flag
# that disables hooks or signing follows that git in the same simple command.
# A text command (git_gate_text_head) starts a simple command whose words
# are text. A word the shell builds is read as what it may yield: the words
# of a brace expansion (git_gate_fallback_braces), and for a pattern the
# file it may match. The value of an option written -o=VALUE may be the
# program that option runs (git_gate_literal_name).
git_gate_fallback_scan() {
  gfb_one=$1
  shift
  gfb_head=1
  gfb_skip=0
  gfb_git=0
  gfb_sure=0
  gfb_brace=0
  gfb_hit=0
  gfb_sub=
  gfb_off=0
  gfb_prev=
  gfb_text=
  gfb_val=0
  gfb_lit=
  while [ "$#" -gt 0 ]; do
    gfb_kind=${1%"${1#?}"}
    gfb_word=${1#?}
    shift
    # The literal word right before this record, if any.
    gfb_left=$gfb_lit
    gfb_lit=
    [ "$gfb_kind" != 0 ] || gfb_lit=$gfb_word
    case "$gfb_kind$gfb_word" in
      0';'|0'&&'|0'||'|0'|'|3'('|3')'|3'&')
        git_record_ends_command "$gfb_prev" "$gfb_kind$gfb_word" "${1-}" || continue
        git_gate_fallback_subst "$gfb_text"
        [ "$gfb_one" -eq 0 ] || return 0
        gfb_text=
        gfb_head=1
        gfb_skip=0
        gfb_git=0
        gfb_brace=0
        gfb_hit=0
        gfb_off=0
        gfb_prev=
        gfb_val=0
        continue
        ;;
      # A brace expansion is the words it yields, read in order.
      '3{')
        [ "$gfb_skip" -eq 0 ] && git_gate_fallback_braces "$gfb_left" "$@" || continue
        shift "$gbr_count"
        gbr_ifs=$IFS
        IFS='
'
        # shellcheck disable=SC2086
        set -- $gbr_words ${gbr_git:+'3!'} "$@"
        IFS=$gbr_ifs
        continue
        ;;
      # The end of a brace expansion that can yield git, which the words
      # behind it may follow: a word only run time knows.
      '3!')
        if [ "$gfb_git" -eq 0 ]; then
          gfb_git=1
          gfb_sure=0
          gfb_val=0
        fi
        continue
        ;;
      3*) continue ;;
    esac
    if [ "$gfb_skip" -eq 1 ]; then
      gfb_text="$gfb_text $gfb_word"
      continue
    fi
    # An unquoted ${...} is one word: the records of the text up to its
    # dollar sign, `3{`, the words in it and `3}`. Its default may hold a git
    # command of its own, behind the parameter name and operator; a `$` and
    # a `{` that are two words give the same records, and the words behind
    # them are then code as written. Either way the records are read as
    # they are: a quoted default is one word, not a command. Text may follow
    # the closing brace in the same word (gfb_glued) where the command
    # spells no blank or operator behind it; for a default the command
    # spells another way than its records do, a quoted one, any closing
    # brace of the command with such text counts.
    gfb_glued=$gfb_brace
    gfb_brace=0
    case "$gfb_kind$gfb_word:${1-}" in
      1*'$:3{')
        shift
        gfb_brace=1
        gfb_inner=
        gfb_spelled=
        gfb_depth=1
        while [ "$#" -gt 0 ]; do
          case "$1" in
            '3{') gfb_depth=$((gfb_depth + 1)) ;;
            '3}') gfb_depth=$((gfb_depth - 1)) ;;
          esac
          [ "$gfb_depth" -gt 0 ] || { shift; break; }
          gfb_inner="$gfb_inner${gfb_inner:+
}$1"
          gfb_spelled="$gfb_spelled${gfb_spelled:+ }${1#?}"
          shift
        done
        git_gate_fallback_code "$gfb_inner" records
        # Text before the dollar sign is part of the first word of the
        # default, which then names no program; the words behind that one
        # are read above.
        case "$gfb_word:${gfb_inner%%
*}" in
          '$:'??*[-=+]*) git_gate_fallback_code "${gfb_inner%"${gfb_inner#?}"}${gfb_inner#??*[-=+]}" records ;;
        esac
        case "$cmd" in
          *"{$gfb_spelled}"[!\ \	\;\&\|\)\<\>]*) ;;
          *"{$gfb_spelled}"*) gfb_brace=0 ;;
          *'}'[!\ \	\;\&\|\)\<\>]*) ;;
          *) gfb_brace=0 ;;
        esac
        ;;
    esac
    # A wrapper the gate does not know may pass an assignment on, as env does.
    [ "$gfb_kind" != 0 ] || ! is_assignment_token "$gfb_word" \
      || ! git_env_skips_hooks "$gfb_word" || gfb_off=1
    if [ "$gfb_head" -eq 1 ]; then
      is_assignment_token "$gfb_word" && continue
      gfb_head=0
      if [ "$gfb_kind" = 0 ] && git_gate_text_head "$gfb_word"; then
        gfb_skip=1
        continue
      fi
      if git_gate_code_runner "${gfb_word##*/}"; then
        gfb_code=
        gfb_sh=0
        if git_gate_sh_runner_code "${gfb_word##*/}" "$@"; then
          gfb_code=$gsc_code
          gfb_sh=1
        fi
        while [ "$#" -gt 0 ]; do
          case "$1" in
            0';'|0'&&'|0'||'|0'|'|3*) break ;;
          esac
          [ "$gfb_sh" -eq 1 ] || gfb_code="$gfb_code ${1#?}"
          shift
        done
        git_gate_fallback_code "$gfb_code"
        continue
      fi
    fi
    if [ "$gfb_hit" -eq 1 ]; then
      git_skip_flag "$gfb_sub" "$gfb_kind$gfb_word" && git_fb_flag=1
    fi
    case "$gfb_prev:$gfb_word" in
      -c:*|--command:*|-Command:*|-command:*) git_gate_fallback_code "$gfb_word" ;;
      *:--command=*) git_gate_fallback_code "${gfb_word#--command=}" ;;
    esac
    gfb_prev=$gfb_word
    # A redirection is no word of the git the command runs: in
    # `tool git 2>&1 commit` the shell hands tool `git commit`.
    if [ "$gfb_git" -ne 0 ] && git_redirect_word "$gfb_kind$gfb_word"; then
      if [ "$git_redir_bare" -eq 1 ]; then
        [ "${1-}" = '3&' ] && shift
        [ "$#" -gt 0 ] && shift
      fi
      continue
    fi
    case "$gfb_git" in
      2)
        case "$gfb_opt" in
          -c|--config-env) git_config_skips_hooks "$gfb_word" && gfb_off=1 ;;
        esac
        gfb_git=1
        continue
        ;;
      1)
        case "$gfb_sure$gfb_kind$gfb_word" in
          ?0commit|?0push)
            git_gate_fallback_hit "$gfb_word"
            continue
            ;;
          # A quoted word that starts as an option is an option of git, not
          # its subcommand, which may still follow.
          14-*)
            git_gate_fallback_hit "$gfb_word"
            gfb_git=1
            continue
            ;;
          # A subcommand only run time knows may be commit, the one that
          # reads -n as a flag that skips hooks.
          1[!0]*)
            git_gate_fallback_hit commit
            continue
            ;;
          ?0--config-env=*)
            git_config_skips_hooks "${gfb_word#--config-env=}" && gfb_off=1
            continue
            ;;
          # Behind the literal word an option git does not list may take the
          # next word as its value (gfb_val). The subcommand is then the
          # word behind that one, and only a literal one counts (gfb_sure 2).
          [12]0-*)
            if git_option_takes_value "$gfb_word"; then
              gfb_git=2
              gfb_opt=$gfb_word
            elif ! git_runs_past_option "$gfb_word" && ! git_stops_at_option "$gfb_word"; then
              gfb_val=1
            fi
            continue
            ;;
          00-*)
            if git_option_takes_value "$gfb_word"; then gfb_git=2; gfb_opt=$gfb_word; continue; fi
            ! git_runs_past_option "$gfb_word" || continue
            gfb_git=0
            ;;
          [02][14]-*)
            if git_runs_past_option "$gfb_word"; then continue; fi
            gfb_git=0
            ;;
          [12]0*)
            if [ "$gfb_val" -eq 1 ]; then
              gfb_val=0
              gfb_sure=2
              continue
            fi
            [ "$gfb_glued" -eq 1 ] || gfb_git=0
            ;;
          ?0*) [ "$gfb_glued" -eq 1 ] || gfb_git=0 ;;
          *) gfb_git=0 ;;
        esac
        ;;
    esac
    # What the word runs where the command takes it as a program: the file
    # gfb_name names, or one only run time knows.
    gfb_name=
    gfb_guess=0
    gfb_unknown=0
    case "$gfb_kind$gfb_word" in
      0*) git_gate_literal_name "$gfb_word" ;;
      # A word that starts as an option or as NAME= names no program.
      [14]-*) ;;
      1*) is_assignment_token "$gfb_word" || gfb_unknown=1 ;;
      4*[\$\`]*)
        if is_assignment_token "$gfb_word"; then
          :
        elif git_default_word_is_git "$gfb_word"; then
          gfb_name=git
        elif git_word_file_name "$gfb_word"; then
          gfb_name=${gfb_word##*/}
        else
          gfb_unknown=1
        fi
        ;;
    esac
    # A pattern names the files it matches: one that can match git is a
    # word only run time knows. One with no `*` that matches git-commit or
    # git-push is that file; with one it matches any file that starts or ends so.
    case "$gfb_name" in
      *[*?[]*)
        if git_gate_name_may_be_git "$gfb_name"; then
          gfb_unknown=1
        else
          case "$gfb_name" in
            *'*'*) ;;
            *)
              for gfb_file in git-commit git-push; do
                # shellcheck disable=SC2254
                case "$gfb_file" in $gfb_name) gfb_name=$gfb_file; break ;; esac
              done
              ;;
          esac
        fi
        ;;
    esac
    if [ "$gfb_unknown" -eq 1 ]; then
      gfb_git=1
      gfb_sure=0
      gfb_val=0
    else
      case "$gfb_guess$gfb_name" in
        0[Gg][Ii][Tt]) gfb_git=1; gfb_sure=1; gfb_val=0 ;;
        # The value of an option is a guess at the program it runs: like a
        # word only run time knows, it counts with a literal commit or push.
        1[Gg][Ii][Tt]) gfb_git=1; gfb_sure=0; gfb_val=0 ;;
        0git-commit|0git-push) git_gate_fallback_hit "${gfb_name#git-}" ;;
      esac
    fi
  done
  git_gate_fallback_subst "$gfb_text"
}

# Set gfb_name to the file literal word $1 names where a command takes it as
# a program: the text after its last slash, or the name behind the equals
# sign of the zsh word =name. The value of an option written -o=VALUE is a
# guess at the program that option runs: gfb_guess is then 1.
git_gate_literal_name() {
  gfb_guess=0
  case "$1" in
    */*) gfb_name=${1##*/} ;;
    -*=*) gfb_name=${1#*=}; gfb_guess=1 ;;
    *) gfb_name=${1#=} ;;
  esac
}

# Succeed when file name $1, which may be a pattern, is or can match git in
# any case.
git_gate_name_may_be_git() {
  for gnm_name in git Git gIt giT GIt GiT gIT GIT; do
    # shellcheck disable=SC2254
    case "$gnm_name" in $1) return 0 ;; esac
  done
  return 1
}

git_gate_literal_may_be_git() {
  git_gate_literal_name "$1"
  git_gate_name_may_be_git "$gfb_name"
}

# Read the records behind a `3{` ($2 on) as a brace expansion, with $1 the
# literal word right before the brace, if any. Succeed when they are one:
# one word, so no two records in a row, with a comma or a `..` in it and no
# separator, which a command group holds. gbr_count is then the number of
# records to drop and gbr_words the words between the commas, one record a
# line, nested braces flattened; a letter range alone in its braces is any
# one character. The records do not tell whether the words around the
# braces are glued to them: gbr_git is set when a word can be git alone or
# with either neighbour, and gbr_count takes the word behind where git
# needs it.
git_gate_fallback_braces() {
  gbr_left=$1
  shift
  gbr_count=0
  gbr_depth=1
  gbr_list=0
  gbr_seen=0
  gbr_words=
  gbr_right=
  for gbr_record in "$@"; do
    if [ "$gbr_depth" -eq 0 ]; then
      case "$gbr_record" in
        0';'|0'&&'|0'||'|0'|') ;;
        0*) gbr_right=${gbr_record#?} ;;
      esac
      break
    fi
    gbr_count=$((gbr_count + 1))
    case "$gbr_record" in
      '3{') gbr_depth=$((gbr_depth + 1)); gbr_seen=0; continue ;;
      '3}') gbr_depth=$((gbr_depth - 1)); gbr_seen=0; continue ;;
      0';'|0'&&'|0'||'|0'|'|[!014]*) return 1 ;;
    esac
    [ "$gbr_seen" -eq 0 ] || return 1
    gbr_seen=1
    gbr_kind=${gbr_record%"${gbr_record#?}"}
    gbr_rest=${gbr_record#?}
    case "$gbr_rest" in
      [A-Za-z]..[A-Za-z]|[A-Za-z]..[A-Za-z]..*) gbr_list=1; gbr_rest='?' ;;
      *,*|*..*) gbr_list=1 ;;
    esac
    while :; do
      gbr_word=${gbr_rest%%,*}
      case "$gbr_word" in
        '') ;;
        *[\$\`]*) gbr_words="$gbr_words$gbr_kind$gbr_word
" ;;
        *) gbr_words="${gbr_words}0$gbr_word
" ;;
      esac
      case "$gbr_rest" in *,*) gbr_rest=${gbr_rest#*,} ;; *) break ;; esac
    done
  done
  [ "$gbr_depth$gbr_list" = 01 ] || return 1
  gbr_git=
  gbr_ifs=$IFS
  IFS='
'
  # shellcheck disable=SC2086
  for gbr_record in $gbr_words; do
    case "$gbr_record" in 0*) gbr_word=${gbr_record#?} ;; *) continue ;; esac
    if git_gate_literal_may_be_git "$gbr_word" || git_gate_literal_may_be_git "$gbr_left$gbr_word"; then
      gbr_git=1
    elif [ -n "$gbr_right" ] && { git_gate_literal_may_be_git "$gbr_word$gbr_right" \
      || git_gate_literal_may_be_git "$gbr_left$gbr_word$gbr_right"; }; then
      gbr_git=1
      gbr_count=$((gbr_count + 1))
    else
      continue
    fi
    break
  done
  IFS=$gbr_ifs
  return 0
}

# The fallback found a git commit or push whose subcommand word is $1. A
# commit stays one for the flags behind it in the same simple command: a
# later git word may be its operand, and only commit reads -n as a flag
# that skips hooks.
git_gate_fallback_hit() {
  git_fb_found=1
  [ "$gfb_hit$gfb_sub" = 1commit ] || gfb_sub=$1
  gfb_hit=1
  gfb_git=0
  git_skip_state=
  [ "$gfb_off" -eq 0 ] || git_fb_flag=1
}

# Succeed when literal word $1 is an option git takes before its subcommand
# and still runs the subcommand after, other than those that take the next
# word as a value (git_option_takes_value). Git matches each in full.
git_runs_past_option() {
  case "$1" in
    -p|-P|--paginate|--no-pager|--bare|--no-replace-objects|--no-lazy-fetch|--no-optional-locks|--no-advice) return 0 ;;
    --literal-pathspecs|--no-literal-pathspecs|--glob-pathspecs|--noglob-pathspecs|--icase-pathspecs) return 0 ;;
    --git-dir=*|--work-tree=*|--namespace=*|--exec-path=*|--super-prefix=*|--attr-source=*|--config-env=*) return 0 ;;
  esac
  return 1
}

# Succeed when "${VAR:-default}", given as $1 without its quotes, runs git
# by default_word_mark's reading: the default, or the value this hook's
# environment holds for VAR, is git or an absolute path to a file of that
# name, and the command spells VAR nowhere else.
git_default_word_is_git() {
  case "$1" in
    '${'[A-Z_]*':-'*'}') ;;
    *) return 1 ;;
  esac
  gdw_name=${1#??}
  gdw_name=${gdw_name%%:-*}
  case "$cmd" in
    *"$gdw_name"*"$gdw_name"*) return 1 ;;
  esac
  gdw_reading=$(default_word_mark "\"$1\"") || return 1
  gdw_reading=${gdw_reading#"$DEFAULT_WORD_MARK"}
  gdw_reading=${gdw_reading%\'}
  [ "${gdw_reading##*/}" = git ]
}

# The words of a text-only command, $1, as code when a command substitution
# in them still runs.
git_gate_fallback_subst() {
  case "$1" in
    *'`'*|*'$('*) git_gate_fallback_code "$(printf '%s\n' "$1" | tr '`$()"' '     ')" ;;
  esac
}

# git_gate_fallback_scan for code string $1, in a subshell: its words are
# read as shell words, which is all the fallback needs of any language. Code
# with neither the letters git, an expansion, a pattern, a brace nor a quote
# or backslash, which may part those letters, runs no git it could find.
# With records as $2, $1 holds the records themselves, one a line.
git_gate_fallback_code() {
  case "$1" in
    *[Gg][Ii][Tt]*|*[\$\`]*|*[\*\?\[\{]*|*[\\\'\"]*) ;;
    *) return 0 ;;
  esac
  if [ "${git_fb_depth:-0}" -ge 4 ]; then
    git_fb_found=1
    return 0
  fi
  (
    set -f
    git_fb_depth=$((${git_fb_depth:-0} + 1))
    git_fb_found=0
    git_fb_flag=0
    # Code the tokenizer could not read may run git.
    if [ "${2-}" = records ]; then gfb_records=$1; else gfb_records=$(git_command_records "$1") || exit 1; fi
    gfb_ifs=$IFS
    IFS='
'
    # shellcheck disable=SC2086
    set -- $gfb_records
    IFS=$gfb_ifs
    git_gate_fallback_scan 0 "$@"
    exit $((git_fb_found + git_fb_flag))
  )
  case "$?" in
    1) git_fb_found=1 ;;
    2) git_fb_found=1; git_fb_flag=1 ;;
  esac
}

# The groups for a git commit or push the fallback found behind command $1:
# one the policy decides, and one that still scans the index of the hook's
# directory, where that git most likely runs.
git_gate_fallback_emit() {
  printf 'G\n'
  [ "$git_fb_flag" -eq 0 ] || printf 'N\n'
  git_unresolved "git commit or push runs through $(git_reason_word "$1"), whose arguments or code the scan does not follow"
  printf 'G\n'
}

long_option_abbreviates() {
  [ -n "$1" ] || return 1
  case "$2" in
    "$1"*) return 0 ;;
    *) return 1 ;;
  esac
}

# `git commit -a`, --patch, --interactive, --pathspec-from-file, and a
# pathspec (with or without --only/--include) make Git stage tracked work-tree
# changes itself, after PreToolUse has run. Given the git_command_records after
# `commit`, print W when any tracked change may be staged, I when untracked
# files may be too (--interactive), and P<pathspec> for each literal pathspec.
# Every misreading must widen the scan, never narrow it: a word only known at
# run time may be --interactive, so it becomes I, and an unrecognised option is
# a flag, so the word after it stays a pathspec. Git accepts unambiguous
# long-option prefixes, and an ambiguous one fails the commit, so any prefix of
# a staging option widens the scan.
git_commit_stage_records() {
  stage_skip_next=0
  stage_options_done=0
  while [ "$#" -gt 0 ]; do
    stage_kind=${1%"${1#?}"}
    stage_word=${1#?}
    shift
    if [ "$stage_kind" = 3 ]; then
      case "$stage_word" in
        '&')
          # `2>&1` and `&>log` are redirections, not a background `&`; the
          # pathspec that may follow them still belongs to this commit.
          [ "$stage_skip_next" -ne 0 ] && continue
          case "${1-}" in
            ?'>'*|?'<'*) continue ;;
          esac
          return 0
          ;;
        # Brace expansion can yield any option or pathspec, and `(` here is
        # extglob or a syntax error.
        '{'|'}') printf 'I\n'; continue ;;
        '(') printf 'W\n'; return 0 ;;
        *) return 0 ;;
      esac
    fi
    if [ "$stage_kind" = 0 ] && is_shell_command_separator "$stage_word"; then
      return 0
    fi
    # A quoted operator, like the pathspec in `-- ';'`, is a literal word.
    case "$stage_kind$stage_word" in
      4';'|4'&&'|4'||'|4'|') stage_kind=0 ;;
    esac
    if [ "$stage_skip_next" -eq 1 ]; then
      stage_skip_next=0
      # An option value that may split, like `-m $F`, may also be --interactive.
      case "$stage_kind" in
        0|4) ;;
        *) printf 'I\n' ;;
      esac
      continue
    fi
    if [ "$stage_skip_next" -eq 2 ]; then
      stage_skip_next=0
      # A redirection target, unless the shell saw a quoted `>` pathspec: keep
      # every word that can name a file inside the repository.
      case "$stage_word" in
        /*|..|../*|-) ;;
        *[!0-9]*) [ "$stage_kind" = 0 ] && printf 'P%s\n' "$stage_word" ;;
      esac
      continue
    fi
    if [ "$stage_kind" != 0 ]; then
      printf 'I\n'
      continue
    fi
    # The tokenizer keeps `x>log` whole; the shell passes `x` to Git. Keep the
    # whole word too, in case it was a quoted pathspec.
    stage_prefix=${stage_word%%[<>]*}
    case "$stage_prefix" in
      *[!0-9]*)
        if [ "$stage_prefix" != "$stage_word" ]; then
          printf 'P%s\n' "$stage_word"
          case "$stage_word" in
            *'>'|*'<') stage_skip_next=2 ;;
          esac
          stage_word=$stage_prefix
        fi
        ;;
    esac
    stage_redirect=${stage_word#"${stage_word%%[!0-9]*}"}
    # A redirection word is also a harmless relative pathspec, and keeping it
    # covers a quoted pathspec that merely looks like one.
    case "$stage_redirect" in
      '>'|'>>'|'<'|'<<'|'<<<'|'<>'|'>|') printf 'P%s\n' "$stage_word"; stage_skip_next=2; continue ;;
      '>'*|'<'*) printf 'P%s\n' "$stage_word"; continue ;;
    esac
    # An unquoted glob that starts with `-` or with a glob character can
    # expand to a file named `-a` or `--interactive`; the tokenizer cannot
    # tell it from a quoted one. A glob under a directory is a pathspec.
    case "$stage_word" in
      -*[*?[]*|[*?[]*) printf 'I\n'; continue ;;
    esac
    if [ "$stage_options_done" -eq 0 ]; then
      case "$stage_word" in
        --)
          stage_options_done=1
          continue
          ;;
        --*)
          stage_long=${stage_word#--}
          stage_long=${stage_long%%=*}
          for stage_option in all interactive patch pathspec-from-file; do
            if long_option_abbreviates "$stage_long" "$stage_option"; then
              printf 'W\n'
              break
            fi
          done
          long_option_abbreviates "$stage_long" interactive && printf 'I\n'
          case "$stage_word" in
            *=*) ;;
            --file|--author|--date|--message|--reedit-message|--reuse-message|--fixup|--squash|--trailer|--template|--cleanup|--unified|--inter-hunk-context)
              stage_skip_next=1
              ;;
            # Its file lies outside the repository as often as not; the scan
            # is already whole-tree, so dropping the word loses nothing.
            *) long_option_abbreviates "$stage_long" pathspec-from-file && stage_skip_next=1 ;;
          esac
          continue
          ;;
        -?*)
          stage_short=${stage_word#-}
          while [ -n "$stage_short" ]; do
            stage_flag=${stage_short%"${stage_short#?}"}
            stage_short=${stage_short#?}
            case "$stage_flag" in
              a|p) printf 'W\n' ;;
              F|m|c|C|t|U) [ -n "$stage_short" ] || stage_skip_next=1; break ;;
              # -S and -u take only an attached optional value.
              S|u) break ;;
            esac
          done
          continue
          ;;
      esac
    fi
    printf 'P%s\n' "$stage_word"
  done
  return 0
}

# Given the records after `git add`, succeed when it may add ignored files:
# -f/--force (or a prefix of it, which Git accepts), or a word only known at
# run time — a variable, a brace expansion, or a glob that may match `-f`
# (one that starts with `-` or with a glob character; `src/*.js` cannot).
git_add_is_forced() {
  add_after_redirect=0
  while [ "$#" -gt 0 ]; do
    add_kind=${1%"${1#?}"}
    add_word=${1#?}
    shift
    case "$add_kind:$add_word" in
      # `2>&1` and `&>log` arrive split around a bare `&`; the arguments after
      # them still belong to this `git add`.
      3:'&')
        [ "$add_after_redirect" -eq 1 ] && continue
        case "${1-}" in
          ?'>'*|?'<'*) continue ;;
        esac
        return 1
        ;;
      3:'{'|3:'}') return 0 ;;
      3:*) return 1 ;;
      0:*) is_shell_command_separator "$add_word" && return 1 ;;
      *) return 0 ;;
    esac
    add_after_redirect=0
    case "$add_word" in
      *'>'|*'<') add_after_redirect=1 ;;
    esac
    # The tokenizer keeps `-f>log` whole; the shell passes `-f` to Git.
    add_prefix=${add_word%%[<>]*}
    case "$add_prefix" in
      *[!0-9]*) add_word=$add_prefix ;;
    esac
    case "$add_word" in
      -*[*?[]*|[*?[]*) return 0 ;;
      --) return 1 ;;
      --*) long_option_abbreviates "${add_word#--}" force && return 0 ;;
      -*f*) return 0 ;;
    esac
  done
  return 1
}

# Given the records after `cd` or `pushd`, print the one literal directory it
# changes to. Fail when only run time knows it: no operand ($HOME), `-`
# ($OLDPWD), an option or directory-stack entry, several operands (zsh
# substitutes), a dynamic or glob word, a tilde word other than an unquoted `~`
# or `~/...` while $shell_cd_home holds a known $HOME, a relative one that CDPATH may
# redirect ($shell_cd_cdpath), or a redirection that may fail and skip the cd.
shell_cd_target() {
  cd_target=
  cd_operands=0
  cd_dashdash=0
  cd_skip=0
  cd_dup=0
  while [ "$#" -gt 0 ]; do
    cd_kind=${1%"${1#?}"}
    cd_word=${1#?}
    shift
    if [ "$cd_skip" -eq 1 ]; then
      # `2>&1` arrives as `2>`, `&`, `1`.
      if [ "$cd_kind$cd_word" = '3&' ]; then
        cd_dup=1
        continue
      fi
      cd_skip=0
      # A redirection that fails skips the cd; these cannot fail.
      case "$cd_dup$cd_kind$cd_word" in
        101|102|00/dev/null) continue ;;
        *) return 1 ;;
      esac
    fi
    case "$cd_kind$cd_word" in
      0';'|0'&&'|0'||'|0'|'|3'&'|3')'|3'}') break ;;
      # Brace expansion adds operands; `(` is a syntax error.
      *) [ "$cd_kind" != 3 ] && [ "$cd_kind" != 2 ] || return 1 ;;
    esac
    cd_redirect=${cd_word#"${cd_word%%[!0-9]*}"}
    case "$cd_redirect" in
      '>'|'>>'|'<')
        cd_skip=1
        cd_dup=0
        continue
        ;;
      '>/dev/null'|'>>/dev/null'|'</dev/null') continue ;;
      *'>'*|*'<'*) return 1 ;;
    esac
    [ "$cd_kind" = 0 ] || return 1
    if [ "$cd_word$cd_dashdash$cd_operands" = --00 ]; then
      cd_dashdash=1
      continue
    fi
    cd_operands=$((cd_operands + 1))
    cd_target=$cd_word
  done
  [ "$cd_operands" -eq 1 ] || return 1
  case "$cd_target" in
    '~'|'~/'*)
      [ -n "$shell_cd_home" ] && [ "$shell_cd_home_known" -eq 1 ] || return 1
      cd_target=$shell_cd_home${cd_target#'~'}
      ;;
  esac
  case "$cd_target" in
    # zsh expands a leading `=` to a command path.
    ''|[-+=]*|'~'*|*[*?[]*) return 1 ;;
    /*|.|..|./*|../*) ;;
    *) [ "$shell_cd_cdpath" -eq 0 ] || return 1 ;;
  esac
  printf '%s\n' "$cd_target"
}

# Given `eval` or a shell name and the records after it, print how many of
# them the command takes, a colon, and the code it runs: eval's arguments
# joined by spaces, the script after -c, or a here-string. Fail with 1 when
# only run time knows that code, and with 2 when the command line holds none
# (a script file, or stdin from a pipe, a file or a here-document, whose body
# is tokenized in place).
shell_command_code() {
  code_shell=$1
  shift
  code_taken=0
  code_text=
  code_state=options
  code_c=0
  code_here=
  code_prev=
  while [ "$#" -gt 0 ]; do
    code_kind=${1%"${1#?}"}
    code_word=${1#?}
    case "$code_kind$code_word" in
      0';'|0'&&'|0'||'|0'|'|3'('|3')'|3'}') break ;;
      # `2>&1` arrives as `2>`, `&`, `1`.
      3'&')
        case "$code_prev" in
          *'>'|*'<') ;;
          *) break ;;
        esac
        ;;
      # Brace expansion.
      3*) return 1 ;;
    esac
    shift
    code_taken=$((code_taken + 1))
    code_prev=$code_word
    if [ "$code_shell" = eval ]; then
      case "$code_kind" in
        0|3|4)
          # A quoted operator is not one to eval, but eval parses it as one.
          case "$code_kind$code_word" in
            4';'|4'&&'|4'||'|4'|') ;;
            4*) return 1 ;;
          esac
          ;;
        *) return 1 ;;
      esac
      # eval's `--` may follow redirections, which apply to eval itself.
      if [ "$code_kind" = 0 ] && [ "$code_state" != script ]; then
        case "$code_state:${code_word#"${code_word%%[!0-9]*}"}" in
          redirect:*) code_state=options ;;
          *:'>'|*:'>>'|*:'<'|*:'<>'|*:'>|'|*:'<<<') code_state=redirect ;;
          *:'>'*|*:'<'*) ;;
          *:--) code_state=script; continue ;;
          *) code_state=script ;;
        esac
      fi
      code_text="$code_text${code_text:+ }$code_word"
      continue
    fi
    [ "$code_kind" = 3 ] && continue
    case "$code_state" in
      # The words after a -c script are its $0, $1, ...: data.
      script) continue ;;
      redirect) code_state=options; continue ;;
      here)
        code_state=options
        code_here=$code_kind$code_word
        continue
        ;;
      # An option value that splits may add -c.
      value)
        code_state=options
        case "$code_kind" in
          0|4) continue ;;
          *) return 1 ;;
        esac
        ;;
    esac
    # A $NAME this shell set to one plain word is that word, which may still
    # be an option such as -c.
    case "$git_child_code:$code_kind:$code_word" in
      0:[14]:'$'*)
        code_var=${code_word#?}
        case "$code_kind:$code_var" in
          4:'{'*'}') code_var=${code_var#?}; code_var=${code_var%?} ;;
        esac
        case "$code_var" in
          ''|[0-9]*|*[!A-Za-z0-9_]*) ;;
          *)
            case "$git_args_set" in
              *" $code_var "*)
                code_word=$(printf '%s\n' "$git_command_vars" | sed -n "s/^A	$code_var	//p")
                code_kind=0
                ;;
            esac
            ;;
        esac
        ;;
    esac
    [ "$code_kind" = 0 ] || return 1
    case "${code_word#"${code_word%%[!0-9]*}"}" in
      '<<<') code_state=here; continue ;;
      '<<<'*) code_here=0${code_word#*'<<<'}; continue ;;
      '>'|'>>'|'<'|'<>'|'>|') code_state=redirect; continue ;;
      '>'*|'<'*) continue ;;
    esac
    if [ "$code_state" = options ]; then
      case "$code_word" in
        --|-) code_state=operands; continue ;;
        --rcfile|--init-file) code_state=value; continue ;;
        --*) continue ;;
        [-+]*)
          case "$code_word" in
            -*c*) code_c=1 ;;
          esac
          # -o and -O take an option name.
          case "$code_word" in
            [-+]*[oO]*) code_state=value ;;
          esac
          continue
          ;;
      esac
    fi
    [ "$code_c" -eq 1 ] || return 2
    code_text=$code_word
    code_state=script
  done
  # A shell with no -c and no script file operand reads stdin.
  if [ "$code_shell" != eval ] && [ "$code_state" != script ]; then
    [ "$code_c" -eq 0 ] || return 2
    case "$code_here" in
      '') return 2 ;;
      0*) code_text=${code_here#0} ;;
      *) return 1 ;;
    esac
  fi
  printf '%s:%s\n' "$code_taken" "$code_text"
}

# Print, for command $1 and its gate records $2, the variables whose $NAME
# command word the commit/push gate may read without running it. "S<TAB>NAME":
# every $NAME and ${NAME} in $1 stands apart as a whole word, so a quoted
# "$NAME" command word is that one word. "R<TAB>NAME<TAB>VALUE": moreover an
# unquoted $NAME command word expands to the literal VALUE, whose words are
# plain and whose first word is an ordinary command, not git, a shell or a
# wrapper. That holds when NAME is assigned once, by a bare top-level
# `NAME=VALUE` that nothing before it makes conditional or moves into a
# subshell, and nothing in the line can set it another way: another
# assignment, a mention outside $NAME (read, unset, ${NAME:=x}), a dynamic
# name given to declare, read or printf, or a command name only run time
# knows; eval, source, trap and IFS, which can do any of that unseen; or git
# and the shells, whose code may read NAME in a child that lacks it.
# "A<TAB>NAME<TAB>VALUE": the same for a VALUE that is one plain word, except
# that git or a shell may run and $NAME may be glued to text other than a
# brace: an unquoted $NAME git argument, or a $NAME shell operand, in this
# shell is that word.
git_gate_command_vars() {
  printf '%s\n' "$2" | GGCV_CMD=$1 LC_ALL=C awk -v shellset="$SHELL_SET_VARIABLES_ERE" "$AWK_RECORD_SEPARATOR"'
    function base(t) { sub(/.*\//, "", t); return t }
    function delim(c) { return c == "" || c ~ /[ \t\n;&|()<>]/ }
    # The word from s to e - 1 is not glued to a neighbour, also across a
    # double quote: "$X"{a,} and {a,}$X expand to other words.
    function apart(s, e,   b, a) {
      b = s > 1 ? substr(cmd, s - 1, 1) : ""
      if (b == "\"") b = s > 2 ? substr(cmd, s - 2, 1) : ""
      a = substr(cmd, e, 1)
      if (a == "\"") a = substr(cmd, e + 1, 1)
      return delim(b) && delim(a)
    }
    # Of those neighbours, only a brace or an open paren makes the word from s
    # to e - 1 part of another one: the records keep every other glued text
    # in the same word.
    function braced(s, e,   b, a) {
      b = s > 1 ? substr(cmd, s - 1, 1) : ""
      if (b == "\"") b = s > 2 ? substr(cmd, s - 2, 1) : ""
      a = substr(cmd, e, 1)
      if (a == "\"") a = substr(cmd, e + 1, 1)
      return b ~ /[{}(]/ || a ~ /[{}(]/
    }
    { rec[++n] = $0 }
    END {
      cmd = ENVIRON["GGCV_CMD"]
      # zsh runs `$X eval ...` as eval when X is noglob or -.
      special = "^(git|eval|source|\\.|trap|enable|alias|unalias|exec|command|builtin|noglob|nocorrect|-|env|sudo|nice|nohup|time|xargs|cd|pushd|popd|set|shopt|declare|typeset|local|export|readonly|read|unset|mapfile|readarray|getopts|let|printf|wait|compgen|sh|bash|dash|zsh|ksh|mksh|ash|yash|posh|csh|tcsh|fish)$"
      unseen = "^(git|eval|source|\\.|trap|enable|alias|setopt|unsetopt|emulate|zmodload|autoload|exec|read|mapfile|readarray|getopts|select|coproc|=~|sh|bash|dash|zsh|ksh|mksh|ash|yash|posh|csh|tcsh|fish)$"
      # Of those, the words that matter as an argument too: a resolved $NAME
      # names an ordinary command, which runs no builtin its arguments name,
      # the same as that command written out.
      external = "^(git|=~|sh|bash|dash|zsh|ksh|mksh|ash|yash|posh|csh|tcsh|fish)$"
      namers = "^(declare|typeset|local|export|readonly|read|unset|mapfile|readarray|getopts|let|printf|wait|compgen)$"
      # These may run a builtin of this shell; env, sudo and the like cannot.
      wrappers = "^(command|builtin)$"
      reserved = "^(if|then|else|elif|fi|do|done|while|until|for|case|esac|select|function|coproc|!|in)$"
      abort = cmd ~ /IFS/ || index(cmd, "${!") || index(cmd, "\\\n")

      for (i = 1; i <= length(cmd); ) {
        if (substr(cmd, i, 1) !~ /[A-Za-z0-9_]/) { i++; continue }
        for (j = i; substr(cmd, j, 1) ~ /[A-Za-z0-9_]/; j++) ;
        name = substr(cmd, i, j - i)
        p1 = i > 1 ? substr(cmd, i - 1, 1) : ""
        if (name ~ /^[A-Za-z_]/) {
          if (p1 == "$") {
            used[name] = 1
            if (!apart(i - 1, j)) glued[name] = 1
            if (braced(i - 1, j)) joined[name] = 1
          } else if (p1 == "{" && i > 2 && substr(cmd, i - 2, 1) == "$") {
            used[name] = 1
            if (substr(cmd, j, 1) != "}") tainted[name] = 1
            else if (!apart(i - 2, j + 1)) glued[name] = 1
          } else if (substr(cmd, j, 1) == "=" && (i == 1 || p1 ~ /[ \t\n;]/)) assigned[name]++
          # An option word like `-C` or `+D` names no variable.
          else if (p1 ~ /[-+]/ && (i == 2 || delim(substr(cmd, i - 2, 1))) && delim(substr(cmd, j, 1))) optword[name] = 1
          else tainted[name] = 1
        }
        i = j
      }

      head = 1; wrapped = 0; namer = ""; blocked = 0; depth = 0; varhead = 0
      for (k = 1; k <= n; k++) {
        r = rec[k]; kind = substr(r, 1, 1); t = substr(r, 2)
        if (fd_dup_amp(r, rec[k - 1])) continue
        # A here-document body is tokenized like the line, so a ) in it reads
        # as a closing paren; depth after it says nothing.
        if (index(t, "<<")) blocked = 1
        if (record_separator(r) || kind == "3") {
          # A subshell or substitution that has closed leaves the assignments
          # after it unconditional and in this shell. Braces are not counted:
          # an argument } is emitted as 3} too, so it would close a group
          # that bash still holds open.
          if (t == "(") depth++
          else if (t == ")" && depth > 0) depth--
          else if (kind == "3") blocked = 1
          head = 1; wrapped = 0; namer = ""; varhead = 0
          continue
        }
        if (kind == "2" || kind == "5" || kind == "6") abort = 1
        if (kind == "0" && tolower(base(t)) ~ (varhead ? external : unseen)) {
          if (tolower(base(t)) == "git") gitrun = 1
          # A child shell cannot set NAME here, so only R is lost: its code
          # may read NAME as a command name where NAME is unset.
          else if (tolower(base(t)) ~ /^(sh|bash|dash|zsh|ksh|mksh|ash|yash|posh|csh|tcsh|fish)$/) shellrun = 1
          else abort = 1
        }
        if (namer != "") {
          if (kind != "0") {
            if (!(namer ~ /^(declare|typeset|local|export|readonly)$/ && t ~ /^[A-Za-z_][A-Za-z0-9_]*=/) \
                && !(namer == "printf" && nargs > 0 && printf_ok)) abort = 1
          } else {
            if (namer ~ /^(declare|typeset|local|export|readonly)$/ && t ~ /^-[A-Za-z]*n/) abort = 1
            if (namer == "printf" && nargs == 0) printf_ok = t !~ /^-/
          }
          nargs++
        } else if (kind == "0" && !varhead && base(t) ~ namers) {
          namer = base(t); nargs = 0; printf_ok = 0
        }
        if (head && t ~ /^[A-Za-z_][A-Za-z0-9_]*=/) {
          nm = t; sub(/=.*/, "", nm)
          arec[nm]++
          for (m = k - 1; m >= 1 && rec[m] == "0;"; m--) ;
          if ((kind == "0" || kind == "1" && substr(t, length(nm) + 2) ~ /^(\$HOME|\$\{HOME\})(\/[A-Za-z0-9_.\/:,@%+-]*)?$/) \
              && !blocked && !depth && (k == 1 || rec[k - 1] == "0;") \
              && (m < 1 || rec[m] != "0&&" && rec[m] != "0||" && rec[m] != "0|") \
              && (k == n || rec[k + 1] == "0;"))
            cand[nm] = substr(t, length(nm) + 2)
          continue
        }
        if (head && kind == "0" && t ~ reserved) { blocked = 1; continue }
        if (wrapped && kind == "0" && t ~ /^-/) continue
        if (head || wrapped) {
          wrapped = head && kind == "0" && base(t) ~ wrappers
          varhead = 1
          if (kind == "1" && t == "$" && rec[k + 1] == "3{" && rec[k + 3] == "3}") {
            heads[substr(rec[k + 2], 2)] = 1
            k += 3
          } else if (t ~ /^\$[A-Za-z_][A-Za-z0-9_]*$/) heads[substr(t, 2)] = 1
          else if (kind == "4" && t ~ /^\$\{[A-Za-z_][A-Za-z0-9_]*\}$/) heads[substr(t, 3, length(t) - 3)] = 1
          else {
            varhead = 0
            if (kind != "0") abort = 1
          }
          head = 0
        }
      }

      # NAME=~/x and NAME=$HOME/x start with HOME, unless the line may set it.
      home = ENVIRON["HOME"]
      if (home ~ /^\/[A-Za-z0-9_.\/@%+-]*$/ && !assigned["HOME"] && !tainted["HOME"] && !abort)
        for (nm in cand)
          if (match(cand[nm], /^(~|\$HOME|\$\{HOME\})(\/|$)/))
            cand[nm] = home substr(cand[nm], index(cand[nm], "/") ? index(cand[nm], "/") : length(cand[nm]) + 1)
      for (nm in cand) {
        if (arec[nm] != 1 || assigned[nm] != 1 || tainted[nm] || toupper(nm) ~ shellset) continue
        nw = split(cand[nm], w, /[ \t]+/)
        if (nw == 1 && !joined[nm] && w[1] ~ /^[A-Za-z0-9_.\/:,@%+-][A-Za-z0-9_.\/:=,@%+-]*$/) plain[nm] = cand[nm]
        if (glued[nm] || optword[nm]) continue
        # A case-insensitive file system runs GIT as git; zsh expands =git.
        ok = nw > 0 && tolower(base(w[1])) !~ special
        for (m = 1; m <= nw; m++)
          if (w[m] !~ /^[A-Za-z0-9_.\/:,@%+-][A-Za-z0-9_.\/:=,@%+-]*$/ || tolower(base(w[m])) == "git") ok = 0
        if (ok) resolved[nm] = cand[nm]
      }
      # A command name that resolves to nothing known may be declare or read.
      for (nm in heads) if (!(nm in resolved)) abort = 1
      for (nm in used) if (!glued[nm]) printf "S\t%s\n", nm
      if (!abort && !gitrun && !shellrun) for (nm in resolved) printf "R\t%s\t%s\n", nm, resolved[nm]
      if (!abort) for (nm in plain) printf "A\t%s\t%s\n", nm, plain[nm]
    }
  '
}

# Succeed when the records in "$@", the arguments of a one-word command name
# that may be git, cannot make it commit or push: each is a plain literal that
# is not git, a git-commit or git-push file, commit, push, or an option that
# moves the repository or sets config, and the command reads no input a shell
# could run. An alias or an external git-<name> is left to the git checks.
git_unknown_head_args_safe() {
  gua_prev=
  while [ "$#" -gt 0 ]; do
    case "$1" in
      0';'|0'&&'|0'||'|0'|'|3')'|3'}') return 0 ;;
      3'&')
        case "$gua_prev:${2-}" in
          *'>:'*) shift; [ "$#" -gt 0 ] && shift; continue ;;
          *:0'>'*) shift; continue ;;
          *) return 0 ;;
        esac
        ;;
      0?*) ;;
      *) return 1 ;;
    esac
    gua_prev=${1#?}
    case "$gua_prev" in
      *[!A-Za-z0-9_./:=,@%+\>-]*) return 1 ;;
      [Gg][Ii][Tt]|*/[Gg][Ii][Tt]|git-commit|git-push|*[/=]git-commit|*[/=]git-push|commit|push|-c*|-C*|--git-dir*|--work-tree*|--exec-path*|--config-env*|--namespace*|--no-verify|--no-gpg-sign) return 1 ;;
    esac
    shift
  done
}

# U marks a git commit or push group the scan cannot resolve; the Y record
# after it says why, for the closed-mode message.
git_unresolved() {
  printf 'U\nY%s\n' "$1"
}

# $1 in backticks when it is a short plain word, else a neutral stand-in: the
# reason must not echo a long or unusual word that may be a secret.
git_reason_word() {
  case "$1" in
    ''|*[!A-Za-z0-9_.\$\{\}-]*) printf 'a word' ;;
    *)
      if [ "${#1}" -le 24 ]; then printf '`%s`' "$1"; else printf 'a word'; fi
      ;;
  esac
}

# Succeed when word $1, whose expansions are all double-quoted, runs a file
# named by the text after its last slash whatever the expansions hold: that
# slash ends a directory, as in "$DIR/tool". Inside an expansion it does not:
# the text after the last slash of "${NAME:-/usr/bin/git}" or
# "$(echo /usr/bin/git)" is part of a value, not a file name. Each ${...},
# innermost first, is read as one value. One whose closing brace is not in the
# word (it was quoted apart) may hold all that follows, and a backslash in
# one may hide a brace. A closing paren after the last slash ends a
# substitution only in a word that holds one. zsh edits the value of a
# parameter behind a colon that follows its name, with slashes as its
# delimiters ("$NAME:s/a/b/").
git_word_file_name() {
  gwf_rest=$1
  while :; do
    case "$gwf_rest" in *'$'*) gwf_rest=${gwf_rest#*\$} ;; *) break ;; esac
    case "${gwf_rest#"${gwf_rest%%[!A-Za-z0-9_*@]*}"}" in :[A-Za-z\&]*) return 1 ;; esac
  done
  gwf_word=$1
  gwf_open='${'
  while :; do
    case "$gwf_word" in
      *"$gwf_open"*)
        gwf_rest=${gwf_word##*"$gwf_open"}
        case "${gwf_rest%%\}*}" in "$gwf_rest"|*'\'*) return 1 ;; esac
        gwf_word=${gwf_word%"$gwf_open"*}'$'${gwf_rest#*\}}
        ;;
      *) break ;;
    esac
  done
  case "${gwf_word##*/}" in *[\$\`]*) return 1 ;; esac
  case "$1" in *'$('*) case "${gwf_word##*/}" in *')'*) return 1 ;; esac ;; esac
  return 0
}

# Prints each line of $2 with $1 before it, as a printf piped to sed 's/^/X/'
# does, with no forked writer whose death would drop the lines.
lines_prefixed() {
  lp_rest=$2
  while :; do
    case $lp_rest in
      *'
'*)
        printf '%s%s\n' "$1" "${lp_rest%%'
'*}"
        lp_rest=${lp_rest#*'
'}
        ;;
      *) printf '%s%s\n' "$1" "$lp_rest"; return ;;
    esac
  done
}

is_git_commit_or_push() {
  cmd=$1
  git_alias_workdir=${2:-}
  [ -n "$git_alias_workdir" ] || git_alias_workdir=$(pwd) || producer_signal_mark "$?"
  (
    set -f
    words=$(git_gate_records "$cmd") || producer_signal_mark "$?"
    # Every later git_gate_records call reads code a shell or a git alias runs.
    gate_child_code=1
    old_ifs=$IFS
    IFS='
'
    # shellcheck disable=SC2086
    set -- $words
    IFS=$old_ifs

    git_command_vars=
    git_vars_failed=0
    case "$cmd" in
      *'$'*)
        git_command_vars=$(git_gate_command_vars "$cmd" "$words") \
          || { producer_signal_mark "$?"; git_command_vars=; git_vars_failed=1; }
        ;;
    esac
    # The resolvable variables whose assignment the scan has passed.
    git_vars_set=' '
    # The same for one-word git arguments (A), read only in this shell's own
    # code: code for a shell or a git alias runs in a child that lacks them.
    git_args_set=' '
    git_child_code=0
    # The git command at hand stands for a command name only run time knows.
    git_head_unknown=0
    git_head_sub=0
    git_cmd_reads_input=0
    case "$cmd" in
      *'|'*|*'<'*) git_cmd_reads_input=1 ;;
    esac

    unset git_builtin_names
    # A git alias expands per the configuration its command reads. That is
    # unknown once an earlier part of the line may write a config file
    # (git_config_mutable) or change the variables that locate one
    # (git_env_changed), or when the command's own assignments or options
    # that do so are dynamic. Literal ones are applied to the lookup.
    git_config_mutable=0
    git_env_changed=0
    git_env_args=
    git_env_dynamic=0
    # The git command at hand runs without its hooks or signing through its
    # environment or options (git_hooks_off), or after an earlier git config
    # on the line moved its hooks (git_hooks_moved).
    git_hooks_off=0
    git_hooks_moved=0
    # The same for GIT_DIR and GIT_WORK_TREE, which choose the repository a
    # commit or push uses.
    git_target_changed=0
    git_target_args=
    git_target_dynamic=0
    shell_head=
    git_config_args=
    git_config_dynamic=0
    git_alias_depth=0
    # Only a redirection to a descriptor or /dev/null writes no file.
    case "$cmd" in
      *'>'*)
        git_redirects=$(text_pipe "$cmd" sed -E 's/[0-9]*>&([0-9]+|-)([[:space:];&|)]|$)/\2/g; s/(&|[0-9]*)>>?[|]? *\/dev\/null([[:space:];&|)]|$)/\2/g') \
          || git_config_mutable=1
        case "$git_redirects" in *'>'*) git_config_mutable=1 ;; esac
        ;;
    esac
    # PATH decides which external git-<name> programs exist.
    git_external_known=1
    case "$cmd" in
      *PATH*|*--exec-path*) git_external_known=0 ;;
    esac

    command_start=1
    effective_c_dirs=
    effective_c_dynamic=0
    xargs_wrapped=0
    # Why a wrapper runs git in another root or directory the scan does not
    # follow.
    git_root_moved=
    # A wrapper word only run time knows: like effective_c_dynamic, except
    # that the git command behind it is still scanned in the hook's directory.
    git_wrapper_dynamic=0
    # A for or select loop names its words; they are not a command.
    git_fb_skip=0
    git_index_changed=0
    git_index_forced=0
    matched=1
    # A shell cd moves every later git command, across ; && || and out of a
    # { } group, but not out of a ( ) subshell or a here-document. The scan
    # follows a literal cd whose effect is certain (D records). Any other cd
    # leaves the working directory of every later git command unknown (U):
    # one behind a wrapper, in a pipeline, in a backgrounded list, in braces,
    # after control flow or anything that can redefine cd, after a command
    # that may relink its target, or one reached through && or || once its
    # and-or list ends, since the commands after that run whether or not it
    # did.
    shell_cd_dirs=
    shell_cd_count=0
    shell_cd_unknown=0
    shell_cd_lost=0
    shell_cd_cond=0
    shell_cd_pending=0
    shell_cd_in_list=0
    shell_cd_last=0
    shell_cd_piped=0
    shell_cd_wrapped=0
    shell_cd_braces=0
    shell_cd_untrusted=0
    shell_cd_mutable=0
    shell_cd_mutable_by=
    shell_cd_mutable_git=
    shell_cd_why=
    shell_cd_reason() { [ -n "$shell_cd_why" ] || shell_cd_why=$1; }
    shell_cd_function=0
    shell_cd_stack=
    shell_cd_prev=
    # An earlier command may change HOME without naming it, as arithmetic on a
    # variable read from a file does, so a tilde cd counts only before any
    # command other than cd in this shell (shell_cd_home_known).
    shell_cd_home_known=1
    shell_cd_home=
    case "${HOME:-}" in
      *'
'*) ;;
      /*) shell_cd_home=$HOME ;;
    esac
    shell_cd_cdpath=0
    [ -n "${CDPATH:-}" ] && shell_cd_cdpath=1
    case "$cmd" in
      *[Cc][Dd][Pp][Aa][Tt][Hh]*) shell_cd_cdpath=1 ;;
    esac
    # $1 is a separator or a kind-3 token, $2 the record after it, and $3
    # is 1 when $1 stands where a command starts.
    shell_cd_boundary() {
      shell_cd_last_was=$shell_cd_last
      shell_cd_last=0
      shell_cd_wrapped=0
      shell_cd_piped=0
      case "$1" in
        # cond 1: only && led here, so a cd holds for the rest of the chain;
        # cond 2: an || did, so what follows may run without the cd. A command
        # that runs only because a cd failed keeps its D: the cd fails the
        # same way in the scan, which then reports it could not run.
        '&&') [ "$shell_cd_cond" -eq 2 ] || shell_cd_cond=1 ;;
        '||')
          shell_cd_cond=2
          [ "$shell_cd_pending" -eq 0 ] || { shell_cd_unknown=1; shell_cd_reason "a cd may not run, since an || follows its && list"; }
          ;;
        '|')
          shell_cd_piped=1
          [ "$shell_cd_last_was" -eq 0 ] || { shell_cd_unknown=1; shell_cd_reason "a cd runs in a pipeline"; }
          ;;
        ';'|'&')
          [ "$shell_cd_pending" -eq 0 ] || { shell_cd_unknown=1; shell_cd_reason "a cd may not run, since its && list ends"; }
          # A backgrounded list runs its cds in a subshell.
          [ "$1:$shell_cd_in_list" != '&:1' ] || { shell_cd_unknown=1; shell_cd_reason "a cd runs in a background job"; }
          shell_cd_cond=0
          shell_cd_pending=0
          shell_cd_in_list=0
          ;;
        '{') [ "$3" -eq 0 ] || shell_cd_braces=$((shell_cd_braces + 1)) ;;
        '}')
          if [ "$3" -eq 1 ] && [ "$shell_cd_braces" -gt 0 ]; then
            shell_cd_braces=$((shell_cd_braces - 1))
          fi
          ;;
        '(')
          if [ "$2" = '3)' ]; then
            # `name()` defines a function, which may be cd itself.
            shell_cd_untrusted=1
            shell_cd_function=1
          else
            shell_cd_stack="$shell_cd_stack $shell_cd_count:$shell_cd_unknown:$shell_cd_cond:$shell_cd_pending:$shell_cd_in_list:$shell_cd_braces:$shell_cd_home_known"
            shell_cd_cond=0
            shell_cd_pending=0
            shell_cd_in_list=0
          fi
          ;;
        ')')
          if [ "$shell_cd_function" -eq 1 ]; then
            shell_cd_function=0
          elif [ -z "$shell_cd_stack" ]; then
            :
          elif [ "$shell_cd_untrusted" -eq 1 ]; then
            # A case pattern also ends in `)`; the subshell it closes is unknown.
            [ "$shell_cd_count" -eq 0 ] || { shell_cd_lost=1; shell_cd_reason "a cd runs in a subshell the scan cannot follow"; }
          else
            shell_cd_saved=${shell_cd_stack##* }
            shell_cd_stack=${shell_cd_stack% *}
            shell_cd_count=${shell_cd_saved%%:*}
            shell_cd_saved=${shell_cd_saved#*:}
            shell_cd_unknown=${shell_cd_saved%%:*}
            shell_cd_saved=${shell_cd_saved#*:}
            shell_cd_cond=${shell_cd_saved%%:*}
            shell_cd_saved=${shell_cd_saved#*:}
            shell_cd_pending=${shell_cd_saved%%:*}
            shell_cd_saved=${shell_cd_saved#*:}
            shell_cd_in_list=${shell_cd_saved%%:*}
            shell_cd_saved=${shell_cd_saved#*:}
            shell_cd_braces=${shell_cd_saved%%:*}
            shell_cd_home_known=${shell_cd_saved#*:}
            if [ "$shell_cd_count" -eq 0 ]; then
              shell_cd_dirs=
            else
              shell_cd_dirs=$(text_pipe "$shell_cd_dirs" sed -n "1,${shell_cd_count}p") || producer_signal_mark "$?"
            fi
          fi
          ;;
      esac
    }
    append_effective_c_dir() {
      record=$1
      case "$record" in
        # Tilde expansion is not modeled for a directory option.
        1*|0'~'*) effective_c_dynamic=1 ;;
        0*)
          dir=${record#?}
          effective_c_dirs="${effective_c_dirs:+$effective_c_dirs
}$dir"
          ;;
        *) effective_c_dynamic=1 ;;
      esac
    }
    append_wrapper_c_dir() {
      case "$1" in
        0'~'*|[!0]*) git_wrapper_dynamic=1 ;;
        *) append_effective_c_dir "$1" ;;
      esac
    }
    # $1 is GIT_DIR or GIT_WORK_TREE, $2 the record of the path git takes for
    # it. A commit or push is scanned with them, or fails per the policy.
    git_target_value() {
      case "$2" in
        0|0*'~'*|[!0]*) git_target_dynamic=1 ;;
        *) git_target_args="$git_target_args$1=${2#?}
" ;;
      esac
    }
    # $1 is a NAME=value record before a command name. A tilde in it expands.
    git_env_assignment() {
      git_env_name=${1#?}
      git_env_skips_hooks "$git_env_name" && git_hooks_off=1
      case "$git_env_name" in
        GIT_DIR=*|GIT_WORK_TREE=*) git_target_value "${git_env_name%%=*}" "${1%"$git_env_name"}${1#*=}" ;;
      esac
      is_git_config_env_name "${git_env_name%%=*}" || return 0
      case "$1" in
        0*'~'*|[!0]*) git_env_dynamic=1 ;;
        *) git_env_args="$git_env_args${1#?}
" ;;
      esac
    }
    # $1 is an option that changes the configuration git reads, $2 the record
    # of its value.
    git_config_option() {
      case "$2" in
        0*) git_config_args="$git_config_args$1
${2#?}
" ;;
        *) git_config_dynamic=1 ;;
      esac
    }
    # Set git_arg to record $1, or to the literal an unquoted $NAME in it
    # stands for.
    git_arg_record() {
      git_arg=$1
      case "$git_child_code$git_arg" in
        01'$'*) ;;
        *) return 0 ;;
      esac
      case "${git_arg#??}" in
        ''|*[!A-Za-z0-9_]*) return 0 ;;
      esac
      case "$git_args_set" in
        *" ${git_arg#??} "*)
          git_arg=0$(text_pipe "$git_command_vars" sed -n "s/^A	${git_arg#??}	//p") || producer_signal_mark "$?"
          ;;
      esac
    }
    # Print what git expands subcommand $1 to, with the status of
    # git_alias_lookup; one that only run time knows fails with 2, unless git
    # runs an external command by that name instead.
    git_subcommand_alias() (
      if [ "$git_config_mutable$git_env_changed$git_env_dynamic$git_config_dynamic$effective_c_dynamic$git_wrapper_dynamic$shell_cd_unknown$shell_cd_lost" = 00000000 ]; then
        git_alias_lookup "$1" "$git_alias_workdir" "$shell_cd_dirs
$effective_c_dirs" "$git_config_args" "$git_env_args"
        git_alias_status=$?
        [ "$git_alias_status" -eq 3 ] || exit "$git_alias_status"
      fi
      [ "$git_external_known" -eq 1 ] && git_has_external "$1" && exit 1
      exit 2
    )
    git_fb_want=
    while [ "$#" -gt 0 ]; do
      record=$1
      record_kind=${record%"${record#?}"}
      token=${record#?}

      if [ "$command_start" -eq 1 ]; then
        case "$record_kind$token" in
          0cd|0pushd|3*|0';'|0'&&'|0'||'|0'|') ;;
          0HOME=*) shell_cd_home_known=0 ;;
          0*=*) is_assignment_token "$token" || shell_cd_home_known=0 ;;
          *) shell_cd_home_known=0 ;;
        esac
        # Strip leading `NAME=value` assignments and no-op wrappers so a wrapped
        # invocation like `FOO=1 env git commit --no-verify` still reaches the
        # git check below. command_start stays 1 so the next token is re-examined
        # as the command head.
        if [ "$record_kind" != 5 ] && [ "$record_kind" != 6 ] && is_assignment_token "$token"; then
          case "$record_kind$git_command_vars" in
            [01]*"R	${token%%=*}	"*) git_vars_set="$git_vars_set${token%%=*} " ;;
          esac
          case "$record_kind$git_command_vars" in
            [01]*"A	${token%%=*}	"*) git_args_set="$git_args_set${token%%=*} " ;;
          esac
          git_env_assignment "$record"
          shift
          continue
        fi
        # `git>/dev/null` and `bash<<<code` are a command name and a
        # redirection; the name alone is matched below.
        head_name=${token%%[<>]*}
        if [ "$record_kind" = 0 ] && [ -n "$head_name" ] && [ "$head_name" != "$token" ]; then
          case "$head_name" in
            *[!0-9]*)
              shift
              set -- "0$head_name" "0${token#"$head_name"}" "$@"
              continue
              ;;
          esac
        fi
        # A redirection may precede the command name: `>/dev/null git commit`.
        # One that fails skips the command, so a cd after it is unknown.
        case "${token#"${token%%[!0-9]*}"}" in
          '>'|'>>'|'<'|'<>'|'>|')
            shell_cd_wrapped=1
            case "$token" in *'<'*) git_head_sub=1 ;; esac
            shift
            [ "${1-}" = '3&' ] && shift
            [ "$#" -gt 0 ] && shift
            continue
            ;;
          '>'*|'<'*)
            shell_cd_wrapped=1
            case "$token" in *'<'*) git_head_sub=1 ;; esac
            shift
            continue
            ;;
        esac
        # The next word may be the command name; whether a cd after it runs is
        # then unknown.
        if [ "$record_kind" = 6 ]; then
          shell_cd_mutable=1
          shift
          continue
        fi
        # A command name only run time knows may be git, a shell or eval;
        # git_gate_command_vars names the variables whose value is known
        # anyway. A quoted one whose value is not stands for one word, which
        # is git at worst: the git checks then read its arguments.
        git_var=
        case "$record_kind:$token:${2-}:${4-}" in
          '1:$:3{:3}') git_var=${3#?} ;;
          [14]:'$'*) git_var=${token#?} ;;
        esac
        case "$record_kind:$git_var" in
          4:'{'*'}') git_var=${git_var#?}; git_var=${git_var%?} ;;
        esac
        case "$git_var" in
          ''|[0-9]*|*[!A-Za-z0-9_]*) git_var= ;;
        esac
        if [ -n "$git_var" ]; then
          git_var_skip=1
          [ "$token" = '$' ] && git_var_skip=4
          git_var_value=
          case "$git_vars_set" in
            *" $git_var "*)
              git_var_value=$(text_pipe "$git_command_vars" sed -n "s/^R	$git_var	//p") || producer_signal_mark "$?"
              ;;
          esac
          if [ -n "$git_var_value" ]; then
            shift "$git_var_skip"
            if [ "$record_kind" = 1 ]; then
              # shellcheck disable=SC2086
              git_var_records=$(printf '0%s\n' $git_var_value) || producer_signal_mark "$?"
            else
              git_var_records=0$git_var_value
            fi
            IFS='
'
            # shellcheck disable=SC2086
            set -- $git_var_records "$@"
            IFS=$old_ifs
            continue
          fi
          if [ "$record_kind$git_var_skip$xargs_wrapped$git_head_sub" = 4100 ] \
            && [ "$shell_cd_untrusted$shell_cd_braces" = 00 ] && [ -z "$shell_cd_stack" ] \
            && [ "$git_cmd_reads_input" -eq 0 ] \
            && printf '%s\n' "$git_command_vars" | grep -qxF "S	$git_var"; then
            shift
            if git_unknown_head_args_safe "$@"; then
              git_head_unknown=1
              set -- 0git "$@"
              continue
            fi
            set -- "$record" "$@"
          fi
        fi
        # A quoted word names its file by the text after its last slash only
        # where that slash ends a directory (git_word_file_name).
        git_word_name=${token##*/}
        case "$record_kind:$token" in
          4:*[\$\`]*) git_word_file_name "$token" || git_word_name='$' ;;
        esac
        case "$record_kind:$git_word_name" in
          1:*|4:*[\$\`]*)
            printf 'G\n'
            case $record_kind:$token:${2-}:${3-}:${4-} in
              4:'${'[A-Z_]*':-'*'}':*|1:'$':'3{':?[A-Z_]*':-'*:'3}')
                # A substitution keeps such a word unread; the command's
                # file option takes text built that way instead.
                case $cmd in
                  *'$('*|*'`'*) git_unresolved "the command a \${NAME:-default} word runs is only known at run time; pass text that holds a substitution through the command's file option, such as --body-file or --text-file" ;;
                  *) git_unresolved "the command a \${NAME:-default} word runs is only known at run time" ;;
                esac
                ;;
              *) git_unresolved "the command name $(git_reason_word "$token") is only known at run time" ;;
            esac
            # The variable may be resolvable; the resolver itself failed.
            if [ -n "$git_var" ] && [ "$git_vars_failed" -eq 1 ]; then printf 'F\n'; fi
            matched=0
            shell_cd_mutable=1
            shift
            command_start=0
            continue
            ;;
        esac
        case "$token" in
          cd|pushd|popd)
            shift
            if [ "$token" != popd ] \
              && [ "$shell_cd_untrusted$shell_cd_piped$shell_cd_wrapped" = 000 ] \
              && [ "$shell_cd_cond" -ne 2 ] \
              && [ "$shell_cd_mutable" -eq 0 ] \
              && [ "$shell_cd_braces" -eq 0 ] \
              && { shell_cd_dir=$(shell_cd_target "$@") || producer_signal_mark "$?"; }; then
              shell_cd_dirs="${shell_cd_dirs:+$shell_cd_dirs
}$shell_cd_dir"
              shell_cd_count=$((shell_cd_count + 1))
              shell_cd_in_list=1
              [ "$shell_cd_cond" -eq 0 ] || shell_cd_pending=1
            else
              shell_cd_unknown=1
              if [ "$shell_cd_mutable" -eq 1 ]; then
                if [ -n "$shell_cd_mutable_by" ]; then
                  shell_cd_reason "a cd runs after $shell_cd_mutable_git$(git_reason_word "$shell_cd_mutable_by") that may create or relink paths"
                else
                  shell_cd_reason "a cd runs after a command that may create or relink paths"
                fi
              elif [ "$shell_cd_untrusted$shell_cd_piped$shell_cd_wrapped$shell_cd_braces" != 0000 ] || [ "$shell_cd_cond" -eq 2 ]; then
                shell_cd_reason "a cd runs after control flow, ||, in a pipeline, in braces or behind a redirection"
              else
                shell_cd_reason "a cd goes to a directory only known at run time"
              fi
            fi
            shell_cd_last=1
            command_start=0
            continue
            ;;
          # Reserved words start a command of their own, under control flow.
          if|then|else|elif|fi|do|done|while|until|for|case|esac|select|function|coproc|'!')
            shell_cd_untrusted=1
            shift
            case "$token" in
              for|select) git_fb_skip=1 ;;
            esac
            # `case WORD in` matches WORD, but expands it first. Parameter
            # transformations (e.g. Bash ${X@P}) and arithmetic can execute
            # stored code without a lexical command substitution. Keep those
            # subjects unresolved along with explicit command substitutions.
            if [ "$token" = case ] && [ "${2-}" = 0in ]; then
              case "${1-}" in
                [014]*'$('*|[014]*'`'*|[014]*'${'*|[014]*'$'*'['*) ;;
                [014]?*) shift 2 ;;
              esac
            fi
            continue
            ;;
          builtin)
            shell_cd_wrapped=1
            shift
            continue
            ;;
          # These can redefine or disable cd, or run code that does.
          # exec can also close a descriptor a later `2>&1` duplicates.
          alias|unalias|enable|disable|unset|unfunction|autoload|source|.|eval|exec|trap|shopt|setopt|unsetopt|emulate|*'['*']='*)
            shell_cd_untrusted=1
            ;;
        esac
        # The code a shell or eval runs from its arguments goes through the
        # same checks, in place: a shell's in a ( ) subshell, since its cds
        # do not leave it; eval's in this shell, whose later cds it already
        # made unknown. Code only run time knows may commit or push anywhere;
        # the policy then decides for the whole command, but the open policy
        # still scans the other git commands where they appear to run.
        case "${token##*/}" in
          eval|sh|bash|dash|zsh|ksh|mksh|ash|yash|posh|csh|tcsh)
            shift
            shell_code=$(shell_command_code "${token##*/}" "$@")
            shell_code_status=$?
            producer_signal_mark "$shell_code_status"
            # xargs may append -c and a script, or replace text in one.
            [ "$xargs_wrapped" -eq 0 ] || shell_code_status=1
            # Quoting the records do not follow (shell_quoting_unmodelled) may
            # hide a git command in that code: the policy decides, and the
            # index of the hook's directory is still scanned.
            [ "$shell_code_status" -ne 0 ] || ! shell_quoting_unmodelled "${shell_code#*:}" || shell_code_status=quoting
            case "$shell_code_status" in
              quoting)
                printf 'G\n'
                git_unresolved "quoting the scan does not follow"
                printf 'G\n'
                matched=0
                ;;
              0)
                shift "${shell_code%%:*}"
                shell_code_records=$(git_gate_records "${shell_code#*:}") || producer_signal_mark "$?"
                # An unbalanced ( or ) would restore the cd state of a
                # subshell around this command. printf writes a line even for
                # empty records: no line means it died.
                printf '%s\n' "$shell_code_records" \
                  | LC_ALL=C awk 'END { if (!NR) exit 200 } $0 == "3(" { d++ } $0 == "3)" && --d < 0 { exit 1 } END { if (d) exit 1 }' \
                  || { producer_signal_mark "$?"; shell_cd_untrusted=1; }
                # env -C and --chdir start the shell in their directory.
                shell_code_chdir=
                if [ -n "$effective_c_dirs" ]; then
                  # printf writes a line even for an empty value: no line means it died.
                  shell_code_chdir=$(printf '%s\n' "$effective_c_dirs" \
                    | LC_ALL=C awk '{ print "0cd"; print "0--"; print "0" $0; print "0;" } END { if (!NR) exit 200 }') \
                    || producer_signal_mark "$?"
                fi
                [ "$effective_c_dynamic$git_wrapper_dynamic" = 00 ] || shell_code_chdir="$shell_code_chdir
0cd
1\$
0;"
                # An assignment before eval may outlast it.
                [ -z "$git_env_args" ] && [ "$git_env_dynamic" -eq 0 ] || git_env_changed=1
                [ -z "$git_target_args" ] && [ "$git_target_dynamic" -eq 0 ] || git_target_changed=1
                git_child_code=1
                IFS='
'
                if [ "${token##*/}" = eval ]; then
                  # shellcheck disable=SC2086
                  set -- $shell_code_records "$@"
                elif [ -n "$shell_code_records" ]; then
                  # shellcheck disable=SC2086
                  set -- '3(' $shell_code_chdir $shell_code_records '3)' "$@"
                fi
                IFS=$old_ifs
                continue
                ;;
              1)
                printf 'G\n'
                git_unresolved "the shell code ${token##*/} runs is only known at run time"
                matched=0
                ;;
            esac
            shell_cd_mutable=1
            command_start=0
            continue
            ;;
        esac
        if is_git_gate_wrapper "${token##*/}"; then
          wrapper=${token##*/}
          shell_cd_wrapped=1
          # xargs appends words read from stdin, which may be any argument.
          [ "$wrapper" = xargs ] && xargs_wrapped=1
          # sudo and doas may run git with another HOME, and without GIT_DIR.
          case "$wrapper" in
            sudo|doas)
              git_env_dynamic=1
              [ -z "$git_target_args${GIT_DIR:-}${GIT_WORK_TREE:-}" ] || git_target_dynamic=1
              ;;
            chroot|nsenter) git_root_moved="$wrapper runs git under another root or namespace" ;;
          esac
          git_gate_wrapper_operands "$wrapper"
          wrapper_operands=$?
          shift
          while [ "$#" -gt 0 ]; do
            record=$1
            record_kind=${record%"${record#?}"}
            token=${record#?}
            case "$token" in
              --) shift; break ;;
              -*)
                case "$wrapper:$token" in
                  env:-C|env:--chdir)
                    shift
                    [ "$#" -gt 0 ] || break
                    append_wrapper_c_dir "$1"
                    shift
                    continue
                    ;;
                  env:--chdir=*)
                    append_wrapper_c_dir "$record_kind${token#--chdir=}"
                    shift
                    continue
                    ;;
                  env:-C?*)
                    append_wrapper_c_dir "$record_kind${token#-C}"
                    shift
                    continue
                    ;;
                  # env -S splits its string into more options and the command.
                  env:-S|env:--split-string)
                    shift
                    [ "$#" -gt 0 ] || break
                    env_split=$1
                    ;;
                  env:-S?*) env_split=$record_kind${token#-S} ;;
                  env:--split-string=*) env_split=$record_kind${token#--split-string=} ;;
                  # -i and -u remove variables that locate git configuration.
                  env:-|env:--ignore-environment|env:--unset|env:--unset=*|env:-[!-]*[iu]*|env:-[iu]*)
                    git_env_dynamic=1
                    [ -z "$git_target_args${GIT_DIR:-}${GIT_WORK_TREE:-}" ] || git_target_dynamic=1
                    env_split=
                    ;;
                  *) env_split= ;;
                esac
                wrapper_value=
                wrapper_takes=1
                if [ -z "$env_split" ]; then
                  wrapper_option_takes_value "$wrapper" "$token" && wrapper_takes=0
                  [ -z "$wrapper_value_glued" ] || wrapper_value=$record_kind$wrapper_value_glued
                  if [ "$wrapper_takes" -eq 0 ]; then
                    shift
                    wrapper_value=${1-}
                  fi
                  # A cluster such as env -iS or -iC, and the options of sudo
                  # that move the command.
                  case "$wrapper:$wrapper_value_option" in
                    env:S) env_split=$wrapper_value ;;
                    env:C|sudo:D|sudo:--chdir) git_root_moved="$wrapper changes the directory git runs in" ;;
                    sudo:R|sudo:--chroot) git_root_moved="sudo --chroot runs git under another root" ;;
                  esac
                fi
                if [ -n "$env_split" ]; then
                  shift
                  # env -S splits at any whitespace and has escapes of its
                  # own (`\_` separates words); read it as shell words only
                  # when every character means the same to both.
                  case "$env_split" in
                    0*[!A-Za-z0-9_./=:,+@%^~?*\'\"\ \	-]*) env_split=1 ;;
                  esac
                  if [ "${env_split%"${env_split#?}"}" != 0 ]; then
                    printf 'G\n'
                    git_unresolved "env -S splits a string only known at run time"
                    matched=0
                    break
                  fi
                  git_child_code=1
                  IFS='
'
                  git_set_records=$(git_gate_records "${env_split#?}") || producer_signal_mark "$?"
                  # shellcheck disable=SC2086
                  set -- $git_set_records "$@"
                  IFS=$old_ifs
                  continue
                fi
                # A word that may split, or be -C, may move the command.
                [ "$record_kind" = 0 ] || git_wrapper_dynamic=1
                if [ "$wrapper_takes" -eq 0 ]; then
                  case "${1-}" in
                    1*|2*) git_wrapper_dynamic=1 ;;
                  esac
                  [ "$#" -gt 0 ] && shift
                else
                  shift
                fi
                ;;
              *)
                is_assignment_token "${1#?}" && { git_env_assignment "$1"; shift; continue; }
                # `{}`, as in `xargs -I{}`, is a word, not a group.
                case "$record" in
                  3'{'|3'}') shift; continue ;;
                esac
                break
                ;;
            esac
          done
          # timeout's duration, flock's lock file, taskset's mask and chroot's
          # new root come before the command.
          while [ "$wrapper_operands" -gt 0 ] && [ "$#" -gt 0 ]; do
            case "$1" in
              0';'|0'&&'|0'||'|0'|'|3*) break ;;
              0*|4*) ;;
              *) git_wrapper_dynamic=1 ;;
            esac
            wrapper_operands=$((wrapper_operands - 1))
            shift
          done
          # `flock FILE -c CODE` runs CODE with sh -c.
          case "$wrapper:${1-}" in
            flock:0-c|flock:0--command)
              git_fb_found=0
              git_fb_flag=0
              [ "$#" -lt 2 ] || git_gate_fallback_code "${2#?}"
              if [ "$git_fb_found" -eq 1 ]; then
                [ "$git_hooks_off" -eq 0 ] || git_fb_flag=1
                git_gate_fallback_emit flock
                matched=0
              fi
              shift
              [ "$#" -gt 0 ] && shift
              ;;
          esac
          continue
        fi
        # zsh runs the unquoted word `=name` as the file name has on PATH,
        # and a git-commit or git-push file is git with that subcommand.
        case "$record_kind$token" in
          0*/*) ;;
          0=*) git_word_name=${token#=} ;;
        esac
        case "$git_word_name" in
          git-commit|git-push)
            shift
            set -- 0git "0${git_word_name#git-}" "$@"
            continue
            ;;
        esac
        if [ "$git_word_name" = git ]; then
          shift
          git_alias_depth=0
          git_option_unlisted=
          git_split_c=0
          git_split_hooks=0
          git_spec=0
          [ "$shell_cd_mutable" -eq 0 ] || git_config_mutable=1
          while [ "$#" -gt 0 ]; do
            # A redirection is not a git argument: `git 2>&1 commit`,
            # `git &>log commit`.
            git_redirects_ahead "$@"
            shift "$git_redir_n"
            [ "$#" -gt 0 ] || break
            git_arg_record "$1"
            record=$git_arg
            token=${record#?}
            # `git --version && cd x` still reaches the cd.
            case "$record" in
              3*|0';'|0'&&'|0'||'|0'|') break ;;
            esac
            shift
            # A word only run time knows may be an option that moves the
            # repository, or the subcommand itself: scan it as a commit in an
            # unknown directory. A long option's quoted value is one word.
            if git_option_takes_value "$token"; then
              git_redirects_ahead "$@"
              shift "$git_redir_n"
              [ "$#" -gt 0 ] || continue
              # A separator is no value: git fails there, and the command
              # behind the separator is one of its own.
              case "$1" in
                0';'|0'&&'|0'||'|0'|'|'3&'|'3)') continue ;;
              esac
              git_arg_record "$1"
              shift
              set -- "$git_arg" "$@"
              [ "$token" = -C ] && append_effective_c_dir "$1"
              git_value=$1
              shift
              case "$token" in
                -c|--git-dir) git_config_option "$token" "$git_value" ;;
                --config-env) git_config_dynamic=1 ;;
              esac
              case "$token" in
                -c|--config-env) git_config_skips_hooks "${git_value#?}" && git_hooks_off=1 ;;
              esac
              case "$token" in
                --git-dir) git_target_value GIT_DIR "$git_value" ;;
                --work-tree) git_target_value GIT_WORK_TREE "$git_value" ;;
              esac
              case "$git_value" in
                0*|4*) continue ;;
              esac
              # Only a split of an unquoted -C value makes the subcommand
              # commit here: git_split_c keeps the refusal of a flag that
              # skips hooks for commit alone apart (S).
              case "$token:$git_value:${1-}" in
                -C:1*:0commit) ;;
                -C:1*) git_split_c=1 ;;
              esac
              token=commit
              effective_c_dynamic=1
              git_spec=1
            else
              case "$record" in
                0--git-dir=*|0--bare) git_config_args="$git_config_args$token
" ;;
                0--config-env=*|4--git-dir=*|4--config-env=*) git_config_dynamic=1 ;;
              esac
              case "$token" in
                --config-env=*) git_config_skips_hooks "${token#--config-env=}" && git_hooks_off=1 ;;
              esac
              case "$token" in
                --git-dir=*) git_target_value GIT_DIR "${record%"$token"}${token#*=}" ;;
                --work-tree=*) git_target_value GIT_WORK_TREE "${record%"$token"}${token#*=}" ;;
              esac
              case "$record" in
                0-*)
                  # Behind an option git does not list, which word is the
                  # subcommand is unknown: a commit the scan cannot resolve.
                  # A command name that only may be git has options of its
                  # own.
                  if [ "$git_head_unknown" -eq 1 ] || git_runs_past_option "$token"; then continue; fi
                  git_stops_at_option "$token" && break
                  git_option_unlisted=$token
                  token=commit
                  ;;
                4--*=*)
                  case "${token%%=*}" in
                    *[!A-Za-z-]*) ;;
                    *)
                      git_runs_past_option "$token" && continue
                      ;;
                  esac
                  ;;
              esac
              if [ "${record%"$token"}" != 0 ]; then
                token=commit
                effective_c_dynamic=1
                git_spec=1
              fi
            fi

            case "$token" in
              status|log|diff|show|add|stage|rev-parse|config|remote|branch|tag|ls-files|describe|shortlog|blame|grep|fetch) ;;
              # Checkout, hooks and the rest may move a path a later cd follows.
              *)
                shell_cd_mutable=1
                [ -n "$shell_cd_mutable_by" ] || { shell_cd_mutable_by=$token; shell_cd_mutable_git='git '; }
                ;;
            esac
            case "$token" in
              commit|push)
                # A root or directory the scan cannot follow gets a group of
                # its own, so that the work tree is still scanned as before.
                [ -z "$git_root_moved" ] || { printf 'G\n'; git_unresolved "$git_root_moved"; }
                [ "$git_wrapper_dynamic" -eq 0 ] || { printf 'G\n'; git_unresolved "a wrapper option or operand before git is only known at run time"; }
                # One G-led group per git command: a later `git commit -a`
                # in the same command line must not hide behind an earlier
                # plain commit or push.
                printf 'G\n'
                [ "$git_head_unknown" -eq 1 ] && git_unresolved "git is reached through a command name only known at run time"
                [ -z "$git_option_unlisted" ] || git_unresolved "git is given $(git_reason_word "$git_option_unlisted"), an option the scan does not know: the word after it may be its value or the subcommand"
                [ "$effective_c_dynamic" -eq 1 ] && git_unresolved "a git option or argument is only known at run time; an unquoted variable may split into more words, so quote it"
                [ "$shell_cd_unknown$shell_cd_lost" = 00 ] || git_unresolved "${shell_cd_why:-an earlier cd could not be followed}"
                [ -n "$shell_cd_dirs" ] && lines_prefixed D "$shell_cd_dirs"
                [ -n "$effective_c_dirs" ] && lines_prefixed D "$effective_c_dirs"
                [ "$git_target_changed$git_target_dynamic" = 00 ] || git_unresolved "GIT_DIR or GIT_WORK_TREE changes in a way the scan cannot follow"
                [ -n "$git_target_args" ] && lines_prefixed E "${git_target_args%?}"
                # N: a flag that disables hooks or signing, also from code
                # that is_git_hook_bypass cannot see in the command line.
                git_words_skip_hooks "$token" "$@"
                if [ "$git_hooks_off$git_hooks_moved" != 00 ]; then
                  printf 'N\n'
                elif [ "$git_split_hooks" -eq 1 ]; then
                  printf 'S\n'
                fi
                if [ "$token" = commit ]; then
                  [ "$xargs_wrapped" -eq 1 ] && printf 'I\n'
                  [ "$git_index_changed" -eq 1 ] && printf 'I\n'
                  [ "$git_index_forced" -eq 1 ] && printf 'X\n'
                  stage_records=$(git_commit_stage_records "$@") || producer_signal_mark "$?"
                  [ -n "$stage_records" ] && printf '%s\n' "$stage_records"
                fi
                matched=0
                break
                ;;
              # Stages after PreToolUse, like `git commit -a`; the scan cannot
              # tell which paths, so a later commit scans all of them.
              add|stage|rm|mv)
                git_index_changed=1
                case "$token" in
                  add|stage) git_add_is_forced "$@" && git_index_forced=1 ;;
                esac
                break
                ;;
              # It may define an alias a later git command runs.
              config)
                git_config_mutable=1
                git_config_sets_hooks "$@" && git_hooks_moved=1
                break
                ;;
              *)
                git_is_builtin "$token" && break
                # Expand an alias in place, so that the checks above see the
                # git command it runs. Git refuses an alias loop.
                git_alias=$(git_subcommand_alias "$token") || producer_signal_mark "$?"
                case "$?" in
                  0)
                    if [ "$git_alias_depth" -lt 10 ]; then
                      git_alias_depth=$((git_alias_depth + 1))
                      git_child_code=1
                      IFS='
'
                      git_set_records=$(git_gate_records "$git_alias") || producer_signal_mark "$?"
                      # shellcheck disable=SC2086
                      set -- $git_set_records "$@"
                      IFS=$old_ifs
                      continue
                    fi
                    ;;
                  1) break ;;
                esac
                # As in git_gate_fallback_emit, an empty group after it still
                # scans the index of the hook's directory under the open policy.
                printf 'G\n'
                git_unresolved "git $(git_reason_word "$token") is an alias or external command that could not be expanded"
                printf 'G\n'
                matched=0
                break
                ;;
            esac
          done
          git_env_args=
          git_hooks_off=0
          # A command other than git may also relink a path a later cd uses.
          [ "$git_head_unknown" -eq 0 ] || shell_cd_mutable=1
          git_head_unknown=0
          git_env_dynamic=0
          git_target_args=
          git_target_dynamic=0
          git_root_moved=
          command_start=0
          continue
        fi
        # The scan resolves every cd before the command runs, so any earlier
        # command that may create, remove or relink a path leaves a later cd
        # unknown. These cannot; redirections write regular files only.
        case "$record_kind$token" in
          # A brace expansion where a command starts is the words it
          # yields, the first of them the command.
          '3{')
            shift
            if [ "$git_fb_skip" -eq 0 ] && git_gate_fallback_braces '' "$@"; then
              git_fb_found=0
              git_fb_flag=0
              git_gate_fallback_scan 1 "$record" "$@"
              if [ "$git_fb_found" -eq 1 ]; then
                [ "$git_hooks_off" -eq 0 ] || git_fb_flag=1
                git_gate_fallback_emit "$token"
                matched=0
              fi
            fi
            set -- "$record" "$@"
            ;;
          3*|0';'|0'&&'|0'||'|0'|') ;;
          *)
            if [ "$record_kind" != 0 ] || ! git_gate_inert_head "$token"; then
              # A command the gate does not know may still run git commit or
              # push from its arguments. A quoted NAME=value word (5) names
              # no command that exists.
              # It finds one behind the letters git, an expansion, a
              # pattern or a brace. A quote or a backslash may part those
              # letters (g''it): the records hold each word without them,
              # and a word that still holds one there is code or text of
              # its own. Asked once, for all the records from here on. A
              # quoted word that reaches this point names its file
              # ("$DIR/runner") and is such a command too.
              case "$git_fb_want" in
                '')
                  git_fb_want=0
                  case "$cmd" in
                    *[Gg][Ii][Tt]*|*[\$\`]*|*[\*\?\[\{]*) git_fb_want=1 ;;
                    *[\\\'\"]*)
                      case "$*" in
                        *[Gg][Ii][Tt]*|*[\\\'\"]*) git_fb_want=1 ;;
                      esac
                      ;;
                  esac
                  ;;
              esac
              case "$record_kind$git_fb_skip$git_fb_want" in
                [04]01)
                  git_fb_found=0
                  git_fb_flag=0
                  git_gate_fallback_scan 1 "$@"
                  if [ "$git_fb_found" -eq 1 ]; then
                    [ "$git_hooks_off" -eq 0 ] || git_fb_flag=1
                    git_gate_fallback_emit "${token##*/}"
                    matched=0
                  fi
                  ;;
              esac
              # gh subcommands that only talk to the API; checkout, clone,
              # download, extension and alias may write or relink local paths.
              case "$record_kind${token##*/} ${2-} ${3-}" in
                '0gh 0auth 0status'|'0gh 0api '*|'0gh 0search '*|'0gh 0status '*) ;;
                '0gh 0pr 0view'|'0gh 0pr 0list'|'0gh 0pr 0checks'|'0gh 0pr 0diff'|'0gh 0pr 0status'|'0gh 0pr 0edit'|'0gh 0pr 0comment') ;;
                '0gh 0issue 0view'|'0gh 0issue 0list'|'0gh 0issue 0comment'|'0gh 0run 0view'|'0gh 0run 0list'|'0gh 0run 0watch') ;;
                '0gh 0repo 0view'|'0gh 0release 0view'|'0gh 0release 0list') ;;
                *)
                  shell_cd_mutable=1
                  [ -n "$shell_cd_mutable_by" ] || shell_cd_mutable_by=${token##*/}
                  ;;
              esac
            fi
            ;;
        esac
      fi

      mentions_git_config_env "$token" && git_env_changed=1
      # Only these builtins set or remove a variable named in an argument;
      # any other command, such as cat for a commit message, does not.
      [ "$command_start" -eq 1 ] && shell_head=$record_kind$token
      case "$shell_head" in
        0export|0unset|0declare|0typeset|0readonly|0local|0read)
          mentions_git_target_env "$token" && git_target_changed=1
          ;;
      esac
      shift
      if [ "$record_kind" = 3 ] || is_shell_command_separator "$token"; then
        # `>&2` and `2>&1` redirect; they neither background anything nor
        # start a command.
        case "$record_kind$token:$shell_cd_prev" in
          '3&:'*'>'|'3&:'*'<') shell_cd_prev=$token; continue ;;
          *) shell_cd_boundary "$token" "${1-}" "$command_start" ;;
        esac
        command_start=1
        effective_c_dirs=
        effective_c_dynamic=0
        git_wrapper_dynamic=0
        xargs_wrapped=0
        git_root_moved=
        git_fb_skip=0
        git_head_sub=0
        # An assignment no git command took may stay in the environment.
        [ -z "$git_env_args" ] && [ "$git_env_dynamic" -eq 0 ] || git_env_changed=1
        git_env_args=
        git_env_dynamic=0
        git_hooks_off=0
        [ -z "$git_target_args" ] && [ "$git_target_dynamic" -eq 0 ] || git_target_changed=1
        git_target_args=
        git_target_dynamic=0
        git_config_args=
        git_config_dynamic=0
      else
        command_start=0
      fi
      shell_cd_prev=$token
    done
    return "$matched"
  )
}

is_git_hook_bypass() {
  cmd=$1
  (
    set -f
    words=$(git_command_records "$cmd")
    old_ifs=$IFS
    IFS='
'
    # shellcheck disable=SC2086
    set -- $words
    IFS=$old_ifs

    while [ "$#" -gt 0 ]; do
      token=${1#?}
      shift
      case "$token" in
        --no-verify|--no-gpg-sign) return 0 ;;
      esac
    done
    return 1
  )
}

check_git_command() {
  # A default-value command word reads as its name where the gate can tell
  # what it runs (default_words_as_names); anywhere else it stays a name only
  # run time knows.
  cmd=$(default_words_as_names "$1") || producer_signal_mark "$?"
  [ "$cmd" != "$1" ] || cmd=$(default_words_as_names "$1" heredoc) || producer_signal_mark "$?"
  workdir=${2:-}
  # Quoting the records do not follow (shell_quoting_unmodelled) may hide a
  # git command anywhere on the line: the policy decides, and the index of
  # the hook's directory is still scanned.
  if shell_quoting_unmodelled "$1"; then
    git_c_records=$(printf 'G\n'; git_unresolved 'quoting the scan does not follow'; printf 'G\n')
    git_command_status=0
  else
    git_c_records=$(is_git_commit_or_push "$cmd" "$workdir")
    git_command_status=$?
  fi
  producer_signal_mark "$git_command_status"
  if [ "$git_command_status" -eq 0 ]; then
    if is_git_hook_bypass "$cmd" || text_pipe "$git_c_records" grep -qx N; then
      info "$PROGRAM: blocked git command that disables hooks/signing"
      exit 2
    fi
    case "
$git_c_records
" in
      *'
S
'*)
        info "$PROGRAM: blocked git command that may disable hooks: an unquoted git -C value is only known at run time and may split into more words, one of them the subcommand commit, which reads -n as --no-verify; quote the value (git -C \"\$DIR\") or write the path out"
        exit 2
        ;;
    esac
    if ! command -v git >/dev/null 2>&1; then
      handle_hook_infrastructure_failure PreToolUse "${HOOK_INPUT:-}" \
        "$PROGRAM: git is unavailable, so staged changes could not be scanned;"
      return $?
    fi
    # A group with U cannot be scanned. The closed policy blocks the whole
    # command; the open policy still scans every other group.
    if text_pipe "$git_c_records" grep -qx F; then
      handle_hook_infrastructure_failure PreToolUse "${HOOK_INPUT:-}" \
        "$PROGRAM: awk failed while reading the command variables of this command, so a git commit or push it may run could not be resolved;"
    elif text_pipe "$git_c_records" grep -qx U; then
      git_c_reason=$(printf '%s\n' "$git_c_records" | sed -n 's/^Y//p' | head -n 1)
      handle_hook_infrastructure_failure PreToolUse "${HOOK_INPUT:-}" \
        "$PROGRAM: a git commit or push may run in a working directory, or with arguments, a git alias or shell code, that could not be resolved safely (${git_c_reason:-unresolved}); run that git command as its own Bash call, as git -C <absolute path> with literal arguments;"
    fi
    (
      set -f
      git_scan_status=0
      git_group=
      git_in_group=0
      git_ifs=$IFS
      IFS='
'
      # The trailing G flushes the last group.
      # shellcheck disable=SC2086
      for git_c_record in $git_c_records G; do
        if [ "$git_c_record" != G ]; then
          git_group="$git_group$git_c_record
"
          continue
        fi
        case "
$git_group" in
          *'
U
'*) git_in_group=0 ;;
        esac
        if [ "$git_in_group" -eq 1 ]; then
          IFS=$git_ifs
          scan_git_command_group "${workdir:-$PWD}" "$git_group"
          git_group_status=$?
          # A finding outranks every other status. A scanner that failed
          # outranks a scan that could not run, whose default is open.
          case "$git_scan_status:$git_group_status" in
            1:*|*:0) ;;
            *:1|0:*) git_scan_status=$git_group_status ;;
            "$SCAN_STATUS_UNAVAILABLE":*|"$GIT_SCAN_STATUS_NO_REPOSITORY":*)
              case "$git_group_status" in
                "$SCAN_STATUS_UNAVAILABLE"|"$GIT_SCAN_STATUS_NO_REPOSITORY") ;;
                *) git_scan_status=$git_group_status ;;
              esac
              ;;
          esac
        fi
        git_in_group=1
        git_group=
      done
      exit "$git_scan_status"
    )
    git_scan_status=$?
    case "$git_c_records" in
      *'
'[WIPX]*) git_scan_message="changes this git commit would stage contain secret-like values; blocking git command" ;;
      *) git_scan_message="staged changes contain secret-like values; blocking git command" ;;
    esac
    if [ "$git_scan_status" -eq "$GIT_SCAN_STATUS_NO_REPOSITORY" ]; then
      handle_hook_infrastructure_failure PreToolUse "${HOOK_INPUT:-}" \
        "$PROGRAM: a git commit or push runs in a directory that does not exist or is not a git repository when the hook runs, such as one this command creates, so what it commits could not be scanned; create the repository in one Bash call and commit or push in the next;"
      return $?
    fi
    block_on_scan_status "$git_scan_status" "$git_scan_message" ''
  fi
}

# Scan one git commit/push command: apply its D<dir> cwd changes in order, then
# scan the index plus whatever its W/P records say Git will stage itself.
scan_git_command_group() (
  set -f
  CDPATH= cd -- "$1" 2>/dev/null || exit "$SCAN_STATUS_UNAVAILABLE"
  group_stage_all=0
  group_untracked=0
  group_pathspecs=
  group_env=
  group_ifs=$IFS
  IFS='
'
  # shellcheck disable=SC2086
  for group_record in $2; do
    case "$group_record" in
      D*)
        # A shell cd resolves `..` logically unless `set -P` is on; git -C and
        # env -C resolve it physically. Refuse to guess when they disagree.
        group_physical=$(CDPATH= cd -P -- "${group_record#D}" 2>/dev/null && pwd -P) \
          || { producer_signal_mark "$?"; exit "$GIT_SCAN_STATUS_NO_REPOSITORY"; }
        CDPATH= cd -- "${group_record#D}" 2>/dev/null || exit "$GIT_SCAN_STATUS_NO_REPOSITORY"
        group_here=$(pwd -P) || { producer_signal_mark "$?"; exit "$SCAN_STATUS_UNAVAILABLE"; }
        [ "$group_here" = "$group_physical" ] || exit "$SCAN_STATUS_UNAVAILABLE"
        ;;
      E*) group_env="$group_env${group_record#E}
" ;;
      W) group_stage_all=1 ;;
      I) group_stage_all=1; [ "$group_untracked" -eq 2 ] || group_untracked=1 ;;
      X) group_stage_all=1; group_untracked=2 ;;
      P*) group_pathspecs="$group_pathspecs${group_record#P}
" ;;
      *) exit "$SCAN_STATUS_UNAVAILABLE" ;;
    esac
  done
  # Git reads a relative GIT_DIR or GIT_WORK_TREE from where it starts; the
  # scan changes directory after that.
  for group_assignment in $group_env; do
    group_value=${group_assignment#*=}
    case "$group_value" in
      /*) ;;
      *) group_value=$(pwd -P)/$group_value || producer_signal_mark "$?" ;;
    esac
    export "${group_assignment%%=*}=$group_value"
  done
  # The scan runs Git from the work tree root, where it would find another
  # repository than the one GIT_WORK_TREE was given with.
  case "
$group_env" in
    *'
GIT_DIR='*|'
') ;;
    *)
      GIT_DIR=$(git rev-parse --absolute-git-dir 2>/dev/null) || { producer_signal_mark "$?"; exit "$GIT_SCAN_STATUS_NO_REPOSITORY"; }
      export GIT_DIR
      ;;
  esac
  # shellcheck disable=SC2086
  set -- $group_pathspecs
  IFS=$group_ifs
  set +f
  scan_commit_candidate "$group_stage_all" "$group_untracked" "$@"
)

AG_LIB_VERSION=3.22.0
