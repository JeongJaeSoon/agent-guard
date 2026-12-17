# shellcheck shell=sh
# A code module of bin/agent-guard, which sources it before dispatch: the
# Bash path checks: deny-rule matching, the compiled deny-path regex and its
# cache, the helpers that normalize a command and strip what cannot name a
# file, and the scan that finds a deny-listed path in a Bash command. Sourcing
# it defines functions and plain initial values only (tests/lib-files.sh). The
# last line names its release.

# Return 0 when $1 holds nothing but printable ASCII. The characters are
# listed because a range follows the locale.
text_is_printable_ascii() {
  case "$1" in
    *[!]\ !\"#\$%\&\'\(\)\*+,./0123456789:\;\<=\>\?@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\^_\`abcdefghijklmnopqrstuvwxyz{\|}~-]*) return 1 ;;
  esac
  return 0
}

# A shell reads the "?" and the bracket expression of a pattern as one
# character of its own kind: one byte in dash and in the C locale, one whole
# UTF-8 character in bash under a UTF-8 locale. A bracket expression also
# follows the locale's collation there, even between ASCII letters. Return 0
# when that choice could decide whether the deny list matches path $1: an
# active rule holds a "[", or it holds a "?" and the path holds a byte
# outside printable ASCII. For such a path every rule with a "?" or a "[" is
# matched by deny_rules_by_character, for one verdict in every shell and
# locale, and the shell's own matching reads only the other rules, which no
# shell or locale reads differently. No bundled rule holds a "[", so a plain
# path under the bundled list needs no look at it.
deny_match_counts_characters() {
  dmc_plain=1
  text_is_printable_ascii "$1" || dmc_plain=0
  [ "$dmc_plain:$DENY_READ_PATHS_CUSTOM" != 1:0 ] || return 1
  while IFS= read -r dmc_rule || [ -n "$dmc_rule" ]; do
    case "$dmc_plain:$dmc_rule" in
      ?:|?:\#*) ;;
      ?:*'['*|0:*'?'*) return 0 ;;
    esac
  done <"$DENY_READ_PATHS"
  return 1
}

# Shell pattern matching over whole UTF-8 characters, the way bash matches in
# a UTF-8 locale: "*", "?", a bracket expression (ranges by code point) and a
# backslash that quotes the next character. Only the rules that hold a "?" or
# a "[" are read.
# $1 = path: those rules against path $2 and every directory above it, as
#      candidate_matches_deny reads them.
# $1 = tree: those of them that also hold a slash, against the resolved path
#      $2 and the path as written $3, as tracked_file_exception_applies does.
# $1 = chars: print the characters of $2, one per line, each after its
#      length in bytes and a blank; no rule is read.
# For path and tree it prints "match" or "clear" and exits 0. Anything else
# means it did not run: an awk that fails can exit like one that found
# nothing, or print before it fails. $2 is its first input, so no limit on an
# argument or an environment string bounds it; $3 is the path of a file that
# exists.
deny_rules_by_character() {
  # A relative name gets a "./": awk reads an operand such as a=b as an
  # assignment.
  case "$DENY_READ_PATHS" in
    /*) drc_list=$DENY_READ_PATHS ;;
    *) drc_list=./$DENY_READ_PATHS ;;
  esac
  [ "$1" != chars ] || drc_list=/dev/null
  printf '%s\n' "$2" | DM_WRITTEN=${3-} LC_ALL=C awk -v mode="$1" '
  # Characters of s into out[1..n]; returns n. reading 1: a byte outside a
  # well-formed UTF-8 sequence is a character; 2: a run of such bytes is one
  # character; 3: every byte is a character.
  function chars(s, out, reading,    n, len, at, t, tl, i, w, run) {
    n = 0; run = 0; len = length(s)
    # Piece by piece: in some awks a substr of the whole text costs its
    # length. A piece ends where fewer than four bytes are left of it, so a
    # sequence is never cut in two.
    for (at = 1; at <= len; at += i - 1) {
      t = substr(s, at, 512); tl = length(t)
      for (i = 1; i <= tl && (i + 3 <= tl || at + tl > len); i += (w ? w : 1)) {
        w = reading == 3 ? 0 : utf8_width(substr(t, i, 4))
        if (w) { out[++n] = substr(t, i, w); run = 0; continue }
        if (reading != 3) ill = 1
        if (reading == 2 && run) out[n] = out[n] substr(t, i, 1)
        else out[++n] = substr(t, i, 1)
        run = 1
      }
    }
    out[n + 1] = ""
    return n
  }
  function utf8_tail(c) { return c >= "\200" && c <= "\277" }
  # The length of the well-formed UTF-8 sequence at the start of t, or 0. It
  # takes four bytes, not the text: awk copies a string argument on each call.
  function utf8_width(t,    b, c) {
    b = substr(t, 1, 1)
    if (b < "\200") return 1
    c = substr(t, 2, 1)
    if (b >= "\302" && b <= "\337") return utf8_tail(c) ? 2 : 0
    if (b >= "\340" && b <= "\357")
      return c >= (b == "\340" ? "\240" : "\200") && c <= (b == "\355" ? "\237" : "\277") \
        && utf8_tail(substr(t, 3, 1)) ? 3 : 0
    if (b >= "\360" && b <= "\364")
      return c >= (b == "\360" ? "\220" : "\200") && c <= (b == "\364" ? "\217" : "\277") \
        && utf8_tail(substr(t, 3, 1)) && utf8_tail(substr(t, 4, 1)) ? 4 : 0
    return 0
  }
  # P[j] is "[": the index of the "]" that ends [:name:], [=c=] or [.c.], or 0.
  function class_end(pn, j,    m) {
    if (P[j + 1] != ":" && P[j + 1] != "=" && P[j + 1] != ".") return 0
    for (m = j + 2; m < pn; m++) if (P[m] == P[j + 1] && P[m + 1] == "]") return m + 1
    return 0
  }
  # P[i] is "[": the index of the "]" that closes the bracket expression, or 0.
  function bracket_end(pn, i,    j, m) {
    j = i + 1
    if (P[j] == "!" || P[j] == "^") j++
    if (P[j] == "]") j++
    for (; j <= pn; j++) {
      if (P[j] == "]") return j
      if (P[j] == "\\") j++
      else if (P[j] == "[" && (m = class_end(pn, j))) j = m
    }
    return 0
  }
  # Tokens K[1..kn] of pattern P[1..pn]: "*", "?", "=" (the literal L[k]) or
  # "[" (a bracket expression whose members are P[B[k]..E[k]-1]).
  function compile(pn,    i, j, c) {
    kn = 0
    for (i = 1; i <= pn; i++) {
      c = P[i]
      if (c == "*") { if (kn == 0 || K[kn] != "*") K[++kn] = "*" }
      else if (c == "?") K[++kn] = "?"
      else if (c == "[" && (j = bracket_end(pn, i))) { K[++kn] = "["; B[kn] = i + 1; E[kn] = j; i = j }
      else {
        # A backslash quotes the next character; one that ends the pattern
        # matches nothing, as in the shell.
        if (c == "\\") c = (i < pn ? P[++i] : "")
        K[++kn] = "="; L[kn] = c
      }
    }
  }
  function span(a, b,    s) { s = ""; for (; a <= b; a++) s = s P[a]; return s }
  function in_class(c, name) {
    if (name == "cntrl") return c < " " || c == "\177"
    if (name == "ascii") return 1
    return index(CLASS[name], c) > 0
  }
  # 1 when character c is in the bracket expression of token k. The shell asks
  # the locale whether a non-ASCII character is in a class or an equivalence
  # class; here it always is, whether or not the expression is negated.
  function in_bracket(c, k,    i, j, m, neg, hit, lo, hi) {
    i = B[k]; j = E[k]; neg = 0; hit = 0
    if (P[i] == "!" || P[i] == "^") { neg = 1; i++ }
    while (i < j) {
      lo = P[i]
      if (lo == "[" && (m = class_end(j, i))) {
        if (P[i + 1] != "." && (length(c) > 1 || c >= "\200")) return 1
        # An equivalence class holds what the locale says it holds: the
        # expression matches every character.
        if (P[i + 1] == "=") return 1
        # A collating symbol with a name ([.hyphen.]) is a character only a
        # table inside the shell knows: the expression matches every character.
        if (P[i + 1] == "." && m - i > 4) return 1
        lo = span(i + 2, m - 2)
        if (P[i + 1] == ":") {
          # A class name outside the table is one only some shells know: the
          # expression matches every character.
          if (!(lo in CLASS)) return 1
          if (in_class(c, lo)) hit = 1
          i = m + 1; continue
        }
        i = m + 1
      } else {
        if (lo == "\\" && i + 1 < j) lo = P[++i]
        i++
      }
      hi = lo
      if (P[i] == "-" && i + 1 < j) {
        hi = P[++i]
        if (hi == "\\" && i + 1 < j) hi = P[++i]
        else if (hi == "[" && (m = class_end(j, i))) {
          # Only a collating symbol of one character can end a range.
          if (P[i + 1] != "." || m - i > 4) return 1
          hi = span(i + 2, m - 2); i = m
        }
        i++
      }
      if (c >= lo && c <= hi) hit = 1
    }
    return neg ? !hit : hit
  }
  # 1 when the compiled pattern matches the characters S[1..sn] or, with dirs,
  # a directory above them: what stands before a "/", but for the root.
  function glob(sn, dirs,    s, k, star_k, star_s) {
    s = 1; k = 1; star_k = 0
    while (s <= sn) {
      if (k <= kn && K[k] == "*") { star_k = k++; star_s = s }
      else if (k <= kn && (K[k] == "?" || (K[k] == "=" ? L[k] == S[s] : in_bracket(S[s], k)))) { s++; k++ }
      else if (dirs && k > kn && S[s] == "/" && s > 1 && (s > 2 || S[1] != "/")) return 1
      else if (star_k) { k = star_k + 1; s = ++star_s }
      else return 0
    }
    while (k <= kn && K[k] == "*") k++
    return k > kn
  }
  # The longest stretch of rule p, before any bracket, that a match must hold
  # as written. A text without it cannot match and is not taken apart.
  function fixed_part(p,    best, run, i, c) {
    best = run = ""
    for (i = 1; (c = substr(p, i, 1)) != "" && c != "["; i++) {
      if (c == "*" || c == "?" || c == "\\") {
        if (length(run) > length(best)) best = run
        run = ""
        if (c == "\\") i++
      } else run = run c
    }
    return length(run) > length(best) ? run : best
  }
  # 1 when a rule, written between pre and post, matches text or, with dirs,
  # a directory above it. Text that is not well-formed UTF-8 is read in all
  # three ways, so it cannot pass a rule in one reading only. A rule that is
  # not well-formed is read in all three ways too, and only that rule.
  function rule_matches(text, pre, post, dirs,    r, n, i, odd, more, live) {
    for (i = 1; i <= rules; i++) if ((keep[i] = (fixed[i] == "" || index(text, fixed[i]) > 0))) live = 1
    if (!live) return 0
    for (r = 1; r <= 3; r++) {
      ill = 0
      n = chars(text, S, r)
      if (r == 1) odd = more = ill
      for (i = 1; i <= rules; i++) {
        if (!keep[i] || (r > 1 && !odd && !bad[i])) continue
        ill = 0
        compile(chars(pre rule[i] post, P, r))
        if (r == 1 && (bad[i] = ill)) more = 1
        if (glob(n, dirs)) return 1
      }
      if (!more) return 0
    }
    return 0
  }
  BEGIN {
    CLASS["upper"] = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"; CLASS["lower"] = "abcdefghijklmnopqrstuvwxyz"
    CLASS["digit"] = "0123456789"; CLASS["xdigit"] = CLASS["digit"] "ABCDEFabcdef"
    CLASS["alpha"] = CLASS["upper"] CLASS["lower"]; CLASS["alnum"] = CLASS["alpha"] CLASS["digit"]
    CLASS["word"] = CLASS["alnum"] "_"; CLASS["punct"] = "!\"#$%&\047()*+,-./:;<=>?@[\\]^_`{|}~"
    CLASS["graph"] = CLASS["alnum"] CLASS["punct"]; CLASS["print"] = CLASS["graph"] " "
    CLASS["blank"] = " \t"; CLASS["space"] = " \t\n\v\f\r"
    CLASS["cntrl"] = CLASS["ascii"] = ""
  }
  # The first input is the text, the second the list.
  FNR == 1 { part++ }
  part == 1 { text = (FNR == 1 ? $0 : text "\n" $0); next }
  (index($0, "?") || index($0, "[")) && substr($0, 1, 1) != "#" && (mode != "tree" || index($0, "/")) {
    rule[++rules] = $0
    fixed[rules] = fixed_part($0)
  }
  END {
    if (mode == "chars") {
      n = chars(text, S, 1)
      for (i = 1; i <= n; i++) print length(S[i]) " " S[i]
      exit
    }
    written = ENVIRON["DM_WRITTEN"]
    if (mode == "tree") {
      hit = rule_matches(text, "", "") || rule_matches(text, "*/", "") || rule_matches(text, "*/", "/*") \
        || rule_matches(written, "*/", "") || rule_matches(written, "*/", "/*")
    } else {
      # A rule that matches a directory protects everything below it.
      hit = rule_matches(text, "", "", 1) || rule_matches(text, "*/", "", 1)
    }
    print hit ? "match" : "clear"
  }
  ' - "$drc_list"
}

# Status 0 when a rule with a "?" or a "[" matches path $1 or a directory
# above it, 1 when none does, and 2 when the match did not run.
deny_wildcard_rules_match() {
  if dwm_verdict=$(deny_rules_by_character path "$1" 2>/dev/null); then
    case "$dwm_verdict" in
      clear) return 1 ;;
      match) return 0 ;;
    esac
  fi
  return 2
}

# Match a candidate without applying any template exception. Keep this in a
# subshell because POSIX sh has no local variables and callers also iterate the
# deny file.
candidate_matches_raw_deny() (
  raw_deny_candidate=$1
  [ -f "$DENY_READ_PATHS" ] || return 1
  while IFS= read -r raw_deny_pattern || [ -n "$raw_deny_pattern" ]; do
    # With deny_by_character=1, deny_rules_by_character has read the rules
    # that hold a "?" or a "[".
    case "${deny_by_character-0}:$raw_deny_pattern" in
      ?:|?:\#*|1:*'?'*|1:*'['*) continue ;;
    esac
    case "$raw_deny_candidate" in
      $raw_deny_pattern|*/$raw_deny_pattern) return 0 ;;
    esac
  done <"$DENY_READ_PATHS"
  return 1
)

# A template basename never exempts a file inside a deny-listed directory. Walk
# every ancestor rather than only the complete parent string: `local.env/sub`
# must be caught by `*.env` before `local.env/sub/sample.env` can be allowed.
candidate_parent_matches_deny() (
  deny_parent_path=$1
  while [ -n "$deny_parent_path" ] && [ "$deny_parent_path" != / ]; do
    candidate_matches_raw_deny "$deny_parent_path" && return 0
    case "$deny_parent_path" in
      */*)
        next_deny_parent=${deny_parent_path%/*}
        [ "$next_deny_parent" = "$deny_parent_path" ] && break
        [ -n "$next_deny_parent" ] || next_deny_parent=/
        deny_parent_path=$next_deny_parent
        ;;
      *) break ;;
    esac
  done
  return 1
)

# Classify explicitly named environment placeholder templates. Accepted suffix
# markers are `example`, `sample`, `template`, `dist`, `tpl`, and `tmpl`,
# separated by `.`, `-`, or `_` (`.env.example`, `.env-example`, `.env_sample`,
# `.env.tpl`); the marker must be final. `.env.default(s)` is deliberately not
# a marker: dotenv-defaults loads it at runtime, so it may hold real values.
# `example.env`, `sample.env`, and `template.env` (plus their envrc forms) are
# also accepted because that prefix convention is common and unambiguous.
#
# The name on the other side of a suffix marker must still be an environment
# file family: env/envrc, *.env/*.envrc, .flaskenv, or .dev.vars. Consequently,
# runtime names such as `.env.local`, `local.env`, `env.local`, and
# `example.env.local` are not templates. This function checks the basename
# grammar only; candidate_matches_deny retains parent, non-environment, and
# custom-policy precedence.
candidate_is_allowed() {
  template_base=${1##*/}
  template_stem=

  case "$template_base" in
    example.env|sample.env|template.env|example.envrc|sample.envrc|template.envrc|\
    .example.env|.sample.env|.template.env|.example.envrc|.sample.envrc|.template.envrc)
      ;;
    *[._-]example) template_stem=${template_base%[._-]example} ;;
    *[._-]sample) template_stem=${template_base%[._-]sample} ;;
    *[._-]template) template_stem=${template_base%[._-]template} ;;
    *[._-]dist) template_stem=${template_base%[._-]dist} ;;
    *[._-]tpl) template_stem=${template_base%[._-]tpl} ;;
    *[._-]tmpl) template_stem=${template_base%[._-]tmpl} ;;
    *) return 1 ;;
  esac

  if [ -n "$template_stem" ]; then
    case "$template_stem" in
      .env|.env.*|env|env.*|.envrc|.envrc.*|envrc|envrc.*|*.env|*.envrc|\
      .flaskenv|.flaskenv.*|.dev.vars|.dev.vars.*) ;;
      *) return 1 ;;
    esac
  fi
  return 0
}

# Keep ordinary source modules such as `config.env.ts` readable without opening
# data/config suffixes such as `config.env.json`. Require a non-empty prefix for
# reverse-extension forms so `.env.ts` remains a protected runtime variant.
#
# The basename must end in a known code extension; the stem in front of it may
# carry at most ONE intermediate segment (`env.d.ts`, `env.server.ts`,
# `app.env.spec.ts`) because those are ordinary committed modules. Enforced by
# stripping the final dot-free segment from the stem: what remains must itself
# be a bare env stem, so `env.production.backup.ts` and `app.env.local.copy.js`
# stay on the deny globs. A stem with no code extension (`env.d`, `env.local`,
# `config.env.json`) is never a source module.
candidate_is_env_source_module() {
  env_source_base=${1##*/}
  case "$env_source_base" in
    *.ts|*.tsx|*.js|*.jsx|*.mjs|*.cjs|*.py|*.rb|*.go|*.rs|*.java|*.kt|*.kts|\
    *.swift) ;;
    *) return 1 ;;
  esac
  env_source_stem=${env_source_base%.*}
  case "$env_source_stem" in
    env|envrc|?*.env|?*.envrc) return 0 ;;
  esac
  case "${env_source_stem%.*}" in
    env|envrc|?*.env|?*.envrc) return 0 ;;
    *) return 1 ;;
  esac
}

candidate_has_default_env_exception() {
  candidate_is_allowed "$1" || candidate_is_env_source_module "$1"
}

# Only these shipped environment-family rules may be relaxed by a classified
# template or source-module basename. Custom deny files are always authoritative,
# and unrelated built-in rules such as `.ssh/id_*` must still win.
deny_pattern_allows_env_exception() {
  case "$1" in
    '.env*'|'*.env'|'*.env.*'|'*.envrc'|'*.envrc.*'|'env.*'|'envrc.*'|\
    '.flaskenv.*'|'.dev.vars.*') return 0 ;;
    *) return 1 ;;
  esac
}

# Status 0 when $1 is deny-listed. A character match that did not run counts
# as a match as well, and sets DENY_SCAN_FAILED for a caller that has to tell
# the two apart: the verdict comes from a subshell, which hands back a status
# and nothing else.
DENY_SCAN_FAILED=0
candidate_matches_deny() {
  candidate_deny_verdict "$1"
  case $? in
    0) return 0 ;;
    1) return 1 ;;
  esac
  DENY_SCAN_FAILED=1
  return 0
}

# Status 0: deny-listed. 1: not. 2: a character match did not run.
candidate_deny_verdict() (
  deny_candidate=$1
  deny_by_character=0
  if deny_match_counts_characters "$deny_candidate"; then
    deny_wildcard_rules_match "$deny_candidate"
    case $? in
      0) return 0 ;;
      1) deny_by_character=1 ;;
      *) return 2 ;;
    esac
  fi
  case "$deny_candidate" in
    */*) candidate_parent_matches_deny "${deny_candidate%/*}" && return 0 ;;
  esac

  deny_candidate_has_env_exception=0
  candidate_has_default_env_exception "$deny_candidate" \
    && deny_candidate_has_env_exception=1
  while IFS= read -r deny_pattern || [ -n "$deny_pattern" ]; do
    case "$deny_by_character:$deny_pattern" in
      ?:|?:\#*|1:*'?'*|1:*'['*) continue ;;
    esac
    case "$deny_candidate" in
      $deny_pattern|*/$deny_pattern)
        if [ "$deny_candidate_has_env_exception" -eq 1 ] \
          && [ "$DENY_READ_PATHS_CUSTOM" -eq 0 ] \
          && deny_pattern_allows_env_exception "$deny_pattern"; then
          continue
        fi
        return 0
        ;;
    esac
  done <"$DENY_READ_PATHS"
  return 1
)

# matches_deny_path for a caller that shows more of a file on a match. A
# character match that did not run (DENY_SCAN_FAILED) did not show the file to
# be protected, so it is no match here.
deny_path_match_is_confirmed() {
  DENY_SCAN_FAILED=0
  matches_deny_path "$1" && [ "$DENY_SCAN_FAILED" -eq 0 ]
}

# The Bash scan already runs in the directory the hook took from the event.
# The exception applies only when that is the absolute directory
# exception_workdir names: an empty or stray tool_input field can leave the
# scan in the hook's own directory, where a relative word means another file.
exception_workdir_is_here() {
  ewh_dir=$(exception_workdir "$1") || return 1
  case "$ewh_dir" in /*) ;; *) return 1 ;; esac
  ewh_real=$(CDPATH= cd -P -- "$ewh_dir" 2>/dev/null && pwd -P) || return 1
  [ "$ewh_real" = "$(pwd -P)" ]
}

# $1 is a path a file tool was given, $2 the hook input and $3 the jq path of
# the tool's own path field. Only that field qualifies, compared as a whole
# string: a Grep glob is a name filter applied under the path, any other
# field is not known to be a path, and a path with a newline is a different
# file from the line read here. One jq run answers both questions. Without a
# workdir in the event the path cannot be placed, and the block stands.
tool_path_tracked_exception() (
  [ "${AGENT_GUARD_TRACKED_FILE_EXCEPTION-on}" = on ] || exit 1
  # The host opens the path as written, after collapsing `..` by name; the
  # check below follows symlinks. A path with a `..` part, a URL prefix or a
  # tilde could therefore mean two different files, and keeps the block. A
  # file tool takes no directory of its own, so only the event cwd counts.
  case "/$1/" in */../*|/file:*|/'~'*) exit 1 ;; esac
  # The host may also trim blanks and normalise Unicode before it opens the
  # path, so only plain path characters qualify.
  case "$1" in *[!A-Za-z0-9_./@%+,=-]*) exit 1 ;; esac
  tpt_workdir=$(exception_workdir "$2" "$1" \
    "(\$in | $3) == \$v and (\$in.cwd | type) == \"string\" and \$in.cwd != \"\"") || exit 1
  case "$tpt_workdir" in /*) ;; *) exit 1 ;; esac
  CDPATH= cd -- "$tpt_workdir" 2>/dev/null || exit 1
  tracked_file_exception_applies "$1"
)

# Start reading entry $1 one character at a time; deny_entry_next_char then
# sets dec_char to each character in turn, and dec_bytes to its length in
# bytes, and returns 1 after the last. The
# shell takes a non-ASCII character apart byte by byte in dash and in the C
# locale, so deny_rules_by_character splits such an entry, one character per
# line. If that fails, dec_failed is 1 and the entry is read the shell's own
# way: no verdict and no stored regex may rest on that reading.
deny_entry_chars() {
  dec_rest=$1 dec_lines=0 dec_failed=0
  dec_nl='
'
  text_is_printable_ascii "$1" && return 0
  if dec_split=$(deny_rules_by_character chars "$1" 2>/dev/null) && [ -n "$dec_split" ]; then
    dec_rest=$dec_split dec_lines=1
  else
    dec_failed=1
  fi
}

deny_entry_next_char() {
  [ -n "$dec_rest" ] || return 1
  if [ "$dec_lines" -eq 1 ]; then
    dec_char=${dec_rest%%"$dec_nl"*}
    case "$dec_rest" in
      *"$dec_nl"*) dec_rest=${dec_rest#*"$dec_nl"} ;;
      *) dec_rest= ;;
    esac
    dec_bytes=${dec_char%% *}
    dec_char=${dec_char#* }
  else
    dec_char=${dec_rest%"${dec_rest#?}"}
    dec_rest=${dec_rest#?}
    dec_bytes=1
  fi
}

# A letter or digit of an entry. Any non-ASCII character counts as a letter:
# the shell's own class follows the locale. While dec_ascii_pins is 1 only an
# ASCII one counts.
deny_entry_char_is_alnum() {
  case "$1" in
    [abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789]) return 0 ;;
  esac
  [ "${dec_ascii_pins-0}" -eq 0 ] && ! text_is_printable_ascii "$1"
}

deny_path_regex_fragment() {
  # Set dprf_out to the POSIX ERE fragment for a supported deny-read shell
  # glob. The shell-expanded mode also catches command words that the shell
  # can expand into a deny-listed path, such as .e[n]v, .e?v, .e*v, or
  # $'.e\x6ev'. The helpers assign many plain global names, so every caller
  # runs inside a subshell of its own.
  pattern=$1
  mode=${2:-literal}
  case "$mode" in
    shell-expanded|shell-expanded-starless-positions)
      deny_path_shell_expanded_fragment "$pattern" "$mode"
      return
      ;;
  esac
  py=
  remaining=$pattern
  while [ -n "$remaining" ]; do
    ch=${remaining%"${remaining#?}"}
    remaining=${remaining#?}
    case "$ch" in
      '*') py=${py}'[^[:space:]<>|;&`$()]*' ;;
      '.'|'^'|'$'|'+'|'?'|'('|')'|'['|']'|'{'|'}'|'|'|'\\') py=${py}'\'${ch} ;;
      '/') py=${py}'/' ;;
      *) py=${py}${ch} ;;
    esac
  done
  dprf_out=$py
}

# A shell word reaches an entry in two ways. Position by position, each entry
# character may be itself, a \xHH escape, or one glob character (.e[n]v, .e?v,
# .e*v, $'.e\x6ev'). A `*` can also stand for a whole run of characters (.e*,
# ~/.n*, .n*c, .*v), but only inside one `/` component: bash never lets a star
# match a slash, so ~/.config* does not reach .config/gh/hosts.yml. The second
# kind of alternative therefore picks the component that holds the stars and
# spells every other component position by position. Inside that component
# the word is an entry prefix, a `*` (more stars may follow), and an entry
# suffix; prefix and suffix are nested optionals instead of one alternative
# per split point, which keeps the ERE linear in the entry length, at the
# price of letting them overlap (.n*netrc), which can only over-block. A dot
# that starts a component must be spelled out, because bash globs never match
# a leading dot.
#
# The match must also pin at least one of the entry's letters or digits with
# that character, its hex escape, or a bracket listing it: accepting a bare
# star, `?`, or a generic class instead would turn `.*`, `\s*`, and
# `\.[^.]*$` in ordinary sed/grep regexes into protected-path matches. Another
# component spelled out with its first letter pinned is enough. Otherwise the
# prefix pins the component's first letter and is at least two characters long
# (.e*), or, for a component that starts with a dot, the suffix pins its last
# letter (.*v). A suffix pin needs that leading dot: without it, *.json would
# name credentials.json. An entry `*` after the pinned last letter matches only
# stars there, so .*version stays a regex rather than a way to name .env*.
#
# The position-by-position spelling has no pin requirement, so a `*` standing
# for a single entry character lets regex text such as `(.*?)` read as `*.p8`.
# Mode shell-expanded-starless-positions drops that one-character star; the
# caller blocks a word that needs it only when the word also pins a letter.
deny_path_shell_expanded_fragment() {
  deny_entry_chars "$1"
  sx_mode=${2:-shell-expanded}
  # An entry with a non-ASCII character is built three times, once for each
  # way a shell can read it, and a word is held to one of them. Reading 1: a
  # glob character stands for a whole character, and that character is a
  # letter. Reading 2: the same, but only an ASCII letter or digit pins a
  # word, as in a locale that does not take the character for a letter.
  # Reading 3: the shell expands byte by byte (the C locale), so as many
  # one-byte wildcards as the character has bytes stand for it. $3 is the
  # reading and $4 the fragments of the readings before it.
  sx_reading=${3:-1}
  dec_ascii_pins=0
  [ "$sx_reading" -eq 1 ] || dec_ascii_pins=1
  sx_any='[^[:space:]<>|;&`$()]*'
  sx_gap='\*([^[:space:]<>|;&`$()/]*\*)?'
  sx_n=0 sx_full= sx_alnum_segs=0 sx_seg_pinned=0
  # sx_c_<i>: the entry character at i; sx_t_<i>: the same, but an entry `*`
  # matches only stars; sx_p_<i>: the same as sx_c_<i>, except that each
  # component's first letter is pinned. sx_w_<i>: in reading 3, some but not
  # all bytes of a multibyte character, for a star that takes the rest of it.
  while deny_entry_next_char; do
    ch=$dec_char
    sx_n=$((sx_n + 1))
    sx_w=
    case "$ch" in
      '*')
        sx_c=$sx_any
        sx_t='\**'
        ;;
      *)
        deny_path_shell_expansion_char_pattern "$ch"
        sx_c=$sx_char
        # Reading 3: the one-byte wildcards that stand for the character. A
        # "*" may be one of them, except where the caller asks for a match
        # without a one-character star.
        if [ "$dec_bytes" -gt 1 ] && [ "$sx_reading" -eq 3 ]; then
          sx_bytes='(\?|\*|\[[^]]+\]){'$dec_bytes'}'
          [ "$sx_mode" != shell-expanded-starless-positions ] || sx_bytes='(\?|\[[^]]+\]){'$dec_bytes'}'
          sx_c="($sx_char_literal|$sx_bytes)"
          sx_w='(\?|\*|\[[^]]+\]){1,'$((dec_bytes - 1))'}'
        fi
        sx_t=$sx_c
        ;;
    esac
    sx_p=$sx_c
    case "$ch" in
      /) sx_seg_pinned=0 ;;
      *)
        if [ "$sx_seg_pinned" -eq 0 ] && deny_entry_char_is_alnum "$ch"; then
          sx_seg_pinned=1
          sx_alnum_segs=$((sx_alnum_segs + 1))
          deny_path_pin_char_pattern "$ch"
          sx_p=$sx_pin
        fi
        ;;
    esac
    eval "sx_r_$sx_n=\$ch sx_c_$sx_n=\$sx_c sx_t_$sx_n=\$sx_t sx_p_$sx_n=\$sx_p sx_w_$sx_n=\$sx_w"
    case "$sx_mode:$sx_c" in
      shell-expanded-starless-positions:*'|\*|'*)
        sx_c=${sx_c%%'|\*|'*}'|'${sx_c#*'|\*|'}
        ;;
    esac
    sx_full=${sx_full}${sx_c}
  done

  sx_alts=
  sx_a=1
  sx_i=1
  while [ "$sx_i" -le $((sx_n + 1)) ]; do
    sx_ch=/
    [ "$sx_i" -le "$sx_n" ] && eval "sx_ch=\$sx_r_$sx_i"
    if [ "$sx_ch" = / ]; then
      [ "$sx_i" -gt "$sx_a" ] \
        && deny_path_spanning_component_alternatives "$sx_a" $((sx_i - 1))
      sx_a=$((sx_i + 1))
    fi
    sx_i=$((sx_i + 1))
  done
  if [ -n "$sx_alts" ]; then
    dprf_out="($sx_full$sx_alts)"
  else
    dprf_out=$sx_full
  fi
  dec_ascii_pins=0
  [ "$dec_lines" -eq 1 ] || return 0
  # Two readings that built the same fragment count once.
  [ "$dprf_out" = "${4-}" ] || dprf_out=${4:+$4|}$dprf_out
  if [ "$sx_reading" -lt 3 ]; then
    deny_path_shell_expanded_fragment "$1" "$sx_mode" $((sx_reading + 1)) "$dprf_out"
    return
  fi
  dprf_out="($dprf_out)"
}

# Append to sx_alts the alternatives whose stars fall in component $1..$2.
deny_path_spanning_component_alternatives() {
  sca_a=$1
  sca_b=$2
  sca_first= sca_last= sca_j=$sca_a
  while [ "$sca_j" -le "$sca_b" ]; do
    eval "sca_ch=\$sx_r_$sca_j"
    if deny_entry_char_is_alnum "$sca_ch"; then
      [ -n "$sca_first" ] || sca_first=$sca_j
      sca_last=$sca_j
    fi
    sca_j=$((sca_j + 1))
  done
  eval "sca_lead=\$sx_r_$sca_a"
  deny_path_sx_concat p 1 $((sca_a - 1))
  sca_before=$sx_out
  deny_path_sx_concat p $((sca_b + 1)) "$sx_n"
  sca_after=$sx_out
  deny_path_sx_suffixes c "$sca_a" "$sca_b"
  sca_suffixes=$sx_out
  # The leading dot of a component is mandatory in every prefix.
  sca_pre_from=$sca_a
  [ "$sca_lead" = . ] && sca_pre_from=$((sca_a + 1))
  deny_path_sx_concat c "$sca_a" $((sca_pre_from - 1))
  sca_prefixes=$sx_out
  deny_path_sx_prefixes c "$sca_pre_from" "$sca_b"
  sca_prefixes=$sca_prefixes$sx_out

  sca_others=$sx_alnum_segs
  [ -n "$sca_first" ] && sca_others=$((sca_others - 1))
  if [ "$sca_others" -ge 1 ]; then
    sx_alts="$sx_alts|$sca_before$sca_prefixes$sx_gap$sca_suffixes$sca_after"
    return 0
  fi
  [ -n "$sca_first" ] || return 0

  sca_head_end=$sca_first
  [ "$sca_head_end" -gt "$sca_a" ] || sca_head_end=$((sca_a + 1))
  if [ "$sca_head_end" -le "$sca_b" ]; then
    deny_path_sx_concat p "$sca_a" "$sca_head_end"
    sca_head=$sx_out
    deny_path_sx_prefixes c $((sca_head_end + 1)) "$sca_b"
    sx_alts="$sx_alts|$sca_before$sca_head$sx_out$sx_gap$sca_suffixes$sca_after"
    # The head may end inside its last character.
    eval "sca_part=\${sx_w_$sca_head_end-}"
    if [ -n "$sca_part" ]; then
      deny_path_sx_concat p "$sca_a" $((sca_head_end - 1))
      sx_alts="$sx_alts|$sca_before$sx_out$sca_part$sx_gap$sca_suffixes$sca_after"
    fi
  fi

  [ "$sca_lead" = . ] || return 0
  eval "sca_ch=\$sx_r_$sca_last"
  deny_path_pin_char_pattern "$sca_ch"
  deny_path_sx_suffixes t "$sca_a" $((sca_last - 1))
  sca_tail=$sx_out$sx_pin
  deny_path_sx_concat t $((sca_last + 1)) "$sca_b"
  sca_tail=$sca_tail$sx_out
  sx_alts="$sx_alts|$sca_before$sca_prefixes$sx_gap$sca_tail$sca_after"
}

# Set sx_pin to the pattern for $1 as a pinning character: itself, a bracket
# listing it, or its \xHH escape when it has an ASCII one.
deny_path_pin_char_pattern() {
  if deny_path_char_hex_pattern "$1"; then
    sx_pin="($1|\\[[^]]*$1[^]]*\\]|\\\\x$sx_hex)"
  else
    sx_pin="($1|\\[[^]]*$1[^]]*\\])"
  fi
}

# Set sx_out to the concatenation of sx_<$1>_<i> for i in $2..$3.
deny_path_sx_concat() {
  sx_out=
  sx_j=$2
  while [ "$sx_j" -le "$3" ]; do
    eval "sx_out=\"\${sx_out}\${sx_$1_$sx_j}\""
    sx_j=$((sx_j + 1))
  done
}

# Set sx_out to an ERE for any prefix, possibly empty, of sx_<$1>_<$2..$3>.
# The prefix may end inside a character that has an sx_w.
deny_path_sx_prefixes() {
  sx_out=
  sx_close=
  sx_j=$2
  while [ "$sx_j" -le "$3" ]; do
    eval "sx_out=\"\${sx_out}(\${sx_$1_$sx_j}\" sx_part=\${sx_w_$sx_j-}"
    sx_close="${sx_part:+|$sx_part})?$sx_close"
    sx_j=$((sx_j + 1))
  done
  sx_out=$sx_out$sx_close
}

# Set sx_out to an ERE for any suffix, possibly empty, of sx_<$1>_<$2..$3>.
# The suffix may start inside a character that has an sx_w.
deny_path_sx_suffixes() {
  sx_out=
  sx_j=$2
  while [ "$sx_j" -le "$3" ]; do
    eval "sx_out=\"(\${sx_out}\${sx_$1_$sx_j}\" sx_part=\${sx_w_$sx_j-}"
    sx_out="$sx_out${sx_part:+|$sx_part})?"
    sx_j=$((sx_j + 1))
  done
}

deny_path_char_hex_pattern() {
  sx_hex=
  case "$1" in
    0) sx_hex='3[0]' ;; 1) sx_hex='3[1]' ;; 2) sx_hex='3[2]' ;; 3) sx_hex='3[3]' ;;
    4) sx_hex='3[4]' ;; 5) sx_hex='3[5]' ;; 6) sx_hex='3[6]' ;; 7) sx_hex='3[7]' ;;
    8) sx_hex='3[8]' ;; 9) sx_hex='3[9]' ;;
    a|A) sx_hex='6[1]' ;; b|B) sx_hex='6[2]' ;; c|C) sx_hex='6[3]' ;;
    d|D) sx_hex='6[4]' ;; e|E) sx_hex='6[5]' ;; f|F) sx_hex='6[6]' ;;
    g|G) sx_hex='6[7]' ;; h|H) sx_hex='6[8]' ;; i|I) sx_hex='6[9]' ;;
    j|J) sx_hex='6[aA]' ;; k|K) sx_hex='6[bB]' ;; l|L) sx_hex='6[cC]' ;;
    m|M) sx_hex='6[dD]' ;; n|N) sx_hex='6[eE]' ;; o|O) sx_hex='6[fF]' ;;
    p|P) sx_hex='7[0]' ;; q|Q) sx_hex='7[1]' ;; r|R) sx_hex='7[2]' ;;
    s|S) sx_hex='7[3]' ;; t|T) sx_hex='7[4]' ;; u|U) sx_hex='7[5]' ;;
    v|V) sx_hex='7[6]' ;; w|W) sx_hex='7[7]' ;; x|X) sx_hex='7[8]' ;;
    y|Y) sx_hex='7[9]' ;; z|Z) sx_hex='7[aA]' ;;
    '.') sx_hex='2[eE]' ;; '_') sx_hex='5[fF]' ;; '-') sx_hex='2[dD]' ;;
    *) return 1 ;;
  esac
}

# Set sx_char rather than spawning a command-substitution shell per character.
# These helpers share only private output variables; the enclosing fragment
# conversion already runs in a subshell of its own.
deny_path_shell_expansion_char_pattern() {
  sx_char_input=$1
  case "$sx_char_input" in
    '.'|'^'|'$'|'+'|'?'|'('|')'|'['|']'|'{'|'}'|'|'|'\\')
      sx_char_literal=\\$sx_char_input
      ;;
    *) sx_char_literal=$sx_char_input ;;
  esac
  deny_path_char_hex_pattern "$sx_char_input" || :
  case "$sx_char_input" in
    '/') sx_char=/ ;;
    '.')
      if [ -n "$sx_hex" ]; then
        sx_char="($sx_char_literal|\\\\x$sx_hex)"
      else
        sx_char=$sx_char_literal
      fi
      ;;
    *)
      # A bracket made only of digits and `-` (`[0-9]`) cannot match an ASCII
      # letter. The letters are listed because a range follows the locale.
      sx_bracket='\[[^]]+\]'
      case "$sx_char_input" in
        [abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ])
          sx_bracket='\[[^]]*[^]0-9-][^]]*\]' ;;
      esac
      if [ -n "$sx_hex" ]; then
        sx_char="($sx_char_literal|\\\\x$sx_hex|\\?|\\*|$sx_bracket)"
      else
        sx_char="($sx_char_literal|\\?|\\*|$sx_bracket)"
      fi
      ;;
  esac
}

deny_path_command_regex() {
  deny_path_command_regex_set "$1" "$2" || return
  printf '%s' "$dcr_regex"
}

# Set dcr_regex to what deny_path_command_regex prints. Like
# deny_path_regex_fragment, it must run inside a subshell of its own.
deny_path_command_regex_set() {
  dec_failed=0
  deny_path_regex_fragment "$1" "$2"
  # Status 2: the entry could not be split into characters (deny_entry_chars),
  # so there is no regex to trust for it.
  [ "$dec_failed" -eq 0 ] || return 2
  converted=$dprf_out
  [ -n "$converted" ] || return 1
  # Catch path arguments and shell words without matching substrings like myenv.
  # A `[` just before an expanded word opens a bracket expression that matches
  # one character, so the word after it is not where a file name starts: CSS
  # selectors such as div[id*="x"] stay allowed.
  dcr_lead='[^[:alnum:]_./~-]'
  case "$2" in
    shell-expanded*) dcr_lead='[^[:alnum:][_./~-]' ;;
  esac
  dcr_regex='(^|'"$dcr_lead"')('"${converted}"'|[^[:space:]<>|;&`$()]*/'"${converted}"')([^[:alnum:]_.-]|$)'
}

# Set sx_out to an ERE matching any pin of the entry's letters and digits.
deny_path_entry_pin_regex() {
  deny_entry_chars "$1"
  sx_out=
  while deny_entry_next_char; do
    if deny_entry_char_is_alnum "$dec_char"; then
      deny_path_pin_char_pattern "$dec_char"
      sx_out=${sx_out:+$sx_out|}$sx_pin
    fi
  done
}

# $1 already matched the shell-expanded regex $3 for entry $2. Return 0 when
# the match holds without a one-character star, or when a word that matches
# also pins a letter of the entry; return 1 for a match that relies on a star
# alone, such as `(.*?)` for `*.p8`. A word that pins a letter elsewhere only
# over-blocks. Any other status is a failed scan.
bash_shell_expanded_match_is_pinned() {
  sp_regex=$(deny_path_command_regex "$2" shell-expanded-starless-positions) || {
    # Status 2: the entry could not be split into characters.
    [ "$?" -eq 2 ] || return 0
    return 2
  }
  printf '%s\n' "$1" | grep -Eq "$sp_regex"
  sp_status=$?
  [ "$sp_status" -eq 1 ] || return "$sp_status"
  deny_path_entry_pin_regex "$2"
  [ "$dec_failed" -eq 0 ] || return 2
  [ -n "$sx_out" ] || return 0
  sp_words=$(printf '%s\n' "$1" | tr -s '[:space:]<>|;&`$()' '[\n*]' | grep -E "$3")
  sp_status=$?
  # A bracket can hold a separator, so a split can lose the line's match.
  [ "$sp_status" -eq 1 ] && return 0
  [ "$sp_status" -eq 0 ] || return "$sp_status"
  printf '%s\n' "$sp_words" | grep -Eq "$sx_out"
}

# A read error ends the loop like end of file. Count the active entries in a
# second pass: every one of them must have written exactly one regex.
deny_path_cache_complete() {
  # Skips exactly what the loop skips: an empty line or one starting with `#`.
  dpc_want=$(grep -Evc '^(#|$)' "$DENY_READ_PATHS") || return 1
  dpc_got=$(grep -c '' "$1") || return 1
  [ "$dpc_want" -eq "$dpc_got" ] 2>/dev/null
}

deny_path_cache_store() {
  dpc_mode=$1
  dpc_tmp=$(umask 077; mktemp "$dpc_file.XXXXXX" 2>/dev/null) || return 1
  # A failed write (a full disk) must not publish the regexes written so far:
  # a file missing an entry would rule that entry's commands out.
  # One subshell for the whole list, not one per entry: the regex helpers
  # assign plain global names.
  if ! {
    (
      while IFS= read -r dpc_entry || [ -n "$dpc_entry" ]; do
        case "$dpc_entry" in
          ''|\#*) continue ;;
        esac
        # The scan skips an entry that yields no regex, but a failure here may
        # be transient, and a file without that entry would rule its commands
        # out.
        deny_path_command_regex_set "$dpc_entry" "$dpc_mode" || exit 1
        printf '%s\n' "$dcr_regex" || exit 1
      done
    ) <"$DENY_READ_PATHS" >"$dpc_tmp" \
      && [ -s "$dpc_tmp" ] \
      && deny_path_cache_complete "$dpc_tmp" && ! producer_signal_seen && mv -f "$dpc_tmp" "$dpc_file"
  } 2>/dev/null; then
    rm -f "$dpc_tmp" 2>/dev/null || :
    return 1
  fi
  # Only the shared state directory holds files of other list, script or
  # locale keys; they stay until a handful pile up.
  [ -n "$AG_STATE_DIR" ] || return 0
  case "$dpc_file" in "$AG_STATE_DIR"/*) ;; *) return 0 ;; esac
  dpc_count=0
  for dpc_old in "$AG_STATE_DIR/deny-path-regex-$dpc_mode-"*; do
    [ -f "$dpc_old" ] && dpc_count=$((dpc_count + 1))
  done
  if [ "$dpc_count" -gt 6 ]; then
    for dpc_old in "$AG_STATE_DIR/deny-path-regex-$dpc_mode-"*; do
      [ "$dpc_old" = "$dpc_file" ] || [ -d "$dpc_old" ] || rm -f "$dpc_old" 2>/dev/null || :
    done
  fi
  return 0
}

# Return 0 only when no deny-list entry can match $1 in mode $2.
deny_path_cache_rules_out() {
  deny_path_cache_file "$2" || return 1
  if ! { [ -s "$dpc_file" ] && [ -f "$dpc_file" ]; }; then
    deny_path_cache_store "$2" || {
      # A run-directory build that failed would fail again in the next pass.
      [ -n "$AG_STATE_DIR" ] || DENY_PATH_RUNDIR_CACHE=off
      return 1
    }
  fi
  text_pipe "$1" grep -Eq -f "$dpc_file"
  [ "$?" -eq 1 ]
}

# Return 0 when a shell-expanded pass over $1 may read it in literal mode.
deny_path_sx_reads_as_literal() {
  case "$1" in
    *'*'*|*'?'*|*'['*|*'\'*) return 1 ;;
  esac
  if [ -z "$DENY_PATH_SX_LITERAL_LIST" ]; then
    DENY_PATH_SX_LITERAL_LIST=yes
    # The entries the scan loop reads. The letters are listed because a range
    # follows the locale.
    while IFS= read -r dpl_entry || [ -n "$dpl_entry" ]; do
      case "$dpl_entry" in
        ''|\#*) ;;
        *[!abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._/~*-]*)
          DENY_PATH_SX_LITERAL_LIST=no
          break
          ;;
      esac
    done <"$DENY_READ_PATHS" 2>/dev/null || DENY_PATH_SX_LITERAL_LIST=no
  fi
  [ "$DENY_PATH_SX_LITERAL_LIST" = yes ]
}

# Private variable name; see check_bash_command (#127).
bash_matches_deny_path_mode() {
  mode_cmd=$1
  mode=$2
  [ -f "$DENY_READ_PATHS" ] || return 1
  if [ "$mode" = shell-expanded ] && deny_path_sx_reads_as_literal "$mode_cmd"; then
    mode=literal
  fi
  ! deny_path_cache_rules_out "$mode_cmd" "$mode" || return 1
  while IFS= read -r entry || [ -n "$entry" ]; do
    case "$entry" in
      ''|\#*) continue ;;
    esac
    regex=$(deny_path_command_regex "$entry" "$mode") || {
      dpm_status=$?
      [ "$dpm_status" -eq 2 ] || { producer_signal_mark "$dpm_status"; continue; }
      info "$PROGRAM: deny-read-paths Bash scan failed; refusing to allow command"
      exit 2
    }
    text_pipe "$mode_cmd" grep -Eq "$regex"
    grep_status=$?
    if [ "$grep_status" -eq 0 ] && [ "$mode" = shell-expanded ]; then
      bash_shell_expanded_match_is_pinned "$mode_cmd" "$entry" "$regex"
      grep_status=$?
    fi
    case "$grep_status" in
      0)
        # Name what tripped the gate on stdout, so a block can be diagnosed
        # without guessing (#99): the value of this line is that a false
        # positive can be rewritten instead of answered by weakening the deny
        # list. Report the entry only -- it is public policy text. An excerpt of
        # the matched text is NOT safe to emit: both wildcards in the regex
        # swallow whatever else shares the shell word (an entry's own trailing
        # `*` eats a URL query string, the `<prefix>/` alternative eats a
        # userinfo field or a directory component), so the excerpt can carry a
        # credential, and this branch blocks before any scanner runs, leaving
        # nothing downstream to redact it.
        # The caller prints it once the block is final.
        deny_path_report="matched deny-read-paths entry '$entry'"
        deny_path_regex=$regex
        return 0
        ;;
      1) ;;
      *)
        # grep failed (e.g. a custom deny-read entry produced an invalid ERE).
        # Fail closed, mirroring check_bash_command: silently allowing here
        # would let one bad entry disable the rest of the deny-read path check.
        info "$PROGRAM: deny-read-paths Bash scan failed; refusing to allow command"
        exit 2
        ;;
    esac
  done <"$DENY_READ_PATHS"
  return 1
}

# Print $1 with every quote and every backslash removed (the character after a
# backslash is kept), wherever it stands: a quoted program may be shell code
# that removes them too, and a program may join its arguments into code (the
# e flag of sed), so this copy reads across words. With $2 set to words, a
# blank outside quotes and substitutions, where the shell splits words,
# becomes a line break instead, so the line-based deny-path match cannot join
# the end of one word to the next (`"[t" "]"'?*'` is not the word `[t ]?*`).
# The only caller of that mode reads lines of inert commands, where an
# operator is always followed by a command name and so splits no match a
# blank leaves. Quotes and substitutions are followed as shell_command_words
# follows them; after an unclosed one nothing is split.
shell_dequote_for_policy() {
  printf '%s\n' "$1" | LC_ALL=C awk -v words="${2-}" '
    { t = (NR == 1) ? $0 : t "\n" $0 }
    function push(k) { st = st k }
    function pop() { st = substr(st, 1, length(st) - 1) }
    END {
      n = length(t); out = ""; st = ""
      for (i = 1; i <= n; i++) {
        c = substr(t, i, 1); nx = substr(t, i + 1, 1); top = substr(st, length(st))
        if (c == "\\") {
          i++
          if (i <= n) out = out nx
          # Inside single quotes the backslash is text and the quote closes.
          if (top == "S" && nx == "\047") pop()
          continue
        }
        if (top == "S" || top == "A") {
          if (c == "\047") pop(); else if (c != "\"") out = out c
          continue
        }
        if (top == "Q" && c == "`") { pop(); out = out c; continue }
        if (top == "D") {
          if (c == "\"") { pop(); continue }
          if (c == "$" && (nx == "(" || nx == "{")) { push(nx == "(" ? "P" : "B"); out = out c nx; i++; continue }
          if (c == "`") push("Q")
          if (c != "\047") out = out c
          continue
        }
        if (top == "") {
          if (words && (c == " " || c == "\t")) { out = out "\n"; continue }
        } else if (top == "P" && c == ")" || top == "B" && c == "}") pop()
        else if (top == "P" && c == "(") push("P")
        if (c == "$" && nx == "$") { out = out c nx; i++; continue }
        if (c == "$" && nx == "\047") { push("A"); out = out c; i++; continue }
        if ((c == "$" || c == "<" || c == ">") && nx == "(" || c == "$" && nx == "{") {
          push(nx == "(" ? "P" : "B"); out = out c nx; i++; continue
        }
        if (c == "\047") { push("S"); continue }
        if (c == "\"") { push("D"); continue }
        if (c == "`") push("Q")
        out = out c
      }
      print out
    }
  '
}

# shell_dequote_for_policy for the shell-expanded pass over the one-line
# command $1 (words split the same way when $2 is words), with one
# difference: a backslash-escaped [ becomes \001 when no
# ] follows it in the same simple command. With no ] after it, no word that
# command receives can hold a bracket expression opened there, whatever
# removes the backslash, so the [ cannot stand for a letter of a protected
# name. The coarse copy turns it into an active [ that can pair with a ] in a
# later command of the line (grep '\[0m' f | sed 's/.*\[0m//' | awk '!s[$0]++').
# A ] anywhere later in the same command, quoted or escaped, keeps the [.
# Returns 1, and the caller keeps the coarse copy, when the quotes cannot be
# followed without parsing nested code: more than one line, a comment, a
# here-document, a backquote, a $( ${ <( or >( substitution, or an
# unterminated quote.
shell_dequote_escaped_globs_for_policy() {
  printf '%s\n' "$1" | LC_ALL=C awk -v words="${2-}" '
    NR > 1 { exit 1 }
    {
      out = ""; st = 0; cmd = 0; nc = 0; n = length($0)
      for (i = 1; i <= n; i++) {
        c = substr($0, i, 1); nx = substr($0, i + 1, 1)
        if (c == "`") exit 1
        if (c == "\\") {
          i++
          if (nx == "]") last[cmd] = length(out) + 1
          if (nx == "[") { cand[++nc] = length(out) + 1; candcmd[nc] = cmd }
          out = out nx
          # A backslash inside single quotes escapes nothing.
          if (st == 1 && nx == "\047") st = 0
          continue
        }
        if (c == "]") last[cmd] = length(out) + 1
        if (st == 0) {
          if (c == "#" && (i == 1 || substr($0, i - 1, 1) ~ /[ \t;&|()<>]/)) exit 1
          if (c == "<" && nx == "<") exit 1
          if ((c == "$" || c == "<" || c == ">") && nx == "(") exit 1
          if (c == "$" && nx == "{") exit 1
          if (c == "$" && (nx == "\047" || nx == "\"")) { out = out c; st = (nx == "\047") ? 3 : 2; i++; continue }
          if (c == "\047") { st = 1; continue }
          if (c == "\"") { st = 2; continue }
          if (index("|;&()", c)) cmd++
          # Words split at blanks, as in shell_dequote_for_policy.
          if (words && index(" \t", c)) { out = out "\n"; continue }
        } else if (st == 2) {
          if (c == "$" && (nx == "(" || nx == "{")) exit 1
          if (c == "\"") { st = 0; continue }
        } else if (c == "\047") {
          st = 0
          continue
        }
        if (c == "\047" || c == "\"") continue
        out = out c
      }
      if (st) exit 1
      for (k = 1; k <= nc; k++)
        if (!(candcmd[k] in last) || last[candcmd[k]] < cand[k])
          out = substr(out, 1, cand[k] - 1) "\001" substr(out, cand[k] + 1)
      print out
    }
  '
}

# Replace the brackets of a quoted subscript with \001. shell_dequote_for_policy
# drops the quotes, so a program such as python3 -c 'a["x"]["y"]' would
# otherwise read as the bracket glob a[x][y] in the shell-expanded passes; the
# raw text reads `["x"]` as a bracket expression too. Only a '...' quote that is
# the program argument of python -c (the text just before it ends in that
# option, and python itself is in command position, after at most NAME=value
# assignments) can hold a subscript: other quoted text may be a pattern that
# find, a shell run through `. /dev/stdin`, rg, or another interpreter that
# only received `python3 -c` as arguments expands itself. Inside such a program
# the Python strings are followed (", """, backslash escapes), and only a `[`
# followed by a quote that sits outside every Python string opens a subscript;
# the next `]` outside a string closes it. A `[` inside a string literal is
# pattern text (re.fullmatch("""e["n"]v""", name)) and keeps its brackets, as
# does `[^ ]` in a quoted regex and every bracket outside quotes (a glob such
# as .e[n]"v"). A program with a `#` outside a string, or a string that does
# not close, is left alone.
# The text comes back unchanged, so every bracket is read, when the quote state
# cannot be followed to the end (an unterminated quote, or $( or a backtick
# inside double quotes), or when the command could expand a pattern from inside
# the program (a shell, eval, source, ssh, xargs, a process-spawning call, or
# glob/fnmatch): python3 -c 'glob.glob("""e["n"]v""")' reads a real glob. The
# same goes for a command that turns the program's output into shell words
# ($(...), backticks, <(...), read): cat $(python3 -c 'print("""e["n"]v""")')
# lets the shell expand what the program printed. After the program's closing
# quote the command may only continue through pipes: a `;`, `&`, redirection,
# backtick, $( or a following line could run what the program wrote
# (python3 -c '...' > code; . ./code), and the dot command is on the list above.
# Also left alone: a multi-line command (a here-document or function body is
# not attributable to python), a function definition, alias or PATH assignment
# (python3 may not be python), a backslash before a separator (the text this
# function receives has already lost whether a `;` was escaped), and a program
# that can list a directory or
# import its way to one (os, pathlib, listdir...), since only such a program
# can match names against pattern text; one that cannot opens literal names,
# which the unmodified scan already reads.
# $2, when set, is the same command before its jq field names were dropped.
# A dot command is then looked for only there: dropping `.name` from
# `select(.name | ...)` leaves `(. ` inside the filter, which runs nothing.
# A `#` that starts a word ends the line for quote tracking, so a comment's
# apostrophe cannot flip the state for the lines below it.
# Under the same conditions, every glob character becomes \001 in the whole
# '...' program word of python -c, node/bun -e|-p, jq (no-argument options
# only before it) or awk (only -F options before it): regex text such as
# id[_a-z]* or /id_r?a/ then no longer reads as a glob that names id_rsa. That
# needs a program that cannot match names it learns against the pattern and
# open them, nor hand the pattern to a module that expands it: a python
# program that imports only a few stdlib modules or a node program that loads
# none, either with nothing piped into it, an awk program without getline or
# ARGV, or any jq filter; for awk, also no `|` that pipes to a command; and
# output that only goes through plain text filters
# (wc, head, sort, grep...), never to a command that may expand what the
# program printed. The literal passes still read the unmodified word.
shell_neutralize_quoted_brackets_for_policy() {
  # A second line may be a here-document body or a function body, neither of
  # which this scan can attribute to python, so such a command is left alone.
  case "$1" in
    *'
'*) printf '%s\n' "$1"; return ;;
  esac
  nq_bail='(^|[^[:alnum:]_.-])(sh|bash|zsh|dash|ksh|ash|csh|tcsh|fish|eval|source|xargs|read|mapfile|readarray|alias|function|os)([^[:alnum:]_.-]|$)|ssh|system|popen|Popen|subprocess|spawn|exec|child_process|glob|fnmatch|listdir|iterdir|scandir|walk|pathlib|Path|shutil|fileinput|__import__|importlib|compile|getattr|globals|builtins|<<|\$\(|`|<\(|>\(|[A-Za-z_][A-Za-z0-9_]*[[:space:]]*\(\)[[:space:]]*[{(]|(^|[[:space:];&|(])PATH=|\\[[:space:]]*[;&|(]'
  nq_dot='(^|[[:space:];&|(])\.([[:space:]]|$)'
  if printf '%s\n' "$1" | grep -Eq "$nq_bail|$nq_dot"; then
    # The text before field names were dropped must pass the whole test.
    if [ -z "${2-}" ] ||
      printf '%s\n' "$1" | grep -Eq "$nq_bail" ||
      printf '%s\n' "$2" | grep -Eq "$nq_bail|$nq_dot"; then
      printf '%s\n' "$1"
      return
    fi
  fi
  printf '%s\n' "$1" | LC_ALL=C awk '
    function closed(l, p,   r) {
      r = substr(l, p + 1)
      if (r ~ /[;&<>`]/ || r ~ /\$\(/) bail = 1
      lastclose = NR
    }
    function pyneutral(s,   j, m, ch, ps, sub2, res2) {
      m = length(s); ps = 0; sub2 = 0; res2 = ""
      for (j = 1; j <= m; j++) {
        ch = substr(s, j, 1)
        if (ps == 0) {
          if (ch == "#") return s
          if (ch == "\"") {
            # An f-string or t-string may nest quotes (Python 3.12, 3.14), which this scan cannot follow.
            if (substr(s, (j > 2 ? j - 2 : 1), (j > 2 ? 2 : j - 1)) ~ /[fFtT]$|[fFtT][rR]$/) return s
            if (substr(s, j, 3) == "\"\"\"") { ps = 3; res2 = res2 "\"\"\""; j += 2; continue }
            ps = 1
          } else if (ch == "[" && substr(s, j + 1, 1) == "\"") { sub2 = 1; ch = "\001" }
          else if (ch == "]" && sub2) { sub2 = 0; ch = "\001" }
        } else if (ch == "\\") {
          res2 = res2 ch substr(s, j + 1, 1); j++; continue
        } else if (ps == 1 && ch == "\"") ps = 0
        else if (ps == 3 && substr(s, j, 3) == "\"\"\"") { ps = 0; res2 = res2 "\"\"\""; j += 2; continue }
        res2 = res2 ch
      }
      return (ps == 0 && !sub2) ? res2 : s
    }
    # Whole-word rewrite: w is the program, pre the text before it, r the rest
    # of its line. A python or node program has too many ways to open a file
    # to list, so it may not read names from a pipe; awk opens files only
    # through getline and ARGV; jq opens none. None may list or glob a
    # directory, nor (awk) pipe to a command, and the output may only reach
    # plain text filters. Any File substring (FileIO, GzipFile, readFileSync,
    # the source name of an imported alias) counts as opening a file. An
    # outside module may expand a pattern argument itself (polars, dask,
    # shelljs), so a python program may import only the modules pymodok names,
    # in a shape pyimportsok reads with certainty, and a node or bun program
    # may load no module at all.
    function progneutral_ok(w, pre, r, isawk, isjq, ispy,   t, segs, k, m, wd) {
      if (w ~ /open|File|ReadStream|readdir|readDir|Glob|Bun\.file|getline|ARGV/) return 0
      if (ispy && !pyimportsok(w)) return 0
      if (!ispy && !isawk && !isjq && w ~ /require|import|binding|mainModule|getBuiltinModule|module/) return 0
      # Any pipe earlier on the line may feed the program (`| (`, `|&`).
      t = pre; gsub(/\|\|/, "", t)
      if (!isawk && !isjq && index(t, "|")) return 0
      t = w; gsub(/\|\|/, "", t)
      if (isawk && index(t, "|")) return 0
      gsub(/\|\|/, "\002", r)
      m = split(r, segs, "|")
      for (k = 2; k <= m; k++) {
        wd = segs[k]; sub(/^[ \t]+/, "", wd); match(wd, /^[A-Za-z0-9_-]*/)
        if (substr(wd, 1, RLENGTH) !~ /^(wc|head|tail|sort|uniq|tr|cut|nl|grep|column)$/) return 0
      }
      return 1
    }
    function pymodok(m) {
      return m ~ /^(re|sys|json|string|math|itertools|collections|functools|textwrap|unicodedata)$/
    }
    function pynamesok(l, mods,   p, q, k, nm) {
      q = split(l, p, ",")
      for (k = 1; k <= q; k++) {
        nm = p[k]; sub(/^[ \t]+/, "", nm); sub(/[ \t]+$/, "", nm)
        sub(/[ \t]+as[ \t]+[A-Za-z_][A-Za-z0-9_]*$/, "", nm)
        if (nm !~ /^[A-Za-z_][A-Za-z0-9_]*$/ || (mods && !pymodok(nm))) return 0
      }
      return q > 0
    }
    # Every import token must open a ;-separated statement of one of the two
    # forms below; one anywhere else (after `if x:`, in a string) fails too.
    function pyimportsok(w,   s, q, k, t) {
      q = split(w, s, ";")
      for (k = 1; k <= q; k++) {
        t = s[k]; sub(/^[ \t]+/, "", t)
        if (t ~ /^import[^A-Za-z0-9_]/) {
          if (!pynamesok(substr(t, 7), 1)) return 0
        } else if (t ~ /^from[ \t]+[A-Za-z0-9_]+[ \t]+import[ \t]/) {
          sub(/^from[ \t]+/, "", t); match(t, /^[A-Za-z0-9_]+/)
          if (!pymodok(substr(t, 1, RLENGTH))) return 0
          t = substr(t, RLENGTH + 1); sub(/^[ \t]+import/, "", t)
          if (!pynamesok(t, 0)) return 0
        } else if (t ~ /(^|[^A-Za-z0-9_])import([^A-Za-z0-9_]|$)/) return 0
      }
      return 1
    }
    function progneutral(s) {
      gsub(/[[*?]/, "\001", s)
      gsub(/\]/, "\001", s)
      return s
    }
    BEGIN {
      lead = "(^|[;&|(])[ \t]*([A-Za-z_][A-Za-z0-9_]*=[^ \t]*[ \t]+)*"
      pyprog = lead "python[0-9.]*([ \t]+-[A-Za-z]+)*[ \t]+-c[ \t]+$"
      prog = lead "(python[0-9.]*([ \t]+-[A-Za-z]+)*[ \t]+-c" \
        "|(node|nodejs|bun)([ \t]+-[A-Za-z][-A-Za-z0-9=]*)*[ \t]+(-e|-p|-pe|-ep|--eval|--print)" \
        "|jq([ \t]+(-[nrjcsSaCMeR]+|--(raw-output|compact-output|slurp|null-input|exit-status|sort-keys|join-output|raw-input|ascii-output|tab)))*)[ \t]+$"
      awkprog = lead "(awk|gawk|mawk)([ \t]+-F[^ \t\047\"]+)*[ \t]+$"
      jqprog = lead "jq([ \t]+(-[nrjcsSaCMeR]+|--(raw-output|compact-output|slurp|null-input|exit-status|sort-keys|join-output|raw-input|ascii-output|tab)))*[ \t]+$"
    }
    {
      orig[NR] = $0
      out = ""
      n = length($0)
      for (i = 1; i <= n; i++) {
        c = substr($0, i, 1)
        nx = substr($0, i + 1, 1)
        if (st == 0) {
          if (c == "\\") { out = out c nx; i++; continue }
          if (c == "#" && (i == 1 || substr($0, i - 1, 1) ~ /[ \t;&|(]/)) {
            out = out substr($0, i); break
          }
          if (c == "$" && nx == "\047") { out = out "$\047"; i++; st = 3; continue }
          if (c == "\047" && (out ~ prog || out ~ awkprog)) {
            e = index(substr($0, i + 1), "\047")
            w = substr($0, i + 1, e - 1)
            if (e > 0 && progneutral_ok(w, out, substr($0, i + e + 1), out ~ awkprog, out ~ jqprog, out ~ pyprog)) w = progneutral(w)
            else if (e > 0 && out ~ pyprog) w = pyneutral(w)
            else e = 0
            if (e > 0) {
              out = out "\047" w "\047"
              i += e
              closed($0, i)
              continue
            }
          }
          if (c == "\047") st = 1
          else if (c == "\"") st = 2
          out = out c
          continue
        }
        if (st == 1) {
          if (c == "\047") st = 0
          out = out c
          continue
        }
        if (st == 2) {
          if (c == "\\") { out = out c nx; i++; continue }
          if (c == "`" || (c == "$" && nx == "(")) bail = 1
          if (c == "\"") st = 0
          out = out c
          continue
        }
        if (c == "\\") { out = out c nx; i++; continue }
        if (c == "\047") st = 0
        out = out c
      }
      res[NR] = out
    }
    END {
      keep = (st != 0 || bail || (lastclose && lastclose < NR))
      for (k = 1; k <= NR; k++) print keep ? orig[k] : res[k]
    }
  '
}

# Unquote the command the way bash would, decoding $'...' escapes. The coarse
# pass above turns $'.e\x6e'v into $.ex6ev, so an ANSI-C escape spliced with
# unquoted text slipped past both it and the raw \xHH alternatives. A byte that
# no deny-read path contains (a control character, a backslash, or anything
# above ASCII) becomes \001; a NUL ends the $'...' string, as in bash. Every
# backslash left in the output is literal text, such as the \x6e in '\x6e' or
# \$'\x6e', so it must not reach the shell-expanded pass, which would read it
# as an escape again. Expansions and globs are left as text for the literal and
# shell-expanded passes.
shell_decode_ansi_c_for_policy() {
  printf '%s\n' "$1" | LC_ALL=C awk '
    function hexval(ch) { return index("0123456789abcdef", tolower(ch)) - 1 }
    function emit(v) {
      if (nul) return
      if (v == 0) { nul = 1; return }
      if (v < 32 || v > 126) v = 1
      out = out sprintf("%c", v)
    }
    { s = (NR == 1) ? $0 : s "\n" $0 }
    END {
      q = "\047"; out = ""; state = ""; n = length(s)
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (state == "single") {
          if (c == q) state = ""; else out = out c
          continue
        }
        if (state == "double") {
          if (c == "\"") { state = ""; continue }
          if (c == "\\" && i < n && index("$`\"\\\n", substr(s, i + 1, 1))) {
            i++
            if (substr(s, i, 1) != "\n") out = out substr(s, i, 1)
            continue
          }
          out = out c
          continue
        }
        if (state == "ansi") {
          if (c == q) { state = ""; continue }
          if (c != "\\" || i == n) { if (!nul) out = out c; continue }
          i++
          e = substr(s, i, 1)
          if (e == "x" || e == "u" || e == "U") {
            max = (e == "x") ? 2 : ((e == "u") ? 4 : 8)
            v = 0; k = 0
            while (k < max && i < n && hexval(substr(s, i + 1, 1)) >= 0) {
              i++; v = v * 16 + hexval(substr(s, i, 1)); k++
            }
            if (k > 0) emit(v); else if (!nul) out = out "\\" e
          } else if (e ~ /[0-7]/) {
            v = e + 0; k = 1
            while (k < 3 && i < n && substr(s, i + 1, 1) ~ /[0-7]/) {
              i++; v = v * 8 + substr(s, i, 1); k++
            }
            emit(v)
          } else if (e == "c") {
            if (i < n) i++
            emit(1)
          } else if (index("abefnrtvE", e)) {
            emit(1)
          } else if (index("\\\047\"?", e)) {
            if (!nul) out = out e
          } else if (!nul) {
            out = out "\\" e
          }
          continue
        }
        if (c == "\\") {
          if (i < n) { i++; if (substr(s, i, 1) != "\n") out = out substr(s, i, 1) }
          continue
        }
        if (c == q) { state = "single"; continue }
        if (c == "\"") { state = "double"; continue }
        if (c == "$" && i < n && substr(s, i + 1, 1) == q) {
          state = "ansi"; nul = 0; i++
          continue
        }
        if (c == "$" && i < n && substr(s, i + 1, 1) == "\"") {
          state = "double"; i++
          continue
        }
        out = out c
      }
      gsub(/\\/, "\001", out)
      print out
    }
  '
}

# Drop the backslash-newline pairs bash removes before it splits words: those
# outside quotes and inside "...", but not inside '...' or $'...'. The later
# passes split the command into words and rejoin them with spaces, which would
# turn $\<newline>'...' into `$\ '...'` and hide the $'...' string bash reads.
shell_join_line_continuations() {
  printf '%s\n' "$1" | LC_ALL=C awk '
    { s = (NR == 1) ? $0 : s "\n" $0 }
    END {
      q = "\047"; out = ""; state = ""; dollar = 0; n = length(s)
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (state == "single") {
          if (c == q) state = ""
          out = out c
          continue
        }
        if (state == "ansi") {
          out = out c
          if (c == "\\" && i < n) { i++; out = out substr(s, i, 1) }
          else if (c == q) state = ""
          continue
        }
        if (c == "\\" && i < n) {
          i++
          if (substr(s, i, 1) != "\n") { out = out c substr(s, i, 1); dollar = 0 }
          continue
        }
        if (state == "double") {
          if (c == "\"") state = ""
          out = out c
          continue
        }
        if (c == q) state = dollar ? "ansi" : "single"
        else if (c == "\"") state = "double"
        dollar = (c == "$" && !dollar)
        out = out c
      }
      print out
    }
  '
}

# Remove only exclusion operands whose command context proves they do not name a
# file to read. This is intentionally narrow: globally dropping `!*.pem` would
# turn a literal path such as `cat '!secret.pem'` into a policy bypass. Ripgrep's
# negative glob is common in repository scans and has an unambiguous grammar.
#
# The value must be one literal word: a single-quoted part holding no quote, a
# double-quoted part holding no quote, `$`, backquote or backslash, or an
# unquoted word holding none of those nor a brace. Anything else may expand
# into a command substitution that reads a file, or (`!{a,b}.pem`) into a
# second word that rg opens.
bash_strip_exclusion_operands() {
  (
    set -f
    shell_words_marker "$1"
    shell_command_words_to "$1" || { printf '%s' "$1"; exit 0; }
    words=$SCW_OUT
    IFS='
'
    # shellcheck disable=SC2086
    set -- $words
    unset IFS
    result= shell_words_nl= command_name= pending_glob= git_state=
    # A literal-pathspec setting makes `:!name` the name of a file.
    case "$* ${GIT_LITERAL_PATHSPECS+GIT_LITERAL_PATHSPECS}" in
      *GIT_LITERAL_PATHSPECS*|*--literal-pathspecs*|*--no-index*) git_state=off ;;
    esac

    # A git pathspec that only leaves paths out (`:!name`, `:^name`,
    # `:(exclude)name`) can make git read nothing more. The same limits as
    # for a negative glob apply to what follows the prefix.
    is_exclude_pathspec_value() {
      value=$1
      case "$value" in
        \'*\') value=${value#\'}; value=${value%\'} ;;
        \"*\") value=${value#\"}; value=${value%\"} ;;
        *'{'*|*'}'*) return 1 ;;
      esac
      case "$value" in
        ':!'*|':^'*) value=${value#:?} ;;
        ':(exclude)'*) value=${value#':(exclude)'} ;;
        *) return 1 ;;
      esac
      case "$value" in
        *[[:space:]]*|*\'*|*\"*|*'$'*|*'`'*|*\\*|*';'*|*'|'*|*'&'*|\
        *'<'*|*'>'*|*'('*|*')'*|*"$SHELL_WORD_NL"*) return 1 ;;
      esac
      return 0
    }

    is_negative_glob_value() {
      value=$1
      case "$value" in
        \'*\') value=${value#\'}; value=${value%\'} ;;
        \"*\") value=${value#\"}; value=${value%\"} ;;
        *'{'*|*'}'*) return 1 ;;
      esac
      # Where shell_command_words reads quotes unlike the shell, the quoted
      # value is shell code; without blanks, operators, expansions or quotes
      # it cannot run anything.
      case "$value" in
        *[[:space:]]*|*\'*|*\"*|*'$'*|*'`'*|*\\*|*';'*|*'|'*|*'&'*|\
        *'<'*|*'>'*|*'('*|*')'*|*"$SHELL_WORD_NL"*) return 1 ;;
      esac
      case "$value" in !*) return 0 ;; *) return 1 ;; esac
    }

    for token in "$@"; do
      # is_shell_command_separator, a lone `&` and the newline word, matched
      # inline because this runs once per word (#595).
      case $token in
        ';'|'&&'|'||'|'|'|'&'|"$SHELL_WORD_NL")
          [ -n "$pending_glob" ] && shell_words_append "$pending_glob"
          pending_glob=
          shell_words_append "$token"
          command_name=
          case $git_state in off) ;; *) git_state= ;; esac
          continue
          ;;
      esac

      if [ -z "$command_name" ]; then
        if is_assignment_token "$token" || is_noop_wrapper "${token##*/}"; then
          shell_words_append "$token"
          continue
        fi
        command_name=${token##*/}
        case "$command_name" in
          *[!abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._+-]*)
            command_name=$(printf '%s' "$command_name" | tr -d "'\"")
            ;;
        esac
        shell_words_append "$token"
        continue
      fi

      if [ "$command_name" = rg ]; then
        if [ -n "$pending_glob" ]; then
          if is_negative_glob_value "$token"; then
            pending_glob=
            continue
          fi
          shell_words_append "$pending_glob"
          pending_glob=
        fi
        case "$token" in
          -g|--glob|--iglob)
            pending_glob=$token
            continue
            ;;
          --glob=*|--iglob=*)
            value=${token#*=}
            is_negative_glob_value "$value" && continue
            ;;
        esac
      fi
      # git_state: empty at the word after `git`, then `sub` for a
      # subcommand whose words after `--` are pathspecs, `dd` past that
      # `--`, `no` for the rest of another segment, and `off` for the rest
      # of the command.
      case $command_name:$git_state in
        git:)
          case $token in
            grep|diff|log|show|status|ls-files|add) git_state=sub ;;
            *) git_state=no ;;
          esac
          ;;
        git:sub)
          case $token in
            --) git_state=dd ;;
            *'<'*|*'>'*) git_state=off ;;
          esac
          ;;
        git:dd)
          # A word after a redirection is a file, and one after an option may
          # be its value (`-e -- -f NAME` makes `--` the pattern).
          case $token in
            -*|*'<'*|*'>'*) git_state=off ;;
            *) is_exclude_pathspec_value "$token" && continue ;;
          esac
          ;;
      esac
      shell_words_append "$token"
    done
    [ -n "$pending_glob" ] && shell_words_append "$pending_glob"
    shell_words_print "$result"
  )
}

# Set env_exception_token to a literal shell token suitable for template
# classification, or return 1 and leave it unchanged. Fully quoted tokens
# without expansion syntax are safe to unwrap; partial quoting, double-quoted
# expansions, and tokens split at whitespace remain conservative.
env_exception_literal_shell_token() {
  literal_shell_token=$1
  literal_env_unquoted=0
  # A quoted word from shell_command_words may hold an operator or a newline,
  # which `eval` would run as a command boundary.
  case "$literal_shell_token" in
    *';'*|*'|'*|*'&'*|*"$SHELL_WORD_NL"*) return 1 ;;
  esac
  case "$literal_shell_token" in
    \'*\')
      literal_env_value=${literal_shell_token#\'}
      literal_env_value=${literal_env_value%\'}
      case "$literal_env_value" in *\'*) return 1 ;; esac
      ;;
    \"*\")
      literal_env_value=${literal_shell_token#\"}
      literal_env_value=${literal_env_value%\"}
      case "$literal_env_value" in
        *\"*|*\\*|*'$'*|*'`'*) return 1 ;;
      esac
      ;;
    *\'*|*\"*) return 1 ;;
    *)
      literal_env_value=$literal_shell_token
      literal_env_unquoted=1
      ;;
  esac

  # The exception candidate must remain literal even if a wrapper such as
  # `eval` performs another round of shell parsing. Apply this after unquoting,
  # not only to initially unquoted tokens: a single-quoted expansion is inert
  # for the first parse but becomes active when eval reinterprets it. Otherwise
  # a dynamic prefix can hide a denied read behind an allowed basename and the
  # whole token would be removed before the deny regex sees the protected path.
  case "$literal_env_value" in
    *\'*|*\"*|*'$'*|*'`'*|*\\*|*'*'*|*'?'*|*'['*|*']'*|*'{'*|*'}'*|\
    *'('*|*')'*|*'<'*|*'>'*) return 1 ;;
  esac

  # Only an initially unquoted `~/...` is normalized to the same path the shell
  # expands. Quoted tildes and account-lookup forms such as `~other/...` can
  # change meaning under another parse and therefore stay in the deny scan.
  case "$literal_env_value" in
    '~/'*) [ "$literal_env_unquoted" -eq 1 ] || return 1 ;;
    *'~'*) return 1 ;;
  esac
  case "$literal_env_value" in *[[:space:]]*) return 1 ;; esac
  env_exception_token=$literal_env_value
}

# Set env_exception_token to the name under a quoted `:(glob)` or `:(literal)`
# git pathspec, and env_pathspec_magic to the magic word, or return 1. The
# name passes the same literal rules, so it holds no wildcard and matches only
# itself. `:(top)` and `:/` resolve from the repository top, not the workdir
# the exception checks, so they are not taken.
env_exception_pathspec_token() {
  case "$1" in
    \':\(glob\)*|\":\(glob\)*) env_pathspec_magic=glob ;;
    \':\(literal\)*|\":\(literal\)*) env_pathspec_magic=literal ;;
    *) return 1 ;;
  esac
  env_exception_literal_shell_token "${1%"${1#?}"}${1#?":($env_pathspec_magic)"}"
}

# A template *name* that is actually a symlink to a deny-listed secret is NOT
# stripped: mirroring the Read path (matches_deny_path), the token is resolved
# and kept when its target is itself deny-listed, so the whole-command deny gate
# still blocks it. A genuine template file resolves to a same-named target and
# is still stripped. When the command changes cwd once to a static directory, a
# relative token must pass this check from both the event workdir and that
# directory.
bash_env_exception_path_is_safe() {
  candidate_matches_deny "$1" && return 1
  env_exception_resolved=$(resolve_path "$1")
  [ "$env_exception_resolved" = "$1" ] || ! candidate_matches_deny "$env_exception_resolved"
}

# Drop tokens that name an allowed `.env` template (e.g. `.env.example`) before
# the whole-command deny regex runs, so `cat .env.example` is allowed while
# `cat .env.example .env` still blocks on the bare `.env` token. Globbing is
# disabled inside a subshell so a stray `*` in the command is not expanded
# against the real filesystem during word splitting.
bash_strip_allowed_tokens() {
  (
    set -f
    bash_relative_env_exception_safe=1
    bash_rebase_target=
    # Both checks below start from these records.
    git_command_records_to "$1"
    if bash_command_may_rebase_relative_paths "$1" echo; then
      bash_rebase_target=$(bash_command_rebase_target "$1" echo) \
        || bash_relative_env_exception_safe=0
    fi
    shell_words_marker "$1"
    shell_command_words_to "$1" || { printf '%s' "$1"; exit 0; }
    words=$SCW_OUT
    IFS='
'
    # shellcheck disable=SC2086
    set -- $words
    unset IFS
    result= shell_words_nl=
    # Status 0 when name $1 is safe to read from the event workdir and from
    # the one static directory the command may change to.
    env_token_path_is_safe() {
      normalized=$(normalize_path "$1")
      bash_rebased_token=
      case "$normalized" in
        /*) ;;
        *)
          [ "$bash_relative_env_exception_safe" -eq 1 ] || return 1
          [ -z "$bash_rebase_target" ] \
            || bash_rebased_token=$(normalize_path "$bash_rebase_target/$normalized")
          ;;
      esac
      bash_env_exception_path_is_safe "$normalized" \
        && { [ -z "$bash_rebased_token" ] \
          || bash_env_exception_path_is_safe "$bash_rebased_token"; }
    }
    for token in "$@"; do
      env_exception_token= env_pathspec_magic=
      env_exception_literal_shell_token "$token" 2>/dev/null \
        || env_exception_pathspec_token "$token" 2>/dev/null || :
      # A pathspec word is also a file name to any other command, and zsh
      # reads its parentheses as a glob group if eval parses it again.
      if [ -n "$env_exception_token" ] \
        && candidate_has_default_env_exception "$env_exception_token" \
        && env_token_path_is_safe "$env_exception_token" \
        && { [ -z "$env_pathspec_magic" ] \
          || { env_token_path_is_safe ":($env_pathspec_magic)$env_exception_token" \
            && env_token_path_is_safe ":$env_pathspec_magic$env_exception_token"; }; }; then
        continue
      fi
      shell_words_append "$token"
    done
    shell_words_print "$result"
  )
}

# Recognize only complete, static prose sinks. Do not trim punctuation on
# arbitrary shell fragments: they may be filenames or code re-read by eval,
# sh -c, or a pipeline. The normal path check still sees every other command.
bash_strip_source_module_prose() (
  set -f
  prose_original=$1
  if [ "$DENY_READ_PATHS_CUSTOM" -eq 1 ]; then
    printf '%s' "$prose_original"
    exit
  fi
  git_command_records_to "$1"
  prose_records=$GCR_OUT
  IFS='
'
  # shellcheck disable=SC2086
  set -- $prose_records
  prose_message=
  case "$#:${1-}:${2-}" in
    2:0echo:0*) prose_message=${2#0} ;;
    3:0printf:0%s|3:0printf:0%s\\n)
      case "$3" in 0*) prose_message=${3#0} ;; esac
      ;;
    4:0git:0commit)
      case "$3:$4" in
        0-m:0*|0--message:0*) prose_message=${4#0} ;;
      esac
      ;;
  esac
  # Require prose, not an option or a one-word path; dynamic/malformed records,
  # additional arguments and shell operators never match the shapes above.
  case "$prose_message" in
    -*) printf '%s' "$prose_original"; exit ;;
    *[' 	']*) ;;
    *) printf '%s' "$prose_original"; exit ;;
  esac
  # The sinks do not evaluate these, but later policy dequoting/ANSI-C decoding
  # does. Keep that existing conservative treatment rather than changing it.
  case "$prose_message" in
    *'$'*|*'\'*) printf '%s' "$prose_original"; exit ;;
  esac
  prose_words=$(printf '%s\n' "$prose_message" | LC_ALL=C awk '{
    for (i = 1; i <= NF; i++) print $i
  }')
  # shellcheck disable=SC2086
  set -- $prose_words
  prose_result=
  for prose_word in "$@"; do
    prose_candidate=$(printf '%s' "$prose_word" | LC_ALL=C awk '
      { sub(/^["\047`<(]+/, ""); sub(/["\047`>,;:)]+$/, ""); print }
    ')
    if candidate_is_env_source_module "$prose_candidate" \
      && bash_env_exception_path_is_safe "$(normalize_path "$prose_candidate")"; then
      continue
    fi
    prose_result="$prose_result $prose_word"
  done
  printf '%s' "$prose_result"
)

# Succeed when every PATH entry is absolute; an empty entry means the current
# directory, so a cd could change what a later command name runs.
path_entries_absolute() {
  case ":${PATH-}:" in *::*|*:[!/]*) return 1 ;; esac
}

# Succeed when $HOME is one absolute word with no glob, blank or `..` step,
# so a bare `~` or `~/path` expands to that word and nothing else.
home_is_plain_path() {
  case ${HOME-} in /*) ;; *) return 1 ;; esac
  case $HOME in *[!A-Za-z0-9_./@%+,:-]*|*/../*|*/..) return 1 ;; esac
}

# Print the record numbers (git_command_records) of message values the
# command sends as data: the title and body of `gh pr|issue
# create|comment|edit` and `gh pr review`, and the message of `git commit`.
# These CLIs open no file the text names; their file-taking forms
# (--body-file, -F) are not listed. An option of any other command is read
# as written. As in
# search_operand_spans, a segment qualifies only when it starts with the bare
# command name and every segment before it is an inert command without a
# redirection, so nothing earlier on the line can change what the name runs.
# One more segment may come before `git commit` alone: `git add` or
# `git status` in literal words with no redirection, as heredoc_body_rewrite
# accepts before a commit message read from stdin.
# A value that starts with `-` is one only when a blank follows the dash (a
# list item): no option is written that way, and a word shaped like an option
# may be read as one.
# Prints nothing when the line may hide a command (heredoc, group, eval).
# With `files` as $2, print instead the record numbers of the files such a
# segment reads as a body: the --body-file or -F of the gh commands above.
# With `gate` as $2, print nothing and succeed when a word of the text $4
# starts with the mark $3, and each such word is the command word of a
# segment the commit/push gate may read by the name behind the mark
# (default_words_as_names): every word of the segment is literal or a bare
# parameter reference, and every segment before it is an inert command
# without a redirection, a printf or a read-only gh command as below, or
# another marked segment that runs the same name, which is no shell builtin,
# and whose only redirections are `2>&1` and /dev/null. None of those can
# assign the variable behind a mark or write a file. $5 is set when the text
# holds an unquoted glob (message_command_has_glob): the records do not tell
# one from a quoted character, so no gh command of such a text is inert.
message_value_records() {
  printf '%s\n' "$1" | MV_CLI_WORD=${3-} MV_CLI_TEXT=${4-} MV_CLI_GLOB=${5-} LC_ALL=C awk -v cd_ok="$(path_entries_absolute && echo 1)" -v mode="${2-}" \
    -v inert_names="$INERT_SEGMENT_COMMANDS_ERE" -v builtin_names="$SHELL_BUILTIN_NAMES_ERE" -v writer_mark="$HEREDOC_WRITER_MARK" "$AWK_PLAIN_WORD$AWK_RECORD_SEPARATOR$AWK_INERT_COMMAND"'
    # In END a bare exit would end with status 0 before the last line there.
    function bail() { failed = 1; exit (ending && mode == "gate") }
    # git commit operands are pathspecs it reads, so pair a message option
    # only through options known to take no separate value; `--` or anything
    # else ends the search.
    function git_flag(w) {
      return w ~ /^-[aqsvne]+$/ || w ~ /^--[a-z-]+=/ \
        || w ~ /^--(all|quiet|verbose|signoff|no-signoff|edit|no-edit|amend|allow-empty|allow-empty-message|only|include|dry-run|reset-author|status|no-status|no-gpg-sign|short|porcelain|long)$/
    }
    # A redirection may write a file a command name resolves to. The gate
    # also takes a printf whose format is a literal with no leading dash (so
    # no -v assignment and no option, no zsh =name) whose conversions only
    # print strings: %n assigns in bash and zsh, and zsh reads the argument
    # of a number or a * width as arithmetic, which may assign. A glob in
    # the format may expand to an option.
    function inert(   j) {
      if (kind[1] != "0") return 0
      if (mode == "gate" && gh_reads()) return quiet()
      if (!inert_command(word[1]) && !(mode == "gate" && gate_printf())) return 0
      for (j = 1; j <= n; j++) if (word[j] ~ /[<>]/) return 0
      return 1
    }
    # For the gate, a gh command that only asks the API and prints: `gh
    # pr|issue|run view|list|checks|status|diff` in literal words, so no
    # expansion can turn out to be another subcommand, and without -w or
    # --web, which starts a browser. A glob may expand to either.
    function gh_reads(   j) {
      if (ENVIRON["MV_CLI_GLOB"] != "") return 0
      if (word[1] != "gh" || word[2] !~ /^(pr|issue|run)$/ || word[3] !~ /^(view|list|checks|status|diff)$/) return 0
      for (j = 1; j <= n; j++) if (kind[j] != "0") return 0
      for (j = 4; j <= n; j++) if (word[j] ~ /^(--web(=|$)|-[A-Za-z]*w)/) return 0
      return 1
    }
    function gate_printf(   f) {
      if (word[1] != "printf" || n < 2 || kind[2] != "0" || word[2] ~ /^[-=]|[][*?{}~^#]/) return 0
      f = word[2]; gsub(/%%|%[-0-9.]*[sb]/, "", f)
      return index(f, "%") == 0
    }
    # The index of the git subcommand after the global options that only move
    # git (-C <dir>) or set one config value (-c <name>=<value>) (#500); 0
    # when another option comes first. An alias is not taken: git ignores one
    # that hides a builtin, but the line is read as written.
    function git_sub_at(   j) {
      if (word[1] != "git") return 0
      for (j = 2; j < n && word[j] ~ /^-[Cc]$/; j += 2)
        if (substr(word[j + 1], 1, 1) == "-" || word[j] == "-c" && tolower(word[j + 1]) ~ /^alias\./) return 0
      return j
    }
    # git commit opens the editor on the message for -e or --edit (or an
    # abbreviation), before or after a pathspec, and an editor such as
    # core.editor=sh runs that file, so the message is then not data.
    function git_edits(   j, w) {
      for (j = gc + 1; j <= n; j++) {
        w = word[j]
        if (w == "--") return 0
        if (w ~ /^(-m|--message)$/ || w ~ /^-[aqsvn]+m$/) { j++; continue }
        if (w ~ /^--e(d(it?)?)?$/ || w ~ /^-[A-Za-z]*e/) return 1
      }
      return 0
    }
    function gh_message() {
      return word[1] == "gh" && (word[2] ~ /^(pr|issue)$/ && word[3] ~ /^(create|comment|edit)$/ || word[2] == "pr" && word[3] == "review")
    }
    # The options of this segment whose value is text the command sends.
    function text_options() {
      if (gh_message()) return "|-t|--title|-b|--body|"
      if (gc && word[gc] == "commit") return "|-m|--message|"
      return ""
    }
    # The options of this segment whose value is a file it sends as a body.
    function file_options() {
      if (gh_message()) return "|-F|--body-file|"
      return ""
    }
    # No redirection of this segment writes a file: only `2>&1` (dup[] marks
    # the word before the `&`) and a /dev/null target.
    function quiet(   j) {
      for (j = 1; j <= n; j++) {
        if (word[j] !~ /[<>]/) continue
        if (word[j] ~ /^[12]?>\/dev\/null$/) continue
        if (word[j] ~ /^[12]?>$/ && j < n && (dup[j] && word[j + 1] ~ /^[12]$/ || !dup[j] && word[j + 1] == "/dev/null")) { j++; continue }
        return 0
      }
      return 1
    }
    # The gate reads a loop `for NAME in VALUE...; do BODY; done`: NAME is
    # a short lowercase name no shell gives a meaning (path, IFS and PATH
    # are long or upper case), and each VALUE is a literal that can be no
    # option, blank or glob. The body runs again after
    # its last command, so a marked command word in the body needs every
    # segment before `done` accepted, and nothing may read the loop, redirect
    # it or run beside it. NAME holds a VALUE only in the body: a loop in a
    # pipeline runs in a subshell, and one behind `||` may not run. A loop of
    # any other shape, or one that fails these with no marked word in
    # its body, is read as before: no command after it is accepted.
    function loop_segment(bound,   j) {
      if (quoted_keyword) return 0
      if (want_do) {
        want_do = 0
        if (n == 0 || kind[1] != "0" || word[1] != "do") { loop_off(); return 0 }
        for (j = 1; j < n; j++) { word[j] = word[j + 1]; kind[j] = kind[j + 1]; rec[j] = rec[j + 1]; dup[j] = dup[j + 1] }
        delete word[n]; delete kind[n]; delete rec[n]; delete dup[n]; n--
        if (n > 0) return 0
        if (bound != "0;") loop_off()
        return 1
      }
      if (n >= 4 && bound == "0;" && !pipe_target && kind[1] == "0" && word[1] == "for" && kind[2] == "0" \
          && word[2] ~ /^[a-z][a-z0-9_]?[a-z0-9_]?$/ && kind[3] == "0" && word[3] == "in") {
        for (j = 4; j <= n; j++)
          if (kind[j] != "0" || word[j] !~ /^[A-Za-z0-9_.:\/@%+,]+$/) return 0
        loop_var[word[2]] = 1; want_do = 1; loop_name[++depth] = word[2]; loop_cli[depth] = cli_ok
      } else if (depth && kind[1] == "0" && word[1] == "done") {
        if (n > 1 || !ok || bound == "0|" || bound == "3&") {
          if (cli_ok > loop_cli[depth]) bail()
          ok = 0; ok_commit = 0
        }
        delete loop_var[loop_name[depth--]]
      } else return 0
      n = 0; pipe_target = 0
      split("", dup); split("", word); split("", kind)
      return 1
    }
    function loop_off() { delete loop_var[loop_name[depth--]]; ok = 0; ok_commit = 0 }
    # A word whose only expansions are loop variables, so it holds one of
    # their values and expands nothing else.
    function loop_word(k, v,   s, name) {
      if (k != "1" && k != "4" || v ~ /\$[A-Za-z_][A-Za-z0-9_]*\[/) return 0
      s = v
      while (match(s, /\$\{[A-Za-z_][A-Za-z0-9_]*\}|\$[A-Za-z_][A-Za-z0-9_]*/)) {
        name = substr(s, RSTART, RLENGTH); gsub(/[$${}]/, "", name)
        if (!(name in loop_var)) return 0
        s = substr(s, 1, RSTART - 1) substr(s, RSTART + RLENGTH)
      }
      return s !~ /[$`]/ && (k == "4" || s ~ /^[A-Za-z0-9_.:\/@%+,=-]*$/)
    }
    function finish(bound,   j, w, topts, fopts, all, lit, before, commit, cli) {
      if (mode == "gate" && loop_segment(bound)) return
      if (n == 0) return
      # heredoc_file_is_document judges a here-document file as the hook
      # finds it, so its writer may follow inert commands only: any other
      # may have changed what the path names.
      if (mode == "files" && !ok && word[2] == writer_mark) bail()
      # The gate reads a marked command word by the name behind the mark.
      cli = mode == "gate" && kind[1] == "0" && index(word[1], ENVIRON["MV_CLI_WORD"]) == 1
      if (cli) word[1] = substr(word[1], length(ENVIRON["MV_CLI_WORD"]) + 1)
      all = 1; lit = 1
      for (j = 1; j <= n; j++) {
        if (!(cli && loop_word(kind[j], word[j])) && !plain_word(kind[j], word[j])) all = 0
        if (kind[j] != "0") lit = 0
      }
      # The commands of a pipeline start together, so one piped after a
      # message command may replace it before it runs.
      if (pipe_target && !(all && inert())) bail()
      before = length(out)
      topts = ""; fopts = ""; gc = git_sub_at()
      if (all && kind[1] == "0") { topts = text_options(); fopts = file_options() }
      commit = topts ~ /-m\|/
      # Its other words are read as written, so none may hold an expansion
      # that can assign, and a marked word before it must run the same name.
      cli = cli && all && (cli_name == "" || cli_name == word[1])
      if (cli && ok) cli_ok++
      if (ok || commit && ok_commit) {
        for (j = (commit ? gc + 1 : 2); topts fopts != "" && j <= n; j++) {
          w = word[j]
          if (w == "--") break
          if (index(topts, "|" w "|") || commit && w ~ /^-[aqsvn]+m$/) {
            if (mode != "files" && j + 1 <= n && (substr(word[j + 1], 1, 1) != "-" || word[j + 1] ~ /^-[ \t]/)) out = out rec[j + 1] "\n"
            j++
            continue
          }
          if (mode == "files" && index(fopts, "|" w "|")) {
            if (j + 1 <= n && substr(word[j + 1], 1, 1) != "-") out = out rec[j + 1] "\n"
            j++
            continue
          }
          if (commit && !git_flag(w)) break
        }
        if (commit && git_edits()) out = substr(out, 1, before)
      }
      # What this segment leaves for the ones after it.
      if (all && inert()) ;
      else if (cli && word[1] !~ builtin_names && quiet()) cli_name = word[1]
      else if (lit && word[1] == "git" && word[2] ~ /^(add|status)$/ && quiet_none()) ok = 0
      else { ok = 0; ok_commit = 0 }
      pipe_target = bound == "0|" && (pipe_target || length(out) > before || cli)
      # A shorter segment must not read the words of the one before it.
      n = 0
      split("", dup); split("", word); split("", kind)
    }
    function quiet_none(   j) {
      for (j = 1; j <= n; j++) if (word[j] ~ /[<>]/) return 0
      return 1
    }
    # A keyword written with a quote or a backslash in it is a command name
    # (or a continued line), so the gate then reads no loop on the line.
    function quoted_keywords(s,   i, c, q, w, quoted, len) {
      len = length(s); q = 0; w = ""; quoted = 0
      for (i = 1; i <= len + 1; i++) {
        c = i <= len ? substr(s, i, 1) : " "
        if (q == 1) { if (c == "\047") q = 0; else w = w c; continue }
        if (q == 2) {
          if (c == "\"") q = 0
          else { if (c == "\\") c = substr(s, ++i, 1); w = w c }
          continue
        }
        if (c == "\\") { quoted = 1; w = w substr(s, ++i, 1); continue }
        if (c == "\047") { q = 1; quoted = 1; continue }
        if (c == "\"") { q = 2; quoted = 1; continue }
        if (c ~ /[ \t\n;&|<>()]/) {
          if (quoted && w ~ /^(for|in|do|done)$/) return 1
          w = ""; quoted = 0
          continue
        }
        w = w c
      }
      return 0
    }
    BEGIN { ok = 1; ok_commit = 1; n = 0; if (mode == "gate") quoted_keyword = quoted_keywords(ENVIRON["MV_CLI_TEXT"]) }
    {
      prev = r; r = $0; k = substr(r, 1, 1); v = substr(r, 2)
      # A subshell or a process substitution (`<(`, `>(`, zsh `=(`) runs
      # before the command it sits in, so it can replace what the name runs.
      if (r ~ /^3[][(){}]$/ || k == "2") bail()
      # For the gate such a word matters as a command name only: behind one
      # it is an argument, read as text.
      if (k == "0" && v ~ /^(eval|alias|function|trap|source|\.)$/ && (mode != "gate" || n == 0)) bail()
      if (record_separator(r)) { finish(r); next }
      if (fd_dup_amp(r, prev)) { dup[n] = 1; next }
      # A backgrounded command (or `|&`) runs alongside whatever follows.
      if (r == "3&") { finish(r); if (out != "") bail(); ok = 0; ok_commit = 0; next }
      if (k == "3") { ok = 0; ok_commit = 0; next }
      n++; kind[n] = k; word[n] = v; rec[n] = NR
    }
    END {
      ending = 1
      if (!failed) finish("")
      if (depth && cli_ok > loop_cli[1]) failed = 1
      if (mode == "gate") {
        s = ENVIRON["MV_CLI_TEXT"]; w = ENVIRON["MV_CLI_WORD"]; total = 0
        while (w != "" && (p = index(s, w)) > 0) { total++; s = substr(s, p + length(w)) }
        exit !(!failed && total > 0 && cli_ok == total)
      }
      if (!failed) printf "%s", out
    }
  '
}

# Succeed when $1 gets no data exemption and is read as written. It uses
# `$_`, the last argument of the command before it, through which a word an
# exemption left out as data can come back as an operand or a command name
# (`git commit -m NAME; cat $_`); a longer name that starts with an
# underscore is another variable. Or it holds quoting the word readers do not
# follow (shell_quoting_unmodelled), where text they take for a quoted word
# may be code the shell runs.
bash_reads_as_written() {
  case "$1" in
    *'$_'|*'$_'[!A-Za-z0-9_]*|*'${_'[!A-Za-z0-9_]*) return 0 ;;
  esac
  shell_quoting_unmodelled "$1"
}

# Print $1 with each word `"${VAR:-name}"`, with or without the quotes, that
# runs name replaced by $DEFAULT_WORD_MARK and what it runs; fail when there
# is none. The word runs name while this hook's environment, which the
# command inherits, leaves VAR unset or empty or holds name, and the command
# spells VAR nowhere else (an assignment, unset, read or another expansion
# would change what the word runs). It runs a path that VAR holds when that
# is absolute with name as its last component: the path stays in the
# reading, as one quoted word, since a file named like a builtin is not the
# builtin. The unquoted word needs a path the shell cannot split or expand,
# the quoted one a path with no quote or newline in it. VAR is an upper-case
# name no shell sets itself. name is a plain
# word and no reserved word: a shell runs what a word expands to as a
# command, never as a keyword. The default may also be an absolute path of
# plain components, a directory among them with a leading dot, whose last
# one is name: the word then runs that file while VAR is unset or empty, and
# the path stays in the reading. A path is no keyword, so the reserved words
# count only where the word is read as a bare name.
default_word_mark() {
  case "$1" in *"$DEFAULT_WORD_MARK"*) return 1 ;; esac
  DW_CMD=$1 LC_ALL=C awk -v mark="$DEFAULT_WORD_MARK" -v shellset="$SHELL_SET_VARIABLES_ERE" -v startup="$SHELL_STARTUP_VARIABLES_ERE" 'BEGIN {
    s = ENVIRON["DW_CMD"]; out = ""; rest = ""; found = 0
    while (match(s, /\$\{[A-Z_][A-Z0-9_]*:-((\/\.?[A-Za-z0-9_][A-Za-z0-9_.+-]*)*\/[A-Za-z0-9_][A-Za-z0-9_.+-]*|[A-Za-z0-9_][A-Za-z0-9_.+-]*)\}/)) {
      a = RSTART; len = RLENGTH
      var = substr(s, a + 2, len - 3); dflt = var
      sub(/:-.*/, "", var); sub(/^[^:]*:-/, "", dflt)
      name = dflt; sub(/.*\//, "", name)
      quoted = a > 1 && substr(s, a - 1, 1) == "\"" && substr(s, a + len, 1) == "\""
      if (quoted) { a--; len += 2 }
      before = a > 1 ? substr(s, a - 1, 1) : (out == "" ? " " : substr(out, length(out), 1))
      after = substr(s, a + len, 1)
      val = ENVIRON[var]
      path = substr(val, 1, 1) == "/" && substr(val, length(val) - length(name)) == "/" name \
        && (quoted ? val !~ /[\047\n]/ : val ~ /^[A-Za-z0-9_.\/@%+,:=-]+$/)
      bare = !path && (val != "" || dflt == name)
      if (before ~ /[ \t\n;&|]/ && (after == "" || after ~ /[ \t\n]/) \
          && var !~ shellset && var !~ startup \
          && (!bare || name !~ /^(if|then|else|elif|fi|case|esac|for|select|while|until|do|done|in|function|time|coproc|foreach|end|repeat|nocorrect)$/) \
          && (val == "" || val == name || path)) {
        out = out substr(s, 1, a - 1) mark (path ? "\047" val "\047" : val == "" ? dflt : name); rest = rest substr(s, 1, a - 1) " "
        vars[var] = 1; found = 1
      } else {
        out = out substr(s, 1, a + len - 1); rest = rest substr(s, 1, a + len - 1)
      }
      s = substr(s, a + len)
    }
    if (!found) exit 1
    rest = rest s
    for (var in vars) if (index(rest, var)) exit 1
    printf "%s%s", out, s
  }' </dev/null
}

# Print $1 with each default-value command word read as its name
# (default_word_mark), or unchanged. A variable can be assigned without its
# name being spelled (a name split by quotes or built from another variable),
# and a file written before a word may be what it runs, so a word reads as
# its name only where nothing before it can have done either: every marked
# word must be the command word of a segment message_value_records accepts
# for the gate. One marked word anywhere else (an argument, a wrapper's
# operand, inside a substitution or a here-document body) leaves all of them
# expansions. With `heredoc` as $2 the command is judged as
# heredoc_body_rewrite's gate view of it, which exists only when cat or tee
# writes every here-document and holds each writer's own words: a file
# written before a word leaves it an expansion, with a here-document as with
# a redirection alone.
default_words_as_names() {
  case "$1" in
    *'${'*':-'*'}'*) ;;
    *) printf '%s' "$1"; return 0 ;;
  esac
  if dw_marked=$(default_word_mark "$1"); then
    dw_text=$dw_marked
    if [ "${2-}" = heredoc ]; then
      if dw_text=$(printf '%s\n' "$dw_marked" | heredoc_body_rewrite 0 view gate); then
        dw_text=${dw_text#*"
"}
      else
        dw_text=
      fi
    fi
    dw_glob=
    case $dw_marked in
      *[*?[^#]*) ! message_command_has_glob "$dw_marked" any || dw_glob=1 ;;
    esac
    if [ -n "$dw_text" ] \
      && message_value_records "$(git_command_records "$dw_text")" gate "$DEFAULT_WORD_MARK" "$dw_marked" "$dw_glob" \
      && DW_TEXT=$dw_marked LC_ALL=C awk -v mark="$DEFAULT_WORD_MARK" 'BEGIN {
        s = ENVIRON["DW_TEXT"]; out = ""
        while ((p = index(s, mark)) > 0) { out = out substr(s, 1, p - 1); s = substr(s, p + length(mark)) }
        printf "%s", out s
      }' </dev/null; then
      return 0
    fi
  fi
  printf '%s' "$1"
}

# Succeed when a command named git or gh holds an unquoted glob
# character. The records show a glob word as a literal, but its expansion can
# add words (files named `--` or `-m`) and turn a message value into a
# pathspec. `^` and `#` are globs under zsh EXTENDED_GLOB.
# With $2 set, succeed for such a character in any command.
message_command_has_glob() {
  MV_CMD=$1 LC_ALL=C awk -v any="${2-}" 'BEGIN {
    s = ENVIRON["MV_CMD"]; n = length(s); q = 0; fw = ""; inw = 1; glob = 0
    for (i = 1; i <= n; i++) {
      c = substr(s, i, 1)
      if (q == 1) { if (c == "\047") q = 0; else if (inw) fw = fw c; continue }
      if (q == 2) {
        if (c == "\"") q = 0
        else { if (c == "\\") c = substr(s, ++i, 1); if (inw) fw = fw c }
        continue
      }
      if (c == "\\") { c = substr(s, ++i, 1); if (c != "\n" && inw) fw = fw c; continue }
      if (c == "\047") { q = 1; started = 1; continue }
      if (c == "\"") { q = 2; started = 1; continue }
      if (c ~ /[;&|\n]/) {
        if (glob && (any != "" || fw ~ /^(git|gh)$/)) exit 0
        fw = ""; inw = 1; started = 0; glob = 0
        continue
      }
      if (c == " " || c == "\t") { if (started) inw = 0; continue }
      if (c ~ /[*?[^#]/) glob = 1
      if (inw) { fw = fw c; started = 1 }
    }
    exit !(glob && (any != "" || fw ~ /^(git|gh)$/))
  }'
}

# Replace a whole lookup of the host's CLAUDE_JOB_DIR with `:` so the
# deny patterns do not read it as an environment dump. Two shapes qualify, each
# only when every word parses and the segment ends at a command boundary:
#   printenv NAME...   NAME is CLAUDE_JOB_DIR;
#   env | grep PAT... PAT is the quoted anchored whole name `^CLAUDE_JOB_DIR=` and
#                      nothing else: a prefix or a regex prints other
#                      variables with their values, and a count or exit
#                      status still tells a guessed value apart. The grep must
#                      come first, so a filter cannot rewrite lines into the
#                      name; the rest are read-nothing filters (cut sort uniq
#                      head tail wc sed s///).
# Anything else, including file operands, redirects, `$`/backquote/`\` in a
# word, a second pipe branch or `&`, stays untouched and keeps matching. The
# PostToolUse redactor still hides a token-named variable such a lookup prints.
bash_strip_safe_env_lookups() {
  case "$1" in
    *env*) ;;
    *) printf '%s' "$1"; return 0 ;;
  esac
  EG_TEXT=$1 LC_ALL=C awk '
    function isterm(c) { return c == "" || index(" \t\n;|&)", c) > 0 }
    function skipsp(p) {
      while (substr(t, p, 1) == " " || substr(t, p, 1) == "\t") p++
      return p
    }
    function secretish(s) {
      return toupper(s) ~ /TOKEN|SECRET|PASS|CREDENTIAL|CAPAB|KEY|AUTH|COOKIE|SESSION|DSN|PIN|BEARER|PRIV|CERT|HASH|LOGIN/
    }
    # One shell word at p: sets wv (value), wk (u/s/d quoting) and wp (next).
    function word(p,   c, j, k, v) {
      c = substr(t, p, 1)
      if (c == "" || index(" \t\n;|&)", c)) return 0
      if (c == "\047") {
        j = index(substr(t, p + 1), "\047")
        if (!j) return 0
        v = substr(t, p + 1, j - 1)
        if (index(v, "\n")) return 0
        wv = v; wk = "s"; wp = p + j + 1
      } else if (c == "\"") {
        j = p + 1; v = ""
        while (1) {
          k = substr(t, j, 1)
          if (k == "") return 0
          if (k == "\"") break
          if (index("$`\\!\n", k)) return 0
          v = v k; j++
        }
        wv = v; wk = "d"; wp = j + 1
      } else {
        j = p; v = ""
        while (!isterm(substr(t, j, 1))) {
          k = substr(t, j, 1)
          if (!index(SAFE, k)) return 0
          v = v k; j++
        }
        wv = v; wk = "u"; wp = j
      }
      return isterm(substr(t, wp, 1))
    }
    function endok(p,   c, d) {
      p = skipsp(p); c = substr(t, p, 1); d = substr(t, p + 1, 1)
      return c == "" || c == "\n" || c == ";" || c == ")" || (c == "&" && d == "&") || (c == "|" && d == "|")
    }
    function grepok(   i, np, pat) {
      np = 0
      for (i = 1; i <= nargs; i++) {
        if (!np && ak[i] == "u" && substr(a[i], 1, 1) == "-") {
          if (a[i] !~ /^-[iEonceqwsxF]+$/) return 0
        } else {
          np++
          if (np > 1 || ak[i] == "u") return 0
          pat = a[i]
        }
      }
      # Only one whole variable name selects that variable alone. Anything
      # wider, a regex included, prints other variables with their values, and
      # even a count or an exit status tells a regex-guessed value apart.
      return np == 1 && exactname(pat)
    }
    function exactname(s) {
      return s ~ /^\^CLAUDE_JOB_DIR=$/ && !secretish(s)
    }
    function cutok(   i, d, f) {
      # After the prefix grep the name must stay on the line: field 1 or a
      # character range that starts at 1. A later field or range would print a
      # value with its name cut off, which the output redactor cannot key on.
      for (i = 1; i <= nargs; i++) {
        if (a[i] ~ /^-d.$/) d++
        else if (a[i] == "-f1" || a[i] ~ /^-c1?-[0-9]+$/) f++
        else if (a[i] != "-s") return 0
      }
      return f == 1 && d <= 1
    }
    # tail -c would keep only the end of a line, a value without its name.
    function headok(name,   i, s, bytes) {
      bytes = name == "head" ? "[nc]" : "n"
      for (i = 1; i <= nargs; i++) {
        s = a[i]
        if (s ~ /^-[0-9]+$/ || s ~ ("^-" bytes "[0-9]+$")) continue
        if (s ~ ("^-" bytes "$") && a[i + 1] ~ /^[0-9]+$/) { i++; continue }
        return 0
      }
      return 1
    }
    function flagsok(re,   i) {
      for (i = 1; i <= nargs; i++) if (a[i] !~ re) return 0
      return 1
    }
    function sedok(   i, np, parts) {
      i = 1
      if (a[1] == "-E") i = 2
      if (nargs != i) return 0
      np = split(a[i], parts, "/")
      # The pattern must end in `=.*` and the replacement must be literal text
      # (no `&`, no backslash group reference): a group before the `=` could
      # still capture value text, so the sed may only delete a value.
      if (!(np == 4 && parts[1] == "s" && parts[2] ~ /=\.\*$/ && parts[3] !~ /[&\\]/ && parts[4] ~ /^[gIi]*$/)) return 0
      return 1
    }
    function stageok(name, pre,   i) {
      if (name == "grep" || name == "egrep") return grepok()
      if (pre) return 0
      if (name == "sed") return sedok()
      for (i = 1; i <= nargs; i++) if (ak[i] != "u") return 0
      if (name == "cut") return cutok()
      if (name == "head" || name == "tail") return headok(name)
      if (name == "sort") return flagsok("^-[urfnV]+$")
      if (name == "uniq") return flagsok("^-[cdu]$")
      if (name == "wc") return flagsok("^-[lwcm]+$")
      return 0
    }
    function envseg(p,   name, q, greps) {
      p = skipsp(p); greps = 0
      while (1) {
        if (substr(t, p, 1) != "|" || substr(t, p + 1, 1) == "|" || substr(t, p + 1, 1) == "&") return 0
        p = skipsp(p + 1)
        if (!word(p) || wk != "u") return 0
        name = wv; p = wp; nargs = 0
        while (1) {
          q = skipsp(p)
          if (word(q)) { nargs++; a[nargs] = wv; ak[nargs] = wk; p = wp; continue }
          if (!isterm(substr(t, q, 1))) return 0
          p = q
          break
        }
        if (!stageok(name, !greps)) return 0
        if (name == "grep" || name == "egrep") greps = 1
        p = skipsp(p)
        if (substr(t, p, 1) == "|" && substr(t, p + 1, 1) != "|") continue
        break
      }
      if (!greps || !endok(p)) return 0
      return p
    }
    function printenvseg(p,   q, n) {
      n = 0
      while (1) {
        q = skipsp(p)
        if (substr(t, q, 2) == "2>") {
          if (substr(t, q, 11) != "2>/dev/null" || !isterm(substr(t, q + 11, 1))) return 0
          p = q + 11
          break
        }
        if (!word(q)) {
          if (!isterm(substr(t, q, 1))) return 0
          p = q
          break
        }
        if (wk != "u" || wv !~ /^CLAUDE_JOB_DIR$/ || secretish(wv)) return 0
        n++; p = wp
      }
      if (!n || !endok(p)) return 0
      return p
    }
    BEGIN {
      t = ENVIRON["EG_TEXT"]
      SAFE = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_=,:./@%+-"
      n = length(t); out = ""; prev = ""; i = 1
      while (i <= n) {
        c = substr(t, i, 1); e = 0
        if ((prev == "" || index(";&|(`\n", prev)) && (c == "e" || c == "p")) {
          if (substr(t, i, 3) == "env" && isterm(substr(t, i + 3, 1))) e = envseg(i + 3)
          else if (substr(t, i, 8) == "printenv" && isterm(substr(t, i + 8, 1))) e = printenvseg(i + 8)
        }
        if (e) { out = out ":"; i = e; prev = ":"; continue }
        out = out c
        if (c != " " && c != "\t") prev = c
        i++
      }
      printf "%s", out
    }
  ' </dev/null
}

# Cheap gate for bash_join_quoted_words: 0 when that awk pass could change $1.
# The pass only rewrites a word that mixes quoted, escaped and plain parts, or
# a quoted word where a command starts. One plain command whose quotes each
# wrap a whole argument (`printf 'build passed'`, `grep "foo" src`) has
# neither, so it skips the awk run. Every doubtful shape answers 0;
# tests/unit-quoted-words.sh pins that a 1 here means the pass changes nothing.
bash_quoting_may_hide_name() {
  case "$1" in
    *[\'\"\\]*) ;;
    *) return 1 ;;
  esac
  case "$1" in
    # An escape, another command, a redirection, a group, an assignment or a
    # line break: a later word may start a command.
    *[\\\`\;\|\&\(\)\<\>\{\}\!=]*|*'
'*) return 0 ;;
    # A quote or a blank where the first command word starts.
    [\'\"[:space:]]*) return 0 ;;
    # A word that leaves the next word in command position.
    *sudo*|*command*|*builtin*|*exec*|*nohup*|*nice*|*time*|*then*|*do*|*else*|*elif*) return 0 ;;
    # A quote with text on both sides sits inside a word.
    *[![:space:]][\'\"][![:space:]]*) return 0 ;;
    # With both kinds present, one may be plain text inside the other.
    *\'*\"*|*\"*\'*) return 0 ;;
  esac
  # An odd count leaves the last quote open, and the pass closes it at the end
  # of the text, which can join it to the word before it.
  qh_rest=$1 qh_open=0
  while :; do
    case "$qh_rest" in
      *[\'\"]*) qh_rest=${qh_rest#*[\'\"]} qh_open=$((1 - qh_open)) ;;
      *) break ;;
    esac
  done
  return "$((1 - qh_open))"
}

# Print $1 with shell quote removal applied to the words whose quoting only
# hides a name from the deny patterns: a word split into several quoted,
# escaped or plain parts (`c'u'rl`, `"https"://`, `cu\rl`, `$'sec'urity`), and
# a quoted word where a command starts (`"security" dump-keychain`). The text
# of a `'...'` or `$'...'` part is kept as written (no ANSI-C decoding), a
# `"..."` part drops only the backslash before `$`, backquote, `"`, `\` and a
# newline, and an unquoted backslash keeps the character after it. Every other
# word stays exactly as written, so a quoted argument such as `"load the env"`,
# `'a|env|b'` or a JSON body is still read with its quotes. A word whose quoted
# or escaped text holds a blank, a newline or one of ; | & ( ) < > backquote
# also stays as written: removing those quotes would end the word where the
# shell does not. An unclosed quote runs to the end of the text, as if closed
# there (the shell refuses such a command, so reading it either way is safe).
# The deny patterns read this copy in addition to the text, never instead.
bash_join_quoted_words() {
  QJ_TEXT=$1 LC_ALL=C awk '
    function isdelim(ch) { return ch != "" && index(" \t\n;|&()<>`", ch) > 0 }
    function unsafe(seg) { return seg ~ /[ \t\n;|&()<>`]/ }
    BEGIN {
      t = ENVIRON["QJ_TEXT"]; n = length(t); out = ""; i = 1; cmdpos = 1
      while (i <= n) {
        c = substr(t, i, 1)
        if (isdelim(c)) {
          out = out c
          if (index("\n;|&(`", c)) cmdpos = 1
          i++
          continue
        }
        raw = ""; val = ""; parts = 0; quoted = 0; bad = 0; plain = 0
        while (i <= n) {
          c = substr(t, i, 1)
          if (isdelim(c)) break
          if (c == "\\") {
            d = substr(t, i + 1, 1)
            if (d == "") { raw = raw c; val = val c; i++; plain = 0; continue }
            raw = raw c d; quoted = 1; parts++; plain = 0; i += 2
            if (d == "\n") continue
            if (unsafe(d) || d == "\"" || d == "\047") bad = 1
            val = val d
            continue
          }
          q = c; start = i
          if (c == "$" && (substr(t, i + 1, 1) == "\047" || substr(t, i + 1, 1) == "\"")) {
            q = substr(t, i + 1, 1); i++
          }
          if (q == "\047") {
            j = index(substr(t, i + 1), "\047")
            if (j) { seg = substr(t, i + 1, j - 1); i += j + 1 }
            else { seg = substr(t, i + 1); i = n + 1 }
          } else if (q == "\"") {
            seg = ""; j = i + 1
            while (j <= n) {
              d = substr(t, j, 1)
              if (d == "\"") break
              if (d == "\\" && index("$`\"\\\n", substr(t, j + 1, 1))) {
                if (substr(t, j + 1, 1) != "\n") seg = seg substr(t, j + 1, 1)
                j += 2
                continue
              }
              seg = seg d; j++
            }
            i = j + 1
          } else {
            raw = raw c; val = val c; i++
            if (!plain) { parts++; plain = 1 }
            continue
          }
          raw = raw substr(t, start, i - start); val = val seg
          quoted = 1; parts++; plain = 0
          if (unsafe(seg)) bad = 1
        }
        out = out ((quoted && !bad && (parts > 1 || cmdpos)) ? val : raw)
        # An assignment, a reserved word or a wrapper keeps the next word in
        # command position.
        if (!(raw ~ /^[A-Za-z_][A-Za-z0-9_]*=/ || val ~ /^(!|\{|then|do|else|elif|time|command|builtin|exec|nohup|nice|sudo)$/)) cmdpos = 0
      }
      printf "%s", out
    }
  ' </dev/null
}

# Set pc_text to $1 and the copies of it the deny patterns read too, one per
# line: the quote-joined words (bash_join_quoted_words) and, for a command
# that may run jq or gh, the text on one line. A jq filter is one word that
# may span lines, and a backslash at a line end joins two lines, while the
# patterns read a line at a time. That copy drops each backslash-newline and
# makes every other line break a blank.
bash_pattern_copies() {
  pc_text=$1
  if bash_quoting_may_hide_name "$1" \
    && pc_joined=$(bash_join_quoted_words "$1") \
    && [ "$pc_joined" != "$1" ]; then
    pc_text="$pc_text
$pc_joined"
  fi
  case "$1" in
    *jq*|*gh*)
      case "$1" in
        *'
'*)
          pc_joined=$(PC_TEXT=$1 LC_ALL=C awk 'BEGIN {
            t = ENVIRON["PC_TEXT"]; gsub(/\\\n/, "", t); gsub(/\n/, " ", t)
            printf "%s", t
          }' </dev/null) && pc_text="$pc_text
$pc_joined"
          ;;
      esac
      ;;
  esac
}

# The deny-bash-patterns entry that deny_patterns_match reads per command
# (bash_network_command_scope), known by its exact text.
DENY_PATTERN_PER_COMMAND='(curl|wget).*(TOKEN|SECRET|PASSWORD|API[_-]?KEY|ACCESS[_-]?KEY)|[$][{]?[#!]?[A-Za-z0-9_]*(TOKEN|SECRET|PASSWORD|API_?KEY|ACCESS_?KEY).*(curl|wget)'

# Succeed when text $1, which DENY_PATTERN_PER_COMMAND matches on some line,
# holds that match within one command: a curl or wget command whose own words
# name a secret after the program, or one that an earlier stage of its
# pipeline feeds with a secret-named variable. A secret name in another
# command (an assignment for another program, a filter of curl's output) does
# not count. The line-wide match stands, and this succeeds, when the text
# cannot be read whole, or when curl or wget appears in a command other than
# as its name after assignments only: a wrapper, an alias, a variable, a
# function, a group or a quoted word may run it in a way not read here. A
# group, a loop or a condition is one command, so a separator inside it ends
# nothing.
bash_network_command_scope() {
  nc_records=$(git_command_records "$1" gate) || { producer_signal_mark "$?"; return 0; }
  NC_RECORDS=$nc_records LC_ALL=C awk '
    # Records a .. b are one stage of a pipeline. 1: the match holds.
    function stage(a, b,   j, t, w) {
      t = ""
      for (j = a; j <= b; j++) t = t " " substr(rec[j], 2)
      if (t !~ /curl|wget/) {
        if (t ~ /[$][{]?[#!]?[A-Za-z0-9_]*(TOKEN|SECRET|PASSWORD|API_?KEY|ACCESS_?KEY)/) fed = 1
        return 0
      }
      w = ""
      for (j = a; j <= b; j++) {
        w = substr(rec[j], 2)
        if (substr(rec[j], 1, 1) !~ /[014]/ || w !~ /^[A-Za-z_][A-Za-z0-9_]*=/) break
      }
      if (j > b || substr(rec[j], 1, 1) != "0" || w !~ /(^|\/)(curl|wget)$/) return 1
      return fed || t ~ /(curl|wget).*(TOKEN|SECRET|PASSWORD|API[_-]?KEY|ACCESS[_-]?KEY)/
    }
    BEGIN {
      n = split(ENVIRON["NC_RECORDS"], rec, "\n")
      if (!n) exit 0
      depth = 0; cmdpos = 1; fed = 0; s = 1
      for (i = 1; i <= n + 1; i++) {
        sep = ""
        if (i <= n) {
          k = substr(rec[i], 1, 1); v = substr(rec[i], 2)
          if (k == "2") exit 0
          if (k == "3" && (v == "(" || v == "{" || v == "[")) { depth++; cmdpos = 1; continue }
          if (k == "3" && (v == ")" || v == "}" || v == "]") \
            || k == "0" && cmdpos && v ~ /^(fi|done|esac)$/) {
            if (--depth < 0) exit 0
            cmdpos = 0; continue
          }
          if (k == "0" && cmdpos && v ~ /^(if|while|until|for|case|select)$/) { depth++; continue }
          # The & of 2>&1, |& or &> is no separator.
          if (k == "3" && v == "&" && (rec[i - 1] ~ /[<>]$/ || rec[i - 1] == "0|" || rec[i + 1] ~ /^0>/)) continue
          if (k == "0" && (v == ";" || v == "&&" || v == "||" || v == "|") || k == "3" && v == "&") {
            cmdpos = 1
            if (depth > 0) continue
            sep = v
          } else {
            cmdpos = k == "0" && v ~ /^(!|do|then|else|elif|time)$/
            continue
          }
        }
        if (s < i && stage(s, i - 1)) exit 0
        if (sep != "|") fed = 0
        s = i + 1
      }
      exit (depth != 0 ? 0 : 1)
    }' </dev/null
  nc_status=$?
  [ "$nc_status" -eq 1 ] && return 1
  producer_signal_mark "$nc_status"
  return 0
}

# grep -E -q -f "$patterns" over text $1, except that a match of
# DENY_PATTERN_PER_COMMAND alone stands only where bash_network_command_scope
# finds it; dp_scoped_hit is then set. Only a match pays for the second look.
deny_patterns_match() {
  dp_scoped_hit=
  text_pipe "$1" grep -E -q -f "$patterns"
  dpm_status=$?
  [ "$dpm_status" -eq 0 ] || return "$dpm_status"
  if [ -z "${dp_rest-}" ]; then
    grep -q -x -F -e "$DENY_PATTERN_PER_COMMAND" -- "$patterns"
    case "$?" in
      0)
        dp_rest=$(mktemp_file) || return 2
        grep -v -x -F -e "$DENY_PATTERN_PER_COMMAND" -- "$patterns" >"$dp_rest"
        [ "$?" -le 1 ] || return 2
        ;;
      1) dp_rest=- ;;
      *) return 2 ;;
    esac
  fi
  [ "$dp_rest" != - ] || return 0
  text_pipe "$1" grep -E -q -f "$dp_rest"
  dpm_status=$?
  [ "$dpm_status" -eq 1 ] || return "$dpm_status"
  bash_network_command_scope "$1" || return 1
  dp_scoped_hit=1
}

# Print $1 with every word of the form
#   "$(cat <<'EOF'
#   text
#   EOF
#   )"
# replaced by the single-quoted placeholder above, and fail unless at least one
# word was replaced and nothing else on the line is a substitution. With a
# quoted delimiter the body expands nothing, so the word is that text and
# runs nothing else. The proof is textual and holds for a shell that reads the
# here-document inside the substitution (bash 4 and later, zsh, dash, ksh)
# and for one that only matches quotes and parentheses to find where it ends
# (bash 3.2): the body may not hold `$`, a backslash or a double quote, each
# backquote or single quote must pair on its line around text with none of
# them or a parenthesis, the other parentheses of a line must balance, a line
# with `#` (a comment to such a scanner) may hold none of them, and no line
# may start with the delimiter (a `EOF)` that some shell might accept). Any
# other substitution, backquote, here-document or comment outside the words
# makes the whole line fail, and re-tokenizing must show that each word was
# one record that only the placeholder replaced.
message_heredoc_placeholders() (
  set -f
  mh_cmd=$1
  case "$mh_cmd" in *"$MESSAGE_HEREDOC_PLACEHOLDER"*) exit 1 ;; esac
  mh_new=$(MH_CMD=$mh_cmd MH_PH=$MESSAGE_HEREDOC_PLACEHOLDER LC_ALL=C awk '
    function inert(line, d,   x, k, j, ch, depth) {
      x = line; sub(/^[ \t]+/, "", x)
      if (substr(x, 1, length(d)) == d) return 0
      if (line ~ /[\\$"]/) return 0
      if (index(line, "#") && line ~ /[\047`()]/) return 0
      depth = 0
      for (k = 1; k <= length(line); k++) {
        ch = substr(line, k, 1)
        if (ch == "\047" || ch == "`") {
          j = index(substr(line, k + 1), ch)
          if (!j || substr(line, k + 1, j - 1) ~ /[\047`()]/) return 0
          k += j
        } else if (ch == "(") depth++
        else if (ch == ")" && --depth < 0) return 0
      }
      return depth == 0
    }
    # The index just past the closing quote of a safe word at i, or 0.
    function safe(i,   t, d, k, line, after) {
      t = substr(s, i + 1)
      if (!match(t, /^\$\([ \t]*cat[ \t]+<<[ \t]*\047[A-Za-z_][A-Za-z0-9_]*\047[ \t]*\n/)) return 0
      d = substr(t, 1, RLENGTH); sub(/^[^\047]*\047/, "", d); sub(/\047.*/, "", d)
      t = substr(t, RLENGTH + 1)
      while (1) {
        k = index(t, "\n")
        if (!k) return 0
        line = substr(t, 1, k - 1); t = substr(t, k + 1)
        if (line == d) break
        if (!inert(line, d)) return 0
      }
      if (!match(t, /^[ \t]*\)"/)) return 0
      after = substr(t, RLENGTH + 1, 1)
      if (after != "" && index(" \t\n;&|", after) == 0) return 0
      return n - length(t) + 1 + RLENGTH
    }
    BEGIN {
      s = ENVIRON["MH_CMD"]; ph = ENVIRON["MH_PH"]; n = length(s); out = ""; count = 0; i = 1
      while (i <= n) {
        c = substr(s, i, 1)
        if (c == "\047") {
          j = index(substr(s, i + 1), "\047")
          if (!j) exit 1
          out = out substr(s, i, j + 1); i += j + 1; continue
        }
        if (c == "\\") { out = out substr(s, i, 2); i += 2; continue }
        if (c == "\"") {
          p = i == 1 ? " " : substr(s, i - 1, 1)
          if ((p == " " || p == "\t") && (e = safe(i))) {
            out = out "\047" ph "\047"; count++; i = e; continue
          }
          for (j = i + 1; j <= n; j++) {
            d = substr(s, j, 1)
            if (d == "\\") { j++; continue }
            if (d == "`" || d == "$" && substr(s, j + 1, 1) == "(") exit 1
            if (d == "\"") break
          }
          if (j > n) exit 1
          out = out substr(s, i, j - i + 1); i = j + 1; continue
        }
        if (c == "`" || c == "#" || c == "$" && substr(s, i + 1, 1) == "(" || substr(s, i, 2) == "<<") exit 1
        out = out c; i++
      }
      if (!count) exit 1
      printf "%s", out
    }
  ' </dev/null) || exit 1
  MH_OLD=$(git_command_records "$mh_cmd") MH_NEW=$(git_command_records "$mh_new") \
    MH_PH=$MESSAGE_HEREDOC_PLACEHOLDER LC_ALL=C awk 'BEGIN {
      a = split(ENVIRON["MH_OLD"], old, "\n"); b = split(ENVIRON["MH_NEW"], new, "\n")
      if (a != b) exit 1
      for (k = 1; k <= a; k++) {
        if (old[k] == new[k]) continue
        if (new[k] != "0" ENVIRON["MH_PH"] || substr(old[k], 1, 3) != "4$(") exit 1
        changed++
      }
      exit !changed
    }' || exit 1
  printf '%s' "$mh_new"
)

# Replace each message value message_value_records finds, quotes included,
# with `_`. A value is replaced only when it is one quoted literal (single
# quotes, or double quotes holding no unescaped `$` or backquote) and
# re-tokenizing shows that it changed that record and nothing else. Inside
# double quotes a backslash escapes `$`, a backquote, `"` and itself, and
# is text before any other character, as the shell reads it. Leaving no
# quotes lets the deny-path check skip its dequoted pass.
#
# Any other substitution in a message value, or anywhere in the command,
# leaves the value in the scan (#409). The one exception is a value of the
# `"$(cat <<'EOF' ... EOF)"` shape that message_heredoc_placeholders proves is
# only its text: it is read as that literal, and only when every such word on
# the line turned out to be a message value; otherwise the whole line is
# handled as if none of them were literals.
bash_strip_message_values() (
  set -f
  mv_cmd=$1
  # Every message option starts with `-` and follows the command words.
  case "$mv_cmd" in *gh*-*|*git*commit*-*) ;; *) printf '%s' "$mv_cmd"; exit 0 ;; esac
  if bash_reads_as_written "$mv_cmd"; then
    printf '%s' "$mv_cmd"
    exit 0
  fi
  case "$mv_cmd" in
    *'"$('*cat*'<<'*)
      if mv_masked=$(message_heredoc_placeholders "$mv_cmd") \
        && mv_masked=$(bash_strip_literal_message_values "$mv_masked"); then
        case "$mv_masked" in
          *"$MESSAGE_HEREDOC_PLACEHOLDER"*) ;;
          *) printf '%s' "$mv_masked"; exit 0 ;;
        esac
      fi
      ;;
  esac
  bash_strip_literal_message_values "$mv_cmd"
)

bash_strip_literal_message_values() (
  set -f
  mv_cmd=$1
  if bash_command_sources_script "$mv_cmd"; then
    printf '%s' "$mv_cmd"
    exit 0
  fi
  mv_records=$(git_command_records "$mv_cmd") || producer_signal_mark "$?"
  mv_targets=$(message_value_records "$mv_records")
  if [ -n "$mv_targets" ] && message_command_has_glob "$mv_cmd"; then
    printf '%s' "$mv_cmd"
    exit 0
  fi
  for mv_at in $mv_targets; do
    mv_expected=$(printf '%s\n' "$mv_records" | awk -v k="$mv_at" 'NR == k { print "0_"; next } { print }')
    mv_value=$(printf '%s\n' "$mv_records" | awk -v k="$mv_at" 'NR == k { print substr($0, 2) }')
    mv_try=1
    while [ "$mv_try" -le 20 ]; do
      mv_candidate=$(MV_CMD=$mv_cmd MV_VALUE=$mv_value LC_ALL=C awk -v want="$mv_try" '
      # The text of double-quoted body t as the shell reads it, or a byte
      # no value holds when an unescaped $ or backquote may expand.
      function dq_text(t,   out, k, c, m) {
        out = ""; m = length(t)
        for (k = 1; k <= m; k++) {
          c = substr(t, k, 1)
          if (c == "$" || c == "\140") return "\001"
          if (c == "\\" && k < m) {
            c = substr(t, ++k, 1)
            if (c == "\n") continue
            if (c != "$" && c != "\140" && c != "\"" && c != "\\") out = out "\\"
          }
          out = out c
        }
        return out
      }
      BEGIN {
        s = ENVIRON["MV_CMD"]; v = ENVIRON["MV_VALUE"]; n = length(s); seen = 0
        for (i = 1; i <= n; i++) {
          q = substr(s, i, 1)
          if (q != "\047" && q != "\"") continue
          for (j = i + 1; j <= n && substr(s, j, 1) != q; j++) if (q == "\"" && substr(s, j, 1) == "\\") j++
          if (j > n) exit 1
          body = substr(s, i + 1, j - i - 1)
          flat = q == "\"" ? dq_text(body) : body; gsub(/\n/, " ", flat)
          if (flat == v && ++seen == want) {
            printf "%s", substr(s, 1, i - 1) "_" substr(s, j + 1)
            exit 0
          }
          i = j
        }
        exit 1
      }') || break
      if [ "$(git_command_records "$mv_candidate")" = "$mv_expected" ]; then
        mv_cmd=$mv_candidate
        mv_records=$mv_expected
        break
      fi
      mv_try=$((mv_try + 1))
    done
  done
  printf '%s' "$mv_cmd"
)

search_operand_spans() {
  sos_ghcache=
  case $1 in *gh*cache*) if gh_cache_builtin "$1"; then sos_ghcache=1; fi ;; esac
  printf '%s\n' "$1" | LC_ALL=C awk -v grep_env="${GREP_OPTIONS-}" -v rg_env="${RIPGREP_CONFIG_PATH-}" -v cd_ok="$(path_entries_absolute && echo 1)" -v mode="${2-}" \
    -v home_ok="$(home_is_plain_path && echo 1)" -v gh_cache="$sos_ghcache" \
    -v shellset="$SHELL_SET_VARIABLES_ERE" \
    -v inert_names="$INERT_SEGMENT_COMMANDS_ERE" "$AWK_INERT_COMMAND"'
    function bail() { failed = 1; exit }
    function start_word() {
      if (inword) return
      inword = 1; wstart = i; val = ""; dyn = 0; uns = 0; red = 0
    }
    function flush_word() {
      if (!inword) return
      nw++; ws[nw] = wstart; we[nw] = i - 1; wv[nw] = val
      wdyn[nw] = dyn; wuns[nw] = uns; wred[nw] = red; wseg[nw] = nseg
      inword = 0
    }
    function bad(k) { return wdyn[k] || wuns[k] || wred[k] }
    function span(k) { return ws[k] " " we[k] "\n" }
    # A bare assignment of a home-relative path to a short name
    # (`L=~/logs/a.log`): the shell expands the tilde to a $HOME that
    # home_ok says is one plain absolute word. No `~user`, no expansion.
    function tilde_assign(k) {
      return home_ok == "1" && !wdyn[k] && !wred[k] && raw(k) == wv[k] \
        && wv[k] ~ /^[A-Za-z][A-Za-z0-9]?=~(\/[A-Za-z0-9_.\/:@%+,=-]*)?$/
    }
    # Word k, a statement of its own that the loop below found literal (or
    # tilde_assign), assigns a name written bare (`"S"=x` runs a command)
    # that neither a shell nor a command it may run next reads as a setting,
    # in any case (zsh ties path to PATH). Such a name reaches no command
    # unless already exported, and a later reference to it is judged by
    # var_word, whatever this says.
    function inert_assign(k,   name) {
      if (xassign || !match(raw(k), /^[A-Za-z_][A-Za-z0-9_]*=/)) return 0
      name = toupper(substr(raw(k), 1, RLENGTH - 1))
      return name !~ shellset \
        && name !~ /^(LD_|DYLD_|LC_|LANG|GREP|RIPGREP|GIT_|GH_|XDG_|JQ_|GLIBC_|MALLOC|GCONV|LESS|TERM|TZ|TMP|TEMP|_)/ \
        && name !~ /^(COMMAND_MODE|GLOBIGNORE|EXECIGNORE|PROMPT_COMMAND|ZDOTDIR|INPUTRC|COMMANDS|FUNCTIONS|ALIASES|BUILTINS|PARAMETERS|NAMEDDIRS|USERDIRS)$/ \
        && name !~ /PATH|HOME|PAGER|OPTIONS|OPTS|EDITOR|VISUAL|BROWSER|SHELL|POSIX|ENV$/
    }
    # Word k is `$x` or `"$x"` alone, and x got its value from the only
    # assignment of x in this command, outside any loop and before word k.
    function plain_var(k,   t) {
      if (wred[k] || raw(k) !~ /^(\$[A-Za-z][A-Za-z0-9]?|"\$[A-Za-z][A-Za-z0-9]?")$/) return 0
      t = raw(k); gsub(/["$]/, "", t)
      return vcnt[t] == 1 && !(t in vbad) && (t in vfrom) && vfrom[t] < k
    }
    # Stop reading: a segment that is not inert comes before whatever
    # follows. A condition runs each segment once at most, and in order, so
    # the words held inside one stand while it closes as close_ok asks; a
    # loop runs this segment before its earlier ones again.
    function stop() {
      if (mode == "" && cdepth > 0 && ldepth == 0 && closes_ok(sege)) acc = acc held
      printf "%s", acc; exit 0
    }
    # The word as written, quotes and all.
    function raw(k) { return substr(s, ws[k], we[k] - ws[k] + 1) }
    # A redirection that names no file: it writes nothing a later command
    # name could resolve to.
    function quiet(k) { return !wdyn[k] && raw(k) ~ /^(2>&1|[12]?>\/dev\/null)$/ }
    # Word k when it is written bare, as a reserved word has to be: a
    # quoted or escaped `done` is a command name.
    function kw(k) { return !bad(k) && raw(k) == wv[k] ? wv[k] : "" }
    # The reserved words that lead segment k..e: the word after them, and in
    # dc and dl how many loops and conditions, and how many loops, they open.
    function lead(k, e,   h) {
      dc = 0; dl = 0
      for (h = k; h <= e && kw(h) ~ /^(do|then|else|elif|if|while|until)$/; h++) {
        if (kw(h) == "if") dc++
        else if (kw(h) ~ /^(while|until)$/) { dc++; dl++ }
      }
      if (h <= e && kw(h) == "for") { dc++; dl++ }
      return h
    }
    # The `done` or `fi` at word k sends its output nowhere but to
    # plain text filters. Input read from a file is no output.
    function close_ok(k, e,   r) {
      for (r = k + 1; r <= e; r++) {
        if (quiet(r) || raw(r) ~ /^0?<[^<>&(]+$/) continue
        if (raw(r) ~ /^0?<$/ && r < e) { r++; continue }
        return 0
      }
      return sink_ok(k)
    }
    # Every condition open after word e closes that way.
    function closes_ok(e,   k, x, d, low) {
      d = cdepth; low = cdepth
      for (k = e + 1; k <= nw && low > 0; k = x + 1) {
        for (x = k; x < nw && wseg[x + 1] == wseg[k]; x++) ;
        if (kw(k) ~ /^(done|fi)$/ && --d < low) {
          low = d
          if (!close_ok(k, x)) return 0
        }
        lead(k, x); d += dc
      }
      return low == 0
    }
    # A word of a `for` list that is one plain word whatever the shell: no
    # quoting, no expansion, no glob or operator character, no leading dash.
    # Bytes outside ASCII are name characters.
    function list_word(k) {
      return !wdyn[k] && !wred[k] && raw(k) == wv[k] && wv[k] != "" && substr(wv[k], 1, 1) != "-" \
        && wv[k] !~ /[] \t!"#$&\047()*;<>?[\\^`{|}~]/
    }
    # How word k uses the variables this command sets itself (vname). "lit":
    # no expansion. "env": it names none of them, or only ones that may
    # still hold what the shell inherited (owned); the word is judged as it
    # was before the command could set any. "own": plain `$x` references to
    # variables that hold a plain word of this command, so the word starts
    # with no dash unless it is written with one, and is one word: next to
    # name characters only, or inside one pair of double quotes. "mix": the
    # same, with an inherited variable among them. "no": anything else, and
    # any word a dash follows its leading expansions in, unless the first of
    # them is such a variable. A colon or a bracket after a reference is a
    # zsh modifier or subscript.
    function var_word(k,   t, u, n, name, own, env, q, nx) {
      if (!wdyn[k]) return "lit"
      t = raw(k)
      # Expansions that may be empty, then a dash: the word can be an option.
      u = t; gsub(/["\047\\]/, "", u)
      for (n = 0; match(u, /^(\$[A-Za-z_][A-Za-z0-9_]*|\$[0-9@*]|\$\{[^}]*\})/); n++) {
        name = substr(u, 2, RLENGTH - 1)
        if (!(name in vbad) && owned(name, k)) break
        u = substr(u, RLENGTH + 1)
      }
      if (n && substr(u, 1, 1) == "-") return "no"
      if (!nvar || !names_var(t)) return "env"
      if (wred[k]) return "no"
      own = 0; env = 0
      q = t ~ /^"[^"]*"$/
      if (q) t = substr(t, 2, length(t) - 2)
      while (match(t, /\$[A-Za-z_][A-Za-z0-9_]*/)) {
        name = substr(t, RSTART + 1, RLENGTH - 1)
        if (name in vbad) return "no"
        if (name in vname) {
          nx = substr(t, RSTART + RLENGTH, 1)
          if (nx == ":" || nx == "[") return "no"
        }
        if (owned(name, k)) own = 1
        else env = 1
        t = substr(t, 1, RSTART - 1) "/" substr(t, RSTART + RLENGTH)
      }
      if (q ? t ~ /[$`\\]/ : t !~ /^[A-Za-z0-9_.\/@%+,=-]*$/) return "no"
      return own ? (env ? "mix" : "own") : "env"
    }
    # The text names a variable of this command, in whatever form.
    function names_var(t,   n) {
      for (n in vname) if (match(t, "(^|[^A-Za-z0-9_])" n "([^A-Za-z0-9_]|$)")) return 1
      return 0
    }
    # At word k the variable holds a plain word this command gave it.
    function owned(name, k,   r) {
      if (name in vfrom && vfrom[name] < k) return 1
      for (r = 1; r <= nfor; r++)
        if (fname[r] == name && ffrom[r] < k && (fdep[r] == 1 || !fto[r] || k < fto[r])) return 1
      return 0
    }
    function grep_scan(a, b, rg,   k, v, j, ch, rest, sawe, opnd, dd, noconf, out, noarg, numarg, wordarg, longs, longv) {
      if (rg == 2) {
        # git grep. -O opens the matches in a pager, -f reads patterns from
        # a file, and --and, --or, --not and parentheses build an
        # expression: none of them is listed.
        noarg = "nhHiIawvlLocEGPFzqpWr"; numarg = "ABCm"; wordarg = ""
        longs = "^--(cached|untracked|no-index|ignore-case|word-regexp|line-number|column|name-only|files-with-matches|files-without-match|only-matching|count|extended-regexp|basic-regexp|fixed-strings|perl-regexp|invert-match|text|no-color|heading|break|show-function|function-context|full-name|quiet|recursive)$"
        longv = "^--(max-depth|max-count|threads|color|context|after-context|before-context)="
      } else if (rg) {
        noarg = "iISsnNlcovwxFUuHLPazqbp0"; numarg = "ABCmjMd"; wordarg = "gtTEr"
        longs = "^--(hidden|no-ignore|no-ignore-vcs|no-ignore-dot|no-ignore-parent|ignore-case|smart-case|case-sensitive|line-number|no-line-number|count|count-matches|files-with-matches|files-without-match|only-matching|fixed-strings|word-regexp|line-regexp|invert-match|no-filename|with-filename|no-heading|heading|column|multiline|multiline-dotall|pcre2|follow|text|vimgrep|trim|no-messages|quiet|null|byte-offset|crlf|unrestricted|json|no-config)$"
        longv = "^--(glob|iglob|type|type-not|max-count|max-depth|context|after-context|before-context|color|colors|encoding|replace|sort|sortr|max-columns|threads|max-filesize)="
      } else {
        noarg = "EFGPHhilLnoqsvwxcrRaIUzZbTy"; numarg = "ABCm"; wordarg = "dD"
        longs = "^--(recursive|dereference-recursive|ignore-case|no-ignore-case|line-number|count|files-with-matches|files-without-match|only-matching|extended-regexp|fixed-strings|basic-regexp|perl-regexp|word-regexp|line-regexp|invert-match|no-filename|with-filename|quiet|silent|no-messages|null|null-data|text|byte-offset|initial-tab|color|colour)$"
        longv = "^--(include|exclude|exclude-dir|max-count|context|after-context|before-context|binary-files|label|devices|directories|color|colour)="
      }
      out = ""; sawe = 0; opnd = 0; dd = 0; noconf = 0
      for (k = a + 1; k <= b; k++) {
        v = wv[k]
        if (v == "--no-config" && !dd) noconf = 1
        if (dd || v == "-" || substr(v, 1, 1) != "-") {
          if (opnd) {
            # A later operand may expand a variable this command set only
            # where it cannot become an option (var_word).
            if (var_word(k) == "no") return ""
            continue
          }
          if (bad(k)) return ""
          if (!sawe) out = out span(k)
          opnd = 1
          continue
        }
        # An option. grep and git grep reorder their arguments, so one that
        # follows an operand is read against the same tables, and one that
        # gives a pattern there makes the first operand a file.
        if (wdyn[k] || wred[k]) return ""
        if (v == "--") { dd = 1; continue }
        if (substr(v, 1, 2) == "--") {
          if (v == "--regexp") {
            if (opnd || ++k > b || bad(k)) return ""
            out = out span(k); sawe = 1; continue
          }
          if (v ~ /^--regexp=/) {
            if (opnd || wuns[k]) return ""
            out = out span(k); sawe = 1; continue
          }
          # rg also takes the value of a name filter as the next word, as it
          # does for -g. The value stays in the scan.
          if (rg == 1 && (v == "--glob" || v == "--iglob")) {
            if (++k > b || bad(k)) return ""
            continue
          }
          # The value of a name filter may be an unquoted glob: whatever it
          # expands to still starts with the option. A filter that leaves
          # names out makes grep open none of them.
          if (v ~ longv) {
            if (rg == 0 && v ~ /^--exclude(-dir)?=/) out = out span(k)
            continue
          }
          if (!wuns[k] && v ~ longs) continue
          return ""
        }
        if (wuns[k]) return ""
        # grep and git grep read -NUM as that many lines of context.
        if (rg != 1 && v ~ /^-[0-9]+$/) continue
        for (j = 2; j <= length(v); j++) {
          ch = substr(v, j, 1); rest = substr(v, j + 1)
          if (index(noarg, ch)) continue
          if (ch == "e") {
            if (opnd) return ""
            if (rest == "") { if (++k > b || bad(k)) return "" }
            out = out span(k); sawe = 1; break
          }
          if (index(numarg, ch)) {
            if (rest == "") { if (++k > b || bad(k)) return ""; rest = wv[k] }
            if (rest !~ /^[0-9]+$/) return ""
            break
          }
          if (wordarg != "" && index(wordarg, ch)) {
            if (rest == "" && (++k > b || bad(k))) return ""
            break
          }
          return ""
        }
      }
      # Options from the environment come before these words and can turn the
      # pattern into a file: the ripgrep config file RIPGREP_CONFIG_PATH names
      # (unless --no-config is given), and GREP_OPTIONS, which BSD grep still
      # reads. A line that names either variable may set it.
      if (rg == 1 ? env_named["rg"] || !noconf && rg_env != "" : rg == 0 && (env_named["grep"] || grep_env != "")) return ""
      return out
    }
    # A value moved off its option by a valueless one before it would be a
    # stray operand, which these subcommands reject before writing anything.
    function openssl_scan(a, b,   k, out) {
      if (a + 1 > b || wv[a + 1] !~ /^(req|genrsa|genpkey|ecparam)$/ || bad(a + 1)) return ""
      out = ""
      for (k = a + 2; k < b; k++)
        if ((wv[k] == "-out" || wv[k] == "-keyout") && !bad(k) && !bad(k + 1) \
            && substr(wv[k + 1], 1, 1) != "-" && wv[k + 1] != "") {
          out = out "O " ws[k + 1] " " we[k + 1] " " wv[k + 1] "\n"
          k++
        }
      return out
    }
    # The operand words of a command that reads the paths it is given from
    # the directory it runs in: no remote host, container or archive, no name
    # pattern applied to another directory, no wrapped command. git is not
    # one: its operands also select revisions, the index and pathspec
    # wildcards, so it can show bytes the work tree does not hold. Every word
    # of the segment must be literal (a lone `&` or a redirection hides
    # another command or a write), and every option must be on the short
    # table below: none of them takes a name filter or a list of files as
    # its value (`grep --include`, `sort --files0-from`, `grep -f`), so a word
    # that is not an option is either a path the command opens or a value it
    # never opens.
    function tracked_scan(a, b,   k, v, h, opts, out) {
      h = wv[a]
      # Each of these opens every operand it is given, for reading, and no
      # other file because of one: diff and comm pair an operand with a
      # same-named file in a directory operand, uniq writes its second
      # operand, a pager or `tail -f` reopens a name later, and the script
      # word of sed or jq is program text that can name another file
      # (`sed r.env`), not a path.
      if (h == "cat") opts = "^-[AbeEnstTuv]+$"
      else if (h == "head" || h == "tail") opts = "^-([0-9]+|[nc]|[nc][+-]?[0-9]+|[qv]+)$"
      else if (h == "wc") opts = "^-[clmwL]+$"
      else if (h == "cut") opts = "^-[dfcbsz]"
      else if (h == "sort") opts = "^-[bdfgiMhnRrVsuz]+$"
      else if (h ~ /^(grep|egrep|fgrep)$/) opts = "^-([EFGPHhilLnoqsvwxcaIzZbTy]+|[ABCm][0-9]*|e)$"
      else if (h ~ /^(nl|tac|stat|file)$/) opts = "^$"
      else return ""
      out = ""
      for (k = a + 1; k <= b; k++) {
        v = wv[k]
        if (bad(k)) return ""
        if (v == "--") continue
        if (substr(v, 1, 1) == "-") { if (v !~ opts) return ""; continue }
        # `tail +1f` is the old spelling of -n +1 -f.
        if (substr(v, 1, 1) == "+") return ""
        if (v != "") out = out "T " ws[k] " " we[k] " " v "\n"
      }
      return out
    }
    # Program mode. A word that a known tool reads as program text, never as
    # a path: `P kind start end value`. Every word of the segment must be
    # literal, and the options before the program word must be ones this
    # table knows, so no option can take that word as its value or turn it
    # into a file operand (-f).
    function pline(kind, j) { return "P " kind " " ws[pw[j]] " " we[pw[j]] " " wv[pw[j]] "\n" }
    # The kind of the perl program word after pw[j], its -e option. "pls"
    # when the command is perl -pe or perl -ne and its other options are
    # only -l, -0, -C and -i without a suffix: perl then loops over its input
    # (the file operands it edits in place are read as written), and the
    # program alone decides what else runs (perl_script_without_regex). perl reads
    # options after the program as well (-i, a second -e), so none may follow.
    function perl_kind(j,   k, v, loop) {
      loop = 0
      for (k = 2; k <= j; k++) {
        v = wv[pw[k]]
        if (v !~ (k < j ? "^-([lnp]|[lnp]*i|0[0-7]*|C[0-9IOEioASDLa]*)$" : "^-(0[0-7]*)?[lnp]*e$")) return "pl"
        if (v !~ /^-C/ && v ~ /[np]/) loop = 1
      }
      for (k = j + 2; k <= pn; k++) if (substr(wv[pw[k]], 1, 1) == "-") return "pl"
      return loop ? "pls" : "pl"
    }
    # pw[1..pn] are the words of the segment, the command name first, without
    # the redirections that name no file (`2>&1`, `2>/dev/null`). Any other
    # redirection or non-literal word gives the segment up: a `<` word would
    # shift which word is the program.
    # A file operand of sed or jq may also be a plain_var word (pvar), but
    # never the program word or an option value.
    function program_scan(a, b,   k, j, v, h, out, sawe, script, prev, wasi) {
      pn = 0; h = wv[a]
      for (k = a; k <= b; k++) {
        if (wv[k] ~ /^(2>&1|[12]?>\/dev\/null)$/ && !wdyn[k] && k > a) continue
        pvar[k] = k > a && h ~ /^(sed|jq)$/ && plain_var(k)
        if (bad(k) && !pvar[k] && !(h == "gh" && k > a + 1 && gh_own_word(k))) return ""
        pw[++pn] = k
      }
      # The command name as written, with no quoting or escape in it.
      if (we[a] - ws[a] + 1 != length(h)) return ""
      if (h == "jq") {
        if (nojq) return ""
        for (j = 2; j <= pn; j++) if (wv[pw[j]] ~ /^-[A-Za-z]*f/ || wv[pw[j]] == "--from-file") return ""
        for (j = 2; j <= pn; j++) {
          v = wv[pw[j]]
          if (pvar[pw[j]]) return ""
          if (v ~ /^--(arg|argjson|slurpfile|rawfile)$/) { j += 2; continue }
          if (v == "--indent" || v == "-L") { j++; continue }
          if (v ~ /^-[nRscrjaSCMe]+$/ || v ~ /^--(null-input|raw-input|slurp|compact-output|raw-output|raw-output0|join-output|ascii-output|sort-keys|color-output|monochrome-output|tab|unbuffered|exit-status|stream|stream-errors|seq|args|jsonargs)$/) continue
          if (substr(v, 1, 1) == "-") return ""
          return pline("jq", j)
        }
        return ""
      }
      if (h == "sed") {
        out = ""; sawe = 0; script = 0; wasi = 0
        for (j = 2; j <= pn; j++) {
          v = wv[pw[j]]
          if (pvar[pw[j]]) { if (!script && !sawe) return ""; wasi = 0; continue }
          if (v == "--expression" || v ~ /^-[nErsuz]*e$/) {
            if (++j > pn || pvar[pw[j]]) return ""
            out = out pline("sed", j); sawe = 1; wasi = 0
            continue
          }
          # -i may take the next word as its suffix (BSD): an empty one is
          # that suffix under BSD and an empty script under GNU, never a file.
          if (v ~ /^-[nErsuz]*i/ || v == "--in-place" || v ~ /^--in-place=/) { wasi = 1; continue }
          if (v == "" && wasi) { wasi = 0; continue }
          wasi = 0
          if (v ~ /^-[nErsuz]+$/ || v ~ /^--(quiet|silent|regexp-extended|separate|unbuffered|null-data|posix)$/) continue
          if (substr(v, 1, 1) == "-") return ""
          if (!script) script = j
        }
        if (sawe) return out
        return script ? pline("sed", script) : ""
      }
      if (h ~ /^(awk|gawk|mawk)$/) {
        for (j = 2; j <= pn; j++) {
          v = wv[pw[j]]
          if (v == "-F" || v == "-v") { j++; continue }
          if (v ~ /^-F./ || v ~ /^-v[A-Za-z_]/) continue
          if (substr(v, 1, 1) == "-") return ""
          return pline("awk", j)
        }
        return ""
      }
      if (h ~ /^python(3(\.[0-9]+)?)?$/) {
        for (j = 2; j <= pn; j++) {
          v = wv[pw[j]]
          if (v ~ /^-[bBdEIOqsSuvx]*c$/) return j < pn ? pline("py", j + 1) : ""
          if (v !~ /^-[bBdEIOqsSuvx]+$/) return ""
        }
        return ""
      }
      if (h ~ /^(node|nodejs)$/)
        return pn >= 3 && wv[pw[2]] ~ /^(-e|--eval|-p|--print|-pe)$/ ? pline("js", 3) : ""
      if (h == "perl") {
        for (j = 2; j <= pn; j++) {
          v = wv[pw[j]]
          if (v ~ /^-[lnpaw0-9]*[eE]$/) return j < pn ? pline(perl_kind(j), j + 1) : ""
          # -i edits the file operands in place; a letter after it would be
          # its backup suffix, so it ends a cluster here.
          if (v !~ /^-(l|n|p|a|w|[lnp]*i|0[0-7]*|C[0-9IOEioASDLa]*)$/) return ""
        }
        return ""
      }
      if (h == "ruby") {
        for (j = 2; j <= pn; j++) {
          v = wv[pw[j]]
          if (v ~ /^-[nplaw]*e$/) return j < pn ? pline("rb", j + 1) : ""
          if (v !~ /^-(n|p|l|a|w)$/) return ""
        }
        return ""
      }
      if (h == "gh" && !nojq && (k = gh_jq_option(a, b))) {
        if (wv[k] ~ /^--jq=/) return "P jq " (ws[k] + 5) " " we[k] " " substr(wv[k], 6) "\n"
        return "P jq " ws[k + 1] " " we[k + 1] " " wv[k + 1] "\n"
      }
      return ""
    }
    # The index of the --jq (or -q) word of a built-in gh query when it is
    # that option for sure, as in bash_neutralize_first_pipeline: every word
    # literal, no `--` before it, and the word before it no option that could
    # take it as its value. Its value, the next word or what a bare `--jq=`
    # leads, is a jq filter gh runs itself. 0 otherwise.
    function gh_jq_option(a, b,   k, prev) {
      if (!gh_query(a, b, 1)) return 0
      for (k = a + 2; k <= b; k++) {
        if (wv[k] == "--") return 0
        if (!(substr(raw(k), 1, 5) == "--jq=" && length(wv[k]) > 5) && (k == b || wv[k] != "--jq" && wv[k] != "-q")) continue
        if (bad(k) || wv[k] !~ /^--jq=/ && bad(k + 1)) return 0
        prev = wv[k - 1]
        if (substr(prev, 1, 1) == "-" && prev !~ /^(--paginate|--slurp|--include|-i|--silent|--verbose)$/) return 0
        return k
      }
      return 0
    }
    # An operand of a gh query that expands only variables this command set
    # once, before it, to one plain word starting with no dash, and is not
    # written with a dash itself: it stays one word that no option takes, as
    # a literal one would (repos/$R/pulls). gov is that word with the values
    # in place, for the V record the scan after the rewrite reads.
    function gh_own_word(k,   t, name) {
      if (!wdyn[k] || wred[k] || var_word(k) != "own" || raw(k) ~ /^"?-/) return 0
      t = raw(k)
      if (t ~ /^".*"$/) t = substr(t, 2, length(t) - 2)
      if (t !~ /^([A-Za-z0-9_.\/@%+,=:-]|\$[A-Za-z_][A-Za-z0-9_]*)+$/) return 0
      gov = ""
      while (match(t, /\$[A-Za-z_][A-Za-z0-9_]*/)) {
        name = substr(t, RSTART + 1, RLENGTH - 1)
        if (vcnt[name] != 1 || !(name in vfrom) || vfrom[name] >= k) return 0
        gov = gov substr(t, 1, RSTART - 1) vval[name]; t = substr(t, RSTART + RLENGTH)
      }
      gov = gov t
      return 1
    }
    # A gh subcommand that only queries: it writes no file and changes no
    # shell state, and gh accepts no alias or extension named after a
    # built-in. With jq set, the built-ins that take --jq instead.
    function gh_query(a, b, jq,   k, sub1) {
      if (wv[a] != "gh" || a + 1 > b) return 0
      for (k = a; k <= b; k++) if (bad(k) && !quiet(k) && !(jq && k > a + 1 && gh_own_word(k))) return 0
      sub1 = wv[a + 1]
      if (sub1 != "api") sub1 = sub1 " " (a + 2 <= b ? wv[a + 2] : "")
      if (sub1 == "cache list" && gh_cache != "1") return 0
      if (jq) return sub1 ~ /^(api|run view|run list|pr view|pr list|pr checks|pr status|issue view|issue list|issue status|release view|release list|repo view|repo list|cache list)$/
      return sub1 ~ /^(api|run view|run list|run watch|pr view|pr list|pr checks|pr diff|pr status|issue view|issue list|issue status)$/
    }
    # The search words of a gh query, which gh sends to GitHub and never
    # opens: the value of --search or -S of `gh issue list` and `gh pr list`,
    # and every word of `gh search KIND` that is no option. No option of
    # those subcommands reads a file, so a value moved off its option is
    # still no path; every word must be literal.
    function gh_search_scan(a, b,   k, out, list) {
      if (raw(a) != "gh" || a + 2 > b) return ""
      for (k = a; k <= b; k++) if (bad(k) && !quiet(k)) return ""
      list = wv[a + 1] ~ /^(issue|pr)$/ && wv[a + 2] == "list"
      if (!list && (wv[a + 1] != "search" || wv[a + 2] !~ /^(code|commits|issues|prs|repos)$/)) return ""
      out = ""
      for (k = a + 3; k <= b; k++) {
        if (quiet(k)) continue
        if (list) {
          if (wv[k] ~ /^--search=/) out = out span(k)
          else if ((wv[k] == "--search" || wv[k] == "-S") && k < b && !quiet(k + 1)) out = out span(++k)
        } else if (substr(wv[k], 1, 1) != "-") out = out span(k)
      }
      return out
    }
    function git_lists_files(a, b,   k) {
      if (wv[a] != "git" || a + 1 > b || wv[a + 1] != "ls-files") return 0
      for (k = a; k <= b; k++) if (bad(k) && !quiet(k)) return 0
      return 1
    }
    # `curl` that feeds a pipe one https page: its words are literal, hold no
    # `@` (a file it would read or upload), and are only these options, none
    # of which writes a file, reads a config file or sends data.
    function curl_prints(a, b,   k, v, url) {
      if (wv[a] != "curl" || !segpipe[wseg[a]]) return 0
      url = 0
      for (k = a + 1; k <= b; k++) {
        v = wv[k]
        if (bad(k) || index(v, "@")) return 0
        if (v ~ /^-[sSLf]+$/ || v == "--compressed") continue
        if (v == "--max-time" || v == "-A" || v == "-H") {
          if (++k > b || bad(k) || index(wv[k], "@")) return 0
          continue
        }
        if (!url && v ~ /^https:\/\/[^ ]+$/) { url = 1; continue }
        return 0
      }
      return url
    }
    # `git diff` whose every word is literal and whose options are on this
    # list: none names an output file, an order file or a program to run.
    # A revision may hold a tilde or a caret (`HEAD~1`, `main^`) after a
    # name character: no shell expands a tilde there, and a zsh extended
    # glob made of them matches only names that start the same way, so the
    # word is still no option. A leading tilde, or one in a word shaped like
    # an assignment (`a=~/x`, which bash expands), stays refused.
    function git_diff_prints(a, b,   k, dd) {
      if (wv[a] != "git" || a + 1 > b || wv[a + 1] != "diff") return 0
      dd = 0
      for (k = a; k <= b; k++) {
        if (quiet(k)) continue
        if (bad(k) && wv[k] !~ /^[A-Za-z0-9_][A-Za-z0-9_.\/@~^-]*$/) return 0
        if (k < a + 2 || dd || substr(wv[k], 1, 1) != "-") continue
        if (wv[k] == "--") { dd = 1; continue }
        if (wv[k] !~ /^(-U[0-9]+|--unified=[0-9]+|--stat|--numstat|--shortstat|--name-only|--name-status|--cached|--staged|--no-color|--no-ext-diff|--no-textconv|--no-renames|-M|-w|-b|--ignore-all-space|--ignore-space-change|--diff-filter=[A-Za-z]+)$/) return 0
      }
      return 1
    }
    # The word index of `grep` in `git grep`, or 0. Between the two bare
    # words only `--no-pager` and `-C` with a literal directory may stand: no
    # alias or option there can make it another command, and the directory
    # changes where pathspecs resolve, not which word is the pattern.
    function git_grep(a, b,   k) {
      if (raw(a) != "git") return 0
      for (k = a + 1; k < b; k++) {
        if (raw(k) == "--no-pager") continue
        if (raw(k) != "-C" || bad(k + 1) || wv[k + 1] == "" || substr(wv[k + 1], 1, 1) == "-") break
        k++
      }
      return k < b && raw(k) == "grep" ? k : 0
    }
    # Every word after the command name is literal, a quiet redirection, an
    # expansion of variables this command set, or an unquoted glob that
    # starts with a name character: each name it expands to starts the same
    # way, so none reads as an option.
    function plain_words(a, b,   k) {
      for (k = a + 1; k <= b; k++)
        if (!quiet(k) && (wred[k] || (wdyn[k] ? var_word(k) != "own" : wuns[k] && raw(k) !~ /^[A-Za-z0-9_.\/]/))) return 0
      return 1
    }
    # sort or uniq given literal words that name no output: no long option,
    # no sort -o, no uniq operand (its second one is written).
    function writes_nothing(a, b,   k) {
      for (k = a + 1; k <= b; k++)
        if (!quiet(k) && (bad(k) || substr(wv[k], 1, 2) == "--" || wv[a] == "sort" && wv[k] ~ /^-[A-Za-z]*o/ \
            || wv[a] == "uniq" && substr(wv[k], 1, 1) != "-")) return 0
      return 1
    }
    # stat reports on its operands; only the zsh builtin told to fill an
    # array or a hash (-A, -H) assigns a name. An operand may expand only
    # variables this command set, and not behind a dash, where the value
    # would be read as options.
    function stat_reports(a, b,   k) {
      for (k = a + 1; k <= b; k++)
        if (wv[k] ~ /^-[A-Za-z]*[AH]/ || wred[k] && !quiet(k) \
            || wdyn[k] && (var_word(k) != "own" || raw(k) ~ /^"?-/)) return 0
      return 1
    }
    # The word after `-not` or `!` and a name test of find: it leaves names
    # out, so find lists and opens nothing because of it. That holds only
    # while the expression is one AND chain of the tests listed here: an
    # `-o`, a comma, a parenthesis or a second negation can turn an
    # exclusion into a selection, and -exec, -delete or -fprint act on what
    # is selected, so any other word gives the segment up; -print may only
    # end the expression, after every test. The start paths come first, each
    # a literal word or one that expands only variables this command set.
    function find_scan(a, b,   k, v, out, neg) {
      if (raw(a) != "find") return ""
      for (k = a + 1; k <= b && wv[k] != "!" && substr(wv[k], 1, 1) != "-"; k++)
        if (wred[k] || (wdyn[k] ? var_word(k) != "own" : wuns[k])) return ""
      if (k == a + 1) return ""
      out = ""; neg = 0
      for (; k <= b; k++) {
        if (quiet(k)) continue
        if (wdyn[k] || wred[k]) return ""
        v = wv[k]
        if (v == "!" || v == "-not") { if (neg) return ""; neg = 1; continue }
        if (v ~ /^-(name|iname|path|ipath)$/) {
          # An unquoted pattern could expand to several words.
          if (++k > b || bad(k) || wv[k] == "") return ""
          if (neg) out = out span(k)
          neg = 0; continue
        }
        if (v ~ /^-(maxdepth|mindepth|type|mtime|mmin|size)$/) {
          if (++k > b || bad(k) || wv[k] !~ /^[A-Za-z0-9+-]+$/) return ""
          neg = 0; continue
        }
        if (v ~ /^-(xdev|empty)$/) { neg = 0; continue }
        if (neg || v !~ /^-(print|a|and)$/ || v == "-print" && k < b && !quiet(k + 1)) return ""
      }
      return neg ? "" : out
    }
    # Program text can reach the output (a string a jq filter prints, the
    # matched text of grep -o), so every command its pipeline feeds must be a
    # plain text filter: none that runs or opens what it reads (sh, xargs, a
    # pager with shell escapes).
    function sink_ok(k,   j, f, g, ops) {
      for (j = wseg[k]; segpipe[j]; j++) {
        if (!((j + 1) in segfirst)) return 0
        f = segfirst[j + 1]
        if (bad(f)) return 0
        if (wv[f] == "sed") {
          # sed can run what it reads (the e command and flag); a line print
          # or one s command without that flag cannot.
          for (g = f; g < nw && wseg[g + 1] == wseg[f]; g++) ;
          if (!sed_prints_lines(f, g) && !sed_substitutes(f, g)) return 0
        } else if (wv[f] == "awk") {
          for (g = f; g < nw && wseg[g + 1] == wseg[f]; g++) ;
          if (!awk_filters_lines(f, g)) return 0
        } else if (wv[f] == "rg") {
          # rg searches the text it is fed and opens no name in it, under
          # the options and environment grep_scan reads its pattern by.
          for (g = f; g < nw && wseg[g + 1] == wseg[f]; g++) ;
          if (grep_scan(f, g, 1) == "") return 0
        } else if (wv[f] !~ /^(wc|head|tail|sort|uniq|tr|cut|nl|grep|egrep|fgrep|column|cat|jq)$/) return 0
        # A long option or sort -o can make a filter open a list of files it
        # reads (--files0-from) or write one; every word must be literal.
        for (g = f; g <= nw && wseg[g] == wseg[f]; g++)
          if (bad(g) || substr(wv[g], 1, 2) == "--" || wv[f] == "sort" && wv[g] ~ /^-[A-Za-z]*o/) return 0
        # The second operand of uniq is the file it writes its output to.
        if (wv[f] == "uniq") {
          ops = 0
          for (g = f + 1; g <= nw && wseg[g] == wseg[f]; g++) {
            # -f, -s and -w take the next word, also at the end of a cluster.
            if (wv[g] ~ /^-[A-Za-z]*[fsw]$/) g++
            else if (wv[g] == "-" || substr(wv[g], 1, 1) != "-") ops++
          }
          if (ops > 1) return 0
        }
      }
      return 1
    }
    # awk can open or run what it reads: getline from a file or a command,
    # system(), a pipe, a print redirected to a name, an operand added through
    # ARGV (or under another name through gawk SYMTAB), a program or library
    # loaded by -f, -i or @. A program given as one
    # literal word with none of those, behind no option but -F and -v, only
    # filters and prints the lines it is given. A `>` is a comparison unless
    # a print statement can own it, so it is refused only next to one.
    function awk_filters_lines(a, b,   k, v) {
      for (k = a + 1; k <= b; k++) {
        v = wv[k]
        if (bad(k)) return 0
        if (v == "-F" || v == "-v") { if (++k > b || bad(k)) return 0; continue }
        if (v ~ /^-F./ || v ~ /^-v[A-Za-z_][A-Za-z0-9_]*=/) continue
        if (substr(v, 1, 1) == "-") return 0
        break
      }
      if (k > b) return 0
      if (v ~ /getline|system|[|@`]|ARGV|ARGC|SYMTAB|FUNCTAB/ || v ~ />/ && v ~ /print/) return 0
      for (k++; k <= b; k++) if (bad(k) || substr(wv[k], 1, 1) == "-") return 0
      return 1
    }
    # `sed -n 1,50p file` only prints lines: with nothing but these flags
    # (GNU sed reads an option after the script too, so -i, -f or a second
    # script anywhere disqualifies it) and a line-number script, given as the
    # first operand or by one -e, it writes no file and runs nothing, so it
    # cannot rebind the name of a later command.
    function sed_prints_lines(a, b,   k, script) {
      script = 0
      for (k = a + 1; k <= b; k++) {
        if (bad(k)) return 0
        if (wv[k] ~ /^-[nErsuz]+$/) continue
        if (wv[k] == "-e" && !script && k < b) {
          k++
          if (bad(k) || wv[k] !~ /^([0-9]+|\$)(,([0-9]+|\$|[+~][0-9]+))?[pd]$/) return 0
          script = 1
          continue
        }
        if (substr(wv[k], 1, 1) == "-") return 0
        if (!script) {
          if (wv[k] !~ /^([0-9]+|\$)(,([0-9]+|\$|[+~][0-9]+))?[pd]$/) return 0
          script = 1
        }
      }
      return script
    }
    # `sed -E "s/re/text/g"` only rewrites the lines it is given: behind those
    # same flags, a script that is one s command, given as the first operand,
    # whose flags neither write (w) nor run (e) anything. The script must
    # hold its delimiter exactly three times outside a backslash escape, the
    # third followed by nothing but such flags. A sed that reads one of the
    # three as part of a bracket expression finds no complete command and
    # runs nothing, so where the regex ends need not be known here. A byte
    # outside printable ASCII right before one from "@" to "~" is refused as
    # in sed_script_without_regex: a sed may count the delimiters
    # differently there. A script that bash_strip_program_text has already
    # rewritten arrives here as what that function left of it, which keeps
    # the same flags.
    function sed_substitutes(a, b,   k, script, t, d, i, c, cnt) {
      script = 0
      for (k = a + 1; k <= b; k++) {
        if (bad(k)) return 0
        if (wv[k] ~ /^-[nErsuz]+$/) continue
        if (substr(wv[k], 1, 1) == "-") return 0
        if (script) continue
        script = k; t = wv[k]; d = substr(t, 2, 1); cnt = 0
        if (substr(t, 1, 1) != "s" || d == "" || !index("/|#,:@!%", d) || t ~ /[^ -~\t][@-~]/) return 0
        for (i = 2; i <= length(t) && cnt < 3; i++) {
          c = substr(t, i, 1)
          if (c == "\\") i++
          else if (c == d) cnt++
        }
        if (cnt < 3 || substr(t, i) !~ /^[gpIiMm0-9]*$/) return 0
      }
      return script
    }
    BEGIN { safe = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_./:@%+,=-" }
    NR > 1 { bail() }
    {
      s = $0; n = length(s); q = ""; nseg = 1
      named = s; gsub(/[\047"\\]/, "", named)
      env_named["rg"] = index(named, "RIPGREP_CONFIG_PATH") > 0
      env_named["grep"] = index(named, "GREP_OPTIONS") > 0
      if (index(s, "$(") || index(s, "<<") || index(s, "<(") || index(s, ">(")) bail()
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (q == "s") { if (c == "\047") q = ""; else val = val c; continue }
        # A backquote outside single quotes may start a command substitution.
        # bash_reads_as_written has already ruled out quoting this loop does
        # not follow.
        if (c == "`") bail()
        if (q == "d") {
          if (c == "\"") { q = ""; continue }
          if (c == "\\" && i < n && index("$`\"\\", substr(s, i + 1, 1))) { i++; val = val substr(s, i, 1); continue }
          # A `$` before the closing quote, `)`, `|` or a blank expands nothing
          # (a regex anchor).
          if (c == "$" && (i == n || !index("\") |", substr(s, i + 1, 1)))) dyn = 1
          val = val c
          continue
        }
        if (c == " " || c == "\t") { flush_word(); continue }
        if (c == ";" || c == "|" || c == "&" && substr(s, i + 1, 1) == "&") {
          flush_word()
          segpipe[nseg] = (c == "|" && substr(s, i + 1, 1) != "|")
          segsemi[nseg + 1] = (c == ";")
          nseg++
          if (c != ";" && substr(s, i + 1, 1) == c) i++
          continue
        }
        # A lone `&` stays in a word: the next command then starts no segment
        # of its own and is not parsed, which only keeps its text in the scan.
        # A brace inside a word (`src/{a,b}`) is brace expansion: each word it
        # makes starts with the same text, so the word is unsafe, not a group.
        # A word that starts with a brace, and `${`, are still given up.
        if ((c == "{" || c == "}") && inword && substr(s, i - 1, 1) != "$") { uns = 1; val = val c; continue }
        if (index("(){}", c) || c == "#" && !inword) bail()
        start_word()
        if (c == "\\") {
          if (i == n) bail()
          i++; val = val substr(s, i, 1)
          continue
        }
        if (c == "\047") { q = "s"; continue }
        if (c == "\"") { q = "d"; continue }
        if (c == "<" || c == ">" || c == "&") red = 1
        if (c == "$") dyn = 1
        if (!index(safe, c) || c == "=" && i == wstart) uns = 1
        val = val c
      }
      if (q != "") bail()
      flush_word()
    }
    END {
      if (failed) exit 1
      # Tracked mode reads one command only: the first on the line, or the
      # one right after a leading `cd DIR`. A loop, a condition or any other
      # earlier command could run the cd or the read more than once, or wait
      # between the check and the read.
      if (mode == "tracked") {
        if (nw == 0) exit 0
        # An expansion anywhere on the line can reuse the operand under
        # another name (`cat /repo/a.env; cat $_.local`).
        for (r = 1; r <= nw; r++) if (wdyn[r]) exit 0
        for (e = 1; e < nw && wseg[e + 1] == wseg[1]; e++) ;
        k = 1
        if (wv[1] == "cd" && e == 2 && !bad(1) && !bad(2) && cd_ok == "1" && e < nw) {
          k = 3
          for (e = k; e < nw && wseg[e + 1] == wseg[k]; e++) ;
        }
        # What the pipeline of the reader feeds runs at the same time as the
        # reader, so it must be a plain text filter that cannot touch the
        # file before the reader opens it.
        for (j = wseg[k]; segpipe[j]; j++) {
          f = 0
          for (r = 1; r <= nw; r++) {
            if (wseg[r] != j + 1) continue
            if (!f) { f = r; if (wv[r] !~ /^(wc|head|tail|sort|tr|cut|nl|grep|egrep|fgrep|column|cat)$/) exit 0 }
            if (bad(r) || substr(wv[r], 1, 2) == "--" || wv[f] == "sort" && wv[r] ~ /^-[A-Za-z]*o/) exit 0
          }
          if (!f) exit 0
        }
        if (!bad(k)) printf "%s", tracked_scan(k, e)
        exit 0
      }
      for (k = 1; k <= nw; k++) if (!(wseg[k] in segfirst)) segfirst[wseg[k]] = k
      # The variables the line sets. vbad: a name some assignment-shaped
      # word or `for` list may give a value that is not one plain word
      # starting with no dash, or names in a word that is no assignment of
      # its own (a prefix, an argument of export): a reference to it is
      # refused. An assigned name must also be one or two characters long:
      # no shell reads such a name as a setting (PATH, IFS). vfrom: the first
      # assignment outside any loop or condition, which has run in this shell
      # for every word after it: its segment starts the line or follows a `;`
      # (not `&&` or `||`, which may skip it) and feeds no pipe (a subshell).
      # A `for` variable holds a list word from its `for`
      # (ffrom) to its `done` (fto), and after it too when the loop is
      # inside no other (fdep).
      d = 0; nvar = 0; nfor = 0
      for (k = 1; k <= nw; k = e + 1) {
        for (e = k; e < nw && wseg[e + 1] == wseg[k]; e++) ;
        if (kw(k) ~ /^(done|fi)$/) {
          d--
          for (r = 1; r <= nfor; r++) if (!fto[r] && fdep[r] > d) fto[r] = k
        }
        h = lead(k, e); d += dc
        if (h < e && kw(h) == "for") {
          name = wv[h + 1]; nvar++; vname[name] = 1; vcnt[name]++
          c = h + 3 <= e && kw(h + 1) != "" && kw(h + 2) == "in"
          for (r = h + 3; c && r <= e; r++) if (!list_word(r)) c = 0
          if (c) { fname[++nfor] = name; ffrom[nfor] = h; fdep[nfor] = d; fto[nfor] = 0 }
          else vbad[name] = 1
          continue
        }
        for (a = h; a <= e && raw(a) ~ /^[A-Za-z_][A-Za-z0-9_]*=/; a++) ;
        for (r = k; r <= e; r++) {
          v = raw(r)
          if (!match(v, /^[A-Za-z_][A-Za-z0-9_]*=/)) continue
          name = substr(v, 1, RLENGTH - 1); nvar++; vname[name] = 1; vcnt[name]++
          if (a <= e || r < h || name !~ /^[A-Za-z][A-Za-z0-9]?$/ || name == "TZ" \
              || !tilde_assign(r) && (bad(r) || v != wv[r] \
                || substr(v, RLENGTH + 1) !~ /^[A-Za-z0-9_.\/:@%+,=][A-Za-z0-9_.\/:@%+,=-]*$/)) vbad[name] = 1
          else if (d == 0 && !(name in vfrom) && (wseg[r] == 1 || segsemi[wseg[r]]) && !segpipe[wseg[r]]) {
            vfrom[name] = r; vval[name] = substr(v, RLENGTH + 1)
          }
        }
      }
      # An expansion can assign as well (${x:=v}, ${x::=v}, $[x=1]), to any
      # name and any value: then none of the names is known, and no
      # assignment is inert_assign.
      for (k = 1; k <= nw; k++) if (wdyn[k] && raw(k) ~ /\$\{[^}]*=|\$\[/) { xassign = 1; for (name in vname) vbad[name] = 1 }
      # As in bash_neutralize_first_pipeline, a word that holds "jq" anywhere
      # but at a command start may run or redefine jq, unless it is the
      # certain --jq option of a gh query: then no jq filter is rewritten.
      if (mode == "program") for (k = 1; k <= nw; k = e + 1) {
        for (e = k; e < nw && wseg[e + 1] == wseg[k]; e++) ;
        c = wv[k] == "gh" ? gh_jq_option(k, e) : 0
        for (r = k + 1; r <= e; r++) if (wv[r] ~ /jq/ && r != c) nojq = 1
      }
      acc = ""; held = ""; cdepth = 0; ldepth = 0
      for (k = 1; k <= nw; k = e + 1) {
        for (e = k; e < nw && wseg[e + 1] == wseg[k]; e++) ;
        sege = e
        # A loop or condition closes or opens here. Words left out inside
        # one are held until it closes: a loop runs its later segments
        # before its earlier ones, so every segment in it must qualify, and
        # its output may be piped or redirected as a whole (`done | sh`).
        if (kw(k) ~ /^(done|fi)$/) {
          if (!close_ok(k, e)) held = ""
          cdepth--
          if (kw(k) == "done") ldepth--
          if (cdepth < 0 || ldepth < 0) stop()
          if (cdepth == 0) { acc = acc held; held = "" }
        }
        hd = lead(k, e); cdepth += dc; ldepth += dl
        # The command of the segment: past those keywords for the search
        # commands, the first word for every other reading.
        if (mode != "" || hd > e) hd = k
        got = ""; known = 0
        if (!bad(hd)) {
          if (mode == "trusted") { if (wv[k] ~ /^(jq|sed)$/) acc = acc ws[k] "\n" }
          else if (mode == "program") {
            if (sink_ok(k)) {
              if (wv[k] ~ /^(grep|egrep|fgrep)$/) got = grep_scan(k, e, 0)
              else if (wv[k] == "rg") got = grep_scan(k, e, 1)
              else if ((gw = git_grep(k, e))) got = grep_scan(gw, e, 2)
              else got = program_scan(k, e)
              # Each plain_var operand of such a segment, as `V start end
              # value`: the scan after the rewrite reads the value there.
              for (r = k; got != "" && r <= e; r++)
                if (plain_var(r)) { name = raw(r); gsub(/["$]/, "", name); got = got "V " ws[r] " " we[r] " " vval[name] "\n" }
                else if (wv[k] == "gh" && r > k + 1 && gh_own_word(r)) got = got "V " ws[r] " " we[r] " " gov "\n"
            }
          }
          # A pattern selects the lines a later command receives, so what the
          # pipeline feeds must be a plain text filter here too: `xargs cat`
          # would open the names the pattern picked.
          else if (wv[hd] ~ /^(grep|egrep|fgrep)$/) { if (sink_ok(hd)) got = grep_scan(hd, e, 0) }
          else if (wv[hd] == "rg") { if (sink_ok(hd)) known = (got = grep_scan(hd, e, 1)) != "" && plain_words(hd, e) }
          else if ((gw = git_grep(hd, e))) { if (sink_ok(hd)) known = (got = grep_scan(gw, e, 2)) != "" && plain_words(hd, e) }
          else if (wv[hd] == "find") { if (sink_ok(hd)) known = (got = find_scan(hd, e)) != "" }
          else if (wv[hd] == "gh") { if (sink_ok(hd)) got = gh_search_scan(hd, e) }
          else if (wv[k] == "openssl") got = openssl_scan(k, e)
        }
        if (mode == "" && cdepth > 0) held = held got
        else acc = acc got
        # A later command name means what it says only while every segment
        # before it is a command that cannot change how this shell looks up
        # names: any builtin (`hash`, `read PATH`, `printf -v`, `command
        # export`) or loop variable might rebind it, and a command or
        # redirection that writes files might create or replace the file a
        # PATH entry resolves it to, so list the inert ones.
        for (r = k; r <= e; r++) if (wred[r] && !quiet(r) || mode == "trusted" && bad(r)) stop()
        for (h = k; h <= e && kw(h) ~ /^(do|then|else|elif|if|while|until|done|fi|!)$/; h++) ;
        for (a = h; h <= e && wv[h] ~ /^[A-Za-z_][A-Za-z0-9_]*=/ && (!bad(h) || tilde_assign(h)); h++) ;
        if (h > e) {
          if (a > e) continue
          # Assignments alone, each of them inert_assign.
          for (r = a; r <= e && mode ~ /^(program)?$/; r++) if (!inert_assign(r)) break
          if (mode ~ /^(program)?$/ && r > e) continue
          stop()
        }
        if (bad(h)) stop()
        if (kw(h) == "for" && h + 2 <= e && wv[h + 1] ~ /^[a-z]$/ && wv[h + 2] == "in") continue
        # rg runs programs (--pre, --hostname-bin, RIPGREP_CONFIG_PATH), test
        # and [ evaluate array subscripts, and an assignment prefix such as
        # LD_PRELOAD can make any listed command run code; a locale name
        # without a path loads no code.
        for (r = a; r < h; r++) if (wv[r] !~ /^(LC_[A-Z]+|LANG|LANGUAGE|TZ)=[A-Za-z0-9_.@:+-]*$/) stop()
        # rg, git grep or find whose every word was on its table above and
        # is one known word: it writes no file and rebinds no name. A glob
        # operand could expand to a file named like an option (--pre=sh).
        if (known) continue
        if (wv[h] == "sed" && (sed_prints_lines(h, e) || sed_substitutes(h, e))) continue
        # A gh query writes no file and rebinds no name, whether it feeds a
        # pipe or is sequenced with `;`, `&&` or `||` (`gh run watch N &&
        # gh run view N --log | sed ...`), so it cannot change what the next
        # command name runs. Neither does a curl_prints download.
        if (mode == "program" && a == h && (gh_query(h, e, 0) || curl_prints(h, e))) continue
        # So do `git ls-files` and `git diff` that feed a pipe: they print
        # names or changed lines and write nothing. `git ls-files` runs no
        # diff driver or textconv program either, so it may also be
        # sequenced with `;`, `&&` or `||`.
        if (a == h && (git_lists_files(h, e) || segpipe[wseg[k]] && git_diff_prints(h, e))) continue
        if (wv[h] == "stat" && stat_reports(h, e)) continue
        if (wv[h] ~ /^(sort|uniq)$/ && writes_nothing(h, e)) continue
        if (!inert_command(wv[h])) stop()
        # In program mode a loop or condition could run a cd more than once,
        # and `cd old new` goes elsewhere in zsh and ksh: the directory the
        # program reads relative names from must be certain.
        if (mode == "program" && (wv[k] ~ /^(do|then|else|elif|if|while|until|done|fi|for|!)$/ || wv[h] == "cd" && e - h != 1)) stop()
      }
      printf "%s", acc
    }
  '
}

# Replace the words search_operand_spans finds with `_`, keeping every other
# byte, so the later passes still see each file operand, option value and
# redirection exactly as written. An output path is replaced only while
# nothing exists there, from the event workdir and from the one static
# directory the command may change to: overwriting a protected file stays
# blocked.
bash_strip_non_read_operands() (
  set -f
  sn_cmd=$1
  sn_spans=$(search_operand_spans "$sn_cmd") && [ -n "$sn_spans" ] || {
    printf '%s' "$sn_cmd"
    exit 0
  }
  sn_rebase_known=1 sn_rebase=
  case "$sn_spans" in
    O*|*'
O'*)
      if bash_command_may_rebase_relative_paths "$sn_cmd"; then
        sn_rebase=$(bash_command_rebase_target "$sn_cmd") || sn_rebase_known=0
      fi
      ;;
  esac
  sn_keep=
  sn_ifs=$IFS
  IFS='
'
  for sn_span in $sn_spans; do
    IFS=$sn_ifs
    case "$sn_span" in
      'O '*)
        sn_rest=${sn_span#O }
        sn_start=${sn_rest%% *}; sn_rest=${sn_rest#* }
        sn_end=${sn_rest%% *}; sn_path=${sn_rest#* }
        case "$sn_path" in
          /*) set -- "$sn_path" ;;
          *)
            [ "$sn_rebase_known" -eq 1 ] || continue
            set -- "$sn_path"
            [ -z "$sn_rebase" ] || set -- "$sn_path" "$sn_rebase/$sn_path"
            ;;
        esac
        sn_new=1
        for sn_target in "$@"; do
          if [ -e "$sn_target" ] || [ -L "$sn_target" ]; then sn_new=0; fi
        done
        [ "$sn_new" -eq 1 ] || continue
        sn_keep="$sn_keep $sn_start $sn_end"
        ;;
      *) sn_keep="$sn_keep $sn_span" ;;
    esac
  done
  IFS=$sn_ifs
  printf '%s\n' "$sn_cmd" | LC_ALL=C awk -v spans="$sn_keep" '
    # printf writes a line even for an empty value: no line means it died.
    END { if (!NR) exit 200 }
    {
      m = split(spans, p, " "); out = ""; at = 1
      for (k = 1; k < m; k += 2) {
        out = out substr($0, at, p[k] - at) "_"
        at = p[k + 1] + 1
      }
      printf "%s", out substr($0, at)
    }'
)

# Print $1, a jq filter, with the names of the field chains rooted at `.` or
# a variable removed: `.data.key` becomes `.`, `env.X` becomes `env`, and
# `$x.y` becomes `$x`. Strings keep their text (an import or include path
# names a file jq reads), and so does a comment. With $2 set to env, only an
# `env.NAME` that reads one variable becomes `env`; nothing else changes.
jq_filter_without_field_names() {
  JQ_FILTER=$1 LC_ALL=C awk -v envonly="${2-}" '
    # t[k] opens a string; return the index of its closing quote, or 0.
    function skipstr(t, k,   m, c, e) {
      m = length(t)
      for (k++; k <= m; k++) {
        c = substr(t, k, 1)
        if (c == "\"") return k
        if (c == "\\") {
          if (substr(t, k + 1, 1) == "(") {
            e = matchparen(t, k + 2)
            if (!e) return 0
            k = e
            continue
          }
          k++
        }
      }
      return 0
    }
    # k is just past a "("; return the index of the matching ")", or 0. A
    # comment can hide a ")" up to its line end, so it returns 0 too.
    function matchparen(t, k,   m, c, d, e) {
      m = length(t); d = 1
      for (; k <= m; k++) {
        c = substr(t, k, 1)
        if (c == "#") return 0
        if (c == "\"") {
          e = skipstr(t, k)
          if (!e) return 0
          k = e
          continue
        }
        if (c == "(") d++
        else if (c == ")" && --d == 0) return k
      }
      return 0
    }
    # The text of a string is a literal (an import path names a file), but the
    # code of a "\( )" interpolation in it is a filter like any other.
    function strip(t,   out, n, i, c, j, e, chain) {
      out = ""; n = length(t); chain = 0
      for (i = 1; i <= n; i++) {
        c = substr(t, i, 1)
        if (c == "#") { out = out substr(t, i); break }
        if (c == "\"") {
          out = out c
          for (j = i + 1; j <= n && substr(t, j, 1) != "\""; j++) {
            if (substr(t, j, 1) == "\\") {
              if (substr(t, j + 1, 1) == "(") {
                e = matchparen(t, j + 2)
                if (!e) return t
                out = out "\\(" strip(substr(t, j + 2, e - j - 2)) ")"
                j = e
                continue
              }
              out = out substr(t, j, 2)
              j++
              continue
            }
            out = out substr(t, j, 1)
          }
          out = out substr(t, j, 1)
          i = j
          chain = 0
          continue
        }
        # A chain past the name (`env.A.b`) or a path-like left side
        # (`x/env.A`, `~env.A`) keeps its text. Any other use of env or
        # $ENV than reading one named variable (`env`, `env[$k]`, `$ENV |
        # keys`, an object key) keeps the whole filter as written.
        if (envonly != "") {
          if (substr(t, i, 3) == "env" && substr(t, i + 3, 1) !~ /[A-Za-z0-9_]/ \
              && (i == 1 || substr(t, i - 1, 1) !~ /[A-Za-z0-9_$.]/)) {
            if (substr(t, i + 3, 1) == "." && substr(t, i + 4, 1) ~ /[A-Za-z_]/) {
              for (j = i + 4; j <= n && substr(t, j, 1) ~ /[A-Za-z0-9_]/; j++) ;
              if (substr(t, j, 1) != "." && (i == 1 || substr(t, i - 1, 1) !~ /[\/~-]/)) {
                out = out "env"
                i = j - 1
                continue
              }
            } else if (substr(t, i + 3) !~ /^\[ *"[A-Za-z_][A-Za-z0-9_]*" *\]/) whole = 1
          }
          if (substr(t, i, 4) == "$ENV" && substr(t, i + 4, 1) !~ /[A-Za-z0-9_]/ \
              && substr(t, i + 4) !~ /^(\.[A-Za-z_]|\[ *"[A-Za-z_][A-Za-z0-9_]*" *\])/) whole = 1
          out = out c
          continue
        }
        # The builtin env object: its member names are environment variables.
        if (substr(t, i, 4) == "env." && substr(t, i + 4, 1) ~ /[A-Za-z_]/ \
            && (i == 1 || substr(t, i - 1, 1) !~ /[A-Za-z0-9_$.]/)) {
          out = out "env"
          i += 2
          chain = 1
          continue
        }
        # A variable holds a value, never a file: its field chain goes too.
        if (c == "$" && substr(t, i + 1, 1) ~ /[A-Za-z_]/) {
          for (j = i + 1; j <= n && substr(t, j, 1) ~ /[A-Za-z0-9_]/; j++) ;
          out = out substr(t, i, j - i)
          i = j - 1
          chain = 1
          continue
        }
        if (c == "." && substr(t, i + 1, 1) ~ /[A-Za-z_]/ \
            && (chain || i == 1 || substr(t, i - 1, 1) !~ /[A-Za-z0-9_$.]/)) {
          if (!chain) out = out "."
          for (i++; i <= n && substr(t, i, 1) ~ /[A-Za-z0-9_]/; i++) ;
          i--
          chain = 1
          continue
        }
        chain = 0
        out = out c
      }
      return out
    }
    BEGIN {
      r = strip(ENVIRON["JQ_FILTER"])
      printf "%s", whole ? ENVIRON["JQ_FILTER"] : r
    }'
}

# Print $1, a sed script, with the regex of each s command and each `/re/`
# address removed: `s/^a\t[^\t]*//g` becomes `s///g` and `/x/,+5p` becomes
# `//,+5p`. sed never opens a file its regex names. Fail unless the script is
# only commands joined by `;`, each an optional line or `/re/` address (or a
# range of them) and then an s command whose flags neither write (w) nor run
# (e) anything, or one of p, d, = and q. A delimiter or `\]` inside a bracket
# expression also fails, since GNU and BSD sed may end such a regex at
# different places, and so may a newline. So does a byte outside printable
# ASCII right before one from "@" to "~" (a letter, a backslash, a bracket,
# a bar): in some multibyte locales a sed reads the two as one character,
# and the second no longer escapes, delimits or closes anything.
sed_script_without_regex() {
  SED_SCRIPT=$1 LC_ALL=C awk '
  # t[i] opens a regex delimited by d; move i to its closing delimiter.
  function skip_re(d,   c, j, k, e) {
    for (i++; i <= n && (c = substr(t, i, 1)) != d; i++) {
      if (c == "\n") exit 1
      if (c == "\\") { i++; if (substr(t, i, 1) == "\n") exit 1; continue }
      if (c != "[") continue
      j = i + 1
      if (substr(t, j, 1) == "^") j++
      if (substr(t, j, 1) == "]") j++
      for (; j <= n && (c = substr(t, j, 1)) != "]"; j++) {
        if (c == d || c == "\n" || substr(t, j, 2) == "\\]") exit 1
        if (c == "[" && (k = index(":.=", substr(t, j + 1, 1)))) {
          e = index(substr(t, j + 2), substr(":.=", k, 1) "]")
          if (e == 0 || index(substr(t, j + 2, e - 1), d)) exit 1
          j += e + 2
        }
      }
      if (j > n) exit 1
      i = j
    }
    if (i > n) exit 1
  }
  # Copy one address at t[i] to out: a line number, `$`, or `/re/` without
  # its regex; with second set, also `+N` and `~N`. Return 0 when none is there.
  function address(second,   c) {
    c = substr(t, i, 1)
    if (c == "/") { skip_re("/"); out = out "//"; i++; return 1 }
    if (c == "$") { out = out c; i++; return 1 }
    if (second && (c == "+" || c == "~")) { out = out c; i++; c = substr(t, i, 1) }
    if (c !~ /[0-9]/) return 0
    for (; i <= n && substr(t, i, 1) ~ /[0-9]/; i++) out = out substr(t, i, 1)
    return 1
  }
  BEGIN {
    t = ENVIRON["SED_SCRIPT"]; n = length(t); i = 1; out = ""
    if (t ~ /[^ -~\t\n][@-~]/) exit 1
    while (1) {
      while (i <= n && substr(t, i, 1) == " ") i++
      if (i > n) break
      if (address(0) && substr(t, i, 1) == ",") {
        out = out ","; i++
        if (!address(1)) exit 1
      }
      c = substr(t, i, 1)
      if (c != "" && index("pd=q", c)) {
        out = out c; i++
      } else {
        d = substr(t, i + 1, 1)
        if (c != "s" || d == "" || index("/|#,:@!%", d) == 0) exit 1
        i++
        skip_re(d)
        out = out "s" d d
        for (i++; i <= n && (c = substr(t, i, 1)) != d; i++) {
          if (c == "\n") exit 1
          if (c == "\\") { out = out c; i++; c = substr(t, i, 1); if (c == "\n") exit 1 }
          out = out c
        }
        if (i > n) exit 1
        out = out d
        for (i++; i <= n && substr(t, i, 1) ~ /[gpIiMm0-9]/; i++) out = out substr(t, i, 1)
      }
      while (i <= n && substr(t, i, 1) == " ") i++
      if (i > n) break
      if (substr(t, i, 1) != ";") exit 1
      out = out ";"
      i++
    }
    printf "%s", out
  }'
}

# Print $1, an awk program, with the text of each regex literal removed:
# `/x\.y/ && $1 ~ /z/` becomes `// && $1 ~ //`. A regex literal names no file the
# program opens and no command it runs. A `/` opens one only where an operand
# must follow: at the start, or after `(`, `,`, `{`, `}`, `;`, a newline, `!`, `~`,
# `&`, `|`, `?`, `:` or `=`. After anything else it may be a division, and the
# text stays. Strings and comments stay as written. Fail, and the caller keeps
# every byte, on a backslash before a newline, a newline in a string or a
# regex, and a `/` or `\]` in a bracket expression, since awks end such a regex
# at different places; and on the bytes sed_script_without_regex refuses.
awk_program_without_regex() {
  AWK_PROGRAM=$1 LC_ALL=C awk '
  BEGIN {
    t = ENVIRON["AWK_PROGRAM"]; n = length(t); out = ""; prev = ""
    if (t ~ /[^ -~\t\n][@-~]/ || index(t, "\\\n")) exit 1
    for (i = 1; i <= n; i++) {
      c = substr(t, i, 1)
      if (c == "\"") {
        for (j = i + 1; j <= n && (d = substr(t, j, 1)) != "\""; j++) {
          if (d == "\n") exit 1
          if (d == "\\") j++
        }
        if (j > n) exit 1
        out = out substr(t, i, j - i + 1); i = j; prev = c
        continue
      }
      if (c == "#") {
        for (j = i; j <= n && substr(t, j, 1) != "\n"; j++) ;
        out = out substr(t, i, j - i); i = j - 1
        continue
      }
      if (c == "/" && (prev == "" || index("(,{};\n!~&|?:=", prev))) {
        for (i++; i <= n && (c = substr(t, i, 1)) != "/"; i++) {
          if (c == "\n") exit 1
          if (c == "\\") { i++; if (substr(t, i, 1) == "\n") exit 1; continue }
          if (c != "[") continue
          j = i + 1
          if (substr(t, j, 1) == "^") j++
          if (substr(t, j, 1) == "]") j++
          for (; j <= n && (c = substr(t, j, 1)) != "]"; j++) {
            if (c == "/" || c == "\n" || substr(t, j, 2) == "\\]") exit 1
            if (c == "[" && (k = index(":.=", substr(t, j + 1, 1)))) {
              e = index(substr(t, j + 2), substr(":.=", k, 1) "]")
              if (e == 0 || index(substr(t, j + 2, e - 1), "/")) exit 1
              j += e + 2
            }
          }
          if (j > n) exit 1
          i = j
        }
        if (i > n) exit 1
        out = out "//"; prev = "/"
        continue
      }
      out = out c
      if (c != " " && c != "\t") prev = c
    }
    printf "%s", out
  }'
}

# Print $1, the program of perl -pe or perl -ne, without its regexes and
# replacements when it is made only of s/regex/replacement/flags statements
# separated by `;`. Such a program opens no file and runs no command, so its
# text names no path it opens: a replacement only reaches lines printed to
# plain text filters (sink_ok in search_operand_spans) or written to the file
# operands of -i, which are read as written. Return 1, and the caller keeps
# every byte, for anything else:
# - a statement that is not a substitution, a comment, a second line;
# - a delimiter other than the fixed characters below: a bracketing pair
#   nests, and a quote changes how perl reads the text. An escaped delimiter
#   loses its backslash before perl looks for names, so `:` is not one of
#   them: `@\:\:x[...]` would be the array `@::x` and its subscript code;
# - a flag other than g, i, m, s and x: e and ee run the replacement as code;
# - a code block in a pattern, or a backtick anywhere;
# - text perl may interpolate. In a pattern `$` stays only where it is an
#   anchor (before `)`, `|` or the end) and `@` only before a character that
#   starts no array name there. In a replacement `@` never stays, and `$`
#   only as $1 to $9 with no subscript, package or digit after it. `\1` to
#   `\9` there are the same variables to perl, under the same limit;
# - `\c`, which takes the next byte even when that is a backslash, so the
#   escape pairs counted here would be off by one.
# Bytes are counted as in sed_script_without_regex, with its multibyte
# refusal.
perl_script_without_regex() {
  PERL_SCRIPT=$1 LC_ALL=C awk '
  BEGIN {
    t = ENVIRON["PERL_SCRIPT"]; n = length(t); i = 1; out = ""
    if (t ~ /[^ -~\t\n][@-~]/ || t ~ /[`\n]/ || t ~ /\((\?+[a-z]*|\*)\{/) exit 1
    while (1) {
      while (i <= n && substr(t, i, 1) == " ") i++
      if (i > n) break
      d = substr(t, i + 1, 1)
      if (substr(t, i, 1) != "s" || d == "" || index("/|#,!%", d) == 0) exit 1
      for (i += 2; i <= n && (c = substr(t, i, 1)) != d; i++) {
        x = substr(t, i + 1, 1)
        if (c == "\\") { if (x == "c") exit 1; i++; continue }
        if (c == "$" && x != d && x != ")" && x != "|") exit 1
        if (c == "@" && (x ~ /[A-Za-z0-9_:\047{$]/ || x !~ /[ -~]/)) exit 1
      }
      if (i > n) exit 1
      out = out "s" d d
      for (i++; i <= n && (c = substr(t, i, 1)) != d; i++) {
        x = substr(t, i + 1, 1)
        if (c == "$" && x !~ /[1-9]/ || c == "@" || c == "\\" && x == "c") exit 1
        # perl reads \1 in a replacement as $1.
        if ((c == "$" || c == "\\" && x ~ /[1-9]/) && index("[{:-0123456789", substr(t, i + 2, 1))) exit 1
        if (c == "\\") i++
      }
      if (i > n) exit 1
      out = out d
      for (i++; i <= n && index("gimsx", substr(t, i, 1)); i++) out = out substr(t, i, 1)
      while (i <= n && substr(t, i, 1) == " ") i++
      if (i > n) break
      if (substr(t, i, 1) != ";") exit 1
      out = out ";"
      i++
    }
    if (out == "") exit 1
    printf "%s", out
  }'
}

# A jq filter is program text: `select(.key|test("x"))` names a field, not a
# `*.key` file, and jq opens no file the filter names. Drop field names from
# the filter of each jq at a command start of the first pipeline. Only that
# pipeline qualifies: an element left of jq runs in a subshell and one right of
# it (the current shell in zsh or under lastpipe) starts after jq inherited its
# environment, but any command sequenced before jq (`;`, `&&`, `||`, a newline, `&`) runs in the same shell
# and can redefine jq in ways no text test enumerates (alias, eval, a sourced
# script, a command name made by tilde, glob or brace expansion). Inside it,
# only literal words qualify: an expansion can shift which word is the
# filter, -f anywhere turns the first operand into a file, and a PATH
# assignment can pick another jq. Every other word, redirections included,
# still reaches the deny regex. A rewrite is kept only when re-tokenizing
# shows that it changed the filter word and nothing else. The script of a sed
# made only of s and print commands gets the same treatment under the same rules: its
# regexes are dropped (sed_script_without_regex), and -f, -i or an -e after
# the script word keeps the command unchanged.
#
# A jq or sed in a later segment is trusted only where the segment check of
# search_operand_spans already trusts a grep: every segment before it is an
# inert command, so nothing before it can rebind its name. The text from that
# command word on is then rewritten like a first pipeline. Later offsets go
# first, so the earlier ones still point at their words.
#
# A record holds no newline, so a word that spans lines (a jq filter written
# over several lines) is a dynamic record that no rewrite accepts. Such a
# command is read through a copy in which each newline inside '...' is \034
# instead, and only when the records of the copy are those of the command
# with that one change, so the copy splits words and commands where the
# command does. A rewrite of the copy comes back with its newlines restored.
# Callers read it through $(), so it runs in a subshell already: it forks
# nothing of its own, and the status of a rewrite that died reaches them.
bash_neutralize_jq_field_names() {
  nf_cmd=$1
  # The same names bash_neutralize_jq_field_names_text looks for first.
  case "$nf_cmd" in
    *jq*|*sed*|*gh*' -q'*|*gh*' -t'*|*gh*--template*) ;;
    *) printf '%s' "$nf_cmd"; return 0 ;;
  esac
  case "$nf_cmd" in
    *'
'*) ;;
    *) bash_neutralize_jq_field_names_text "$nf_cmd"; return ;;
  esac
  nf_view=$(single_quote_newline_view "$nf_cmd" && printf x) || { producer_signal_mark "$?"; nf_view=; }
  nf_view=${nf_view%x}
  if [ -z "$nf_view" ] || [ "$nf_view" = "$nf_cmd" ]; then
    bash_neutralize_jq_field_names_text "$nf_cmd"
    return
  fi
  # printf writes a line even for empty records: no line means it died.
  nf_want=$(git_command_records "$nf_cmd" | LC_ALL=C awk '{ print } END { if (!NR) exit 200 }') \
    && nf_got=$(git_command_records "$nf_view" | LC_ALL=C awk '
      # A record of the copy that holds \034 is a quoted word: the command
      # gives it as an expansion record with a blank for each newline.
      index($0, "\034") { r = substr($0, 2); gsub("\034", " ", r); print "4" r; next }
      { print }
      END { if (!NR) exit 200 }') \
    && [ "$nf_got" = "$nf_want" ] || {
      producer_signal_mark "$?"
      bash_neutralize_jq_field_names_text "$nf_cmd"
      return
    }
  nf_out=$(bash_neutralize_jq_field_names_text "$nf_view" && printf x) || producer_signal_mark "$?"
  nf_out=${nf_out%x}
  if [ -z "$nf_out" ] || [ "$nf_out" = "$nf_view" ]; then
    printf '%s' "$nf_cmd"
    return 0
  fi
  NF_OUT=$nf_out LC_ALL=C awk 'BEGIN { s = ENVIRON["NF_OUT"]; gsub("\034", "\n", s); printf "%s", s }' \
    || { producer_signal_mark "$?"; printf '%s' "$nf_cmd"; }
}

# Print $1 with each newline inside single quotes written as \034. It fails,
# printing nothing, on text that already holds \034, a here-document, a
# command substitution, $'...' or quoting that does not close.
single_quote_newline_view() {
  SQV_CMD=$1 LC_ALL=C awk 'BEGIN {
    s = ENVIRON["SQV_CMD"]; n = length(s)
    if (index(s, "\034") || index(s, "<<") || index(s, "$(") || index(s, "`") || index(s, "$\047")) exit 1
    out = ""; q = ""; cm = 0
    for (i = 1; i <= n; i++) {
      c = substr(s, i, 1)
      if (cm) { if (c == "\n") cm = 0; out = out c; continue }
      if (q == "s") { if (c == "\047") q = ""; else if (c == "\n") c = "\034"; out = out c; continue }
      if (c == "\\" && i < n) { out = out c substr(s, ++i, 1); continue }
      if (q == "d") { if (c == "\"") q = ""; out = out c; continue }
      if (c == "\047") q = "s"
      else if (c == "\"") q = "d"
      else if (c == "#" && (i == 1 || index(" \t\n;&|()<>", substr(s, i - 1, 1)))) cm = 1
      out = out c
    }
    if (q != "") exit 1
    printf "%s", out
  }'
}

bash_neutralize_jq_field_names_text() (
  set -f
  nj_cmd=$1
  # sed counts only as a whole name, as in jq_names_tool below: a rewrite
  # needs a `sed` command word, and words such as "passed" hold the letters.
  case "$nj_cmd" in
    *jq*|sed|sed[!A-Za-z0-9_]*|*[!A-Za-z0-9_]sed|*[!A-Za-z0-9_]sed[!A-Za-z0-9_]*) ;;
    *gh*' -q'*|*gh*' -t'*|*gh*--template*) ;;
    *) printf '%s' "$nj_cmd"; exit 0 ;;
  esac
  case "$nj_cmd" in
    *PATH*|*path=*|*path+=*|*'path['*) printf '%s' "$nj_cmd"; exit 0 ;;
  esac
  if bash_command_sources_script "$nj_cmd"; then
    printf '%s' "$nj_cmd"
    exit 0
  fi
  for nj_at in $(search_operand_spans "$nj_cmd" trusted | sort -rn); do
    [ "$nj_at" -gt 1 ] || continue
    nj_head=$(NJ=$nj_cmd LC_ALL=C awk -v at="$nj_at" 'BEGIN { printf "%s", substr(ENVIRON["NJ"], 1, at - 1) }')
    nj_tail=$(NJ=$nj_cmd LC_ALL=C awk -v at="$nj_at" 'BEGIN { printf "%s", substr(ENVIRON["NJ"], at) }')
    nj_cmd=$nj_head$(bash_neutralize_first_pipeline "$nj_tail")
  done
  # Past those, a jq at a command start of any segment, or of a loop or
  # condition body, is rewritten too, while nothing in the whole command can
  # change which jq runs (bash_jq_any_segment_vars). A command sequenced
  # before it could still put a jq on PATH in a way no text shows, but so
  # could an earlier Bash call, and that command could read the file itself:
  # the filter text is no defense there (94S-2135). When that rewrite gives
  # up, the first pipeline alone is rewritten as before. A command with no
  # jq, or with no later segment or body, gives the same text either way.
  # The program of a gh query (--jq, -q, --template, -t) is rewritten the
  # same way, with gh in place of jq (#662).
  case "$nj_cmd" in
    *jq*|*gh*' -q'*|*gh*' -t'*|*gh*--template*) ;;
    *) bash_neutralize_first_pipeline "$nj_cmd" || producer_signal_mark "$?"; exit 0 ;;
  esac
  case "$nj_cmd" in
    *';'*|*'&&'*|*'||'*|*'
'*|*do*|*then*|*else*) nj_vars=$(bash_jq_any_segment_vars "$nj_cmd") || { producer_signal_mark "$?"; nj_vars=-; } ;;
    *) nj_vars=- ;;
  esac
  if [ "$nj_vars" != - ]; then
    nj_all=$(bash_neutralize_first_pipeline "$nj_cmd" all "$nj_vars") || producer_signal_mark "$?"
    if [ "$nj_all" != "$nj_cmd" ]; then
      printf '%s' "$nj_all"
      exit 0
    fi
  fi
  bash_neutralize_first_pipeline "$nj_cmd"
)

# Succeed when a jq in any segment of command $1 runs the jq its PATH lookup
# finds, and print the names of the for-loop variables a jq may read as a
# file operand. It fails on: a relative PATH entry (a cd or a write in the
# command changes what it resolves); a here-document; an alias, hash,
# enable, shopt, setopt, unsetopt or emulate word anywhere; a word that
# names jq in another case (JQ is jq on a case-insensitive file system); a
# ( glued inside a command (zsh alternation); and any unquoted-looking glob
# word whose last name part can match jq, whatever command or redirect
# writes it (a literal jq word stops the rewrite already). A loop variable qualifies when its one
# `for NAME in` list is literal words that start with no dash and hold
# no glob, no glob word can name it (`read -r f?`), and every other word that
# names it sits inside that loop's body and names it only by plain reads
# ($NAME or ${NAME}, quoted, or unquoted while the command never names IFS):
# no assignment, read or second loop can give it another value, and no use
# sits where the loop may not have run.
bash_jq_any_segment_vars() {
  path_entries_absolute || return 1
  # A here-document body is data, yet its records read like commands: a jq
  # line there is no jq, and its do and done lines close no loop.
  case $1 in *'<<'*) return 1 ;; esac
  git_command_records_to "$1" || return 1
  printf '%s\n' "$GCR_OUT" | JQ_RAW=$1 LC_ALL=C awk '
    # printf writes a line even for an empty value: no line means it died.
    END { if (!NR) exit 200 }
    # How often "$n" or "${n}" stands as a whole word in the raw text. A
    # record drops quoting, so it cannot tell "$fn" from "$f"n or "$f""n".
    function standalone(n,   r, t, m, from, p, at, a, b, cnt) {
      r = ENVIRON["JQ_RAW"]; cnt = 0
      for (m = 1; m <= 2; m++) {
        t = m == 1 ? "\"$" n "\"" : "\"${" n "}\""
        from = 1
        while ((p = index(substr(r, from), t)) > 0) {
          at = from + p - 1
          a = at > 1 ? substr(r, at - 1, 1) : " "
          b = substr(r, at + length(t), 1)
          if (index(" \t\n;|&(", a) && (b == "" || index(" \t\n;|&)", b))) cnt++
          from = at + length(t)
        }
      }
      return cnt
    }
    function glob(t) { return t ~ /[*?#^{}~<>]/ || index(t, "[") || index(t, "]") }
    # Whether glob p can match name s: * and # (zsh) match any run, ? one
    # character, a [...] set any one character, and a zsh ^ anything. An
    # unclosed [ is literal, as in the shell. Letters match in either case.
    function gm(p, s,   c, q, j) {
      if (p == "") return s == ""
      c = substr(p, 1, 1)
      if (c == "*" || c == "#") return gm(substr(p, 2), s) || s != "" && gm(p, substr(s, 2))
      if (c == "^") return 1
      if (c == "?") return s != "" && gm(substr(p, 2), substr(s, 2))
      if (c == "[") {
        # A POSIX class, equivalence or collating element: any character.
        if (index(p, "[:") || index(p, "[=") || index(p, "[.")) return 1
        q = substr(p, 2); sub(/^[!^]/, "", q)
        j = index(substr(q, 2), "]")
        if (j) return s != "" && gm(substr(q, j + 2), substr(s, 2))
      }
      return s != "" && tolower(substr(s, 1, 1)) == tolower(c) && gm(substr(p, 2), substr(s, 2))
    }
    function bound(i) { return k[i] == "3" || k[i] == "0" && w[i] ~ /^(;|&&|[|][|]|[|])$/ }
    # v with each plain read of n ($n or ${n}) replaced by \001. A $n glued to
    # a name character, a zsh subscript ([) or modifier (:) is no plain read.
    function plainrefs(v, n,   out, p, c, l) {
      out = ""; l = length(n)
      while ((p = index(v, "$")) > 0) {
        out = out substr(v, 1, p - 1)
        if (substr(v, p + 1, l + 2) == "{" n "}") { out = out "\001"; v = substr(v, p + l + 3); continue }
        c = substr(v, p + l + 1, 1)
        if (substr(v, p + 1, l) == n && (c == "" || !index("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_:[", c))) {
          out = out "\001"; v = substr(v, p + l + 1); continue
        }
        out = out "$"; v = substr(v, p + 1)
      }
      return out v
    }
    { k[NR] = substr($0, 1, 1); w[NR] = substr($0, 2) }
    END {
      ifs = index(ENVIRON["JQ_RAW"], "IFS") > 0
      start = 1; ng = 0
      for (i = 1; i <= NR; i++) {
        v = w[i]
        if (k[i] == "0" && v ~ /^(alias|hash|enable|shopt|setopt|unsetopt|emulate)$/) exit 1
        # A case-insensitive file system makes JQ the file jq.
        if (k[i] == "0" && v !~ /jq/ && tolower(v) ~ /jq/) exit 1
        # A ( glued inside a command is zsh alternation or a glob qualifier
        # (`(j|x)q`), which the matcher below does not read.
        if (k[i] == "3" && v == "(" && !start) exit 1
        # An unquoted word holds no blank, so a word with one was quoted.
        if (k[i] == "0" && v !~ /[ \t\n]/ && v ~ /[*?#^[]/) {
          b = v; sub(/^[0-9]*[<>|&]+/, "", b); sub(/.*[\/=]/, "", b)
          if (gm(b, "jq") || gm(b, "gojq")) exit 1
          gw[++ng] = v
        }
        if (bound(i)) { start = 1; continue }
        if (start) {
          if (k[i] == "0" && v ~ /^(do|then|else|elif|if|while|until|!)$/) {
            if (v == "do") stk[++sp] = i
            continue
          }
          if (v ~ /^[A-Za-z_][A-Za-z0-9_]*=/) continue
          start = 0
          # The done that closes the body a for header opened.
          if (k[i] == "0" && v == "done" && sp > 0 && (o = stk[sp--]) in bodyof) be[bodyof[o]] = i
          if (k[i] == "0" && v == "for") {
            n = w[i + 1]; ok = k[i + 1] == "0" && n ~ /^[A-Za-z_][A-Za-z0-9_]*$/ && k[i + 2] == "0" && w[i + 2] == "in"
            for (j = i + 3; ok && j <= NR && !(k[j] == "0" && w[j] == ";"); j++)
              if (k[j] != "0" || w[j] == "" || w[j] ~ /^-/ || glob(w[j]) || w[j] ~ /[\047"\\$`|&;()]/) ok = 0
            if (j > NR || j == i + 3 || k[j + 1] != "0" || w[j + 1] != "do") ok = 0
            loops[n]++; hdr[i + 1] = 1
            if (ok) { bs[n] = j + 1; bodyof[j + 1] = n }
            if (!ok) badv[n] = 1
          }
        }
      }
      out = ""
      for (n in loops) {
        if (loops[n] != 1 || n in badv) continue
        for (j = 1; j <= ng && !gm(gw[j], n); j++) ;
        if (j <= ng) continue
        uses = 0
        for (i = 1; i <= NR; i++) {
          if (i in hdr) continue
          # Only inside the loop body: before it or after it the name holds
          # whatever the caller or a loop that never ran left there.
          inbody = i > bs[n] && (n in be) && i < be[n]
          if (k[i] == "4" && (w[i] == "$" n || w[i] == "${" n "}") && inbody) { uses++; continue }
          # Any other word in the body that names it only by plain reads
          # ("== $n", $n.meta.json): none of them can assign it. Unquoted, the
          # value of a literal word without glob characters stays one word
          # unless IFS changed.
          if ((k[i] == "4" || k[i] == "1" && !ifs) && inbody \
              && (r = plainrefs(w[i], n)) != w[i] && !match(r, "(^|[^A-Za-z0-9_])" n "([^A-Za-z0-9_]|$)")) continue
          if (match(w[i], "(^|[^A-Za-z0-9_])" n "([^A-Za-z0-9_]|$)")) break
        }
        if (i > NR && uses == standalone(n)) out = out " " n
      }
      print out
    }'
}

# Print $1 with each `{name}` in a word of a gh segment quoted ('{name}'),
# as gh api placeholders are written (repos/{owner}/{repo}). A brace with no
# comma and no `..` stays literal in bash and zsh, but git_command_records
# cannot tell it from a group or a brace expansion and gives it records of
# its own. bash_neutralize_first_pipeline reads the quoted copy only to
# decide what to rewrite; the text it rewrites stays as written. A brace
# counts only right after a literal name character (never `$`, a quote or
# another brace) of a word after a bare gh, and that word starts with no
# dash: should zsh's BRACE_CCL split the brace into several words, each
# starts with that same text, so none becomes an option and no gh program
# moves. Any other brace stays for the records to refuse. A comment,
# here-document, command substitution or $'...' leaves the command as written.
gh_placeholder_view() {
  GPV_CMD=$1 LC_ALL=C awk '
    function endw() { if (inw && nw == 1 && wraw == "gh") gh = 1; inw = 0 }
    BEGIN {
      s = ENVIRON["GPV_CMD"]; n = length(s)
      if (index(s, "<<") || index(s, "$(") || index(s, "`") || index(s, "$\047")) { printf "%s", s; exit }
      safe = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_./:@%+=,-"
      out = ""; q = ""; inw = 0; nw = 0; gh = 0
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (q == "s") { if (c == "\047") q = ""; out = out c; wraw = wraw c; continue }
        if (q == "d") {
          if (c == "\\" && i < n) c = c substr(s, ++i, 1)
          else if (c == "\"") q = ""
          out = out c; wraw = wraw c; continue
        }
        if (c == " " || c == "\t") { endw(); out = out c; continue }
        if (index(";&|()\n", c)) { endw(); nw = 0; gh = 0; out = out c; continue }
        if (!inw) {
          if (c == "#") { printf "%s", s; exit }
          inw = 1; nw++; wraw = ""; wdash = c == "-"
        }
        if (c == "{" && gh && !wdash && index(safe, substr(s, i - 1, 1)) && match(substr(s, i), /^\{[A-Za-z_][A-Za-z0-9_]*\}/)) {
          c = substr(s, i, RLENGTH); i += RLENGTH - 1
          out = out "\047" c "\047"; wraw = wraw c; continue
        }
        if (c == "\047") q = "s"
        else if (c == "\"") q = "d"
        else if (c == "\\" && i < n) c = c substr(s, ++i, 1)
        out = out c; wraw = wraw c
      }
      printf "%s", out
    }'
}

bash_neutralize_first_pipeline() (
  set -f
  jq_orig=$1
  # `all` as $2 reads on past `;`, `&&` and `||` and into loop and condition
  # bodies, and lets a jq read a loop variable named in $3 as a file operand;
  # see bash_jq_any_segment_vars for when the caller may ask that. A sed
  # there is left as written.
  jq_mode=${2-} jq_vars=" ${3-} " jq_crossed=0 jq_tool=
  # gh programs found so far (jq_ghq, by record index, `=` when glued to
  # the option), those of the current gh segment (jq_ghseg), and whether
  # any word could put a gh on disk or run one another way (jq_ghbad).
  jq_pre= jq_ghq= jq_ghseg= jq_ghbad=0 jq_broke=0 jq_cmdname= jq_err2=0 jq_loopend=0
  # Programs of a gh that feeds a pipe wait in jq_ghpend until every command
  # the pipe feeds is shown to only print what it reads (jq_sink).
  jq_ghpend= jq_sink= jq_sinkwant=0 jq_sinkcmd= jq_closer=0
  jq_cmd=$jq_orig
  # Records come from the copy with gh placeholders quoted, and so does every
  # rewrite check (jq_phv), so a placeholder gives no `3{` record.
  jq_phv=0 jq_view=$jq_orig
  case "$jq_orig" in
    *gh*'{'*)
      if jq_view=$(gh_placeholder_view "$jq_orig" && printf x); then
        jq_view=${jq_view%x}
      else
        producer_signal_mark "$?"
        jq_view=$jq_orig
      fi
      [ "$jq_view" = "$jq_orig" ] || jq_phv=1
      ;;
  esac
  git_command_records_to "$jq_view"
  jq_records=$GCR_OUT
  jq_sed=0
  case "
$jq_records
" in *'
0sed
'*) jq_sed=1 ;; esac

  # A word that names a rewritten tool anywhere but at its own command start
  # may run or redefine it, so it keeps the command unchanged. sed counts only
  # as a whole name (`sed=`, `[sed]`, `/sed`), since English words such as
  # "passed" hold it.
  jq_names_tool() {
    case "$1" in *jq*) return 0 ;; esac
    [ "$jq_sed" = 1 ] || return 1
    case "$1" in
      sed|sed[!A-Za-z0-9_]*|*[!A-Za-z0-9_]sed|*[!A-Za-z0-9_]sed[!A-Za-z0-9_]*) return 0 ;;
    esac
    return 1
  }
  # A word that can name a file gh: its last name part (past a / or =, and
  # past a glued redirect operator) is gh in any case, or a glob that can
  # match it. A command before the gh could write that file, so then no gh
  # program is rewritten. A word with a blank was quoted and matches nothing.
  jq_names_gh() {
    jq_gb=${1##*[/=]}
    while :; do
      case "$jq_gb" in [0-9]?*|'<'?*|'>'?*|'|'?*|'&'?*) jq_gb=${jq_gb#?} ;; *) break ;; esac
    done
    case "$jq_gb" in
      [gG][hH]) return 0 ;;
      ''|*[[:space:]]*) return 1 ;;
      *[#^]*) return 0 ;;
      *[\*?[]*) ;;
      *) return 1 ;;
    esac
    for jq_gn in gh GH Gh gH; do
      case "$jq_gn" in $jq_gb) return 0 ;; esac
    done
    return 1
  }
  # An echo argument in the body of a while loop a gh pipe feeds: only plain
  # $name or ${name} references: an expansion flag, a modifier or a nested
  # expansion can run the value. A redirection there drops the program anyway.
  jq_body_echo_ok() {
    jq_loop_echo_ok && return 0
    [ "$jq_sink:$jq_state:$jq_cmdname" = 2:other:echo ] || return 1
    JQ_DV=${jq_rec#?} LC_ALL=C awk 'BEGIN {
      v = ENVIRON["JQ_DV"]; gsub(/\$\{[A-Za-z_][A-Za-z0-9_]*\}/, "", v)
      gsub(/\$[A-Za-z_][A-Za-z0-9_]*/, "", v)
      exit index(v, "$") || index(v, "`") || substr(v, 1, 1) == "~"
    }'
  }
  # An echo argument in `all` mode whose only expansions are plain reads of
  # loop variables bash_jq_any_segment_vars let a jq read ($3): their values
  # are literal list words. Never a redirection or its target, which could
  # write a file a later command runs.
  jq_loop_echo_ok() {
    [ "$jq_mode:$jq_state:$jq_cmdname" = all:other:echo ] || return 1
    case "$jq_before$jq_rec" in *'<'*|*'>'*) return 1 ;; esac
    JQ_W=${jq_rec#?} JQ_V=$jq_vars LC_ALL=C awk 'BEGIN {
      w = ENVIRON["JQ_W"]; nv = split(ENVIRON["JQ_V"], v, " ")
      if (index(w, "`") || substr(w, 1, 1) == "~") exit 1
      while ((p = index(w, "$")) > 0) {
        r = substr(w, p + 1)
        for (i = 1; i <= nv; i++) {
          n = v[i]; l = length(n); c = substr(r, l + 1, 1)
          if (substr(r, 1, l + 2) == "{" n "}") { w = substr(r, l + 3); break }
          if (substr(r, 1, l) == n && (c == "" || !index("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_:[", c))) { w = substr(r, l + 1); break }
        }
        if (i > nv) exit 1
      }
    }'
  }
  # A jq file operand that is one loop variable bash_jq_any_segment_vars let
  # a jq read ($3), with literal text around it that adds no option dash, glob,
  # blank or modifier: it names a file whose name the loop list spells out.
  # A $f glued to a name character would read another variable ($fx).
  jq_var_operand() {
    JQ_W=${jq_rec#?} JQ_V=$jq_vars LC_ALL=C awk 'BEGIN {
      w = ENVIRON["JQ_W"]; nv = split(ENVIRON["JQ_V"], v, " ")
      p = index(w, "$")
      if (!p || index(substr(w, p + 1), "$")) exit 1
      if (substr(w, 1, p - 1) !~ /^([A-Za-z0-9_.\/][A-Za-z0-9_.\/-]*)?$/) exit 1
      r = substr(w, p + 1)
      for (i = 1; i <= nv; i++) {
        n = v[i]; l = length(n)
        if (substr(r, 1, l + 2) == "{" n "}" && substr(r, l + 3) ~ /^[A-Za-z0-9_.\/-]*$/) exit 0
        if (substr(r, 1, l) == n && substr(r, l + 1) ~ /^([.\/-][A-Za-z0-9_.\/-]*)?$/) exit 0
      }
      exit 1
    }'
  }
  jq_out_file() {
    [ "$jq_state" != ghopt ] || jq_seg_bad=1
    [ -z "$jq_sink" ] || jq_ghpend=
  }
  jq_try_rewrite() {
    case "$jq_tool" in
      sed) jq_new=$(sed_script_without_regex "$jq_filter") || return 0 ;;
      *) jq_new=$(jq_filter_without_field_names "$jq_filter") ;;
    esac
    [ "$jq_new" = "$jq_filter" ] && return 0
    jq_expected=$(printf '%s\n' "$jq_records" | JQ_NEW=$jq_pre$jq_new awk -v k="$jq_filter_at" '
      NR == k { print "0" ENVIRON["JQ_NEW"]; next } { print }')
    for jq_form in single double bare; do
      case "$jq_form:$jq_filter" in
        single:*\'*) continue ;;
        single:*) jq_old="$jq_pre'$jq_filter'" jq_repl="$jq_pre'$jq_new'" ;;
        double:*\"*|double:*\\*|double:*'$'*|double:*'`'*) continue ;;
        double:*) jq_old="$jq_pre\"$jq_filter\"" jq_repl="$jq_pre\"$jq_new\"" ;;
        # Unquoted, only a plain field chain is sure to stay one literal
        # word: zsh extended glob also expands `#` and `^`.
        bare:*[!A-Za-z0-9_.]*) continue ;;
        bare:*) jq_old=$jq_pre$jq_filter jq_repl=$jq_pre$jq_new ;;
      esac
      jq_candidate=$(JQ_CMD=$jq_cmd JQ_OLD=$jq_old JQ_REPL=$jq_repl LC_ALL=C awk 'BEGIN {
        s = ENVIRON["JQ_CMD"]; p = index(s, ENVIRON["JQ_OLD"])
        if (p == 0) exit 1
        printf "%s", substr(s, 1, p - 1) ENVIRON["JQ_REPL"] substr(s, p + length(ENVIRON["JQ_OLD"]))
      }') || continue
      jq_check=$jq_candidate
      if [ "$jq_phv" = 1 ]; then
        jq_check=$(gh_placeholder_view "$jq_candidate" && printf x) || { producer_signal_mark "$?"; continue; }
        jq_check=${jq_check%x}
      fi
      if [ "$(git_command_records "$jq_check")" = "$jq_expected" ]; then
        jq_cmd=$jq_candidate
        jq_records=$jq_expected
        return 0
      fi
    done
  }
  jq_end_segment() {
    [ "$jq_state:$jq_seg_bad" = after:0 ] && jq_try_rewrite
    if [ "$jq_sink" = 1 ]; then
      [ "${1-}" = '|' ] || { jq_ghq=$jq_ghq$jq_ghpend; jq_ghpend=; }
      jq_sink=
    fi
    if [ "$jq_state:$jq_seg_bad" = ghopt:0 ]; then
      if [ "${1-}" = '|' ]; then jq_ghpend=$jq_ghpend$jq_ghseg; else jq_ghq=$jq_ghq$jq_ghseg; fi
    fi
    [ "${1-}:$jq_sink" != '|:' ] || [ -z "$jq_ghpend" ] || jq_sinkwant=1
    jq_state=start jq_cmdw= jq_ghseg=
  }
  jq_bail() {
    printf '%s' "$jq_orig"
    exit 0
  }

  IFS='
'
  # shellcheck disable=SC2086
  set -- $jq_records
  jq_i=0 jq_state=start jq_need=0 jq_seg_bad=0 jq_prev= jq_cmdw=
  for jq_rec in "$@"; do
    jq_i=$((jq_i + 1))
    case "$jq_prev:$jq_rec" in "3(:3)") jq_bail ;; esac
    jq_before=$jq_prev
    jq_prev=$jq_rec
    # Output of a loop, condition, group or substitution can go on past its
    # closer; only an end of the list or another closer may follow one. A
    # process substitution feeds a command with what runs inside it, and
    # exec can send all later output to a file.
    if [ "$jq_err2" = 1 ]; then
      jq_err2=0
      [ "$jq_rec" = "3&" ] || jq_out_file
    fi
    # zsh runs that loop in this shell, so the names it read stay set (and
    # exported, when the shell exports what it sets): nothing may follow it.
    if [ "$jq_loopend" = 1 ]; then
      case "$jq_rec" in 0done) ;; *) jq_loopend=2 ;; esac
    elif [ "$jq_loopend" = 2 ]; then
      jq_ghbad=1
    fi
    # A group or subshell in the pipe a gh feeds is not read as a filter.
    case "$jq_rec" in
      3*) if [ "$jq_sinkwant" = 1 ] || [ -n "$jq_sink" ]; then jq_ghpend= jq_sinkwant=0 jq_sink=; fi ;;
    esac
    if [ "$jq_closer" = 1 ]; then
      jq_closer=0
      case "$jq_rec" in "0;"|"0&&"|"0||"|"3)"|0done|0fi|0esac) ;; *) jq_ghbad=1 ;; esac
    fi
    case "$jq_rec" in
      "3)"|0done|0fi|0esac) jq_closer=1 ;;
      0exec) jq_ghbad=1 ;;
      "3(") case "$jq_before" in 0*'<'|0*'>'|0*=) jq_ghbad=1 ;; esac ;;
    esac
    case "$jq_rec" in
      0eval|0trap|0function) jq_bail ;;
      # The `&` of `2>&1` keeps jq's arguments going, so a later -f is still
      # seen. Any other `&` among them (`&>out`, a background job) may hide
      # more arguments and keeps the command unchanged. In an earlier command
      # of the pipeline, that `&` and the one of `|&` join no new command.
      3'&')
        case "$jq_state:$jq_before" in
          after:*'>'|after:*'<'|ghopt:*'>'|ghopt:*'<'|other:*'>'|other:*'<'|start:0'|') continue ;;
          opt:*|operand:*|after:*|ghopt:*) jq_seg_bad=1 ;;
        esac
        jq_end_segment
        jq_broke=1
        break
        ;;
      # A record cannot tell a `{ ...; }` group from brace expansion, which
      # can make a command name (`{eval,}`) or turn the filter into a file
      # operand (`.key{,}`).
      3'{'|3'}') jq_bail ;;
      # Inside jq's arguments a `(` is a glob qualifier or a syntax error; a
      # subshell can only open at a command start.
      3'(')
        case "$jq_state" in opt|operand|after) jq_seg_bad=1 ;; esac
        jq_end_segment
        continue
        ;;
      0';'|0'&&'|0'||')
        jq_end_segment
        [ "$jq_mode" = all ] || break
        jq_crossed=1
        continue
        ;;
      0'|') jq_end_segment '|'; continue ;;
      3*) jq_end_segment; continue ;;
      0*) ;;
      4*|1*)
        case "$jq_mode:$jq_state:$jq_tool:$jq_rec" in
          all:after:jq:*'$'*|all:after:gojq:*'$'*) ! jq_var_operand || continue ;;
        esac
        case "$jq_rec" in
          4*) [ "$jq_state" = opt ] && [ "$jq_need" -gt 0 ] || jq_body_echo_ok || jq_bail ;;
          *) jq_body_echo_ok || jq_bail ;;
        esac
        ;;
      *) jq_bail ;;
    esac
    jq_word=${jq_rec#?}
    # bash_command_sources_script sees `.` only at a plain command start, not
    # after `then` or `do` or with a glued redirect (`.</dev/null x.sh`);
    # outside jq's own arguments refuse it anywhere.
    case "$jq_state:${jq_word%%[<>]*}" in
      start:.|start:source|other:.|other:source|*:eval|*:trap|*:function) jq_bail ;;
    esac
    if [ "$jq_state" = start ]; then
      # What a gh program prints can reach the commands its pipe feeds, as
      # in sink_ok: each must be a plain text filter, or, in `all` mode, a
      # while loop that only reads and prints lines.
      if [ "$jq_sinkwant" = 1 ]; then
        jq_sinkwant=0
        case "$jq_rec" in
          0wc|0head|0tail|0sort|0tr|0cut|0nl|0grep|0egrep|0fgrep|0column|0cat|0jq)
            jq_sink=1 jq_sinkcmd=$jq_word ;;
          0while) if [ "$jq_mode" = all ]; then jq_sink=2; else jq_ghpend=; fi ;;
          *) jq_ghpend= ;;
        esac
      elif [ "$jq_sink" = 2 ]; then
        case "$jq_rec" in
          0read|0echo|0printf|0do) ;;
          # The loop ends a filter segment: a pipe after it is read again.
          0done) jq_sink=1 jq_sinkcmd=done jq_loopend=1 ;;
          *) jq_ghpend= jq_sink= ;;
        esac
      fi
      # A glob can expand to a command name such as eval (`ev?l`); zsh
      # extended glob adds `#` and `^`.
      case "$jq_word" in *[\*?[#^]*) jq_bail ;; esac
      if [ "$jq_mode" = all ] && [ -z "$jq_cmdw" ]; then
        case "$jq_rec" in
          0do|0then|0else|0elif|0if|0while|0until|'0!') jq_crossed=1; continue ;;
        esac
        # A command name the shell expands (`~` to HOME, `@(al)ias` by extended
        # glob) can be a dot command or alias that rebinds jq.
        case "$jq_word" in '~'*|*[!A-Za-z0-9_./+:=,-]*) jq_bail ;; esac
      fi
      # `command jq` skips shell functions and aliases, and a system path
      # skips the PATH lookup; either still runs jq itself. Only a bare
      # `command` directly before the tool name qualifies (`command -v jq`
      # prints a path), and only the system directories below, not a jq the
      # session could have written itself.
      case "$jq_cmdw:$jq_rec" in
        :0command) jq_cmdw=1; continue ;;
        *:0jq|*:0gojq|*:0sed|:0/usr/bin/jq|:0/bin/jq|:0/usr/local/bin/jq|:0/opt/homebrew/bin/jq|\
        :0/usr/bin/gojq|:0/usr/local/bin/gojq|:0/opt/homebrew/bin/gojq|\
        :0/usr/bin/sed|:0/bin/sed|:0/usr/local/bin/sed|:0/opt/homebrew/bin/sed)
          jq_tool=${jq_word##*/} jq_state=opt jq_need=0 jq_seg_bad=0 jq_e=0 ;;
        *:0gh) jq_state=ghopt jq_seg_bad=0 jq_ghnext=0 jq_ghn=0 jq_ghsub= jq_ghprev= jq_ghdd=0 jq_ghseg= jq_ghnp=0 ;;
        *) jq_state=other jq_cmdname=$jq_word ;;
      esac
      # Only a bare gh at a command start runs the gh a PATH lookup finds:
      # `command gh`, a path to gh or gh behind a launcher keeps every gh
      # program as written.
      case "$jq_state:$jq_cmdw" in ghopt:) ;; *) ! jq_names_gh "$jq_word" || jq_ghbad=1 ;; esac
      jq_cmdw=
      if [ "$jq_state:$jq_tool:$jq_crossed" = opt:sed:1 ]; then jq_state=other; continue; fi
      if [ "$jq_state" != opt ] && jq_names_tool "$jq_word"; then jq_bail; fi
      continue
    fi
    # --jq is an option of gh, not a command, so it does not stop the rewrite
    # of a jq later in this pipeline, where --jq is that option for sure: the
    # subcommand is a built-in one that takes --jq (an alias or extension may
    # run its arguments as shell, and gh rejects one named after a built-in),
    # no `--` came before it, and the word before it is no option that may
    # take --jq as its value. The gh filter itself is left as written and
    # stays in the scan, which keeps a gh command at its old cost. Anywhere
    # else --jq stops the rewrite, as before.
    case "$jq_state" in
      ghopt)
        if [ "$jq_ghnext" = 1 ]; then
          jq_ghnext=0
          # A redirection is no filter word: it goes on to the checks below.
          # A literal program word is rewritten once the segment ends well.
          case "$jq_word" in
            *'<'*|*'>'*) ;;
            *)
              case "$jq_rec" in 0*) jq_ghseg="$jq_ghseg $jq_i" ;; esac
              continue
              ;;
          esac
        fi
        jq_ghn=$((jq_ghn + 1))
        case "$jq_ghn" in
          1) jq_ghsub=$jq_word ;;
          2) [ "$jq_ghsub" = api ] || jq_ghsub="$jq_ghsub $jq_word" ;;
        esac
        [ "$jq_word" != -- ] || jq_ghdd=1
        # The same holds for -q, --template and -t (and the --jq= and
        # --template= forms), whose value is a program gh runs itself: a jq
        # filter or a Go template, which opens no file it names (#662).
        # Where one of those is not that option for sure, it is a plain word,
        # but --jq still stops the rewrite.
        case "$jq_rec" in
          0--jq|0-q|0--template|0-t|0--jq=?*|0--template=?*) jq_ghok=1 ;;
          *) jq_ghok= ;;
        esac
        if [ -n "$jq_ghok" ]; then
          # With two programs, gh runs only one: rewrite neither.
          jq_ghnp=$((jq_ghnp + 1))
          [ "$jq_ghnp" = 1 ] || jq_seg_bad=1
          [ "$jq_ghdd" = 0 ] || jq_ghok=0
          case "$jq_ghsub" in
            api|'run view'|'run list'|'pr view'|'pr list'|'pr checks'|'pr status'|\
            'issue view'|'issue list'|'issue status'|'release view'|'release list'|\
            'repo view'|'repo list') ;;
            'cache list') gh_cache_builtin "$jq_orig" || jq_ghok=0 ;;
            *) jq_ghok=0 ;;
          esac
          case "$jq_ghprev" in
            --paginate|--slurp|--include|-i|--silent|--verbose) ;;
            -*) jq_ghok=0 ;;
          esac
          case "$jq_ghok:$jq_word" in
            0:--jq|0:--jq=*) jq_bail ;;
            1:*=*)
              case "$jq_word" in *'<'*|*'>'*) ;; *) jq_ghseg="$jq_ghseg $jq_i=" ;; esac
              continue
              ;;
            1:*) jq_ghnext=1; continue ;;
          esac
        fi
        jq_ghprev=$jq_word
        ;;
    esac
    if jq_names_tool "$jq_word"; then jq_bail; fi
    ! jq_names_gh "$jq_word" || jq_ghbad=1
    # Output sent to a file can reach a later command that opens the names
    # in it, so a gh program written there is kept. A jq program prints to
    # standard error too (debug, halt_error), so only 2>&1 is no file.
    case "$jq_word" in
      2'>') jq_err2=1 ;;
      *'>'*) jq_out_file ;;
    esac
    # A long option or sort -o can make a filter open a list of files it
    # reads (--files0-from) or write one.
    if [ "$jq_sink" = 1 ]; then
      case "$jq_sinkcmd:$jq_word" in *:--*|sort:-*o*) jq_ghpend= ;; esac
    fi
    # Records drop quoting, so any glob character in an option value or a
    # later operand may expand into several words, or into an -f option
    # (zsh extended glob: `^x` is every file but x; zsh numeric range: `<0-9>`;
    # a leading tilde becomes HOME, whatever it holds).
    case "$jq_state:$jq_need:$jq_word" in
      opt:[12]:*[\*?[#^]*|operand:[12]:*[\*?[#^]*|after:*[\*?[#^]*) jq_seg_bad=1 ;;
      opt:[12]:*'<'*'>'*|operand:[12]:*'<'*'>'*|after:*'<'*'>'*) jq_seg_bad=1 ;;
      opt:[12]:'~'*|operand:[12]:'~'*|after:*:'~'*) jq_seg_bad=1 ;;
      ghopt:*:*[\*?[#^]*|ghopt:*:*'<'*'>'*|ghopt:*:'~'*) jq_seg_bad=1 ;;
    esac
    case "$jq_state" in
      opt|operand)
        if [ "$jq_need" -gt 0 ]; then
          jq_need=$((jq_need - 1))
          continue
        fi
        if [ "$jq_tool:$jq_e" = sed:1 ]; then
          jq_filter=$jq_word jq_filter_at=$jq_i jq_state=after
          continue
        fi
        if [ "$jq_tool" = sed ]; then
          case "$jq_state:$jq_word" in
            opt:--) jq_state=operand ;;
            opt:--quiet|opt:--silent|opt:--regexp-extended|opt:--separate|\
            opt:--unbuffered|opt:--null-data|opt:--posix) ;;
            opt:--expression) jq_e=1 ;;
            opt:-?*)
              jq_flags=${jq_word#-}
              case "$jq_flags" in *e) jq_flags=${jq_flags%e} jq_e=1 ;; esac
              case "$jq_flags" in *[!nErsuz]*) jq_seg_bad=1 jq_state=other ;; esac
              ;;
            *:'<'*|*:'>'*|*:[0-9]*'<'*|*:[0-9]*'>'*) jq_seg_bad=1 jq_state=other ;;
            *) jq_filter=$jq_word jq_filter_at=$jq_i jq_state=after ;;
          esac
          continue
        fi
        # gojq takes jq's options and these two flags.
        case "$jq_tool:$jq_state:$jq_word" in gojq:opt:--yaml-input|gojq:opt:--yaml-output) continue ;; esac
        case "$jq_state:$jq_word" in
          opt:--) jq_state=operand ;;
          opt:--null-input|opt:--raw-input|opt:--slurp|opt:--compact-output|\
          opt:--raw-output|opt:--raw-output0|opt:--join-output|opt:--ascii-output|\
          opt:--sort-keys|opt:--color-output|opt:--monochrome-output|opt:--tab|\
          opt:--unbuffered|opt:--stream|opt:--stream-errors|opt:--seq|\
          opt:--exit-status|opt:--args|opt:--jsonargs) ;;
          opt:--indent|opt:-L) jq_need=1 ;;
          opt:--arg|opt:--argjson|opt:--slurpfile|opt:--rawfile) jq_need=2 ;;
          opt:-L?*) ;;
          opt:-?*)
            case "${jq_word#-}" in *[!nRscrjaSCMe]*) jq_seg_bad=1 jq_state=other ;; esac
            ;;
          *:'<'*|*:'>'*|*:[0-9]*'<'*|*:[0-9]*'>'*) jq_seg_bad=1 jq_state=other ;;
          *) jq_filter=$jq_word jq_filter_at=$jq_i jq_state=after ;;
        esac
        ;;
      # GNU sed reorders its arguments, so an -e or -f after the script word
      # makes that word a file operand.
      after)
        if [ "$jq_tool" = sed ]; then
          case "$jq_word" in
            --quiet|--silent|--regexp-extended|--separate|--unbuffered|\
            --null-data|--posix|--) ;;
            -?*) case "${jq_word#-}" in *[!nErsuz]*) jq_seg_bad=1 ;; esac ;;
          esac
          continue
        fi
        case "$jq_tool:$jq_word" in gojq:--yaml-input|gojq:--yaml-output) continue ;; esac
        case "$jq_word" in
          --null-input|--raw-input|--slurp|--compact-output|--raw-output|\
          --raw-output0|--join-output|--ascii-output|--sort-keys|--color-output|\
          --monochrome-output|--tab|--unbuffered|--stream|--stream-errors|--seq|\
          --exit-status|--args|--jsonargs|--) ;;
          -?*)
            case "${jq_word#-}" in *[!nRscrjaSCMe]*) jq_seg_bad=1 ;; esac
            ;;
        esac
        ;;
    esac
  done
  jq_end_segment
  # The gh programs go last: a word after one can still put a gh on disk
  # (a loop runs it before the gh again), and a background job in `all`
  # mode leaves words after it unread.
  if [ -n "$jq_ghq" ] && [ "$jq_ghbad" = 0 ] && [ "$jq_mode:$jq_broke" != all:1 ]; then
    IFS=' '
    for jq_g in $jq_ghq; do
      jq_filter_at=${jq_g%=}
      # printf writes a line even for empty records: no line means it died.
      jq_filter=$(printf '%s\n' "$jq_records" | LC_ALL=C awk -v n="$jq_filter_at" 'NR == n; END { if (!NR) exit 200 }') \
        || producer_signal_mark "$?"
      jq_filter=${jq_filter#0} jq_pre=
      case "$jq_g" in *=) jq_pre=${jq_filter%%=*}= jq_filter=${jq_filter#*=} ;; esac
      jq_tool=gh
      jq_try_rewrite
    done
  fi
  printf '%s' "$jq_cmd"
)

# A jq filter that reads one variable (`env.NAME`) looks like an env file
# name. bash_neutralize_jq_field_names drops it only from a jq it can read in
# full, and gives up on a command substitution, a function body, a filter
# that spans lines inside double quotes, or a sourced script. This pass
# rewrites only that member
# (`env.NAME` becomes `env`, see jq_filter_without_field_names) and only in the
# filter word of a jq that it finds by jq's own argument grammar:
# - the jq is a bare `jq`, `command jq` or a jq under a system directory, at a
#   command start, behind nothing but assignments, none to a name with PATH;
# - every word before the filter is a known option or its value, and none
#   anywhere is -f, --from-file or an unknown option; an unquoted expansion
#   or glob, or an expansion that is no option value, keeps the jq as written;
# - the filter is one quoted span: '...', or "..." with no $, ` or \.
# The whole command stays as written on a backquote, $'...', a here-document,
# a case (its patterns close parentheses), eval, alias, trap or function, a
# word naming jq outside a jq's own arguments (`jq()`, `ln -s x jq`), or
# quoting that does not close. Behind that, no file whose name starts with
# env. (in any case) may exist where the command resolves relative names: the
# event working directory and the one static cd target of a command that
# changes directory. A sourced script can change directory, and redefine jq,
# where no text shows it: then only the event working directory is checked.
# Such a script could read the file itself, which this text check cannot see
# either (94S-2135).
bash_neutralize_jq_env_members() (
  set -f
  je_cmd=$1
  case "$je_cmd" in
    *jq*) ;;
    *) printf '%s' "$je_cmd"; exit 0 ;;
  esac
  case "$je_cmd" in
    *env.[A-Za-z_]*) ;;
    *) printf '%s' "$je_cmd"; exit 0 ;;
  esac
  case "$je_cmd" in
    *'<<'*|*'`'*|*"\$'"*) printf '%s' "$je_cmd"; exit 0 ;;
  esac
  je_spans=$(JE_CMD=$je_cmd LC_ALL=C awk '
    function reset() { cs[d] = "start"; need[d] = 0; rskip[d] = 0; cmdw[d] = 0; argn[d] = 0 }
    function startw() {
      if (inw[d]) return
      inw[d] = 1; wv[d] = ""; lit[d] = 1; spl[d] = 0; red[d] = 0; np[d] = 0; pt[d] = ""
      dqx[d] = 0; asg[d] = 0
    }
    function part() { if (pt[d] != "u") { np[d]++; pt[d] = "u" } }
    function push() { d++; inw[d] = 0; q[d] = ""; pd[d] = 0; reset() }
    function optok(w) {
      if (w ~ /^--(null-input|raw-input|slurp|compact-output|raw-output|raw-output0|join-output|ascii-output|sort-keys|color-output|monochrome-output|tab|unbuffered|stream|stream-errors|seq|exit-status|args|jsonargs)?$/) return 1
      if (w == "--indent" || w == "-L") { need[d] = 1; return 1 }
      if (w ~ /^--(arg|argjson|slurpfile|rawfile)$/) { need[d] = 2; return 1 }
      return w ~ /^-L./ || w ~ /^-[nRscrjaSCMe]+$/
    }
    function endw(   w, plain) {
      if (!inw[d]) return
      inw[d] = 0
      w = wv[d]
      plain = np[d] == 1 && pt[d] == "u" && lit[d] && !spl[d]
      if (cs[d] == "start") {
        if (plain && w ~ /^([{}!]|then|do|else|elif|if|while|until|time)$/) return
        if (plain && w ~ /^(eval|alias|trap|function|case)$/) exit 1
        if (asg[d]) {
          if (toupper(substr(w, 1, index(w, "=") - 1)) ~ /PATH/) cs[d] = "other"
          return
        }
        if (w == "." || w == "source") src = 1
        # A command name that is an expansion may be cd too.
        if (w ~ /^(cd|pushd|popd)$/ || !lit[d] || spl[d]) chd = 1
        if (plain && w == "command" && !cmdw[d]) { cmdw[d] = 1; return }
        if (plain && w ~ /^(\/usr\/bin\/|\/bin\/|\/usr\/local\/bin\/|\/opt\/homebrew\/bin\/)?jq$/) { cs[d] = "opt"; return }
        if (w ~ /jq/) exit 1
        cs[d] = "other"
        return
      }
      if (cs[d] == "other") { if (w ~ /jq/) exit 1; return }
      if (cs[d] == "bad") return
      argn[d]++
      if (rskip[d]) { rskip[d] = 0; return }
      if (red[d]) { if (w ~ /[<>&|]$/) rskip[d] = 1; return }
      if (spl[d]) { cs[d] = "bad"; return }
      if (need[d] > 0) { need[d]--; return }
      if (!lit[d]) { cs[d] = "bad"; return }
      if (cs[d] == "opt" && w ~ /^-./) {
        if (w == "--") cs[d] = "operand"
        else if (!optok(w)) cs[d] = "bad"
        return
      }
      if (cs[d] == "opt" || cs[d] == "operand") {
        if (np[d] == 1 && pt[d] != "u" && !dqx[d]) { fs[d] = qs[d]; fe[d] = qe[d]; cs[d] = "after" }
        else cs[d] = "bad"
        return
      }
      if (w ~ /^-./ && !optok(w)) cs[d] = "bad"
    }
    function endc() {
      endw()
      if (cs[d] == "after") print "S " fs[d] " " fe[d]
      reset()
    }
    # Skip the ${...} that starts at i; its text may hold no quote or nesting.
    function brace(   k, b) {
      k = index(substr(s, i + 2), "}")
      if (!k) exit 1
      b = substr(s, i + 2, k - 1)
      if (b ~ /["\047`$\\{(]/) exit 1
      i += k + 1
    }
    BEGIN {
      s = ENVIRON["JE_CMD"]; n = length(s); d = 0; src = 0; chd = 0
      inw[0] = 0; q[0] = ""; pd[0] = 0; reset()
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1); nx = substr(s, i + 1, 1)
        if (q[d] == "s") {
          if (c == "\047") { q[d] = ""; qe[d] = i - 1 } else wv[d] = wv[d] c
          continue
        }
        if (q[d] == "d") {
          if (c == "\"") { q[d] = ""; qe[d] = i - 1; continue }
          if (c == "\\") { dqx[d] = 1; wv[d] = wv[d] nx; i++; continue }
          if (c == "$") {
            dqx[d] = 1; lit[d] = 0
            if (nx == "(") { i++; push() }
            else if (nx == "{") brace()
            continue
          }
          wv[d] = wv[d] c
          continue
        }
        if (c == " " || c == "\t") { endw(); continue }
        if (c == "\n" || c == ";") { endc(); continue }
        if (c == "#" && !inw[d]) {
          while (i < n && substr(s, i + 1, 1) != "\n") i++
          continue
        }
        if (c == "|" || c == "&") {
          if (inw[d] && red[d] && wv[d] ~ (c == "|" ? ">$" : "[<>]$")) { wv[d] = wv[d] c; continue }
          if (c == "&" && nx == ">") { startw(); part(); red[d] = 1; wv[d] = wv[d] c; continue }
          endc()
          continue
        }
        if (c == "(") {
          endw()
          if (cs[d] == "opt" && !argn[d]) exit 1
          endc(); pd[d]++
          continue
        }
        if (c == ")") {
          endc()
          if (pd[d] > 0) pd[d]--
          else if (d > 0) d--
          else exit 1
          continue
        }
        if (c == "\047" || c == "\"") {
          startw(); np[d]++; pt[d] = c; qs[d] = i + 1; q[d] = c == "\047" ? "s" : "d"
          continue
        }
        startw(); part()
        if (c == "\\") { wv[d] = wv[d] nx; i++; continue }
        if (c == "$") {
          lit[d] = 0; spl[d] = 1
          if (nx == "(") { i++; push() }
          else if (nx == "{") brace()
          continue
        }
        if (c == "=" && np[d] == 1 && wv[d] ~ /^[A-Za-z_][A-Za-z0-9_]*$/) asg[d] = 1
        if (c ~ /[*?[]/) spl[d] = 1
        if ((c == "{" || c == "}") && !(wv[d] == "" && index(" \t\n;&|)", nx))) spl[d] = 1
        if ((c == "~" || c == "=") && wv[d] == "") lit[d] = 0
        if (c == "<" || c == ">") red[d] = 1
        wv[d] = wv[d] c
      }
      if (q[d] != "" || d > 0) exit 1
      endc()
      print "F " src " " chd
    }') || {
    je_status=$?
    [ "$je_status" -le 1 ] || producer_signal_mark "$je_status"
    printf '%s' "$je_cmd"
    exit 0
  }
  je_src= je_chd= je_list=
  while IFS=' ' read -r je_kind je_a je_b; do
    case "$je_kind" in
      F) je_src=$je_a je_chd=$je_b ;;
      S) je_list="$je_list$je_a $je_b
" ;;
    esac
  done <<EOF
$je_spans
EOF
  # printf writes the F line even with no span: no F line means awk died.
  [ -n "$je_src" ] || { printf '%s' "$je_cmd"; exit 0; }
  [ -n "$je_list" ] || { printf '%s' "$je_cmd"; exit 0; }
  je_dirs=.
  if [ "$je_src:$je_chd" = 0:1 ]; then
    je_target=$(bash_command_rebase_target "$je_cmd") || { printf '%s' "$je_cmd"; exit 0; }
    case "$je_target" in *[[:space:]]*) printf '%s' "$je_cmd"; exit 0 ;; esac
    je_dirs=". $je_target"
  fi
  for je_dir in $je_dirs; do
    je_found=$(
      CDPATH= cd -- "$je_dir" 2>/dev/null || { echo 1; exit 0; }
      set +f
      for je_path in [eE][nN][vV].*; do
        if [ -e "$je_path" ] || [ -L "$je_path" ]; then echo 1; break; fi
      done
    )
    [ -z "$je_found" ] || { printf '%s' "$je_cmd"; exit 0; }
  done
  # Later spans first, so the earlier ones still point at their text.
  je_out=$je_cmd
  for je_span in $(printf '%s' "$je_list" | sort -rn | tr ' ' :); do
    je_a=${je_span%:*} je_b=${je_span#*:}
    je_old=$(JE=$je_out LC_ALL=C awk -v a="$je_a" -v b="$je_b" 'BEGIN { printf "%s", substr(ENVIRON["JE"], a, b - a + 1) }' && printf x)
    je_old=${je_old%x}
    je_new=$(jq_filter_without_field_names "$je_old" env && printf x)
    je_new=${je_new%x}
    [ "$je_new" != "$je_old" ] || continue
    je_out=$(JE=$je_out JN=$je_new LC_ALL=C awk -v a="$je_a" -v b="$je_b" 'BEGIN {
      s = ENVIRON["JE"]; printf "%s", substr(s, 1, a - 1) ENVIRON["JN"] substr(s, b + 1)
    }' && printf x)
    je_out=${je_out%x}
  done
  printf '%s' "$je_out"
)

# `process.env.PORT` in program text ends in `.env` and so looks like a dotenv
# file name. Rewrite the four runtime objects (process.env, import.meta.env,
# Bun.env, Deno.env) to a non-matching spelling, but only while no file of that
# name or a dotted variant of it exists in the directories the command's
# relative names resolve against; a real file with that name keeps its match.
# Only a member access inside a quoted argument qualifies (inline program text
# or a search pattern): an unquoted word is a file operand, and the bare object
# is a whole-environment dump. The text before the name must be a word start
# (not a path part, a prefix, an expansion or a quoted join), and what follows
# must be member names or a plain index, then a delimiter that cannot extend
# the word into a glob or another name.
# A here-document body can hold a stray quote that the quote tracking would
# carry past the body, so a command with `<<` is read line by line instead,
# and only the body of a heredoc that is the program of an interpreter alone on
# its line (`node <<'EOF'`, `python3 - <<EOF`) qualifies. The rest of such a
# command keeps every name, and anything else with `<<` is left as it is. In
# the body the name must follow a code delimiter, never a quote or a path
# part, and an unquoted delimiter's body may not run a command substitution.
bash_neutralize_runtime_globals() (
  set -f
  rg_orig=$1
  case "$rg_orig" in
    *process.env*|*import.meta.env*|*Bun.env*|*Deno.env*) ;;
    *) printf '%s' "$rg_orig"; exit 0 ;;
  esac
  rg_heredoc=
  case "$rg_orig" in
    *'<<'*) rg_heredoc=1 ;;
  esac
  rg_rebase=
  if bash_command_may_rebase_relative_paths "$rg_orig"; then
    rg_rebase=$(bash_command_rebase_target "$rg_orig") \
      || { printf '%s' "$rg_orig"; exit 0; }
  fi
  rg_dirs=.
  if [ -n "$rg_rebase" ]; then
    case "$rg_rebase" in
      *[[:space:]]*) printf '%s' "$rg_orig"; exit 0 ;;
    esac
    rg_dirs=". $rg_rebase"
  fi
  for rg_dir in $rg_dirs; do
    rg_found=$(
      CDPATH= cd -- "$rg_dir" 2>/dev/null || { echo 1; exit 0; }
      set +f
      for rg_path in process.env process.env.* import.meta.env import.meta.env.* \
        Bun.env Bun.env.* Deno.env Deno.env.*; do
        if [ -e "$rg_path" ] || [ -L "$rg_path" ]; then echo 1; break; fi
      done
    )
    [ -z "$rg_found" ] || { printf '%s' "$rg_orig"; exit 0; }
  done
  rg_out=$(RG_CMD=$rg_orig RG_HEREDOC=$rg_heredoc LC_ALL=C awk '
    function ok_prev(i,   p, q) {
      if (i == 1) return 1
      p = substr(s, i - 1, 1)
      if (p == "\047" || p == "\"") {
        if (i == 2) return 1
        q = substr(s, i - 2, 1)
        return index(" \t\n(,;{=|&!<>", q) > 0
      }
      return index(" \t\n(,;{=|&!<>", p) > 0
    }
    # A quoted word is a file operand for any command that opens files
    # (`tar -xOf a.tar "process.env.PORT"`), whatever the word looks like, so
    # it counts as text only for a command known to treat it as text: the
    # pattern of a grep-family command, the code given to an interpreter with
    # -e or -c, or the output words of echo and printf.
    # echo and printf only print the word, but the output can become a file
    # operand elsewhere: inside a substitution or group, or piped to a command
    # that opens what it reads. Only a pipe to a plain text filter keeps it text.
    function echo_text(qs, p, pre,   rest, e, i, c, d, word) {
      if (p > 0 && substr(pre, p, 1) == "(") return 0
      e = index(substr(s, qs + 1), substr(s, qs, 1))
      if (e == 0) return 0
      rest = substr(s, qs + e + 1)
      for (i = 1; i <= length(rest); i++) {
        c = substr(rest, i, 1)
        if (index(";&\n)", c) > 0) break
        if (c != "|") continue
        if (substr(rest, i + 1, 1) == "|") break
        d = substr(rest, i + 1)
        sub(/^[ \t]+/, "", d)
        match(d, /^[A-Za-z0-9_-]*/)
        word = substr(d, 1, RLENGTH)
        if (word !~ /^(wc|head|tail|sort|uniq|tr|cut|nl)$/) return 0
      }
      return 1
    }
    function text_word(qs,   pre, p, c, seg, nw, w, x, last, cmd, w0) {
      pre = substr(s, 1, qs - 1)
      p = 0
      for (x = length(pre); x >= 1; x--) {
        c = substr(pre, x, 1)
        if (index(";|&\n(", c) > 0) { p = x; break }
      }
      seg = substr(pre, p + 1)
      if (seg ~ /[\047"\\$`*?]/) return 0
      nw = split(seg, w, /[ \t]+/)
      while (nw > 0 && w[nw] == "") nw--
      x = 1
      while (x <= nw && w[x] == "") x++
      if (x > nw) return 0
      cmd = w[x]
      # Look through env, command and similar wrappers to the command they run.
      while (cmd ~ /^(env|command|exec|nohup)$/) {
        w0 = cmd
        for (x++; x <= nw; x++) {
          if (w[x] ~ /^[A-Za-z_][A-Za-z0-9_]*=/) continue
          if (w0 == "env" && w[x] ~ /^-/) continue
          break
        }
        if (x > nw) return 0
        cmd = w[x]
      }
      last = substr(pre, length(pre), 1)
      if (last != " " && last != "\t" && w[nw] !~ /^-/) return 0
      if (cmd ~ /^(echo|printf)$/) return echo_text(qs, p, pre)
      if (cmd ~ /^(grep|egrep|fgrep|rg|ag|ack)$/) {
        for (x++; x <= nw; x++) {
          if (w[x] !~ /^-/ || w[x] ~ /^-[A-Za-z]*f/ || w[x] ~ /^--file/) return 0
        }
        return 1
      }
      if (cmd ~ /^(node|nodejs|bun|python|python3|ruby|perl|deno)$/) {
        if (x == nw || w[nw] !~ /^(-e|-p|-pe|-ep|-c|--eval|--print)$/ && !(cmd == "deno" && w[nw] == "eval")) return 0
        for (x++; x <= nw; x++) {
          if (cmd == "deno" && w[x] == "eval") continue
          if (w[x] !~ /^-/) return 0
        }
        return 1
      }
      return 0
    }
    function ok_tail(j,   c, k, body, members, first, b) {
      members = 0
      while (j <= n) {
        c = substr(s, j, 1)
        if (c == "." && substr(s, j + 1, 1) ~ /[A-Za-z_]/) {
          b = j + 1
          for (j++; j <= n && substr(s, j, 1) ~ /[A-Za-z0-9_]/; j++) ;
          if (!members) first = substr(s, b, j - b)
          members++
          continue
        }
        if (c == "[") {
          k = index(substr(s, j), "]")
          if (k == 0) return 0
          body = substr(s, j + 1, k - 2)
          if (body !~ /^["\047]?[A-Za-z0-9_]+["\047]?$/) return 0
          if (!members) { first = body; gsub(/["\047]/, "", first) }
          j += k
          members++
          continue
        }
        break
      }
      if (!members) return 0
      # A member that the object itself defines (toObject, valueOf, entries, ...)
      # hands back the whole environment however long the chain after it is, or
      # even when it is only referenced and called later.
      if (first ~ /^(toObject|valueOf|toString|toLocaleString|toJSON|constructor|__proto__|__defineGetter__|__defineSetter__|__lookupGetter__|__lookupSetter__|entries|keys|values)$/) return 0
      # A direct call on the object is a lookup only for the keyed accessors.
      if (members == 1 && substr(s, j, 1) == "(" && first !~ /^(get|has|set|delete)$/) return 0
      if (j > n) return 1
      return index(" \t\n()]},;\047\"|&=+!<>", substr(s, j, 1)) > 0
    }
    # line starts at offset pos of s and is a line of an interpreter heredoc body.
    # A name inside a string literal may be a file name, so it stays; a line
    # that ends inside a string (a multi-line template, a comment apostrophe)
    # gives up on the whole command, and so does a line with a name and a `/`,
    # since a regex literal or a comment can hold a quote that flips the state.
    function body_rewrite(line, pos,   r, i, ln, k, m, p, c, q) {
      if (index(line, "/") && line ~ /process\.env|import\.meta\.env|Bun\.env|Deno\.env/) exit 1
      r = ""; ln = length(line); q = ""
      for (i = 1; i <= ln; ) {
        c = substr(line, i, 1)
        if (q != "") {
          if (c == "\\") { r = r substr(line, i, 2); i += 2; continue }
          if (c == q) q = ""
          r = r c; i++; continue
        }
        if (c == "\047" || c == "\"" || c == "`") { q = c; r = r c; i++; continue }
        k = 0
        for (m = 1; m <= nn; m++)
          if (substr(line, i, length(names[m])) == names[m]) { k = m; break }
        if (k) {
          p = i == 1 ? " " : substr(line, i - 1, 1)
          if (index(" \t([{,;=!|&<>?:+*%^~}", p) && ok_tail(pos + i - 1 + length(names[k]))) {
            r = r repl[k]; i += length(names[k]); continue
          }
        }
        r = r substr(line, i, 1); i++
      }
      if (q != "") exit 1
      return r
    }
    function heredoc_pass(   nl, L, li, line, t, pos, delim, dash, quoted, rest, res) {
      nl = split(s, L, "\n"); pos = 1; delim = ""; res = ""
      for (li = 1; li <= nl; li++) {
        line = L[li]
        if (delim != "") {
          t = line
          if (dash) sub(/^\t+/, "", t)
          if (t == delim) delim = ""
          else {
            if (!quoted && (index(line, "`") || index(line, "$("))) exit 1
            line = body_rewrite(line, pos)
          }
        } else if (index(line, "<<")) {
          if (line !~ /^[ \t]*((node|nodejs|python[0-9.]*)([ \t]+(-|-[A-Za-z][-A-Za-z0-9=]*))*|(bun|deno)([ \t]+(-|-[A-Za-z][-A-Za-z0-9=]*|run))*)[ \t]*<<-?[ \t]*(\047[A-Za-z_][A-Za-z0-9_]*\047|"[A-Za-z_][A-Za-z0-9_]*"|[A-Za-z_][A-Za-z0-9_]*)[ \t]*$/) exit 1
          rest = substr(line, index(line, "<<") + 2)
          dash = sub(/^-/, "", rest)
          gsub(/[ \t]/, "", rest)
          quoted = rest ~ /^[\047"]/
          gsub(/[\047"]/, "", rest)
          delim = rest
        }
        res = res line (li < nl ? "\n" : "")
        pos += length(L[li]) + 1
      }
      if (delim != "") exit 1
      return res
    }
    BEGIN {
      s = ENVIRON["RG_CMD"]; n = length(s); out = ""; quote = ""
      nn = split("process.env import.meta.env Bun.env Deno.env", names, " ")
      split("process_env import.meta_env Bun_env Deno_env", repl, " ")
      if (ENVIRON["RG_HEREDOC"] != "") { printf "%s", heredoc_pass(); exit 0 }
      for (i = 1; i <= n; ) {
        k = 0
        for (m = 1; m <= nn; m++)
          if (substr(s, i, length(names[m])) == names[m]) { k = m; break }
        if (k && quote != "" && ok_prev(i) && ok_tail(i + length(names[k])) && text_word(qstart)) {
          out = out repl[k]; i += length(names[k]); continue
        }
        ch = substr(s, i, 1)
        if (quote != "\047" && ch == "\\") { out = out ch substr(s, i + 1, 1); i += 2; continue }
        if (quote == "" && (ch == "\047" || ch == "\"")) { quote = ch; qstart = i }
        else if (quote != "" && ch == quote) quote = ""
        out = out ch; i++
      }
      printf "%s", out
    }') || { printf '%s' "$rg_orig"; exit 0; }
  printf '%s' "$rg_out"
)

# Print $1 without the bodies of the here-documents that `cat` or `tee` only
# write out, or that a gh or git commit message command reads from stdin
# (`--body-file -`, `-F -`) behind a quoted delimiter: that text is data, so a
# protected-path name in it opens no file. A message body qualifies only in a
# first-line command, alone with its heredoc, with nothing but `git add`
# before it and `git push` after it, as a later command could run the stored
# message. The line that starts the heredoc (its redirect target included) and
# the delimiter line stay. Anything not read with confidence prints $1
# unchanged: another head (a shell or python runs its body), a pipe, group or
# background on the line, a body with no terminator, an unquoted delimiter whose
# body expands anything but a bare parameter reference, or a line the command gate does not read the same
# way after the rewrite (a later `sh`, `.` or `eval` may run what was written),
# or a written file that is no document (heredoc_files_are_documents).
# heredoc_body_rewrite reads the text on stdin and holds that decision; with
# $1 set to 1 it prints, for a text it accepts, the whole text with only a
# backquote or `$(` in each body line replaced (see
# bash_neutralize_literal_substitutions) instead of the text without bodies.
# With $2 set, a written file may be named again, and
# heredoc_reused_as_body_file decides what those mentions are: `view` prints
# what it reads (cat and tee writers only), `skip` the text without bodies.
# With `targets` as $2 it prints, for a text it accepts with a written file
# named again or not, the word each file is written as, one on a line,
# as the shell reads it, for heredoc_files_are_documents: `?` stands for a
# word that names no path here (one cut at a quoted blank, a `~` beside a
# quote) and for a tee word before `--` that may be a file.
# With `gate` as $3 the view keeps each writer's own words in place of
# `true`, so the commit/push gate judges them as on a line with no
# here-document.
heredoc_body_rewrite() {
  LC_ALL=C awk -v neutral="${1:-0}" -v reuse="${2-}" -v reader="${3-}" -v mark="$HEREDOC_WRITER_MARK" '
    function reject() { bad = 1; exit 1 }
    # The words of s, quoted text replaced by Q, in w[1..]; returns the count.
    function words(s, w) {
      gsub(/\047[^\047]*\047|"[^"]*"/, "Q", s)
      sub(/^[ \t]+/, "", s)
      return split(s, w, /[ \t]+/)
    }
    # Succeed when segment s is `gh pr|issue create|comment|edit`,
    # `gh pr review` or `git commit` (the commands message_value_records
    # exempts) reading its body or message from stdin with `-F -`,
    # `--body-file -` or `--file -`, and no option starts an editor, a web
    # browser or an interactive prompt that would read the same stdin.
    function message_stdin(s,   w, m, k, gh, gc, dash) {
      if (match(s, /(;|&&)/)) s = substr(s, 1, RSTART - 1)
      m = words(s, w)
      gh = w[1] == "gh" && (w[2] ~ /^(pr|issue)$/ && w[3] ~ /^(create|comment|edit)$/ || w[2] == "pr" && w[3] == "review")
      gc = w[1] == "git" && w[2] == "commit"
      if (!gh && !gc) return 0
      for (k = 3; k <= m; k++) {
        if (w[k] == "--") break
        if (gh && (w[k] ~ /^-[A-Za-z]*[ew]/ || w[k] ~ /^--(editor|web)/)) return 0
        if (gc && (w[k] ~ /^-[A-Za-z]*[cCeip]/ || w[k] ~ /^--(edit|patch|interactive|reedit-message|reuse-message|squash|fixup|template)/)) return 0
        if ((w[k] == "-F" || gh && w[k] == "--body-file" || gc && w[k] == "--file") && w[k + 1] == "-") dash = 1
        if (gh && w[k] == "--body-file=-" || gc && w[k] == "--file=-") dash = 1
      }
      return dash
    }
    # Commands that may come before the message command on its line: none
    # of them can change what gh or git names or reads.
    function lead_inert(s,   seg) {
      while (s != "") {
        if (match(s, /(;|&&)/)) { seg = substr(s, 1, RSTART - 1); s = substr(s, RSTART + RLENGTH) }
        else { seg = s; s = "" }
        if (seg ~ /[<>$]/ || seg !~ /^[ \t]*git[ \t]+(add|status)([ \t]|$)/) return 0
      }
      return 1
    }
    # The word a shell makes of s by removing its quotes, or `?` when that
    # is not s without them: an open quote, or a `~` beside a quote, which
    # may not expand. A quote character inside the other kind stays.
    function dequote(s,   i, c, q, out, quoted) {
      sub(/<<.*/, "", s); q = ""; out = ""
      for (i = 1; i <= length(s); i++) {
        c = substr(s, i, 1)
        if (q == "" && (c == "\047" || c == "\"")) { q = c; quoted = 1 }
        else if (c == q) q = ""
        else out = out c
      }
      return (q != "" || quoted && out ~ /^~/) ? "?" : out
    }
    # After the message command, only `git push` may follow on its line.
    function tail_inert(s,   seg) {
      if (!match(s, /(;|&&)/)) return 1
      s = substr(s, RSTART + RLENGTH)
      while (s != "") {
        if (match(s, /(;|&&)/)) { seg = substr(s, 1, RSTART - 1); s = substr(s, RSTART + RLENGTH) }
        else { seg = s; s = "" }
        if (seg ~ /[<>$]/ || seg !~ /^[ \t]*git[ \t]+push([ \t]|$)/) return 0
      }
      return 1
    }
    delim != "" {
      line = $0
      if (strip) sub(/^\t+/, "", line)
      if (line == delim) { delim = ""; kept[++nk] = $0; ended[nk] = 1; ntext = ntext $0 "\n"; if (msg) mend = nk; next }
      if (!quoted) {
        # An unquoted delimiter expands its body. A bare parameter reference
        # runs nothing and opens no file unless an earlier `declare -n` made
        # it a name reference; that declaration is itself on the scanned
        # line, not in the body. A substitution, arithmetic (which
        # evaluates the values of the names it reads), a subscript, any other
        # `${...}` form or a backslash keeps the command in the scan.
        line = $0
        if (line ~ /[`\\]/ || line ~ /\$[A-Za-z_][A-Za-z0-9_]*\[/) reject()
        gsub(/\$\{[A-Za-z_][A-Za-z0-9_]*\}/, "", line)
        gsub(/\$[A-Za-z_][A-Za-z0-9_]*/, "", line)
        if (index(line, "$")) reject()
      }
      line = $0; gsub(/`/, "_", line); gsub(/\$\(/, "_(", line)
      ntext = ntext line "\n"
      next
    }
    {
      kept[++nk] = $0; ntext = ntext $0 "\n"
      if (index($0, "<<") == 0) next
      rest = $0
      if (rest ~ /<<</ || rest ~ /\\/) reject()
      # cat with a quoted delimiter piped to `gh ... --body-file -`: cat only passes the body on and
      # the message command reads it as data, under the limits of a body it
      # reads straight from stdin.
      piped = ""
      if (match(rest, /^[ \t]*cat[ \t]*<<-?[ \t]*\047[A-Za-z_][A-Za-z0-9_]*\047[ \t]*\|/) && substr(rest, RLENGTH + 1) !~ /[|()`<>]/) {
        piped = substr(rest, RLENGTH + 1)
        rest = substr(rest, 1, RLENGTH - 1)
        t = piped; gsub(/&&/, "", t)
        q = piped
        if (t ~ /&/ || gsub(/\047/, "", q) % 2 || gsub(/"/, "", q) % 2) reject()
      }
      pre = substr(rest, 1, index(rest, "<<") - 1)
      post = substr(rest, index(rest, "<<") + 2)
      if (index(post, "<<") > 0) reject()
      t = rest; gsub(/&&/, "", t)
      if (t ~ /[&()`|]/) reject()
      q = rest; if (gsub(/\047/, "", q) % 2 || gsub(/"/, "", q) % 2) reject()
      lead = ""
      while (match(pre, /(&&|;)/)) { lead = lead substr(pre, 1, RSTART + RLENGTH - 1); pre = substr(pre, RSTART + RLENGTH) }
      writer = pre ~ /^[ \t]*(cat|tee)([ \t]|$)/
      if (!writer && pre !~ /^[ \t]*(gh|git)[ \t]/) reject()
      nh++
      strip = 0
      if (post ~ /^-/) { strip = 1; post = substr(post, 2) }
      sub(/^[ \t]+/, "", post)
      c = substr(post, 1, 1)
      if (c == "\047" || c == "\"") {
        quoted = 1
        e = index(substr(post, 2), c)
        if (e == 0) reject()
        delim = substr(post, 2, e - 1)
        post = substr(post, e + 2)
      } else {
        quoted = 0
        if (!match(post, /^[A-Za-z_][A-Za-z0-9_]*/)) reject()
        delim = substr(post, 1, RLENGTH)
        post = substr(post, RLENGTH + 1)
      }
      if (delim == "" || delim ~ /[ \t$`\\\047"]/ || post !~ /^([ \t;&<>]|$)/) reject()
      if (reuse == "view") {
        # Only a writer with plain `>`, `>>` or tee targets stands aside: the
        # names listed below are then all it writes.
        if (!writer || piped != "" || rest ~ /[0-9][<>]/ || rest ~ /[<>]&/) reject()
        view[nk] = lead (reader == "gate" ? pre : " true " mark) post
      }
      if (!writer) {
        # A message body read from stdin: the line must be the first, the
        # heredoc its only one and nothing may run after it (a later
        # `git log --format=%B | sh` would run what was stored).
        if (!quoted || NR != 1 || !message_stdin(pre post) || !lead_inert(lead) || !tail_inert(post)) reject()
        msg = 1
      }
      if (piped != "") {
        if (NR != 1 || !message_stdin(piped) || !tail_inert(piped)) reject()
        msg = 1
      }
      # Name what the line writes: a word after > or >>, with or without a
      # file descriptor number before it, and the operands of tee. Any other
      # word with a > in it, and a target that holds another redirection,
      # cannot be named with confidence; /dev/null is no file.
      m = split(rest, w, /[ \t]+/); tee = 0; operands = 0
      for (k = 1; k <= m; k++) {
        name = ""
        if (w[k] ~ /^[0-9]*>>?$/) name = w[k + 1]
        else if (w[k] ~ /^[0-9]*>>?[^>]/) { name = w[k]; sub(/^[0-9]*>>?/, "", name) }
        else if (w[k] == "tee") { tee = 1; continue }
        else if (tee && w[k] !~ /^[<>&;]/ && (operands || w[k] !~ /^-/)) name = w[k]
        else if (w[k] ~ />/) reject()
        # After `--` every tee word is a file. Before it, a word that starts
        # with a dash and is no option tee knows may be one, so the files
        # are then not all named.
        if (tee && !operands && w[k] == "--") operands = 1
        else if (tee && !operands && w[k] ~ /^-/ && w[k] !~ /^(-[ai]+|--append|--ignore-interrupts)$/) unnamed = 1
        if (w[k] ~ /^&&$|;$/) { tee = 0; operands = 0 }
        raw = dequote(name)
        gsub(/["\047]/, "", name); sub(/<<.*/, "", name)
        if (name ~ /[<>]/) reject()
        if (name == "/dev/null") continue
        sub(/.*\//, "", name)
        if (name != "") { target[++nt] = name; written[nt] = raw }
      }
    }
    END {
      if (bad || delim != "") exit 1
      if (msg) {
        if (nh != 1 || !mend) exit 1
        for (k = mend + 1; k <= nk; k++) if (kept[k] !~ /^[ \t]*$/) exit 1
      }
      if (reuse == "targets") {
        if (unnamed) print "?"
        for (k = 1; k <= nt; k++) print written[k]
        exit 0
      }
      text = ""
      for (k = 1; k <= nk; k++) text = text kept[k] "\n"
      # Whatever the line writes may run later, as a script or an interpreter
      # argument, so the file name may not come up again. With reuse set,
      # heredoc_reused_as_body_file makes that check instead.
      for (k = 1; reuse == "" && k <= nt; k++) {
        c = 0; s = text
        while ((p = index(s, target[k])) > 0) { c++; s = substr(s, p + length(target[k])) }
        for (j = 1; j <= nt; j++) if (target[j] == target[k] && j != k) c--
        if (c > 1) exit 1
      }
      if (text ~ /(^|[^A-Za-z0-9_.-])(python[0-9.]*|node|nodejs|ruby|perl|php|lua|deno|bun|awk|gawk|mawk|osascript|tclsh|Rscript|swift|java|jshell)([^A-Za-z0-9_-]|$)/) exit 1
      if (reuse == "view") {
        # The written names on one line, then the text with each writer as
        # `true` and the mark, and no delimiter line.
        s = ""
        for (k = 1; k <= nt; k++) s = s (k > 1 ? "/" : "") target[k]
        print s
        for (k = 1; k <= nk; k++) if (!(k in ended)) print (k in view ? view[k] : kept[k])
        exit 0
      }
      printf "%s", (neutral == 1 ? ntext : text)
      # 3: accepted as a body piped from cat to a message command.
      if (piped != "") exit 3
    }
  '
}

# $1 is a command heredoc_body_rewrite refused. Print it without its bodies
# when the only obstacle was that a file cat or tee writes is named again, and
# every such mention is the value of a body-file option of a message command
# (message_value_records, files): that command sends the file as text and
# runs nothing in it. The command is judged with each writer standing aside
# as `true`, so the usual rule holds: nothing before the message command may
# be able to change what its name runs. Any other mention of the file (an
# operand, a second option, a later `sh`) fails, as does a value that is not
# one literal word ending in that name, or a `$_` anywhere in the command.
# Each writer must come behind inert commands only (message_value_records):
# any other command may change what the written path names before
# heredoc_files_are_documents judges it.
heredoc_reused_as_body_file() {
  case "$1" in *-file*|*' -F '*) ;; *) return 1 ;; esac
  # `$_` can hand the file on to a later command without naming it.
  ! bash_reads_as_written "$1" || return 1
  hr_view=$(printf '%s\n' "$1" | heredoc_body_rewrite 0 view) || return 1
  hr_names=${hr_view%%"
"*}
  hr_text=${hr_view#*"
"}
  [ -n "$hr_names" ] && [ "$hr_text" != "$hr_view" ] || return 1
  ! bash_command_sources_script "$hr_text" || return 1
  ! message_command_has_glob "$hr_text" || return 1
  hr_records=$(git_command_records "$hr_text")
  hr_files=$(message_value_records "$hr_records" files)
  [ -n "$hr_files" ] || return 1
  HR_TEXT=$hr_text HR_NAMES=$hr_names HR_RECORDS=$hr_records HR_FILES=$hr_files LC_ALL=C awk 'BEGIN {
    split(ENVIRON["HR_RECORDS"], rec, "\n"); m = split(ENVIRON["HR_FILES"], at, "\n")
    t = split(ENVIRON["HR_NAMES"], name, "/")
    for (k = 1; k <= t; k++) {
      if (name[k] == "" || name[k] in seen) continue
      seen[name[k]] = 1
      c = 0; s = ENVIRON["HR_TEXT"]
      while ((p = index(s, name[k])) > 0) { c++; s = substr(s, p + length(name[k])) }
      v = 0
      for (j = 1; j <= m; j++) {
        if (at[j] == "") continue
        r = rec[at[j]]; val = substr(r, 2); base = val; sub(/.*\//, "", base)
        if (base != name[k]) continue
        if (substr(r, 1, 1) != "0") exit 1
        x = 0; s = val
        while ((p = index(s, name[k])) > 0) { x++; s = substr(s, p + length(name[k])) }
        if (x != 1) exit 1
        v++
      }
      if (c != v) exit 1
      total += c
    }
    exit !(total > 0)
  }' </dev/null || return 1
  printf '%s\n' "$1" | heredoc_body_rewrite 0 skip
}

# Succeed when every file the here-documents of $1 are written to is a
# document: a file the same command may run under a name it never spells is
# none, so its body stays in the scan. The word must be a literal path, and
# the file not there yet or a regular file with one name and no execute bit:
# a link, a second name of a file or an executable file may be what a later
# command name runs. A relative path is placed in the event workdir
# (exception_workdir) and `~/` in a plain home directory; a word only run
# time knows names no file here, nor does a relative one when a command name
# of $2, the command without its bodies, is cd, pushd or popd, however it is
# quoted. A terminal or standard stream (/dev/stdout, /dev/stderr, /dev/tty)
# is no file.
heredoc_files_are_documents() {
  hf_words=$(printf '%s\n' "$1" | heredoc_body_rewrite 0 targets) || return 1
  hf_moves=
  for hf_word in $hf_words; do
    case "$hf_word" in
      /*|'~/'*) ;;
      *)
        # Read once: a command that changes directory returns at once. A
        # command name follows a separator, a reserved word, an assignment
        # or a word that runs its operand in this shell. Records that could
        # not be read name no directory, so the word is then not placed.
        if [ -z "$hf_moves" ]; then
          hf_records=$(git_command_records "$2") && [ -n "$hf_records" ] || return 1
          printf '%s\n' "$hf_records" | LC_ALL=C awk '
            BEGIN { start = 1 }
            { k = substr($0, 1, 1); w = substr($0, 2) }
            k == "3" || $0 ~ /^0(;|&&|\|\||\|)$/ { start = 1; next }
            start && k == "0" && w ~ /^(cd|pushd|popd)$/ { found = 1; exit }
            k == "0" && w ~ /^([A-Za-z_][A-Za-z0-9_]*=.*|builtin|command|eval|time|!|if|then|else|elif|do|while|until|\{)$/ { next }
            { start = 0 }
            END { exit found ? 3 : 0 }'
          case "$?" in
            0) hf_moves=0 ;;
            *) return 1 ;;
          esac
        fi
        ;;
    esac
    heredoc_file_is_document "$hf_word" || return 1
  done
}
heredoc_file_is_document() {
  case "$1" in
    '~/'*) home_is_plain_path || return 1; set -- "$HOME/${1#??}" ;;
  esac
  case "$1" in
    ''|-*|*[!A-Za-z0-9_./@%+,:=-]*) return 1 ;;
    /dev/stdout|/dev/stderr|/dev/tty) return 0 ;;
  esac
  case "$1" in
    /*) ;;
    *)
      hf_dir=$(exception_workdir "${input-}") || return 1
      case "$hf_dir" in /*) ;; *) return 1 ;; esac
      set -- "$hf_dir/$1"
      ;;
  esac
  [ ! -L "$1" ] || return 1
  [ -e "$1" ] || return 0
  [ -f "$1" ] || return 1
  hf_entry=$(file_stat entry -P "$1") || return 1
  hf_entry=${hf_entry#*:}
  case "${hf_entry%%:*}" in *[1357]*) return 1 ;; esac
  hf_entry=${hf_entry#*:}
  [ "${hf_entry%%:*}" = 1 ]
}

bash_strip_heredoc_bodies() (
  set -f
  hd_cmd=$1
  case "$hd_cmd" in
    *'<<'*) ;;
    *) printf '%s' "$hd_cmd"; exit 0 ;;
  esac
  hd_new=$(printf '%s\n' "$hd_cmd" | heredoc_body_rewrite)
  hd_status=$?
  case "$hd_status" in
    0|3) ;;
    *)
      hd_new=$(heredoc_reused_as_body_file "$hd_cmd") || { printf '%s' "$hd_cmd"; exit 0; }
      hd_status=0
      ;;
  esac
  if [ "$hd_new" = "$hd_cmd" ] || ! heredoc_files_are_documents "$hd_cmd" "$hd_new"; then
    printf '%s' "$hd_cmd"
    exit 0
  fi
  # The command gate reads a body on a line with a pipe as code, whatever
  # reads it, so its records cannot vouch for this form. It was accepted
  # only as the whole command: cat, one message command reading stdin, and
  # at most a `git push` after it.
  if [ "$hd_status" -eq 3 ]; then
    printf '%s' "$hd_new"
    exit 0
  fi
  hd_before=$(git_gate_records "$hd_cmd")
  hd_after=$(git_gate_records "$hd_new")
  if [ "$hd_before" = "$hd_after" ]; then
    printf '%s' "$hd_new"
  else
    printf '%s' "$hd_cmd"
  fi
)

# Succeed when every command in the git_command_records stream $1 only treats
# the text it is given as data, so a literal backquote or `$(` handed to it
# runs nothing: its name is literal and on the inert list message_value_records
# and search_operand_spans share (cd only when PATH holds no relative entry),
# every word is literal or a bare parameter reference, and nothing on the line
# is a redirection, a group, a subshell, a background job, a substitution or a
# word the tokenizer could not read. With $2 set to heredoc, a segment holding
# a `<<` word may also be the cat, tee, gh or git command that
# bash_strip_heredoc_bodies accepted, with its redirections, and mkdir or git
# may come before or after it; none of them can change what that command
# runs. A git command beside a cat or tee writer fails: git reads files a
# writer may have just written (its config, attributes and hooks) and runs
# the commands they name. Anything else fails, so a shell, eval, ssh, xargs, trap, an
# interpreter, an assignment prefix, a function or alias definition or a pipe
# into any of them keeps the whole line in the scan.
literal_consumers_inert() {
  printf '%s\n' "$1" | LC_ALL=C awk -v cd_ok="$(path_entries_absolute && echo 1)" -v mode="${2-}" \
    -v inert_names="$INERT_SEGMENT_COMMANDS_ERE" "$AWK_PLAIN_WORD$AWK_RECORD_SEPARATOR$AWK_INERT_COMMAND"'
    # An exit with no status in END keeps 0, so give it one.
    function bail() { failed = 1; exit 1 }
    function finish(   j, hd, redir) {
      if (n == 0) return
      if (kind[1] != "0") bail()
      hd = 0; redir = 0
      for (j = 1; j <= n; j++) {
        if (word[j] ~ /^<</) hd = 1
        if (word[j] ~ /[<>]/) redir = 1
      }
      if (hd) {
        if (mode != "heredoc" || word[1] !~ /^(cat|tee|gh|git)$/) bail()
        if (word[1] ~ /^(cat|tee)$/) wrote = 1
      } else {
        if (redir) bail()
        if (!inert_command(word[1]) && !(mode == "heredoc" && word[1] ~ /^(mkdir|git)$/)) bail()
        if (word[1] == "git") ran_git = 1
      }
      if (wrote && ran_git) bail()
      n = 0
    }
    {
      r = $0; k = substr(r, 1, 1); v = substr(r, 2)
      if (record_separator(r)) { finish(); next }
      if (!plain_word(k, v)) bail()
      n++; kind[n] = k; word[n] = v
    }
    END { if (!failed) finish(); exit failed }
  '
}

# Print $1 with each backquote and `$(` that the shell reads as text, and that
# only a command literal_consumers_inert accepts receives, replaced by `_` (the
# `(` stays), so the deny patterns do not read it as a command substitution.
# Two places qualify: the body of a quoted-delimiter here-document that
# bash_strip_heredoc_bodies leaves out (cat, tee, a gh or git commit message
# from stdin), and a single-quoted word on a line with no here-document.
# Every other character stays, so an argument that names an environment dump
# (`printenv`, `env | ...`) or any other deny-listed command is still read
# (check_bash_command then reads such a body as data only through
# bash_strip_heredoc_bodies); a double-quoted word, an unquoted delimiter, `$'...'`, a
# backslash-quoted or partly quoted delimiter, a here-string and anything
# outside the quotes keep their backquotes. Re-tokenizing a single-quoted
# rewrite must show the same records with nothing but those characters
# changed. Whenever any check fails, $1 is printed unchanged.
bash_neutralize_literal_substitutions() (
  set -f
  ln_cmd=$1
  case "$ln_cmd" in
    *'`'*|*'$('*) ;;
    *) printf '%s' "$ln_cmd"; exit 0 ;;
  esac
  case "$ln_cmd" in
    *'<<'*)
      ln_strip=$(bash_strip_heredoc_bodies "$ln_cmd")
      if [ "$ln_strip" != "$ln_cmd" ] \
        && literal_consumers_inert "$(git_command_records "$ln_strip")" heredoc \
        && ln_new=$(printf '%s\n' "$ln_cmd" | heredoc_body_rewrite 1) \
        && [ -n "$ln_new" ]; then
        printf '%s' "$ln_new"
      else
        printf '%s' "$ln_cmd"
      fi
      exit 0
      ;;
    *"'"*) ;;
    *) printf '%s' "$ln_cmd"; exit 0 ;;
  esac
  ln_records=$(git_command_records "$ln_cmd")
  literal_consumers_inert "$ln_records" || { printf '%s' "$ln_cmd"; exit 0; }
  ln_new=$(LN_CMD=$ln_cmd LC_ALL=C awk 'BEGIN {
    s = ENVIRON["LN_CMD"]; n = length(s); out = ""; q = ""; started = 0
    for (i = 1; i <= n; i++) {
      c = substr(s, i, 1)
      if (q == "s") {
        if (c == "\047") q = ""
        else if (c == "`" || c == "$" && substr(s, i + 1, 1) == "(") c = "_"
        out = out c; continue
      }
      if (q == "d") {
        if (c == "\\") { out = out c substr(s, i + 1, 1); i++; continue }
        if (c == "\"") q = ""
        out = out c; continue
      }
      if (c == "\\") { out = out c substr(s, i + 1, 1); i++; started = 1; continue }
      # A comment runs to the end of its line and is copied as written.
      if (c == "#" && !started) {
        k = index(substr(s, i), "\n")
        if (!k) { out = out substr(s, i); break }
        out = out substr(s, i, k - 1); i += k - 2; continue
      }
      if (c == "\047") q = "s"
      else if (c == "\"") q = "d"
      started = index(" \t\n;&|()<>", c) == 0
      out = out c
    }
    if (q != "") exit 1
    printf "%s", out
  }') || { printf '%s' "$ln_cmd"; exit 0; }
  if [ "$ln_new" = "$ln_cmd" ]; then
    printf '%s' "$ln_cmd"
    exit 0
  fi
  LN_OLD=$ln_records LN_NEW=$(git_command_records "$ln_new") LC_ALL=C awk 'BEGIN {
    a = split(ENVIRON["LN_OLD"], old, "\n"); b = split(ENVIRON["LN_NEW"], new, "\n")
    if (a != b) exit 1
    for (k = 1; k <= a; k++) {
      if (old[k] == new[k]) continue
      if (substr(old[k], 1, 1) != substr(new[k], 1, 1) || length(old[k]) != length(new[k])) exit 1
      for (j = 1; j <= length(old[k]); j++) {
        x = substr(old[k], j, 1); y = substr(new[k], j, 1)
        if (x != y && !(y == "_" && (x == "`" || x == "$" && substr(old[k], j + 1, 1) == "("))) exit 1
      }
    }
  }' || { printf '%s' "$ln_cmd"; exit 0; }
  printf '%s' "$ln_new"
)

# Print $1 with the text of each single-quoted word replaced by `_` when the
# whole command is one echo or printf, optionally redirected to one file:
# `echo 'const m = obj.env;' > note.md`. Those commands only print their
# words, so a path-shaped word opens nothing. The redirect target keeps its
# text, and a quote after the `>`, a second redirection, a newline outside the
# quotes, or any unquoted character that could expand, glob, join another
# command or open a pipe prints $1 unchanged.
bash_strip_echo_literal_text() {
  case "$1" in
    "echo '"*|"echo -"*|"printf '"*|"printf -"*) ;;
    *) printf '%s' "$1"; return 0 ;;
  esac
  ET_CMD=$1 LC_ALL=C awk 'BEGIN {
    s = ENVIRON["ET_CMD"]; n = length(s); out = ""; redir = 0
    for (i = 1; i <= n; i++) {
      c = substr(s, i, 1)
      if (c == "\047") {
        e = index(substr(s, i + 1), "\047")
        if (e == 0 || redir) exit 1
        out = out "\047_\047"; i += e; continue
      }
      if (c == ">") {
        if (redir) exit 1
        redir = 1; out = out c
        if (substr(s, i + 1, 1) == ">") { out = out c; i++ }
        continue
      }
      if (c != " " && c != "\t" && c !~ /[A-Za-z0-9_.\/:@%+,=-]/) exit 1
      out = out c
    }
    printf "%s", out
  }' || printf '%s' "$1"
}

# Private variable name; see check_bash_command (#127).
# The tracked-file exception: what is committed to the repository that holds
# the event workdir is not secret from an agent working in that repository,
# so a name pattern alone does not protect it. Return 0 only when $1, read
# from the current directory, is all of: a regular file that is not a symlink;
# inside that repository's work tree by its physical path, so no symlinked
# directory leads out of it; in the index (git ls-files); byte for byte the
# blob committed at HEAD under that path, so the read shows nothing the
# repository does not already hold (a file committed with placeholders and
# filled in locally, or one that is only staged, stays blocked); and matched
# by no deny entry that names a directory (`.aws/credentials`, `.ssh/id_*`),
# which stays protected wherever it is. Anything else, a git that fails or is
# missing included, returns 1 and the block stands. Git variables are dropped
# so the answer describes the work tree on disk, and the file is hashed
# without filters, so no configured filter command runs.
tracked_file_exception_applies() (
  [ "${AGENT_GUARD_TRACKED_FILE_EXCEPTION-on}" = on ] || exit 1
  tfe_path=$1
  case "$tfe_path" in
    ''|*'
'*) exit 1 ;;
  esac
  [ -f "$tfe_path" ] && [ ! -L "$tfe_path" ] || exit 1
  case "$tfe_path" in
    */*) tfe_dir=${tfe_path%/*}; [ -n "$tfe_dir" ] || tfe_dir=/ ;;
    *) tfe_dir=. ;;
  esac
  tfe_dir=$(CDPATH= cd -P -- "$tfe_dir" 2>/dev/null && pwd -P) || exit 1
  tfe_real=${tfe_dir%/}/${tfe_path##*/}
  # The path as written must be that same location for every process that
  # opens it: no symlink, `.` or `..` part on the way. `/proc/self/cwd/x` is
  # one file for this check and another for a command that has changed
  # directory.
  case "$tfe_path" in
    /*) tfe_written=$tfe_path ;;
    *) tfe_written=$(pwd -P)/${tfe_path#./} ;;
  esac
  [ "$tfe_written" = "$tfe_real" ] || exit 1
  unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
    GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE GIT_CEILING_DIRECTORIES \
    GIT_DISCOVERY_ACROSS_FILESYSTEM GIT_CONFIG
  # Replace refs can make HEAD:<path> name an object that was never committed.
  unset GIT_REPLACE_REF_BASE
  GIT_OPTIONAL_LOCKS=0 GIT_NO_LAZY_FETCH=1 GIT_NO_REPLACE_OBJECTS=1
  export GIT_OPTIONAL_LOCKS GIT_NO_LAZY_FETCH GIT_NO_REPLACE_OBJECTS
  tfe_top=$(git rev-parse --show-toplevel 2>/dev/null) || exit 1
  tfe_top=$(CDPATH= cd -P -- "$tfe_top" 2>/dev/null && pwd -P) || exit 1
  case "$(pwd -P)/" in
    "${tfe_top%/}"/*) ;;
    *) exit 1 ;;
  esac
  case "$tfe_real" in
    "${tfe_top%/}"/*) ;;
    *) exit 1 ;;
  esac
  tfe_rel=${tfe_real#"${tfe_top%/}"/}
  [ -f "$DENY_READ_PATHS" ] || exit 1
  tfe_by_character=0
  if deny_match_counts_characters "$tfe_real$tfe_path"; then
    tfe_verdict=$(deny_rules_by_character tree "$tfe_real" "/$tfe_path" 2>/dev/null) \
      && [ "$tfe_verdict" = clear ] || exit 1
    tfe_by_character=1
  fi
  while IFS= read -r tfe_entry || [ -n "$tfe_entry" ]; do
    case "$tfe_entry" in
      ''|\#*) continue ;;
      */*)
        case "$tfe_by_character:$tfe_entry" in
          1:*'?'*|1:*'['*) continue ;;
        esac
        # shellcheck disable=SC2254
        case "$tfe_real" in
          $tfe_entry|*/$tfe_entry|*/$tfe_entry/*) exit 1 ;;
        esac
        # The path as written too: a symlinked directory can carry the name.
        # shellcheck disable=SC2254
        case "/$tfe_path" in
          */$tfe_entry|*/$tfe_entry/*) exit 1 ;;
        esac
        ;;
    esac
  done <"$DENY_READ_PATHS"
  git -c core.fsmonitor=false --literal-pathspecs -C "$tfe_top" \
    ls-files --error-unmatch -- "$tfe_rel" >/dev/null 2>&1 || exit 1
  # ls-tree, not HEAD:<path>: the revision parser would read a name ending in
  # -g<hex> as an object id. Exactly one regular-file entry under that path.
  tfe_tree=$(git --literal-pathspecs -C "$tfe_top" ls-tree --full-tree HEAD -- "$tfe_rel" 2>/dev/null) \
    && [ -n "$tfe_tree" ] || exit 1
  case "$tfe_tree" in
    *'
'*) exit 1 ;;
    '100644 blob '*"	$tfe_rel"|'100755 blob '*"	$tfe_rel") ;;
    *) exit 1 ;;
  esac
  tfe_head=${tfe_tree#?????? blob }
  tfe_head=${tfe_head%%"	"*}
  tfe_disk=$(git -C "$tfe_top" hash-object --no-filters -- "$tfe_real" 2>/dev/null) || exit 1
  [ "$tfe_disk" = "$tfe_head" ]
)

# Replace with `_` each operand word (search_operand_spans, tracked mode)
# that names a file under the tracked-file exception, keeping every other
# byte, so the scan that follows still reads every other word. A relative
# word is read from the event workdir or from the one static directory the
# command may change to: it qualifies only when, at each of the two, the path
# is either such a file or absent, and at one of them it is such a file. An
# unknown directory change leaves relative words alone.
bash_strip_tracked_file_operands() (
  set -f
  tf_cmd=$1
  tf_spans=$(search_operand_spans "$tf_cmd" tracked) && [ -n "$tf_spans" ] || {
    printf '%s' "$tf_cmd"
    exit 0
  }
  tf_rebase_known=1 tf_rebase=
  if bash_command_may_rebase_relative_paths "$tf_cmd"; then
    tf_rebase=$(bash_command_rebase_target "$tf_cmd") || tf_rebase_known=0
  fi
  tf_keep=
  tf_ifs=$IFS
  IFS='
'
  for tf_span in $tf_spans; do
    IFS=$tf_ifs
    tf_rest=${tf_span#T }
    tf_start=${tf_rest%% *}; tf_rest=${tf_rest#* }
    tf_end=${tf_rest%% *}; tf_path=${tf_rest#* }
    case "$tf_path" in
      /*) set -- "$tf_path" ;;
      *)
        [ "$tf_rebase_known" -eq 1 ] || continue
        set -- "$tf_path"
        [ -z "$tf_rebase" ] || set -- "$tf_path" "$tf_rebase/$tf_path"
        ;;
    esac
    tf_tracked=0 tf_other=0
    for tf_target in "$@"; do
      if tracked_file_exception_applies "$tf_target"; then
        tf_tracked=1
      elif [ -e "$tf_target" ] || [ -L "$tf_target" ]; then
        tf_other=1
      fi
    done
    [ "$tf_tracked" -eq 1 ] && [ "$tf_other" -eq 0 ] || continue
    tf_keep="$tf_keep $tf_start $tf_end"
  done
  IFS=$tf_ifs
  [ -n "$tf_keep" ] || { printf '%s' "$tf_cmd"; exit 0; }
  printf '%s\n' "$tf_cmd" | LC_ALL=C awk -v spans="$tf_keep" '
    {
      m = split(spans, p, " "); out = ""; at = 1
      for (k = 1; k < m; k += 2) {
        out = out substr($0, at, p[k] - at) "_"
        at = p[k + 1] + 1
      }
      printf "%s", out substr($0, at)
    }'
)

# Print the deny-read suffixes that name no file by themselves: `.p8` for the
# entry `*.p8`. Such a word in program text is an extension being mentioned
# (endswith(".p8"), /\.key$/), not a path, unless a file of exactly that name
# exists where the command reads relative names ($@: the event workdir is
# the current directory; the arguments are further base directories). A
# suffix that another entry also matches as a whole name (`.env` under
# `.env*`) is a file name and is never listed.
program_text_bare_suffixes() (
  [ -f "$DENY_READ_PATHS" ] || exit 0
  bs_out=
  while IFS= read -r bs_entry || [ -n "$bs_entry" ]; do
    case "$bs_entry" in
      '*.'?*) bs_suffix=${bs_entry#\*} ;;
      *) continue ;;
    esac
    case "${bs_suffix#.}" in *[!A-Za-z0-9_]*) continue ;; esac
    bs_bare=1
    while IFS= read -r bs_other || [ -n "$bs_other" ]; do
      case "$bs_other" in ''|\#*) continue ;; esac
      # shellcheck disable=SC2254
      case "$bs_suffix" in
        $bs_other) [ "$bs_other" = "*$bs_suffix" ] || { bs_bare=0; break; } ;;
      esac
    done <"$DENY_READ_PATHS"
    [ "$bs_bare" -eq 1 ] || continue
    for bs_dir in . "$@"; do
      if [ -e "$bs_dir/$bs_suffix" ] || [ -L "$bs_dir/$bs_suffix" ]; then bs_bare=0; fi
    done
    [ "$bs_bare" -eq 1 ] && bs_out="$bs_out $bs_suffix"
  done <"$DENY_READ_PATHS"
  printf '%s' "$bs_out"
)

# Print program text $2 of kind $1 without the parts that cannot name a file
# the program opens; $3 is the list from program_text_bare_suffixes. Every
# string literal, path part and glob stays as written for the scan.
# - jq: the field names of the filter (jq_filter_without_field_names).
# - sed: the regexes of a script made only of s and print commands
#   (sed_script_without_regex); any other script keeps its text.
# - awk: the regex literals of the program (awk_program_without_regex).
# - pls (perl -pe or -ne, see perl_kind): the regexes of a program made only
#   of s statements (perl_script_without_regex); any other keeps its text.
# - py, js: member names in code outside string literals (`row.key`,
#   `process.env.PORT`). Only where the quoting can be followed for sure: a
#   python program without a comment or a triple quote, a node program
#   without a `/` (regex, comment) or a backquote outside strings.
# - every kind: a bare suffix that is only mentioned (mention_ok), unless
#   the text can change directory, since the suffix was only checked where
#   the command starts.
program_text_residual() {
  pr_text=$2
  case "$1" in
    jq) pr_text=$(jq_filter_without_field_names "$pr_text") || return 1 ;;
    # A script outside that grammar may run a command (the e command and
    # flag) or name a file (r, w): it keeps every byte.
    sed) pr_text=$(sed_script_without_regex "$pr_text") || return 1 ;;
    pls) pr_text=$(perl_script_without_regex "$pr_text") || return 1 ;;
    # Only a program that can neither open a file nor run a command loses its
    # regexes (the awk row of tier below, past the regex text): elsewhere a
    # regex may pick the names the program opens. Any other keeps them, not
    # its other exemptions.
    awk)
      if pr_awk=$(awk_program_without_regex "$pr_text"); then
        case "$pr_awk" in
          *getline*|*system*|*ARGV*|*ARGC*|*SYMTAB*|*FUNCTAB*|*ENVIRON*|*FILENAME*|*close*|*'|'*|*@*|*'`'*) ;;
          *) pr_text=$pr_awk ;;
        esac
      fi
      ;;
  esac
  PT_TEXT=$pr_text LC_ALL=C awk -v kind="$1" -v suffixes="$3" '
    function chains(t,   out, n, i, c, q, p) {
      # The environment objects (process.env, os.environ) keep their names:
      # the bare object is a dump of every variable, and the scan decides
      # which member accesses are safe.
      if (t ~ /(^|[^A-Za-z0-9_])(env|environ|ENV)([^A-Za-z0-9_]|$)/) return t
      out = ""; n = length(t); q = ""
      for (i = 1; i <= n; i++) {
        c = substr(t, i, 1)
        if (q != "") {
          out = out c
          if (c == "\\") { i++; out = out substr(t, i, 1) }
          else if (c == q) {
            q = ""
            # Text glued to a closing quote is no code this scan can read.
            if (substr(t, i + 1, 1) ~ /[A-Za-z0-9_]/) return t
          }
          continue
        }
        if (c == "\047" || c == "\"") {
          if (kind == "py" && substr(t, i, 3) == c c c) return t
          # An f-string or t-string may nest quotes, which this scan cannot follow.
          if (kind == "py" && substr(t, (i > 2 ? i - 2 : 1), (i > 2 ? 2 : i - 1)) ~ /[fFtT]$|[fFtT][rR]$/) return t
          q = c; out = out c
          continue
        }
        if (c == "]" && substr(t, i + 1, 1) ~ /[A-Za-z0-9_]/) return t
        if (kind == "py" && c == "#") return t
        if (kind == "js" && (c == "/" || c == "`")) return t
        if (c == "." && substr(t, i + 1, 1) ~ /[A-Za-z_]/ && i > 1 && substr(t, i - 1, 1) ~ /[])A-Za-z0-9_]/) {
          for (i++; i <= n && substr(t, i, 1) ~ /[A-Za-z0-9_]/; i++) ;
          i--
          continue
        }
        out = out c
      }
      return q == "" ? out : t
    }
    # A bare suffix is dropped only where it cannot be the end of a name the
    # program builds: as regex text after a backslash (`\.key$`); as the whole
    # string literal handed to a suffix test or a comparison, whose result is
    # a boolean (`endswith(".p8")`, `ext == ".p8"`); or inside a longer
    # literal, with other text on both sides (`"keys (.p8) stay out"`). A literal that is
    # only the suffix anywhere else (`name + ".key"`, awk `$1".key"`) and a
    # suffix that ends a literal (`"\(.name).key"`, `"cat .key"`) stay.
    # A suffix is dropped only from a program that can neither open a file,
    # list a directory, read names from its input nor run a command: there a
    # suffix test only filters text the program was given. Any other program
    # could pick the files to open with it, or cut the suffix out of a
    # longer literal, so it keeps every suffix (tier 0).
    function tier(t,   u) {
      if (kind == "jq" || kind == "sed") return 2
      if (kind == "awk") return t ~ /getline|system|ARGV|ENVIRON|FILENAME|close|[|]/ ? 0 : 2
      if (kind == "py") {
        u = t
        gsub(/import[ \t]+(sys|re|json|string|math|itertools|collections|functools|textwrap|unicodedata)([ \t]*,[ \t]*(sys|re|json|string|math|itertools|collections|functools|textwrap|unicodedata))*/, "", u)
        if (u ~ /import|exec|eval|compile|__|getattr|globals|locals|vars|modules|breakpoint|input|stdin/) return 0
        return u ~ /open/ ? 0 : 2
      }
      if (kind == "js") return t ~ /require|import|binding|module|eval|Function|global|child|stdin|process\.[a-z]*[A-Z(]/ ? 0 : 2
      # perl and ruby have too many ways to run a command or open a file
      # (readpipe, qx, %x, open modes, -n/-p) for a word list to rule out.
      return 0
    }
    function mention_ok(t, p, len,   before, after, head, tail) {
      before = p > 1 ? substr(t, p - 1, 1) : ""
      after = substr(t, p + len, 1)
      if (before ~ name_before || after ~ name_after) return 0
      if (before == "\\") return 1
      if (before ~ quote) {
        if (after != before) return 0
        head = substr(t, 1, p - 2); tail = substr(t, p + len + 1)
        sub(/[ \t]+$/, "", head); sub(/^[ \t]+/, "", tail)
        return head ~ /(endswith|endsWith|end_with\?|ends_with|hasSuffix|HasSuffix)\($|[=!]=$/ || tail ~ /^[=!]=/
      }
      # Inside a longer literal: a character that is neither blank nor a
      # quote must stand on each side, so no trimming leaves the bare suffix.
      head = substr(t, 1, p - 1); tail = substr(t, p + len)
      sub(/[ \t]+$/, "", head); sub(/^[ \t]+/, "", tail)
      return head != "" && tail != "" && substr(head, length(head)) !~ quote && substr(tail, 1, 1) !~ quote
    }
    function mentions(t,   m, k, sfx, out, p, rest, at) {
      if (t ~ /chdir|cwd|pushd|(^|[^A-Za-z0-9_])cd[ \t]/) return t
      level = tier(t)
      if (level == 0) return t
      m = split(suffixes, sfx, " ")
      for (k = 1; k <= m; k++) {
        out = ""; at = 1
        while ((p = index(substr(t, at), sfx[k])) > 0) {
          p += at - 1
          if (mention_ok(t, p, length(sfx[k]))) {
            t = substr(t, 1, p - 1) "_" substr(t, p + length(sfx[k]))
            at = p + 1
          } else at = p + length(sfx[k])
        }
      }
      return t
    }
    BEGIN {
      name_before = "[]A-Za-z0-9_./~*?-]"; name_after = "[[A-Za-z0-9_.*?-]"; quote = "[\047\"`]"
      # Mentions first: the suffix test is recognized by its method name.
      t = mentions(ENVIRON["PT_TEXT"])
      if (kind == "py" || kind == "js") t = chains(t)
      printf "%s", t
    }'
}

# Print program text $2 of kind $1 (jq, awk, py or js) with its string
# literals read as text, when the whole program $4 can neither open a file,
# list a directory nor run a command (sealed below). Its output reaches only
# plain text filters (sink_ok in search_operand_spans), so such a literal is
# only text the program compares or prints:
# - a glob character in it is no glob, since no shell and no glob call reads
#   it (`re.sub(r'<script.*?>', '', t)`), and becomes `_`;
# - a literal whose whole text names a file under the env template or
#   source-module exemption becomes `_`. The name is judged as
#   bash_strip_allowed_tokens judges a plain operand, from the event workdir
#   and from $3, the one static directory the command may change to (a
#   symlink to a protected file stays).
# A program that could open a file keeps every literal: it could open a name
# cut out of one. So does text whose quoting this scan cannot follow.
program_text_literals() (
  set -f
  case "$1" in jq|awk|py|js) ;; *) exit 1 ;; esac
  pel_walk='
    # jq reads a file only through import and include; for awk, python and
    # node these are the words of program_text_residual, without the ones
    # that read standard input (nothing after the program opens what it
    # prints) and with the html module, which opens nothing. An import is
    # dropped only when the statement ends after the listed modules, so
    # `import re, polars` or `import re as x` keeps its import word.
    function sealed(t,   u) {
      if (kind == "jq") return t !~ /import|include/
      if (kind == "awk") return t !~ /getline|system|ARGV|ARGC|SYMTAB|FUNCTAB|ENVIRON|FILENAME|close|[|]|@|`/
      if (kind == "js") return t !~ /require|import|binding|module|eval|Function|global|child|process\.[a-z]*[A-Z(]/
      u = t ";"
      gsub(/import[ \t]+(sys|re|json|string|math|itertools|collections|functools|textwrap|unicodedata|html)([ \t]*,[ \t]*(sys|re|json|string|math|itertools|collections|functools|textwrap|unicodedata|html))*[ \t]*[;\n]/, ";", u)
      return u !~ /import|exec|eval|compile|__|getattr|globals|locals|vars|modules|breakpoint|open/
    }
    # q is the open quote; a literal of path bytes alone is a name. A jq
    # "\( )" interpolation is copied through when it holds no quote and no
    # comment, so the literal around it is no name.
    function walk(t,   out, n, i, c, q, body, d) {
      out = ""; n = length(t); q = ""
      for (i = 1; i <= n; i++) {
        c = substr(t, i, 1)
        if (q != "") {
          if (c == "\\" && kind == "jq" && substr(t, i + 1, 1) == "(") {
            body = body "\\("; d = 1
            for (i += 2; i <= n && d > 0; i++) {
              c = substr(t, i, 1)
              if (c == "\"" || c == "#") exit 1
              d += (c == "(") - (c == ")")
              body = body c
            }
            if (d > 0) exit 1
            i--
            continue
          }
          if (c == "\\") { body = body c substr(t, i + 1, 1); i++; continue }
          if (c != q) { body = body c; continue }
          if (body ~ /^[A-Za-z0-9_.\/-]+$/) {
            if (put == "") print "N " body
            else if (body in keep) body = "_"
          } else if (body ~ /[*?[]/) {
            if (put == "") print "G"
            else gsub(/[*?[]/, "_", body)
          }
          out = out q body q; q = ""
          continue
        }
        if (c == "\"" || c == "\047" && (kind == "py" || kind == "js")) {
          if (kind == "py" && substr(t, i, 3) == c c c) exit 1
          if (kind == "py" && substr(t, (i > 2 ? i - 2 : 1), (i > 2 ? 2 : i - 1)) ~ /[fFtT]$|[fFtT][rR]$/) exit 1
          q = c; body = ""
          continue
        }
        # A comment, an awk or js regex and a js template may hold a quote.
        if (c == "#" && kind != "js" || c == "/" && (kind == "awk" || kind == "js") || c == "`" && kind == "js") exit 1
        out = out c
      }
      if (q != "") exit 1
      return out
    }
    BEGIN {
      if (!sealed(ENVIRON["PT_ORIG"])) exit 1
      put = ENVIRON["PEL_PUT"]
      m = split(ENVIRON["PEL_KEEP"], names, "\n")
      for (k = 1; k <= m; k++) keep[names[k]] = 1
      t = walk(ENVIRON["PT_TEXT"])
      if (put != "") printf "%s", t
    }'
  pel_found=$(PT_TEXT=$2 PT_ORIG=${4-} PEL_PUT= PEL_KEEP= LC_ALL=C awk -v kind="$1" "$pel_walk") || exit 1
  pel_rebase=${3-}
  pel_glob= pel_keep=
  pel_ifs=$IFS
  IFS='
'
  for pel_name in $pel_found; do
    IFS=$pel_ifs
    case "$pel_name" in
      G) pel_glob=1; continue ;;
      *) pel_name=${pel_name#N } ;;
    esac
    # The name check first: it costs no read of the deny list.
    candidate_has_default_env_exception "$pel_name" || continue
    pel_path=$(normalize_path "$pel_name")
    bash_env_exception_path_is_safe "$pel_path" || continue
    case "$pel_path" in
      /*) ;;
      *)
        [ -z "$pel_rebase" ] \
          || bash_env_exception_path_is_safe "$(normalize_path "$pel_rebase/$pel_path")" || continue
        ;;
    esac
    pel_keep="$pel_keep$pel_name
"
  done
  IFS=$pel_ifs
  [ -n "$pel_glob$pel_keep" ] || exit 1
  PT_TEXT=$2 PT_ORIG=${4-} PEL_PUT=1 PEL_KEEP=$pel_keep LC_ALL=C awk -v kind="$1" "$pel_walk"
)

# The second reading of a command that is about to be blocked: print $1 with
# the program text of known tools (search_operand_spans, program mode)
# reduced to what can still name a file (program_text_residual,
# program_text_literals), and each grep or rg pattern there replaced
# with `_`. Every other byte stays, so the
# scan that follows reads each file operand, option value, redirection and
# string literal as written. A program word that itself names an existing
# path is left alone, and so is everything when the directory the command
# reads from is not known.
bash_strip_program_text() (
  set -f
  pt_cmd=$1
  pt_spans=$(search_operand_spans "$pt_cmd" program) && [ -n "$pt_spans" ] || {
    printf '%s' "$pt_cmd"
    exit 0
  }
  pt_spans=$(printf '%s\n' "$pt_spans" | LC_ALL=C awk '
    /^P / { n = $3; sub(/^P /, ""); print n " " $0; next }
    /^V / { print $2 " " $0; next }
    /^[0-9]/ { print $1 " pat " $0 }' | sort -rn)
  # Where the shell reads relative names from is decided without the program
  # words: a `$1` or a `cd` in awk or python text moves nothing in the shell,
  # and text that changes the program's own directory keeps its suffixes
  # (program_text_residual).
  # A cd to a bare home-relative path goes where $HOME says, when that is one
  # plain word (home_is_plain_path).
  pt_home=
  if home_is_plain_path; then pt_home=$HOME; fi
  pt_shape=$(printf '%s\n' "$pt_spans" | PT_CMD=$pt_cmd PT_HOME=$pt_home LC_ALL=C awk '
    { s = NR == 1 ? ENVIRON["PT_CMD"] : s; a = $3; b = $4; s = substr(s, 1, a - 1) "_" substr(s, b + 1) }
    END {
      h = ENVIRON["PT_HOME"]; s = ";" s; out = ""
      while (h != "" && match(s, /[;&|][ \t]*cd[ \t]+~(\/[A-Za-z0-9_.\/:@%+,=-]*)?([ \t;&|]|$)/)) {
        t = RSTART + index(substr(s, RSTART, RLENGTH), "~") - 1
        out = out substr(s, 1, t - 1) h; s = substr(s, t + 1)
      }
      printf "%s", substr(out s, 2)
    }')
  pt_rebase=
  if bash_command_may_rebase_relative_paths "$pt_shape"; then
    pt_rebase=$(bash_command_rebase_target "$pt_shape") || { printf '%s' "$pt_cmd"; exit 0; }
  fi
  # shellcheck disable=SC2086
  pt_suffixes=$(program_text_bare_suffixes ${pt_rebase:+"$pt_rebase"})
  pt_ifs=$IFS
  IFS='
'
  for pt_span in $pt_spans; do
    IFS=$pt_ifs
    pt_rest=${pt_span#* }
    pt_kind=${pt_rest%% *}; pt_rest=${pt_rest#* }
    pt_start=${pt_rest%% *}; pt_rest=${pt_rest#* }
    case "$pt_kind" in
      pat) pt_end=$pt_rest pt_new=_ ;;
      V) pt_end=${pt_rest%% *} pt_new=${pt_rest#* } ;;
      *)
        pt_end=${pt_rest%% *}; pt_value=${pt_rest#* }
        [ "$pt_end" != "$pt_rest" ] || continue
        pt_exists=0
        for pt_dir in . ${pt_rebase:+"$pt_rebase"}; do
          if [ -e "$pt_dir/$pt_value" ] || [ -L "$pt_dir/$pt_value" ]; then pt_exists=1; fi
        done
        case "$pt_value" in /*) [ ! -e "$pt_value" ] && [ ! -L "$pt_value" ] || pt_exists=1 ;; esac
        [ "$pt_exists" -eq 0 ] || continue
        pt_new=$(program_text_residual "$pt_kind" "$pt_value" "$pt_suffixes") || pt_new=$pt_value
        pt_lit=$(program_text_literals "$pt_kind" "$pt_new" "$pt_rebase" "$pt_value") && pt_new=$pt_lit
        [ "$pt_new" != "$pt_value" ] || continue
        ;;
    esac
    pt_next=$(PT_CMD=$pt_cmd PT_NEW=$pt_new LC_ALL=C awk -v a="$pt_start" -v b="$pt_end" -v kind="$pt_kind" 'BEGIN {
      s = ENVIRON["PT_CMD"]; t = ENVIRON["PT_NEW"]
      if (kind != "pat" && kind != "V") { gsub(/\047/, "\047\\\047\047", t); t = "\047" t "\047" }
      printf "%s", substr(s, 1, a - 1) t substr(s, b + 1)
    }') && [ -n "$pt_next" ] || continue
    pt_cmd=$pt_next
  done
  IFS=$pt_ifs
  printf '%s' "$pt_cmd"
)

# Return 0 and print the matched entry when the command names a protected
# path. A command that passes costs what it did before: only once a block is
# pending is the command read a second time, with the operands that name a
# committed file replaced (git is asked only here) and the program text of
# known tools reduced to what can name a file. The rescan reads every other
# word as written.
# Print $1 for the deny patterns with each wholly quoted literal word of a
# grep, egrep, fgrep, rg, `git grep` or echo command replaced by `''`: a
# search pattern, a file name or text that such a command is given runs
# nothing, so an `env|` inside a regex alternation is not a pipeline. A word qualifies only
# as one single-quoted part, or one double-quoted part holding no unescaped
# `$` or backquote; the command name must be the first word of its
# segment, every command before it inert, and everything its pipeline feeds
# a plain text filter that writes no file, since
# `grep -o` prints the pattern's text. A word that starts with `-`, or that
# follows an option not known to take no value, stays. Returns 1, and the caller keeps $1,
# when no word qualifies, when PATH holds a relative entry, or when the
# command defines or rebinds a name (a function, an alias, eval, trap,
# source, export, a PATH assignment): the search command may then be
# something else. Words are those of shell_command_words; one blank joins
# them again, which no pattern can tell from the original spacing.
bash_neutralize_search_words() {
  case "$1" in *"'"*|*'"'*) ;; *) return 1 ;; esac
  path_entries_absolute || return 1
  shell_words_marker "$1"
  sw_words=$(shell_command_words "$1") || return 1
  printf '%s\n' "$sw_words" | LC_ALL=C awk '
    function sep(v) { return v == ";" || v == "&&" || v == "||" || v == "|" || v == "&" || v == nl }
    function literal(v) {
      if (index(v, nl) || substr(v, 2, 1) == "-") return 0
      return v ~ /^\047[^\047]+\047$/ || v ~ /^"([^"$`\\]|\\.)+"$/
    }
    # The word before a data word: an operand, `--`, a pattern option, or an
    # option known to take no value. Any other option may take the word as a
    # command it runs (`git grep -O`, `rg --pre`) or a file it reads (-f).
    function before_ok(p) {
      if (substr(p, 1, 1) != "-" || p == "--" || p == "--regexp" || p ~ /^--[a-z-]+=/) return 1
      if (p ~ /^--(extended-regexp|fixed-strings|perl-regexp|basic-regexp|ignore-case|line-number|files-with-matches|count|only-matching|word-regexp|recursive|invert-match|no-config|hidden)$/) return 1
      return p ~ /^-[EFGPHhilLnoqsvwxcrRaIzZbTySNuUp0]*e?$/
    }
    function plain(v) { return v ~ /^[A-Za-z0-9_.\/:@%+,=-]+$/ || v ~ /^2>(&1|\/dev\/null)$/ }
    # A later search command means what it says only while every command
    # before it is one that cannot change how the shell looks up names, as
    # in search_operand_spans: an inert command given plain or quoted
    # literal words, or `git ls-files` feeding a pipe.
    function inert_segment(a, b,   k) {
      for (k = a + 1; k <= b; k++) if (!plain(w[k]) && w[k] != "\047\047" && !literal(w[k])) return 0
      if (w[a] == "git") return a < b && w[a + 1] == "ls-files" && b < n && w[b + 1] == "|"
      return w[a] ~ /^(grep|egrep|fgrep|ls|cat|head|tail|wc|cut|tr|echo|true|false|pwd|cd|jq|diff|comm|basename|dirname|date|sleep)$/
    }
    BEGIN { nl = "\034" }
    { w[NR] = $0 }
    END {
      n = NR; changed = 0
      # A `.` word is most often a directory operand (`rg x .`). As the dot
      # command (`. f`, `time . f`, `{ . f; }`) it sits in a segment that
      # is not inert, and the loop below rewrites nothing past such a segment.
      for (k = 1; k <= n; k++)
        if (w[k] ~ /^(eval|alias|function|trap|source|export|hash|enable|command|builtin|exec)$/ || w[k] ~ /\(\)/ || w[k] ~ /^PATH=/) exit 1
      # echo prints its words, so they are data only on a line where every
      # command is inert as written, as the literal-substitution reading
      # requires: nothing else on it runs, substitutes or writes.
      lone = 1
      for (s = 1; s <= n; s = e + 2) {
        for (e = s; e <= n && !sep(w[e]); e++) ;
        e--
        if (e >= s && !inert_segment(s, e)) lone = 0
      }
      for (s = 1; s <= n; s = e + 2) {
        for (e = s; e <= n && !sep(w[e]); e++) ;
        e--
        if (e < s) continue
        if (!(w[s] ~ /^(grep|egrep|fgrep|rg|echo)$/ || w[s] == "git" && s < e && w[s + 1] == "grep")) {
          if (!inert_segment(s, e)) break
          continue
        }
        # The output may not reach a file or another process: no word of
        # the segment redirects anything but stderr, and each command down
        # the pipeline is a plain text filter given plain words only.
        ok = w[s] != "echo" || lone
        for (k = s; k <= e; k++) if (w[k] ~ /[<>]/ && !literal(w[k]) && w[k] !~ /^2>(&1|\/dev\/null)$/) ok = 0
        for (j = e + 1; ok && j <= n && w[j] == "|"; j = f) {
          if (j + 1 > n || w[j + 1] !~ /^(wc|head|tail|sort|uniq|tr|cut|nl|grep|egrep|fgrep|column|cat)$/) { ok = 0; break }
          # As in sink_ok of search_operand_spans: no long option, no sort -o.
          for (f = j + 1; f <= n && !sep(w[f]); f++)
            if (!plain(w[f]) || substr(w[f], 1, 2) == "--" || w[j + 1] == "sort" && w[f] ~ /^-[A-Za-z]*o/) ok = 0
        }
        if (ok) for (k = e; k > s; k--) if (literal(w[k]) && before_ok(w[k - 1])) { w[k] = "\047\047"; changed = 1 }
        if (!inert_segment(s, e)) break
      }
      if (!changed) exit 1
      out = ""; fresh = 1
      for (k = 1; k <= n; k++) {
        if (w[k] == nl) { out = out "\n"; fresh = 1; continue }
        v = w[k]; gsub(/\034/, "\n", v)
        out = out (fresh ? "" : " ") v; fresh = 0
      }
      printf "%s", out
    }
  '
}

# Print, one per line, the text of each wholly quoted word of an eval, ssh,
# trap, watch or su command, which runs its words as shell code, for the
# secret variable write check. That check reads a `sh -c` program in place,
# so it needs no copy here. Double-quoted text loses the backslash of an
# escaped `"`, `$`, backquote or backslash.
bash_shell_program_texts() {
  shell_words_marker "$1"
  pt_words=$(shell_command_words "$1") || { producer_signal_mark "$?"; return 1; }
  printf '%s\n' "$pt_words" | LC_ALL=C awk '
    # printf writes a line even for an empty value: no line means it died.
    END { if (!NR) exit 200 }
    function unescape(v,   r, i, c) {
      r = ""
      for (i = 1; i <= length(v); i++) {
        c = substr(v, i, 1)
        if (c == "\\" && index("\"$`\\", substr(v, i + 1, 1))) { i++; c = substr(v, i, 1) }
        r = r c
      }
      return r
    }
    function base(v) { gsub(/["\047\\]/, "", v); sub(/.*\//, "", v); return v }
    function flush(   i, k, v, all) {
      # eval, ssh, trap, watch and su run their words when they are the
      # command of the segment, past assignments and wrappers.
      all = 0
      for (i = 1; i <= m && (seg[i] ~ /^[A-Za-z_][A-Za-z0-9_]*=/ || base(seg[i]) ~ /^(sudo|command|exec|time|nohup|nice|env|builtin)$/); i++) ;
      if (i <= m && base(seg[i]) ~ /^(eval|ssh|trap|watch|su)$/) all = 1
      if (all) for (k = 1; k <= m; k++) {
        v = seg[k]
        if (v ~ /^\047[^\047]*\047$/) v = substr(v, 2, length(v) - 2)
        else if (v ~ /^"([^"\\]|\\.)*"$/) v = unescape(substr(v, 2, length(v) - 2))
        else continue
        gsub(/\034/, "\n", v)
        print v
      }
      m = 0
    }
    {
      if ($0 == ";" || $0 == "&&" || $0 == "||" || $0 == "|" || $0 == "&" || $0 == "\034") { flush(); next }
      seg[++m] = $0
    }
    END { flush() }
  '
}

# Print, one per line, every text a shell runs that the deny patterns cannot
# anchor in the command as written, because it starts right after a quote or
# inside a substitution: the code word of sh -c, every quoted word of eval,
# ssh, trap, watch and su, the words of the commands a pipeline
# feeds into a shell, eval, source, . or xargs, a here-string given to one of
# them, the text of an interpreter's code word (python -c, perl -e and the
# like) split at each quote, and the output of a substitution in command
# position or a process substitution a shell reads. Each such text is also read
# as a command line of its own, three levels deep. With $2 = 1 the output of $1
# is itself code (a substitution in command position). Extra text only adds
# matches: the deny patterns read it besides the command, never instead.
bash_shell_code_texts() {
  shell_words_marker "$1"
  sc_words=$(shell_command_words "$1") || { producer_signal_mark "$?"; return 1; }
  sc_out=$(printf '%s\n' "$sc_words" | SC_CODE=${2:-0} LC_ALL=C awk '
    function base(v) { gsub(/["\047\\]/, "", v); sub(/.*\//, "", v); return v }
    function shell(v) { return base(v) ~ /^(sh|bash|zsh|dash|ksh|mksh|ash|fish)$/ }
    # Quote removal as the shell does it: single-quoted and ANSI-C strings keep
    # their text, double quotes drop the backslash before $, backquote, " and \,
    # and a bare backslash keeps the character after it.
    function dequote(v,   r, i, j, n, c) {
      r = ""; n = length(v)
      for (i = 1; i <= n; i++) {
        c = substr(v, i, 1)
        if (c == "$" && index("\047\"", substr(v, i + 1, 1))) { i++; c = substr(v, i, 1) }
        if (c == "\047") {
          j = index(substr(v, i + 1), "\047"); if (!j) j = n - i + 1
          r = r substr(v, i + 1, j - 1); i += j; continue
        }
        if (c == "\"") {
          for (i++; i <= n && substr(v, i, 1) != "\""; i++) {
            c = substr(v, i, 1)
            if (c == "\\" && index("\"$`\\", substr(v, i + 1, 1))) { i++; c = substr(v, i, 1) }
            r = r c
          }
          continue
        }
        if (c == "\\" && i < n) { i++; c = substr(v, i, 1) }
        r = r c
      }
      return r
    }
    # The command text inside the first $(, <( or >( (to the last closing
    # parenthesis) or backquote of a word.
    function inner(v,   p) {
      p = index(v, "$("); if (!p) p = index(v, "<("); if (!p) p = index(v, ">(")
      if (p) { v = substr(v, p + 2); sub(/\)[^)]*$/, "", v); return v }
      p = index(v, "`"); if (!p) return ""
      v = substr(v, p + 1); sub(/`[^`]*$/, "", v); return v
    }
    # A text a shell runs: printed for the patterns (with \n and \t escapes
    # as printf and echo -e write them), and asked back as a command line.
    function emit(t,   o) {
      gsub(/\\n/, "\n", t); gsub(/\\t/, "\t", t)
      o = t; gsub(/\034/, "\n", o); gsub(/\035/, "\036", o); print o
      ask(0, t)
    }
    # Only a text that may hold another shell sink or substitution is read
    # again, unless its output is code.
    function ask(flag, t) {
      if (t == "" || !flag && t !~ /(sh|eval|source|xargs|<<<|python|perl|ruby|node|php|\$\(|`|\. )/) return
      gsub(/\n/, "\034", t); printf "\035%d%s\n", flag, t; asked = 1
    }
    function flush(sepv,   i, j, k, v, only, all, sink, feeds, words, joined, hs, n) {
      for (i = 1; i <= m && (seg[i] ~ /^[A-Za-z_][A-Za-z0-9_]*=/ || seg[i] ~ /^[({!]$/ || base(seg[i]) ~ /^(sudo|command|exec|time|nohup|nice|env|builtin|if|then|do|else|elif|while|until)$/ || i > 1 && base(seg[i - 1]) ~ /^(sudo|env|nice|nohup)$/ && substr(seg[i], 1, 1) == "-"); i++) ;
      only = 0
      all = i <= m && base(seg[i]) ~ /^(eval|ssh|trap|watch|su)$/
      for (k = 1; k <= m && !only; k++) if (shell(seg[k]))
        for (j = k + 1; j <= m && substr(seg[j], 1, 1) == "-" && !only; j++) if (seg[j] ~ /^-[A-Za-z]*c$/) only = j + 1
      if (all || only) for (k = i + 1; k <= m; k++) if (all || k == only) emit(dequote(seg[k]))
      # A command that reads its standard input, or a here-string, as code.
      sink = i <= m && base(seg[i]) ~ /^(eval|source|\.|xargs)$/
      for (k = 1; k <= m; k++) {
        if (shell(seg[k])) sink = 1
        n = index(seg[k], "<<<")
        if (n > 1 && shell(substr(seg[k], 1, n - 1))) sink = 1
        if (seg[k] ~ /^>\(/ && inner(seg[k]) ~ /(^|[^A-Za-z0-9_])(sh|bash|zsh|dash|ksh|eval|source)([^A-Za-z0-9_]|$)/) feeds = 1
      }
      if (sink && ptext != "") emit(ptext)
      for (k = 1; k <= m; k++) {
        hs = ""
        if (seg[k] == "<<<") hs = seg[k + 1]
        else if ((n = index(seg[k], "<<<"))) hs = substr(seg[k], n + 3)
        if (sink && hs != "") emit(dequote(hs))
        if (seg[k] ~ /^<\(/) ask(sink, inner(seg[k]))
        else if (seg[k] ~ /\$\(|`/ && seg[k] !~ /^>\(/) ask(k == i || code, inner(seg[k]))
      }
      # An interpreter code word: a call such as system("...") runs the text
      # after a quote, so each quote starts a line.
      if (i <= m && base(seg[i]) ~ /^(python[0-9.]*|perl|ruby|node|php)$/)
        for (k = i + 1; k <= m; k++) {
          v = dequote(seg[k]); gsub(/\034/, "\n", v); gsub(/["\047`]/, "\n", v); gsub(/\035/, "\036", v)
          print v
        }
      # What the segment writes when it is echo, printf or the like: its
      # words joined, and each word on a line of its own.
      words = ""; joined = ""
      for (k = i + 1; k <= m; k++) {
        v = dequote(seg[k]); joined = joined (joined == "" ? "" : " ") v; words = words "\n" v
      }
      if (joined != "" && (feeds || code)) emit(joined words)
      if (sepv == "|") ptext = ptext (ptext == "" ? "" : "\n") joined words
      else ptext = ""
      m = 0
    }
    BEGIN { code = ENVIRON["SC_CODE"] == "1" }
    {
      if ($0 == ";" || $0 == "&&" || $0 == "||" || $0 == "|" || $0 == "&" || $0 == "\034") { flush($0); next }
      seg[++m] = $0
    }
    END {
      # printf writes a line even for an empty value: no line means it died.
      if (!NR) exit 200
      flush("")
      exit asked ? 10 : 0
    }
  ')
  sc_status=$?
  case "$sc_status" in
    0) [ -z "$sc_out" ] || printf '%s\n' "$sc_out"; return 0 ;;
    10) ;;
    *) return "$sc_status" ;;
  esac
  sc_req=$(printf '\035') || return 1
  sc_depth=${3:-0}
  printf '%s\n' "$sc_out" | while IFS= read -r sc_line; do
    case "$sc_line" in
      "$sc_req"*)
        [ "$sc_depth" -lt 3 ] || continue
        sc_line=${sc_line#?}
        sc_text=$(printf '%s' "${sc_line#?}" | tr '\034' '\n') || continue
        ( bash_shell_code_texts "$sc_text" "${sc_line%"${sc_line#?}"}" "$((sc_depth + 1))" ) || :
        ;;
      *) printf '%s\n' "$sc_line" ;;
    esac
  done
}

# Print where ERE $2 matches in command $1, as `word N` or `words N, M`
# (three at most): the shell words of $1 counted from 1, an operator such as
# `|` or `&&` counting as a word. A position says where to look and shows no
# text of the command. Returns 1 when the match cannot be placed (no grep -o,
# or the pattern only matches after quote removal or expansion).
bash_match_words() {
  mw_offsets=$(printf '%s\n' "$1" | grep -n -o -E -e "$2" 2>/dev/null | MW_CMD=$1 LC_ALL=C awk '
    BEGIN {
      n = split(ENVIRON["MW_CMD"], L, "\n"); base[1] = 0
      for (k = 1; k <= n; k++) base[k + 1] = base[k] + length(L[k]) + 1
    }
    {
      c = index($0, ":"); ln = substr($0, 1, c - 1) + 0; m = substr($0, c + 1)
      if (ln < 1 || ln > n || m == "") next
      if (ln != last) { from = 1; last = ln }
      p = index(substr(L[ln], from), m)
      if (!p) next
      p += from - 1; from = p + length(m)
      # The first character of the match that belongs to a word.
      for (j = 1; j <= length(m) && index(" \t;|&(`", substr(m, j, 1)); j++) ;
      if (j > length(m)) j = 1
      print base[ln] + p + j - 1
      if (++shown == 3) exit
    }') || return 1
  [ -n "$mw_offsets" ] || return 1
  shell_words_marker "$1"
  mw_list= mw_count=0
  for mw_offset in $mw_offsets; do
    mw_prefix=$(MW_CMD=$1 LC_ALL=C awk -v n="$mw_offset" 'BEGIN { printf "%s", substr(ENVIRON["MW_CMD"], 1, n) }')
    mw_word=$(shell_command_words "$mw_prefix" | LC_ALL=C awk '$0 != "\034" { n++ } END { print n + 0 }') || return 1
    case ", $mw_list," in
      *", $mw_word,"*) ;;
      *) mw_list=${mw_list:+"$mw_list, "}$mw_word; mw_count=$((mw_count + 1)) ;;
    esac
  done
  case "$mw_count" in
    0) return 1 ;;
    1) printf 'word %s' "$mw_list" ;;
    *) printf 'words %s' "$mw_list" ;;
  esac
}

# Print, one per line, each segment of the one-line command $1 that is a
# plain cp, mv or mkdir: the name, single-letter options and relative operands
# made of name characters and brace groups, between `&&` or `;` on both
# sides, with no redirection. Such a command cannot put a file where a later
# command name is looked up: PATH holds only absolute entries, none of them
# under the directory the scan runs in, nothing on the line changes
# directory, and no operand is absolute or can reach a parent directory (a
# brace group can spell `..` from two single dots, so a dot next to a brace
# or comma is refused). Returns 1 when there is none.
bash_file_mover_segments() {
  case "$1" in
    *'
'*|*'<<'*) return 1 ;;
  esac
  case "$1" in *'&&'*|*';'*) ;; *) return 1 ;; esac
  case "$1" in *'cp '*|*'mv '*|*'mkdir '*) ;; *) return 1 ;; esac
  path_entries_absolute || return 1
  case ":$PATH:" in *":$PWD:"*|*":$PWD/"*) return 1 ;; esac
  shell_words_marker "$1"
  fm_words=$(shell_command_words "$1") || return 1
  printf '%s\n' "$fm_words" | LC_ALL=C awk '
    function ok_word(v) {
      if (v !~ /^[A-Za-z0-9_.\/@%+,{}-]+$/) return 0
      if (substr(v, 1, 1) == "-") return v ~ /^-[A-Za-z]+$/
      return !(substr(v, 1, 1) == "/" || v ~ /\.[{},]*\./ || v ~ /[{,][.\/]/ || v ~ /\.[,}]/)
    }
    function sep(v) { return v == ";" || v == "&&" || v == "||" || v == "|" || v == "&" }
    { w[NR] = $0 }
    END {
      for (k = 1; k <= NR; k++) if (w[k] ~ /^(cd|pushd|popd)$/) exit 1
      # No operand may hold the name of a command the line runs, as the file
      # `cp tool bin/grep` writes would.
      for (k = 1; k <= NR; k++) if (k == 1 || sep(w[k - 1])) { v = w[k]; sub(/.*\//, "", v); head[v] = 1 }
      found = 0
      for (s = 1; s <= NR; s = e + 2) {
        for (e = s; e <= NR && !sep(w[e]); e++) ;
        e--
        if (e <= s || w[s] !~ /^(cp|mv|mkdir)$/) continue
        if (e + 1 > NR || w[e + 1] != "&&" && w[e + 1] != ";") continue
        if (s > 1 && w[s - 1] != "&&" && w[s - 1] != ";") continue
        good = 1; line = w[s]
        for (k = s + 1; k <= e; k++) {
          if (!ok_word(w[k])) good = 0
          m = split(w[k], part, /[\/{},]/)
          for (j = 1; j <= m; j++) if (part[j] in head) good = 0
          line = line " " w[k]
        }
        if (good) { print line; found = 1 }
      }
      exit !found
    }
  '
}

# Print $1 with each segment of $2 (bash_file_mover_segments) replaced by a
# `true` command carrying a marker word ($3 = out), or with those markers
# replaced by the segments again ($3 = in). Returns 1 when a segment or a
# marker is not found as written.
bash_file_mover_swap() {
  FM_CMD=$1 FM_SEGMENTS=$2 LC_ALL=C awk -v dir="$3" 'BEGIN {
    s = ENVIRON["FM_CMD"]; n = split(ENVIRON["FM_SEGMENTS"], seg, "\n")
    for (k = 1; k <= n; k++) {
      mark = "true agent-guard-file-mover-" k
      from = dir == "out" ? seg[k] : mark
      to = dir == "out" ? mark : seg[k]
      p = index(s, from)
      if (!p) exit 1
      s = substr(s, 1, p - 1) to substr(s, p + length(from))
    }
    printf "%s", s
  }'
}

# Print the pending deny-path report, with the place of the match in command
# $1 when it can be found there.
deny_path_report_print() {
  [ -n "$deny_path_report" ] || return 0
  if [ -n "${deny_path_regex-}" ] && deny_path_where=$(bash_match_words "$1" "$deny_path_regex"); then
    deny_path_report="$deny_path_report at $deny_path_where of the command (counted over the full command text; operators such as && and ; count as words)"
  else
    # The match may sit only in a rewritten reading (quotes and escapes
    # removed), where it can run across several of the words as written.
    deny_path_report="$deny_path_report; no word number: the match was not found in the command as written, only in the check's reading of it with quotes and escapes removed, where it need not fall on one word"
  fi
  printf '%s\n' "$deny_path_report"
}

# Succeed (and print a deny-read report when an assigned value matched) when
# a file operand of a reading program, or the target of an input redirect, is
# built from a command substitution or a variable this scan cannot resolve
# (#507). The raw-text scan reads only the words as written, so
# cat "$(printf %s .e; printf nv)" or cat "$F" names no protected file there,
# yet may open one. A literal assignment earlier in the same command is
# followed (f=README.md; cat "$f"), and its value is matched against the deny
# list. The variable of a for loop over literal words or globs stands for each
# of them, also inside the substitutions of the loop body. The pattern or program operand of grep, rg, sed, awk and jq, and the
# values of their known options, are not file operands. Command substitutions
# anywhere, including in unquoted here-document bodies, are read the same way.
# $2 is the nesting depth; past 8 the command is treated as unresolved.
# $PWD and $(pwd) with no arguments name the hook workdir, the directory
# the scan runs in, until the command changes directory (cd, pushd, popd, or
# code the scan does not follow); $3 carries that change into nested code,
# and $4 the literal assignments known where the nested code starts.
# Known limit: a protected directory name hidden inside the variable itself
# ("$D/config" with D pointing into a key directory) is not seen.
bash_unresolved_read_operand() {
  # Checked before the subshell below, so a command without an expansion
  # costs no extra process.
  case "$1" in *'$'*|*'`'*) ;; *) return 1 ;; esac
  [ -f "$DENY_READ_PATHS" ] || return 1
  bash_unresolved_read_operand_scan "$@"
}

bash_unresolved_read_operand_scan() (
  set -f
  uo_text=$1
  uo_depth=${2:-0}
  [ "$uo_depth" -lt 8 ] || exit 3
  case "$uo_text" in
    *'<<'*) uo_text=$(printf '%s\n' "$uo_text" | bash_read_operand_heredoc_view) || uo_text=$1 ;;
  esac
  case "$uo_text" in
    *"\\
"*) uo_text=$(shell_join_line_continuations "$uo_text") ;;
  esac
  shell_words_marker "$uo_text"
  uo_words=$(shell_command_words "$uo_text") || exit 3
  uo_moved=${3:-0}
  uo_records=$(printf '%s\n' "$uo_words" | UO_TAB=${4-} LC_ALL=C awk -v moved="$uo_moved" "$AWK_READ_OPERAND_RECORDS") || exit 3
  uo_tab=
  uo_unknown=0
  uo_nl='
'
  while [ -n "$uo_records" ]; do
    uo_record=${uo_records%%"$uo_nl"*}
    case "$uo_records" in
      *"$uo_nl"*) uo_records=${uo_records#*"$uo_nl"} ;;
      *) uo_records= ;;
    esac
    case "$uo_record" in
      U) uo_unknown=1 ;;
      M) uo_moved=1 ;;
      T*) uo_tab=${uo_record#T} ;;
      V*)
        # The full path policy, with its template and tracked-file exceptions;
        # it prints its own report. ${input-} is the hook event, when set.
        bash_matches_deny_path "cat $(sh_squote "${uo_record#V}")" "${input-}" && exit 0
        ;;
      C*)
        uo_body=$(printf '%s' "${uo_record#C}" | tr '\034' '\n')
        bash_matches_deny_path "$uo_body" "${input-}" && exit 0
        ;;
      S*)
        uo_body=$(printf '%s' "${uo_record#S}" | tr '\034' '\n')
        bash_unresolved_read_operand "$uo_body" "$((uo_depth + 1))" "$uo_moved" "$uo_tab"
        uo_status=$?
        [ "$uo_status" -ne 0 ] || exit 0
        [ "$uo_status" -ne 2 ] || exit 2
        [ "$uo_status" -ne 3 ] || uo_unknown=1
        ;;
    esac
  done
  [ "$uo_unknown" -eq 0 ] || exit 3
  exit 1
)

# Print the command with every here-document body left out, for
# bash_unresolved_read_operand. A body behind an unquoted delimiter keeps each
# command substitution it runs, one per line as ": <substitution>". Quotes are
# followed across lines, and a # comment ends the line. Fails when a body has
# no delimiter line (an arithmetic << would otherwise hide the rest), so the
# caller reads the command as written.
bash_read_operand_heredoc_view() {
  LC_ALL=C awk '
    function subs(l,   i, c, d, j, s, q) {
      for (i = 1; i <= length(l); i++) {
        c = substr(l, i, 1)
        if (c == "\\") { i++; continue }
        if (c == "`") {
          j = index(substr(l, i + 1), "`")
          s = j ? substr(l, i, j + 1) : substr(l, i)
          print ": " s
          if (!j) return
          i += j; continue
        }
        if (c == "$" && substr(l, i + 1, 1) == "(") {
          d = 0; q = ""
          for (j = i + 1; j <= length(l); j++) {
            c = substr(l, j, 1)
            if (q != "") { if (c == q) q = ""; continue }
            if (c == "\047" || c == "\"") { q = c; continue }
            if (c == "(") d++
            else if (c == ")" && --d == 0) break
          }
          print ": " substr(l, i, j - i + 1)
          i = j
        }
      }
    }
    { line[NR] = $0 }
    END {
      nq = 0; qh = 0; sq = 0; dq = 0
      for (n = 1; n <= NR; n++) {
        l = line[n]
        if (qh) {
          t = l
          if (dash[qh]) sub(/^\t+/, "", t)
          if (t == delim[qh]) {
            # A substitution in the body may span lines, so read it whole.
            if (!quoted[qh]) subs(body)
            body = ""
            if (++qh > nq) { qh = 0; nq = 0 }
            continue
          }
          body = body (body == "" ? "" : "\n") l
          continue
        }
        print l
        for (i = 1; i <= length(l); i++) {
          c = substr(l, i, 1)
          if (sq) { if (c == "\047") sq = 0; continue }
          if (c == "\\") { i++; continue }
          if (dq) { if (c == "\"") dq = 0; continue }
          if (c == "\047") { sq = 1; continue }
          if (c == "\"") { dq = 1; continue }
          if (c == "#" && (i == 1 || substr(l, i - 1, 1) ~ /[ \t;&|()]/)) break
          if (substr(l, i, 3) == "<<<") { i += 2; continue }
          if (substr(l, i, 2) != "<<") continue
          i += 2
          nq++; dash[nq] = 0; quoted[nq] = 0
          if (substr(l, i, 1) == "-") { dash[nq] = 1; i++ }
          while (substr(l, i, 1) ~ /[ \t]/) i++
          d = ""
          for (; i <= length(l); i++) {
            c = substr(l, i, 1)
            if (c ~ /[ \t;&|<>()]/) break
            if (c == "\047" || c == "\"" || c == "\\") { quoted[nq] = 1; continue }
            d = d c
          }
          delim[nq] = d
          i--
        }
        if (nq && !qh) { if (sq || dq) exit 1; qh = 1 }
      }
      if (qh) exit 1
    }
  '
}

# Print $1 with each empty call in a quoted part, a dotted name glued to
# `()` (`cert.pem()`), reduced to `_()`. No shell opens a
# file through that text: bash rejects the parentheses, and zsh, where a
# parenthesized suffix of a word can be a glob qualifier, rejects an empty
# one. A call with arguments may be such a qualifier (`x.pem(N)` names x.pem in
# zsh) and stays, and so does unquoted text and a call on an environment
# object. A call stays too when its name,
# or the whole quoted part, names an existing path where the command reads
# relative names from, so a program that rewrites the text into a name finds
# no protected file the scan did not see.
bash_strip_empty_calls() (
  set -f
  case "$1" in *'()'*) ;; *) printf '%s' "$1"; exit 0 ;; esac
  ec_rebase=
  if bash_command_may_rebase_relative_paths "$1"; then
    ec_rebase=$(bash_command_rebase_target "$1") || { printf '%s' "$1"; exit 0; }
  fi
  ec_awk='
    function calls(t,   out, name, hold, kept) {
      out = ""
      hold = t in keep
      if (mode == "names") print t
      while (match(t, /[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_]*)+\(\)/)) {
        name = substr(t, RSTART, RLENGTH - 2)
        if (mode == "names") print name
        # An environment object keeps its name, as in program_text_residual:
        # `Deno.env.toObject()` returns every variable.
        kept = hold || (name in keep) || name ~ /(^|\.)(env|environ|ENV)(\.|$)/ \
          || (RSTART > 1 && substr(t, RSTART - 1, 1) ~ /[A-Za-z0-9_$.\/~-]/)
        out = out substr(t, 1, RSTART - 1) (kept ? substr(t, RSTART, RLENGTH) : "_()")
        t = substr(t, RSTART + RLENGTH)
      }
      return out t
    }
    BEGIN {
      s = ENVIRON["EC_CMD"]; n = length(s); out = ""
      m = split(ENVIRON["EC_KEEP"], kl, "\n")
      for (k = 1; k <= m; k++) if (kl[k] != "") keep[kl[k]] = 1
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (c == "\\") { out = out substr(s, i, 2); i++; continue }
        if (c != "\047" && c != "\"") { out = out c; continue }
        for (j = i + 1; j <= n && substr(s, j, 1) != c; j++) if (c == "\"" && substr(s, j, 1) == "\\") j++
        if (j > n) exit 1
        out = out c calls(substr(s, i + 1, j - i - 1)) c
        i = j
      }
      if (mode != "names") printf "%s", out
    }'
  ec_names=$(EC_CMD=$1 LC_ALL=C awk -v mode=names "$ec_awk") || { printf '%s' "$1"; exit 0; }
  ec_keep=
  ec_ifs=$IFS
  IFS='
'
  for ec_name in $ec_names; do
    for ec_dir in . ${ec_rebase:+"$ec_rebase"}; do
      if [ -e "$ec_dir/$ec_name" ] || [ -L "$ec_dir/$ec_name" ]; then ec_keep="$ec_keep$ec_name
"; fi
    done
  done
  IFS=$ec_ifs
  EC_CMD=$1 EC_KEEP=$ec_keep LC_ALL=C awk -v mode=rewrite "$ec_awk" || printf '%s' "$1"
)

# Print $1, a command, with every word that brace expansion splits replaced by
# the words it makes, one blank apart. Quotes, escapes, `$(...)`, `${...}`,
# backquotes and comments follow shell rules: braces there are text, but the
# code of a command substitution is expanded as code, and so is each line of
# a here-document body, which a shell reading it runs.
# A numeric sequence of more than 64 terms is a `*`, which stands for any run
# of digits as a glob does. Returns 3 when the words would pass 4096 or the
# text 262144 bytes.
shell_expand_braces_for_policy() {
  BX_CMD=$1 LC_ALL=C awk '
    function flush(   r) {
      if (wt == "") return
      if (delim_next) {
        delim_next = 0
        r = wt
        gsub(/["\047\\]/, "", r)
        hd_n++; hd_delim[hd_n] = r; hd_tab[hd_n] = hd_dash
        out = out wt
      } else if (index(wm, "1") && wt ~ /[{]/) {
        r = bexp(wt, wm)
        gsub(/\034/, " ", r)
        out = out r
      } else out = out wt
      wt = ""; wm = ""
    }
    function add(c) { wt = wt c; wm = wm "1" }
    function addq(t,   k) { wt = wt t; for (k = 1; k <= length(t); k++) wm = wm "0" }
    # Read a single-quoted span starting at i (the quote); return its text.
    function sq(   j) {
      j = index(substr(s, i + 1), "\047")
      if (!j) { j = n - i + 1; bad = 1 } else j = j + 1
      i += j
      return substr(s, i - j, j)
    }
    function ansi(   j, c, t) {
      t = "$\047"; j = i + 2
      while (j <= n) {
        c = substr(s, j, 1)
        if (c == "\\") { t = t substr(s, j, 2); j += 2; continue }
        t = t c; j++
        if (c == "\047") break
      }
      if (c != "\047") bad = 1
      i = j
      return t
    }
    function param(   j, c, d, t) {
      t = "${"; j = i + 2; d = 1
      while (j <= n && d > 0) {
        c = substr(s, j, 1)
        if (c == "\\") { t = t substr(s, j, 2); j += 2; continue }
        if (c == "{") d++
        else if (c == "}") d--
        t = t c; j++
      }
      if (d > 0) bad = 1
      i = j
      return t
    }
    # Double-quoted text from the quote at i: substitutions in it are code.
    function dq(   t, c, nx) {
      t = "\""; i++
      while (i <= n) {
        c = substr(s, i, 1); nx = substr(s, i + 1, 1)
        if (c == "\\") { t = t c nx; i += 2; continue }
        if (c == "\"") { i++; return t c }
        if (c == "$" && nx == "(") { i += 2; t = t "$(" code(")") ")"; continue }
        if (c == "$" && nx == "{") { t = t param(); continue }
        if (c == "`") { i++; t = t "`" code("`") "`"; continue }
        t = t c; i++
      }
      bad = 1
      return t
    }
    # The text of a here-document body line, expanded as code: a shell that
    # reads the body runs it. The scan leaves out a body that only a command
    # reading data gets, whether or not its words were expanded.
    function bodyline(l,   save_s, save_n, save_i, save_hd, save_dn, t) {
      save_s = s; save_n = n; save_i = i; save_hd = hd_n; save_dn = delim_next
      s = l; n = length(l); i = 1
      t = code("")
      s = save_s; n = save_n; i = save_i; hd_n = save_hd; delim_next = save_dn
      return t
    }
    # After a newline: the bodies of the here-documents its line opened.
    function bodies(   k, e, l, t) {
      for (k = hd_done + 1; k <= hd_n; k++) {
        while (i <= n) {
          e = index(substr(s, i), "\n")
          l = e ? substr(s, i, e - 1) : substr(s, i)
          i += e ? e : length(l)
          if (!e) i = n + 1
          t = l
          if (hd_tab[k]) sub(/^\t+/, "", t)
          out = out bodyline(l) (e ? "\n" : "")
          if (t == hd_delim[k]) break
        }
      }
      hd_done = hd_n
    }
    # Code up to the closer ("" for the end of the text, ")" or a backquote),
    # which is consumed; return the code with brace words expanded.
    function code(closer,   saved_out, saved_wt, saved_wm, depth, c, nx, r) {
      saved_out = out; saved_wt = wt; saved_wm = wm
      out = ""; wt = ""; wm = ""; depth = 0
      while (i <= n) {
        c = substr(s, i, 1); nx = substr(s, i + 1, 1)
        if (closer == ")" && c == ")" && depth == 0) { flush(); i++; break }
        if (closer == "`" && c == "`") { flush(); i++; break }
        if (c == " " || c == "\t" || c == "\n" || c == ";" || c == "&" || c == "|" || c == ">" || c == "(" || c == ")") {
          flush()
          if (c == "(") depth++
          if (c == ")") depth--
          out = out c; i++
          if (c == "\n" && hd_n > hd_done) bodies()
          continue
        }
        if (c == "<") {
          flush()
          if (substr(s, i, 3) == "<<<") { out = out "<<<"; i += 3; continue }
          if (nx == "<") {
            hd_dash = (substr(s, i + 2, 1) == "-")
            out = out "<<" (hd_dash ? "-" : ""); i += 2 + hd_dash
            while (substr(s, i, 1) == " " || substr(s, i, 1) == "\t") { out = out substr(s, i, 1); i++ }
            delim_next = 1
            continue
          }
          if (nx == "(") { i += 2; out = out "<(" code(")") ")"; continue }
          out = out c; i++
          continue
        }
        if (c == "#" && wt == "") {
          r = index(substr(s, i), "\n")
          r = r ? r - 1 : n - i + 1
          out = out substr(s, i, r); i += r
          continue
        }
        if (c == "\\") { addq(c nx); i += 2; continue }
        if (c == "\047") { addq(sq()); continue }
        if (c == "$" && nx == "\047") { addq(ansi()); continue }
        if (c == "\"") { addq(dq()); continue }
        if (c == "$" && nx == "(") { i += 2; addq("$(" code(")") ")"); continue }
        if (c == "$" && nx == "{") { addq(param()); continue }
        if (c == "`") { i++; addq("`" code("`") "`"); continue }
        add(c); i++
      }
      flush()
      r = out
      out = saved_out; wt = saved_wt; wm = saved_wm
      return r
    }
    function seq_terms(a, b, step,   lo, hi, k, w, t, v, cnt) {
      if (step == "") step = 1
      step = step < 0 ? -step : step + 0
      if (step == 0) step = 1
      if (a ~ /^[A-Za-z]$/) {
        lo = index(chars, a); hi = index(chars, b)
        t = ""
        for (k = lo; lo <= hi ? k <= hi : k >= hi; k += lo <= hi ? step : -step) {
          v = substr(chars, k, 1)
          if (v == "\\" || v == "`") v = "\\" v
          t = t (t == "" ? "" : "\035") v
        }
        return t
      }
      cnt = int((a + 0 > b + 0 ? a - b : b - a) / step) + 1
      if (cnt > 64) return "*"
      w = 0
      if (a ~ /^-?0[0-9]/ || b ~ /^-?0[0-9]/) w = length(a) > length(b) ? length(a) : length(b)
      t = ""
      for (k = a + 0; a + 0 <= b + 0 ? k <= b + 0 : k >= b + 0; k += a + 0 <= b + 0 ? step : -step) {
        v = w ? sprintf("%0" w "d", k) : sprintf("%d", k)
        t = t (t == "" ? "" : "\035") v
      }
      return t
    }
    # The words brace expansion makes of t, whose mask m marks the
    # characters brace syntax can use with a 1, joined by \034.
    function bexp(t, m,   p, q, d, c, commas, cl, pre, pm, post, postm, alts, altm, na, k, a, r, inner, g, x) {
      if (over) return t
      for (p = 1; p <= length(t); p++) {
        if (substr(m, p, 1) != "1" || substr(t, p, 1) != "{") continue
        d = 0; cl = 0; commas = ""
        for (q = p; q <= length(t); q++) {
          if (substr(m, q, 1) != "1") continue
          c = substr(t, q, 1)
          if (c == "{") d++
          else if (c == "}" && --d == 0) { cl = q; break }
          else if (c == "," && d == 1) commas = commas " " q
        }
        if (!cl) continue
        pre = substr(t, 1, p - 1); pm = substr(m, 1, p - 1)
        post = substr(t, cl + 1); postm = substr(m, cl + 1)
        na = 0
        if (commas != "") {
          g = split(substr(commas, 2), x, " ")
          a = p
          for (k = 1; k <= g; k++) { na++; alts[na] = substr(t, a + 1, x[k] - a - 1); altm[na] = substr(m, a + 1, x[k] - a - 1); a = x[k] }
          na++; alts[na] = substr(t, a + 1, cl - a - 1); altm[na] = substr(m, a + 1, cl - a - 1)
        } else {
          inner = substr(t, p + 1, cl - p - 1)
          if (substr(m, p + 1, cl - p - 1) ~ /0/) continue
          if (inner ~ /^[-+]?[0-9]+\.\.[-+]?[0-9]+(\.\.[-+]?[0-9]+)?$/ || inner ~ /^[A-Za-z]\.\.[A-Za-z](\.\.[-+]?[0-9]+)?$/) {
            g = split(inner, x, /\.\./)
            r = seq_terms(x[1], x[2], g > 2 ? x[3] : "")
            na = split(r, alts, "\035")
            for (k = 1; k <= na; k++) { altm[k] = alts[k] == "*" ? "1" : ""; while (length(altm[k]) < length(alts[k])) altm[k] = altm[k] "0" }
          } else continue
        }
        r = ""
        for (k = 1; k <= na; k++) {
          a = bexp(pre alts[k] post, pm altm[k] postm)
          r = r (r == "" ? "" : "\034") a
          if (over) return t
        }
        return r
      }
      words++; total++; bytes += length(t) + 1
      if (total > 4096 || bytes > 262144) over = 1
      return t
    }
    BEGIN {
      chars = ""
      for (k = 65; k <= 122; k++) chars = chars sprintf("%c", k)
      s = ENVIRON["BX_CMD"]; n = length(s); i = 1; out = ""; wt = ""; wm = ""
      r = code("")
      if (over) exit 3
      printf "%s", r
    }'
}

# Brace expansion runs before every other expansion and makes the words a
# command runs, so `.e{n,x}v` names the file a protected name names. A command
# whose text may hold a brace list or sequence is scanned once more with its
# words expanded, and so is a quoted program a shell runs (`bash -c '...'`),
# which expands its own braces. One that would make too many words to read is
# blocked.
bash_deny_path_scan() {
  bash_deny_path_scan_text "$1"
  dps_status=$?
  [ "$dps_status" -eq 1 ] || return "$dps_status"
  case "$1" in
    *'{'*','*'}'*|*'{'*'..'*'}'*) ;;
    *) return 1 ;;
  esac
  dps_code=
  case "$1" in
    *[\'\"]*) dps_code=$(bash_shell_code_texts "$1") || { producer_signal_mark "$?"; dps_code=; } ;;
  esac
  for dps_text in "$1" ${dps_code:+"$dps_code"}; do
    dps_expanded=$(shell_expand_braces_for_policy "$dps_text")
    case $? in
      0) ;;
      3)
        deny_path_report="brace expansion makes more words than the deny-read path check reads"
        deny_path_regex=
        return 0
        ;;
      *)
        info "$PROGRAM: deny-read-paths brace expansion failed; refusing to allow command"
        exit 2
        ;;
    esac
    [ "$dps_expanded" != "$dps_text" ] || continue
    bash_deny_path_scan_text "$dps_expanded"
    dps_status=$?
    [ "$dps_status" -eq 1 ] && continue
    [ "$dps_status" -ne 0 ] || deny_path_report="$deny_path_report after brace expansion"
    return "$dps_status"
  done
  return 1
}

bash_matches_deny_path() {
  deny_path_report=
  bash_deny_path_scan "$1" || return "$?"
  # $2 is the hook input. It is read for the event workdir only here, once a
  # block is pending. Without a workdir a relative word cannot be placed (the
  # hook's own directory need not be the shell's), and the block stands.
  if [ -z "${2-}" ] || ! exception_workdir_is_here "$2" || bash_reads_as_written "$1"; then
    deny_path_report_print "$1"
    return 0
  fi
  tfx_cmd=$1
  if [ "${AGENT_GUARD_TRACKED_FILE_EXCEPTION-on}" = on ]; then
    tfx_cmd=$(bash_strip_tracked_file_operands "$1") && [ -n "$tfx_cmd" ] || tfx_cmd=$1
  fi
  tfx_text=$(bash_strip_program_text "$tfx_cmd") && [ -n "$tfx_text" ] || tfx_text=$tfx_cmd
  tfx_calls=$(bash_strip_empty_calls "$tfx_text") && [ -n "$tfx_calls" ] && tfx_text=$tfx_calls
  if [ "$tfx_text" != "$1" ]; then
    deny_path_report=
    bash_deny_path_scan "$tfx_text" || return "$?"
  fi
  deny_path_report_print "$1"
  return 0
}

# The literal and shell-expanded passes of bash_deny_path_scan_text over the
# copy of deny_cmd and neutral_cmd with quotes and escapes removed; return 0
# on a match. With $1 set to words, each copy holds one shell word per line
# (shell_dequote_for_policy); otherwise $dequoted is that copy of deny_cmd.
bash_deny_path_dequoted_passes() {
  [ -z "${1-}" ] || dequoted=$(shell_dequote_for_policy "$deny_cmd" "$1")
  bash_matches_deny_path_mode "$dequoted" "literal" && return 0
  dequoted_sx=
  # Only a command with a backslash can hold an escaped glob character.
  case "$neutral_cmd" in
    *\\*) dequoted_sx=$(shell_dequote_escaped_globs_for_policy "$neutral_cmd" "${1-}") || dequoted_sx= ;;
  esac
  if [ -z "$dequoted_sx" ]; then
    dequoted_sx=$dequoted
    if [ "$neutral_cmd" != "$deny_cmd" ]; then
      dequoted_sx=$(shell_dequote_for_policy "$neutral_cmd" "${1-}") || dequoted_sx=
      [ -n "$dequoted_sx" ] || dequoted_sx=$dequoted
    fi
  fi
  bash_matches_deny_path_mode "$dequoted_sx" "shell-expanded"
}

bash_deny_path_scan_text() {
  deny_cmd=$1
  gcb_memo=
  case "$deny_cmd" in *gh*cache*) if gh_cache_builtin "$deny_cmd"; then gcb_memo=1; else gcb_memo=0; fi ;; esac
  case "$deny_cmd" in
    *"\\
"*) deny_cmd=$(shell_join_line_continuations "$deny_cmd") ;;
  esac
  deny_line=$deny_cmd
  deny_pre_jq=
  # Every step in this branch leaves out text it reads as data.
  if ! bash_reads_as_written "$deny_cmd"; then
    deny_cmd=$(bash_strip_heredoc_bodies "$deny_cmd") || producer_signal_mark "$?"
    deny_cmd=$(bash_strip_echo_literal_text "$deny_cmd") || producer_signal_mark "$?"
    # A plain cp, mv or mkdir before a search or message command stands aside
    # as `true` while the two exemptions below decide what is data, and comes
    # back right after them, so its own operands are scanned as written.
    deny_movers=
    if deny_movers=$(bash_file_mover_segments "$deny_cmd") && [ -n "$deny_movers" ]; then
      deny_with_movers=$deny_cmd
      deny_cmd=$(bash_file_mover_swap "$deny_cmd" "$deny_movers" out) \
        || { deny_cmd=$deny_with_movers; deny_movers=; }
    else
      deny_movers=
    fi
    # A failed rewrite keeps the whole command in the scan.
    # The deny-pattern check already stripped the same text (it depends on
    # nothing but the text), so reuse that result.
    if [ "${mv_strip_in+set}" = set ] && [ "$deny_cmd" = "$mv_strip_in" ]; then
      deny_cmd=$mv_strip_out
    else
      deny_stripped=$(bash_strip_message_values "$deny_cmd") && deny_cmd=$deny_stripped || producer_signal_mark "$?"
    fi
    deny_stripped=$(bash_strip_non_read_operands "$deny_cmd") && deny_cmd=$deny_stripped || producer_signal_mark "$?"
    if [ -n "$deny_movers" ]; then
      deny_cmd=$(bash_file_mover_swap "$deny_cmd" "$deny_movers" in) || deny_cmd=$deny_with_movers
    fi
    deny_pre_jq=$deny_cmd
    deny_cmd=$(bash_neutralize_jq_field_names "$deny_cmd") || producer_signal_mark "$?"
    # Kept only when field names were dropped (see the dot-command test there).
    [ "$deny_cmd" != "$deny_pre_jq" ] || deny_pre_jq=
    deny_pre_env=$deny_cmd
    deny_cmd=$(bash_neutralize_jq_env_members "$deny_cmd") || producer_signal_mark "$?"
    # The text before the members were dropped must pass that test too.
    [ "$deny_cmd" = "$deny_pre_env" ] || [ -n "$deny_pre_jq" ] || deny_pre_jq=$deny_pre_env
    deny_cmd=$(bash_neutralize_runtime_globals "$deny_cmd") || producer_signal_mark "$?"
    # The next two steps and bash_strip_allowed_tokens tokenize this text in
    # sibling subshells, so its records and words are computed here, once,
    # under the same conditions those steps compute them.
    [ "$DENY_READ_PATHS_CUSTOM" -eq 1 ] || git_command_records_to "$deny_cmd"
    deny_cmd=$(bash_strip_source_module_prose "$deny_cmd") || producer_signal_mark "$?"
    shell_command_words_to "$deny_cmd"
    deny_cmd=$(bash_strip_exclusion_operands "$deny_cmd") || producer_signal_mark "$?"
  fi
  deny_cmd=$(bash_strip_allowed_tokens "$deny_cmd") || producer_signal_mark "$?"
  bash_matches_deny_path_mode "$deny_cmd" "literal" && return 0
  # Brackets that bash keeps literal are not globs, so both shell-expanded
  # passes read a copy in which they no longer look like bracket expressions.
  # Only a `[` followed by a quote can be a subscript, and only a quoted
  # interpreter, jq or awk program with a glob character can need rewriting, so
  # any other command is scanned as it is and costs no extra process. A failed or empty rewrite
  # scans the original text, never nothing.
  neutral_cmd=$deny_cmd
  neutral_wanted=
  case "$deny_cmd" in
    *'["'*|*"['"*) neutral_wanted=1 ;;
    *"'"*)
      case "$deny_cmd" in
        *python*|*node*|*bun*|*jq*|*awk*)
          case "$deny_cmd" in *'['*|*'*'*|*'?'*) neutral_wanted=1 ;; esac
          ;;
      esac
      ;;
  esac
  if [ -n "$neutral_wanted" ]; then
    neutral_cmd=$(shell_neutralize_quoted_brackets_for_policy "$deny_cmd" "$deny_pre_jq") || neutral_cmd=
    [ -n "$neutral_cmd" ] || neutral_cmd=$deny_cmd
  fi
  bash_matches_deny_path_mode "$neutral_cmd" "shell-expanded" && return 0
  dequoted=$(shell_dequote_for_policy "$deny_cmd")
  [ "$dequoted" = "$deny_cmd" ] && return 1
  if bash_deny_path_dequoted_passes; then
    # The match may run across words. On a line of inert commands, which run
    # none of their words as code (as for echo words, 94S-1712), only a match
    # inside one shell word stands; any other program may join its arguments
    # into code (the e flag of sed, eval), so its line keeps the match. Records
    # that could not be read count as not inert.
    dpd_records=$(git_command_records "$deny_line") && [ -n "$dpd_records" ] \
      && literal_consumers_inert "$dpd_records" || return 0
    bash_deny_path_dequoted_passes words && return 0
    deny_path_report= deny_path_regex=
  fi
  case "$deny_cmd" in *"\$'"*) ;; *) return 1 ;; esac
  decoded=$(shell_decode_ansi_c_for_policy "$deny_cmd")
  bash_matches_deny_path_mode "$decoded" "literal" && return 0
  bash_matches_deny_path_mode "$decoded" "shell-expanded"
}

# A sourced script runs in this shell and may change cwd where no command text
# shows it (`. ./switch.sh; cat env.py`). Look for `.`/`source` where a command
# starts, past assignments and the builtin/command/eval/time/! prefixes.
bash_command_sources_script() (
  set -f
  # A command the tokenizer could not read may source one.
  git_command_records_to "$1" || return 0
  source_records=$GCR_OUT
  old_ifs=$IFS
  IFS='
'
  # shellcheck disable=SC2086
  set -- $source_records
  IFS=$old_ifs

  source_command_start=1
  for source_record in "$@"; do
    case "$source_record" in
      3*) source_command_start=1; continue ;;
    esac
    case "${source_record#?}" in
      ';'|'&&'|'||'|'|') source_command_start=1 ;;
      .|source) [ "$source_command_start" -eq 1 ] && return 0 ;;
      [A-Za-z_]*=*|builtin|command|eval|time|'!') ;;
      *) source_command_start=0 ;;
    esac
  done
  return 1
)

# Classify word $1 of a command whose -C or -D option owner is $2 by how it
# moves the cwd later relative operands resolve against, in cwd_change:
#   cd     the next word is the directory (cd, pushd)
#   next   an option whose next word is the directory
#   value  an option holding the directory, set in cwd_change_value
#   owner  a command whose -C or -D option changes directory
#   any    a change no static word names (popd, chroot, find -execdir)
#   empty  none
# Command names match by file name, options as the whole word: the value of
# `--chdir=/srv/app` or `-C/srv/app` holds a slash. A word that is no option
# but whose file name looks like one stays an unknown change, as before.
bash_cwd_change() {
  cwd_change=
  cwd_change_value=
  case "${1##*/}" in
    cd|pushd) cwd_change=cd; return 0 ;;
    popd|chroot) cwd_change=any; return 0 ;;
    env|tar|git|make|ninja|cmake|sudo|find) cwd_change=owner; return 0 ;;
  esac
  case "$1" in
    -execdir|-execdir=*) cwd_change=any ;;
    --chdir|--directory) cwd_change=next ;;
    --chdir=*|--directory=*)
      cwd_change=value
      cwd_change_value=${1#*=}
      ;;
    -C|-C?*|-D|-D?*)
      case "${1%"${1#-?}"}:$2" in
        -C:env|-C:tar|-C:git|-C:make|-C:ninja|-C:cmake|-D:sudo) ;;
        *) return 0 ;;
      esac
      case "$1" in
        -?) cwd_change=next ;;
        *)
          cwd_change=value
          cwd_change_value=${1#-?}
          ;;
      esac
      ;;
    */*)
      case "${1##*/}" in
        -execdir|-execdir=*|--chdir|--chdir=*|--directory|--directory=*) cwd_change=any ;;
        -C|-C?*) case "$2" in env|tar|git|make|ninja|cmake) cwd_change=any ;; esac ;;
        -D|-D?*) [ "$2" = sudo ] && cwd_change=any ;;
      esac
      ;;
  esac
  return 0
}

# Status 0 when record $1 is an expanded word (kind 1 or 4) given to `echo` or
# `printf` named by a literal word, and its expansions are plain parameter
# references (`$?`, `$NAME`): neither command changes this shell's directory
# or runs an argument as code. A substitution, `${...}` (`${X@P}` runs one),
# or arithmetic may run code that moves or links files, so it stays. Call it
# once per record, in order, with cwd_command_next=1 before the first; it
# answers only when cwd_inert_mode is echo.
cwd_inert_argument() {
  [ "${cwd_inert_mode-}" = echo ] || return 1
  cwd_inert_token=${1#?}
  case "$1" in
    3*) cwd_command_next=1; return 1 ;;
    [04]*)
      case "${cwd_inert_token##*/}" in
        ';'|'&&'|'||'|'|') cwd_command_next=1; return 1 ;;
      esac
      ;;
  esac
  if [ "$cwd_command_next" -eq 1 ]; then
    cwd_command_next=0
    case "$1" in
      0echo|0printf) cwd_inert_command=1 ;;
      *) cwd_inert_command=0 ;;
    esac
    return 1
  fi
  case "$1" in
    [14]*)
      case "$cwd_inert_token" in
        *'$('*|*'${'*|*'$['*|*'`'*|*'$') return 1 ;;
      esac
      [ "$cwd_inert_command" -eq 1 ]
      ;;
    *) return 1 ;;
  esac
}

# A relative template token can be resolved safely only when the command keeps
# the event workdir as its path base. Refuse the exception when shell syntax is
# dynamic or a command can rebase later relative operands (`cd`, `env -C`,
# `find -execdir`, and common `-C`/directory forms), unless
# bash_command_rebase_target can name the single static base. Absolute template
# paths are unaffected because their resolution does not depend on command-local
# cwd. With echo as $2, an expanded argument of echo or printf is not dynamic
# syntax (cwd_inert_argument).
bash_command_may_rebase_relative_paths() (
  set -f
  cwd_inert_mode=${2-}
  bash_command_sources_script "$1" && return 0
  # No records is no cd only when the tokenizer read the command.
  git_command_records_to "$1" || return 0
  cwd_records=$GCR_OUT
  old_ifs=$IFS
  IFS='
'
  # shellcheck disable=SC2086
  set -- $cwd_records
  IFS=$old_ifs

  cwd_option_owner= cwd_command_next=1
  for cwd_record in "$@"; do
    cwd_inert_argument "$cwd_record" && continue
    case "$cwd_record" in
      4';'|4'&&'|4'||'|4'|') cwd_option_owner=; continue ;;
      1*|2*|4*) return 0 ;;
      3*) cwd_option_owner=; continue ;;
    esac
    cwd_token=${cwd_record#?}
    # A quoted word with whitespace may be code that eval or `sh -c` runs
    # later (`eval "cd sub && cat env.py"`); its cwd changes count too. Only
    # blanks split shell words: a blank in a token was quoted in $1, so the
    # token is shorter and the recursion ends. CR, VT and FF split nothing and
    # would re-parse to the same token forever.
    case "$cwd_token" in
      *[' 	']*)
        [ "$cwd_token" != "$1" ] \
          && bash_command_may_rebase_relative_paths "$cwd_token" && return 0
        ;;
    esac
    case "${cwd_token##*/}" in
      ';'|'&&'|'||'|'|') cwd_option_owner=; continue ;;
    esac
    bash_cwd_change "$cwd_token" "$cwd_option_owner"
    case "$cwd_change" in
      owner) cwd_option_owner=${cwd_token##*/} ;;
      ?*) return 0 ;;
    esac
  done
  return 1
)

# Print the one directory a command may rebase relative operands to, for the
# common `cd /repo && git add pkg/env.py` and `git -C /repo add ...` shapes.
# Fail, leaving the caller conservative, unless exactly one cwd change names a
# static target. Callers check a token against the event workdir AND this
# target, so position within the command does not matter, and a wrong guess
# (`git commit -C <rev>`) only adds a base that must also be safe. $2 is as for
# bash_command_may_rebase_relative_paths.
bash_command_rebase_target() (
  set -f
  cwd_inert_mode=${2-}
  bash_command_sources_script "$1" && return 1
  git_command_records_to "$1"
  rebase_records=$GCR_OUT
  old_ifs=$IFS
  IFS='
'
  # shellcheck disable=SC2086
  set -- $rebase_records
  IFS=$old_ifs

  rebase_owner=
  rebase_target=
  rebase_count=0
  rebase_expect= cwd_command_next=1
  for rebase_record in "$@"; do
    cwd_inert_argument "$rebase_record" && continue
    rebase_token=${rebase_record#?}
    case "$rebase_token" in
      *[' 	']*)
        [ "$rebase_token" != "$1" ] \
          && bash_command_may_rebase_relative_paths "$rebase_token" && return 1
        ;;
    esac
    if [ -n "$rebase_expect" ]; then
      case "$rebase_record" in 0*) ;; *) return 1 ;; esac
      # A redirection may sit between the word and its operand (`cd >log sub`).
      case "$rebase_token" in ';'|'&&'|'||'|'|'|*'<'*|*'>'*) return 1 ;; esac
      [ "$rebase_expect" = cd ] && rebase_target_kind=cd || rebase_target_kind=option
      rebase_expect=
      rebase_target=$rebase_token
      rebase_count=$((rebase_count + 1))
      continue
    fi
    case "$rebase_record" in
      4';'|4'&&'|4'||'|4'|') rebase_owner=; continue ;;
      1*|2*|4*) return 1 ;;
      3*) rebase_owner=; continue ;;
    esac
    case "${rebase_token##*/}" in
      ';'|'&&'|'||'|'|') rebase_owner=; continue ;;
    esac
    bash_cwd_change "$rebase_token" "$rebase_owner"
    case "$cwd_change" in
      cd) rebase_expect=cd ;;
      next) rebase_expect=option ;;
      value)
        rebase_target=$cwd_change_value
        rebase_target_kind=option
        rebase_count=$((rebase_count + 1))
        ;;
      owner) rebase_owner=${rebase_token##*/} ;;
      any) return 1 ;;
    esac
  done
  [ -z "$rebase_expect" ] && [ "$rebase_count" -eq 1 ] || return 1
  # Options, tilde and zsh `=` expansion, globs and brace lists are not static.
  case "$rebase_target" in
    ''|[-+=]*|'~'*|*[*?[{]*|*'<'*|*'>'*) return 1 ;;
  esac
  # A bare cd operand may be redirected by CDPATH or cdable_vars, however they
  # were set, and cd resolves `..` logically while realpath resolves the joined
  # token physically. Accept only `/...` or `./...` cd targets without `..`;
  # directory options use chdir() and need neither restriction.
  if [ "$rebase_target_kind" = cd ]; then
    case "$rebase_target" in /*|./*) ;; *) return 1 ;; esac
    case "/$rebase_target/" in */../*) return 1 ;; esac
  fi
  printf '%s' "$rebase_target"
)

# Transparent wrappers that run the command following them; a git commit/push
# behind one of these still stages/commits, so the gate must see through it.
is_noop_wrapper() {
  case "$1" in
    env|command|sudo|nice|nohup|time|xargs) return 0 ;;
    *) return 1 ;;
  esac
}

AG_LIB_VERSION=3.22.1
