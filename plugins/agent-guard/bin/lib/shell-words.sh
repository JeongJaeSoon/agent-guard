# shellcheck shell=sh
# A code module of bin/agent-guard, which sources it before dispatch: the
# shell tokenizers the Bash path checks and the git gate share:
# shell_command_words, git_command_records and their memoized _to forms.
# Sourcing it defines functions only (tests/lib-files.sh). The last line names
# its release.

is_shell_command_separator() {
  case "$1" in
    ';'|'&&'|'||'|'|') return 0 ;;
    *) return 1 ;;
  esac
}

# Set SHELL_WORD_NL to the byte shell_command_words writes for a newline in
# $1. Text without a newline yields no such byte, so a newline, which no word
# holds, stands in for it there and costs no process.
shell_words_marker() {
  SHELL_WORD_NL='
'
  case "$1" in *"$SHELL_WORD_NL"*) SHELL_WORD_NL=$(printf '\034') || producer_signal_mark "$?" ;; esac
}

# Succeed when $1 may hold quoting that git_command_records and the other word
# readers of the Bash checks do not follow, and that shells do not all read
# alike: a $'...' string whose text up to its next quote ends in a backslash,
# or, inside double quotes, a parameter expansion whose text up to its next }
# holds a quote, a backslash, a backquote or another expansion in braces. A
# caller then reads no word as quoted data. A first pass looks at each $ once
# and starts no process; only text it cannot rule out is read in full, and
# text that read does not follow (a substitution, a here-document) counts.
shell_quoting_unmodelled() {
  case $1 in *'$'[\'{]*) ;; *) return 1 ;; esac
  squ_had_ifs=${IFS+1} squ_ifs=${IFS-} squ_glob=
  case $- in *f*) ;; *) squ_glob=1; set -f ;; esac
  squ_text=$1
  IFS='$'
  # shellcheck disable=SC2086
  set -- $1
  if [ -n "$squ_had_ifs" ]; then IFS=$squ_ifs; else unset IFS; fi
  [ -z "$squ_glob" ] || set +f
  # The text before the first $.
  shift
  squ_open= squ_maybe=
  for squ_word do
    if [ -n "$squ_open" ]; then
      case $squ_word in '{'*) squ_maybe=1; break ;; esac
    else
      case $squ_word in
        "'"*)
          squ_word=${squ_word#?}
          case $squ_word in *"'"*) ;; *) squ_maybe=1; break ;; esac
          case ${squ_word%%"'"*} in *\\) squ_maybe=1; break ;; esac
          continue
          ;;
        '{'*) squ_word=${squ_word#?} ;;
        *) continue ;;
      esac
    fi
    # The braces stay open past this word when it holds no }.
    squ_open=1
    case $squ_word in *'}'*) squ_open= squ_word=${squ_word%%'}'*} ;; esac
    case $squ_word in *[\"\'\\\`]*) squ_maybe=1; break ;; esac
  done
  [ -n "$squ_maybe" ] || return 1
  # Unquoted, a parameter expansion holds ordinary quotes, which every reader
  # follows.
  printf '%s\n' "$squ_text" | LC_ALL=C awk '
    { t = (NR == 1) ? $0 : t "\n" $0 }
    END {
      # printf writes a line even for an empty value: no line means it died.
      if (!NR) exit 2
      n = length(t); q = ""
      for (i = 1; i <= n; i++) {
        c = substr(t, i, 1); nx = substr(t, i + 1, 1)
        if (q == "s") { if (c == "\047") q = ""; continue }
        # Inside double quotes, a quote, a backslash or a backquote in a
        # parameter expansion (b: how many braces are open).
        if (b) {
          if (index("\"\047\\`", c)) exit 0
          if (c == "}") b--
          else if (c == "$" && nx == "{") { b++; i++ }
          continue
        }
        if (c == "\\") { i++; continue }
        if (c == "`" || c == "$" && nx == "(") exit 0
        if (q == "d") {
          if (c == "\"") q = ""
          else if (c == "$" && nx == "{") { b = 1; i++ }
          continue
        }
        if ((c == "<" || c == ">") && (nx == "(" || c == "<" && nx == "<")) exit 0
        if (c == "#" && (i == 1 || substr(t, i - 1, 1) ~ /[ \t\n;&|()]/)) {
          while (i < n && substr(t, i + 1, 1) != "\n") i++
          continue
        }
        if (c == "$" && nx == "$") { i++; continue }
        if (c == "$" && nx == "\047") {
          j = index(substr(t, i + 2), "\047")
          if (!j || substr(t, i + j, 1) == "\\") exit 0
          i += j + 1
          continue
        }
        if (c == "\047") q = "s"
        else if (c == "\"") q = "d"
      }
      exit 1
    }'
  squ_status=$?
  # A reader that died counts as one that found such quoting.
  [ "$squ_status" -le 1 ] || producer_signal_mark "$squ_status"
  [ "$squ_status" -ne 1 ]
}

# git_command_records and shell_command_words read nothing but their
# arguments, and one Bash PreToolUse asks for the same text from sibling
# subshells. These set GCR_OUT or SCW_OUT to what the command substitution
# holds and return its status, reusing the last answer this shell, or the
# shell that started it, computed for the same arguments.
git_command_records_to() {
  if [ "${gcr_memo_set:-}" = 1 ] && [ "${2:-}" = "$gcr_memo_gate" ] \
      && [ "$1" = "$gcr_memo_text" ]; then
    GCR_OUT=$gcr_memo_out
    return 0
  fi
  GCR_OUT=$(git_command_records "$1" "${2:-}")
  gcr_status=$?
  # Only a successful run is kept: the next caller runs a failed one again.
  [ "$gcr_status" -eq 0 ] || { producer_signal_mark "$gcr_status"; return; }
  gcr_memo_text=$1
  gcr_memo_gate=${2:-}
  gcr_memo_out=$GCR_OUT
  gcr_memo_set=1
  return 0
}

shell_command_words_to() {
  if [ "${scw_memo_set:-}" = 1 ] && [ "$1" = "$scw_memo_text" ]; then
    SCW_OUT=$scw_memo_out
    return 0
  fi
  SCW_OUT=$(shell_command_words "$1")
  scw_status=$?
  [ "$scw_status" -eq 0 ] || { producer_signal_mark "$scw_status"; return; }
  scw_memo_text=$1
  scw_memo_out=$SCW_OUT
  scw_memo_set=1
  return 0
}

# Print the words of $1 one per line, split where the shell splits them: at
# blanks and at the operators `;`, `|`, `||`, `&&` and a lone `&` (not the
# `&` of `2>&1` or `&>`), each printed as a word of its own. Quotes, a
# backslash escape and `$(...)`, `${...}`, `<(...)`, `>(...)` or backquotes
# stay inside their word as written. A comment splits only at blanks, so its
# apostrophes and operators change nothing. An unquoted newline is the word "$SHELL_WORD_NL", and a newline
# inside a word is written as that byte too. An unclosed quote runs to the
# end. Returns 1 when $1 already holds that byte. Callers set the byte with
# shell_words_marker first.
shell_command_words() {
  printf '%s\n' "$1" | LC_ALL=C awk '
    # printf writes a line even for an empty value: no line means it died.
    END { if (!NR) exit 200 }
    function flush() { if (w != "") print w; w = "" }
    function push(k) { st = st k }
    { t = (NR == 1) ? $0 : t "\n" $0 }
    END {
      n = length(t); nl = "\034"; w = ""; st = ""
      if (index(t, nl)) exit 1
      for (i = 1; i <= n; i++) {
        c = substr(t, i, 1); nx = substr(t, i + 1, 1); top = substr(st, length(st))
        if (cm) {
          if (c == "\n") { cm = 0; flush(); print nl }
          else if (c == " " || c == "\t") flush()
          else w = w c
          continue
        }
        if (top == "S" || top == "A" || top == "Q" || top == "D") {
          if (c == "\n") c = nl
          if (top != "S" && c == "\\" && i < n) {
            w = w c (nx == "\n" ? nl : nx); i++; continue
          }
          if ((top == "S" || top == "A") && c == "\047" || top == "Q" && c == "`" || top == "D" && c == "\"") {
            st = substr(st, 1, length(st) - 1)
          } else if (top == "D" && c == "$" && nx == "$") {
            w = w c nx; i++; continue
          } else if (top == "D" && c == "$" && (nx == "(" || nx == "{")) {
            push(nx == "(" ? "P" : "B"); w = w c nx; i++; continue
          } else if (top == "D" && c == "`") push("Q")
          w = w c
          continue
        }
        if (top == "") {
          if (c == " " || c == "\t") { flush(); continue }
          if (c == "\n") { flush(); print nl; continue }
          if (c == ";") { flush(); print c; continue }
          if (c == "|") { flush(); if (nx == "|") { print "||"; i++ } else print c; continue }
          if (c == "&" && nx == "&") { flush(); print "&&"; i++; continue }
          if (c == "&" && nx != ">" && w !~ /[<>]$/) { flush(); print c; continue }
          if (c == "#" && w == "") { cm = 1; w = c; continue }
        } else if (c == "\n") c = nl
        else if (top == "P" && c == ")" || top == "B" && c == "}") st = substr(st, 1, length(st) - 1)
        else if (top == "P" && c == "(") push("P")
        if (c == "\\" && i < n) { w = w c (nx == "\n" ? nl : nx); i++; continue }
        # `$$` is one parameter: `$$'...'` is a plain quote.
        if (c == "$" && nx == "$") { w = w c nx; i++; continue }
        if (c == "$" && nx == "\047") { push("A"); w = w c nx; i++; continue }
        if ((c == "$" || c == "<" || c == ">") && nx == "(" || c == "$" && nx == "{") {
          push(nx == "(" ? "P" : "B"); w = w c nx; i++; continue
        }
        if (c == "\047") push("S")
        else if (c == "\"") push("D")
        else if (c == "`") push("Q")
        w = w c
      }
      flush()
    }
  '
}

# Append word $1 of shell_command_words to $result, after a blank unless it
# is the first word or a newline word is on either side; shell_words_nl
# carries that between calls. It runs once per word, so it uses case and
# parameter expansion: a `[` per word cost the Bash pre-tool path 6% (#595).
shell_words_append() {
  case $1 in
    "$SHELL_WORD_NL") result=$result$1 shell_words_nl=1 ;;
    *)
      case $shell_words_nl in
        1) result=$result$1 shell_words_nl= ;;
        *) result=${result:+"$result "}$1 ;;
      esac
      ;;
  esac
}

# Print a result of shell_words_append with its newlines restored.
shell_words_print() {
  case "$1" in *"$SHELL_WORD_NL"*) ;; *) printf '%s' "$1"; return ;; esac
  # Each \034 becomes a newline by field splitting, not by tr reading a pipe
  # whose writer could die unseen. An empty marker is a printf that died,
  # marked already. Both callers read this through $(), which drops the
  # newline after the last field.
  swp_fs=$SHELL_WORD_NL
  [ "$swp_fs" != '
' ] || swp_fs=$(printf '\034') || producer_signal_mark "$?"
  [ -n "$swp_fs" ] || { printf '%s' "$1"; return; }
  swp_had_ifs=${IFS+1} swp_ifs=${IFS-} swp_glob=
  case $- in *f*) ;; *) swp_glob=1; set -f ;; esac
  IFS=$swp_fs
  # shellcheck disable=SC2086
  set -- $1
  if [ -n "$swp_had_ifs" ]; then IFS=$swp_ifs; else unset IFS; fi
  [ -z "$swp_glob" ] || set +f
  printf '%s\n' "$@"
}

# Tokenize only enough POSIX shell syntax to locate git and its cwd-changing
# options without executing the command. Each record is prefixed with 0 for a
# literal token, 4 for one that shell expansion yields as exactly one word
# (every expansion is double-quoted and cannot split, like "$x" or "$(cmd)"),
# or 1 for one whose expansion may split into several words, or into none;
# malformed input is emitted as 2. A quoted or escaped `;`, `&&`, `||` or `|`
# is a 4 too, so that no caller mistakes it for the operator. With $2 set to
# gate (the commit/push gate, git_gate_code_records), so is a word after a `cd` or `pushd` command name (past any
# assignment-shaped words, quoted or not) that starts with `~` and has a
# quoted or escaped part before its first unquoted `/`: only an unquoted tilde
# prefix expands to $HOME alike in every shell (zsh expands `~"/x"`). Also with
# gate, a command-position word shaped like `NAME=value` with a quoted or
# escaped part before its first unquoted `=` is emitted as 5: the shell runs
# it as a command name, not an assignment, and whatever it expands to still
# starts with that literal `NAME=`. It is a 6 instead when an unquoted
# expansion or glob character may make it no word at all (nullglob). With
# gate, the code of each command substitution inside double quotes in a word
# follows that word as one record with prefix 7, each substitution's code
# wrapped as `( code` and `)` lines and every newline written as \034; only
# git_gate_records reads it. Unquoted substitutions, in a word or in a
# here-document body, get the same record. A bare `&` or a `( ) { }` character is emitted on its own with
# prefix 3: a command boundary for most callers, but the commit argument parser
# must tell `2>&1` and brace expansion apart from the end of the command. Newlines cannot be represented safely in the record stream, so
# they make the affected token dynamic and therefore subject to infra policy.
# Comments are dropped. A here-document body is still tokenized, since it may
# be code for another shell, but is wrapped in `3(` and `3)`: nothing in it
# runs in this shell. With gate, a body that cat, tee, python, gh or git
# commit reads, and nothing else on the line can, is wrapped in `3[` and `3]`
# instead: none of them runs it as shell code. Behind an unquoted delimiter
# the code of its substitutions follows the body as 7 records, since this
# shell runs it either way. Python code is outside the gate already, as `python3 -c` and
# `python3 script.py` are. git_gate_records decides what such a body is.
git_command_records() {
  printf '%s\n' "$1" | LC_ALL=C awk -v gate="${2:-}" '
    # printf writes a line even for an empty value: no line means it died.
    END { if (!NR) exit 200 }
    BEGIN { heredoc_next = 1 }
    # A pipe, a subshell or a background job on the line may hand a
    # here-document to a shell after all.
    function stdin_shared(  h) {
      for (h = line_heredocs + 1; h <= heredoc_count; h++) heredoc_inert[h] = 0
    }
    # The body of $(( expr )) is arithmetic, not a command: read it as the
    # arguments of `:` so that only the substitutions in it run as code.
    # $((cmd) ) is a subshell in a substitution and stays one.
    function arith_body(b,   k, d, ch, q) {
      if (!body_dollar || substr(b, 1, 1) != "(" || b ~ /[\\`]/) return b
      d = 0; q = ""
      for (k = 1; k <= length(b); k++) {
        ch = substr(b, k, 1)
        if (q != "") { if (ch == q) q = ""; continue }
        if (ch == "\047" || ch == "\"") q = ch
        else if (ch == "(") d++
        else if (ch == ")" && --d == 0 && k < length(b)) return b
      }
      return d == 0 && q == "" ? "( :" substr(b, 2) : b
    }
    function emit() {
      if (!started) return
      if (heredoc_expect) {
        delim = substr(word, heredoc_mark + 1)
        heredoc_mark = 0
        if (delim != "" || heredoc_quoted) {
          # 1: text; 2: text the shell expands, so the code of its
          # substitutions runs either way. gh reads its stdin as a body or
          # JSON input, except for a --shell alias, and git commit as a
          # message.
          hb = head; sub(/.*\//, "", hb)
          heredoc_inert[heredoc_count + 1] = gate != "" && (hb ~ /^(cat|tee|python|python3|gh)$/ && head_sub != "alias" || head_sub == "commit") ? (heredoc_quoted ? 1 : 2) : 0
          heredoc_quoted = 0
          heredoc_delim[++heredoc_count] = delim
          heredoc_strip[heredoc_count] = heredoc_dash
          heredoc_expect = 0
        }
      }
      if (gate != "" && !at_word && name_quoted && word ~ /^[A-Za-z_][A-Za-z0-9_]*=/) print (splits || globbed ? "6" : "5") word
      else print (splits ? "1" : dynamic || word ~ /^(;|&&|\|\||\|)$/ || gate != "" && cd_args && quoted && word ~ /^~/ ? "4" : "0") word
      if (code != "") {
        if (heredoc_open && heredoc_inert[heredoc_next] == 2) body_code = body_code "7" code "\n"
        else print "7" code
        code = ""
      }
      last_word = word
      if (!at_word && (word !~ /^[A-Za-z_][A-Za-z0-9_]*=/ || name_quoted)) head = dynamic || splits || quoted ? "" : word
      if (!at_word && (word == "cd" || word == "pushd")) cd_args = 1
      if (at_word && (head ~ /(^|\/)git$/ && word == "commit" || head ~ /(^|\/)gh$/ && word == "alias")) head_sub = word
      if (word !~ /^[A-Za-z_][A-Za-z0-9_]*=/ || name_quoted) at_word = 1
      if (word == "[[") in_test = 1
      if (word == "]]") in_test = 0
      word = ""; started = 0; dynamic = 0; splits = 0; quoted = 0; slashed = 0; name_quoted = 0; equaled = 0; globbed = 0
    }
    # A backslash-newline outside quotes and here-documents joins two lines.
    NR > 1 && !joined {
      if (quote == "") { emit(); print "0;"; cd_args = 0; at_word = 0; head = ""; head_sub = "" }
      else { stdin_shared(); word = word (gate != "" && quote ~ /^(double|subst)$/ ? "\034" : " "); dynamic = 1 }
      heredoc_expect = 0; heredoc_quoted = 0
      line_heredocs = heredoc_count
    }
    { joined = 0 }
    nest_hd != "" && NR > nest_hd_line {
      line = $0
      if (nest_hd_strip) sub(/^\t+/, "", line)
      if (line == nest_hd) nest_hd = ""
      word = word $0
      next
    }
    heredoc_next <= heredoc_count && NR > heredoc_line {
      line = $0
      if (heredoc_strip[heredoc_next]) sub(/^\t+/, "", line)
      if (line != heredoc_delim[heredoc_next]) {
        if (!heredoc_open) { print heredoc_inert[heredoc_next] ? "3[" : "3("; heredoc_open = 1 }
      } else {
        if (quote != "") { quote = ""; nest = ""; dynamic = 1; splits = 1 }
        emit()
        if (heredoc_open) { print heredoc_inert[heredoc_next] ? "3]" : "3)"; heredoc_open = 0 }
        printf "%s", body_code; body_code = ""
        heredoc_next++
        next
      }
    }
    {
      in_heredoc = heredoc_next <= heredoc_count && NR > heredoc_line
      for (i = 1; i <= length($0); i++) {
        c = substr($0, i, 1)
        n = substr($0, i + 1, 1)
        if (quote == "single") {
          if (c == "\047") quote = ""
          else word = word c
          started = 1
          continue
        }
        # Inside a command substitution (in double quotes, or unquoted in
        # gate mode): quoting, nesting, a case pattern and a here-document
        # follow shell rules, so that the substitution ends where the shell
        # ends it.
        if (quote ~ /^(double|subst)$/ && nest != "") {
          top = substr(nest, length(nest))
          word = word c
          if (top == "s") { if (c == "\047") nest = substr(nest, 1, length(nest) - 1) }
          else if (c == "\\") { word = word n; i++ }
          else if (top == "b") { if (c == "`") nest = substr(nest, 1, length(nest) - 1) }
          else if (top == "d" && c == "\"") nest = substr(nest, 1, length(nest) - 1)
          else if (c == "$" && n == "(") { word = word n; i++; nest = nest "p" }
          else if (c == "`") nest = nest "b"
          else if (top == "d") ;
          else if (c == "\047") nest = nest "s"
          else if (c == "\"") nest = nest "d"
          else if (c == "(") nest = nest "p"
          else if (c == ")" && top == "p") nest = substr(nest, 1, length(nest) - 1)
          else if (substr($0, i, 4) ~ /^(case|esac)$/ && (i == 1 || substr($0, i - 1, 1) ~ /[ \t;&|(]/) \
              && substr($0, i + 4, 1) ~ /^[ \t;)]?$/) {
            word = word substr($0, i + 1, 3)
            if (c == "c") nest = nest "c"
            else if (top == "c") nest = substr(nest, 1, length(nest) - 1)
            i += 3
          } else if (c == "<" && n == "<" && substr($0, i + 2, 1) != "<") {
            rest = substr($0, i + 2)
            nest_hd_strip = rest ~ /^-/
            sub(/^-?[ \t]*/, "", rest)
            match(rest, /^[^ \t;&|()<>]*/)
            nest_hd = substr(rest, 1, RLENGTH)
            gsub(/["\047\\]/, "", nest_hd)
            nest_hd_line = NR
          }
          if (nest == "") {
            code = code "( " arith_body(substr(word, body_start, length(word) - body_start)) "\034)\034"
            if (quote == "subst") quote = ""
          }
          continue
        }
        if (quote == "double") {
          if (c == "\"") { quote = ""; started = 1; continue }
          # `"` needs no backslash inside a bracket expression, and `\"` is not
          # a defined escape there: gawk warns on every hook run and another awk
          # is free to read the class differently. `\\` already puts a literal
          # backslash in the set, so the class is unchanged (#99).
          if (c == "\\" && n ~ /^["\\$`]$/) {
            word = word n; started = 1; i++; continue
          }
          if (gate != "" && (c == "`" || c == "$" && n == "(")) {
            word = word c
            if (c == "$") { word = word n; i++ }
            nest = c == "`" ? "b" : "p"
            body_start = length(word) + 1; body_dollar = c == "$"
            dynamic = 1; started = 1
            continue
          }
          # A `$` before the closing quote or a blank expands nothing ("a$").
          if (c == "$" && n != "" && index("\" \t", n)) { word = word c; started = 1; continue }
          if (c == "$" || c == "`") dynamic = 1
          # "$@", "${a[@]}", "${!a@}", zsh "$a[@]" and "${(f)a}" still split;
          # "${a:-b c}" does not.
          if (c == "$" && substr($0, i) !~ /^\$([A-Za-z_][A-Za-z0-9_]*([^A-Za-z0-9_[]|$)|[0-9*#?$!-]|\{#?([A-Za-z_][A-Za-z0-9_]*|[0-9]+)[^}@[]*\}|\()/) splits = 1
          word = word c; started = 1
          continue
        }
        if (c == " " || c == "\t") { emit(); continue }
        # Unquoted, a substitution splits into words and its code is hoisted
        # as in double quotes; the word stays an argument of its command.
        if (gate != "" && (c == "`" || c == "$" && n == "(")) {
          word = word c
          if (c == "$") { word = word n; i++ }
          nest = c == "`" ? "b" : "p"; quote = "subst"
          body_start = length(word) + 1; body_dollar = c == "$"
          dynamic = 1; splits = 1; started = 1
          continue
        }
        # In a here-document body a quote or a `#` is text; a substitution
        # in it still runs.
        # `#` opens a comment only where a word starts; `${#x}` and `a#b` do not,
        # nor does `$(x)#y`, but `(x)#y` does.
        if (c == "#" && !started && !in_heredoc && (i == 1 || substr($0, i - 1, 1) ~ /[ \t;&|(]/ \
            || (substr($0, i - 1, 1) == ")" && closed == "s"))) break
        if ((c == "\047" || c == "\"") && !in_heredoc) {
          # An empty quoted word after << is a valid delimiter.
          if (heredoc_expect) heredoc_quoted = 1
          quote = c == "\047" ? "single" : "double"; started = 1; if (!slashed) quoted = 1; if (!equaled) name_quoted = 1; continue
        }
        if (c == "\\") {
          if (i == length($0)) {
            if (!in_heredoc && !heredoc_expect && heredoc_count == line_heredocs) { joined = 1; continue }
            # The command goes on past the line the body seems to start on.
            stdin_shared(); dynamic = 1; splits = 1; started = 1; continue
          }
          if (heredoc_expect) heredoc_quoted = 1
          word = word n; started = 1; if (!slashed) quoted = 1; if (!equaled) name_quoted = 1; i++; continue
        }
        if (c == "<" && n == "<" && !in_heredoc) {
          if (substr($0, i + 2, 1) == "<") { word = word "<<<"; started = 1; i += 2; continue }
          word = word "<<"; started = 1; i++
          heredoc_dash = substr($0, i + 1, 1) == "-"
          if (heredoc_dash) { word = word "-"; i++ }
          heredoc_expect = 1; heredoc_mark = length(word); heredoc_line = NR
          continue
        }
        # In gate mode the `|` of `>|` stays with its redirection: it is no
        # pipe, though a here-document decision still reads it as one.
        if (gate != "" && c == "|" && n != "|" && redir_at == NR ":" (i - 1) && substr($0, i - 1, 1) == ">") {
          stdin_shared(); word = word c; started = 1; continue
        }
        # `{fd}>log` (bash, zsh) names the descriptor it opens.
        if (gate != "" && c == "{" && !started && match(substr($0, i), /^\{[A-Za-z_][A-Za-z0-9_]*\}[<>]/)) {
          word = word substr($0, i, RLENGTH - 1); started = 1; i += RLENGTH - 2; continue
        }
        if (c == ";" || c == "|" || (c == "&" && n == "&")) {
          emit()
          if (c == "|" && n != "|") stdin_shared()
          if ((c == "|" || c == "&") && n == c) { print "0" c c; i++ }
          else print "0" c
          cd_args = 0; at_word = 0; head = ""; head_sub = ""
          continue
        }
        # Bare &, newline-free ( ) { } grouping: treat as a command boundary so
        # a git commit/push after one is still seen as a command head (#127).
        # Over-splitting can only cause MORE detection, never less.
        if (c == "&" || c == "(" || c == ")" || c == "{" || c == "}") {
          # A `(` that starts a word opens a subshell; `$(`, `<(`, `@(` and a
          # group in a `[[ =~ ]]` pattern do not.
          if (c == "(") parens = parens (started || in_test ? "w" : "s")
          if (c == ")") { closed = substr(parens, length(parens)); parens = substr(parens, 1, length(parens) - 1) }
          emit()
          redirect = c == "&" && redir_at == NR ":" (i - 1)
          if (c == "(" || c == ")" || c == "&" && !redirect) stdin_shared()
          # fd_dup_amp reads a `&` after a word ending in > or < as the `&`
          # of `2>&1`; after a quoted or escaped > it backgrounds, so it gets
          # a second one.
          if (c == "&" && !redirect && last_word ~ /[<>]$/) print "3&"
          print "3" c; cd_args = 0; at_word = 0; head = ""; head_sub = ""; continue
        }
        # A `$` before a blank, an operator or the end of the line expands
        # nothing: a quoted regex anchor such as ` pass$`, re-read as code, is
        # text.
        if (c == "`" || c == "$" && n != "" && !index(" \t;|&)", n)) { dynamic = 1; splits = 1 }
        if (c == "/") slashed = 1
        if (c == "=") equaled = 1
        if (index("*?[", c)) globbed = 1
        if (c == ">" || c == "<") redir_at = NR ":" i
        word = word c; started = 1
      }
    }
    END {
      if (quote != "") print "2"
      else emit()
      if (body_code != "") { if (heredoc_open) print "3]"; printf "%s", body_code }
    }
  '
}

AG_LIB_VERSION=3.19.2
