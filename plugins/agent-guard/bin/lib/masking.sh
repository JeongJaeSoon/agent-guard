# shellcheck shell=sh
# A code module of bin/agent-guard, which sources it before dispatch: the
# tool-output secret redaction and masking: the leaf framers and detectors,
# known-value and live-probe handling, the redactor runs and conservative
# rewrites, PII masking, mask-file, masked views and the mask rules. Sourcing it
# defines functions and plain initial values only (tests/lib-files.sh). The last
# line names its release.

# Literal splitting avoids regex replacement overhead on control-heavy leaves.
frame_json_string_leaves() {
  jq -rj '
    .. | strings
    | (split("\u001f") | join("\u001f\u001f"))
    | (split("\u001e") | join("\u001f\u001e"))
    | . + "\u001e\n"
  '
}

# Frame one raw plaintext leaf without decoding it as UTF-8. This gives exec's
# byte-oriented assignment pass the same collision-safe transport used for JSON
# leaves while preserving invalid bytes inside a credential value.
frame_plaintext_leaf() {
  LC_ALL=C awk '
    BEGIN {
      boundary = sprintf("%c", 30)
      escape = sprintf("%c", 31)
    }
    NR > 1 { printf "\n" }
    {
      # Both patterns/replacements contain only literal control bytes. Escape
      # US first so the US introduced for RS is not escaped again. Whole-record
      # substitution avoids one interpreted function call/printf per byte.
      gsub(escape, escape escape)
      gsub(boundary, escape boundary)
      printf "%s", $0
    }
    END { printf "%s", boundary }
  '
}

# Recall booster for the most common leak shape: `KEY=value`, `export KEY=value`
# or `KEY: value` dumps whose key name looks secret-bearing. gitleaks misses most
# of these (custom value formats), so emit the VALUE for literal redaction.
#
# Read an RS-delimited, US-escaped leaf stream. Each leaf gets independent
# multiline quote state. Emits JSON-string records by default, or raw framed
# secret records for exec's byte-preserving plaintext pass. Probe modes exit on
# the first non-sanitized assignment key. Framed input modes append ordinary
# byte spans in bulk; control bytes retain the same escape/boundary decoder.
#
# The program reaches awk as a here-document on descriptor 3, not as an
# argument: Linux refuses any single argument over 128 KiB (MAX_ARG_STRLEN),
# and this program is close to that (tests/argv-program-size.sh).
secretish_env_values() {
  record_mode=${1:-json}
  LC_ALL=C awk -v record_mode="$record_mode" -f /dev/fd/3 3<<'AG_SECRETISH_AWK'
    BEGIN {
      # AGENT_GUARD_KEY_NAME_REDACT. Only an unset, empty or exact `off` value
      # keeps the default. Any other value, a typo included, selects the
      # stricter masking by key name (see self_named_reference).
      key_name_redact = ENVIRON["AGENT_GUARD_KEY_NAME_REDACT"]
      key_name_redact = !(key_name_redact == "" || key_name_redact == "off")
      core = "password|passwd|passphrase|db[_-]?pass(word)?|secret|secret[_-]?key|token|refresh[_-]?token|auth[_-]?token|session[_-]?key|api[_-]?key|access[_-]?key|private[_-]?key|signing[_-]?key|encryption[_-]?key|credential|client[_-]?secret|bearer|webhook"
      # Match assignment keys whose secret-bearing term is terminal or carries
      # only a bounded qualifier suffix (AWS_ACCESS_KEY_ID, API_KEY_VALUE,
      # DB_PASSWORD_HASH). An unbounded suffix over-masked metadata keys such
      # as password_policy or token_name; no suffix at all dropped these very
      # common real-credential names. Bare PATH/PWD remain excluded; compound
      # _pat/_pwd keys keep their intended coverage.
      qualifier = "([_-](id|ids|value|val|hash|b64|base64|hex|enc|encrypted|encoded|raw|str|string|pem|cert|json|prod|production|dev|development|staging|stage|test|local|old|new|current|primary|secondary|backup|main|default|[0-9]+))*"
      # What every assignment pattern below holds: text without a match of
      # key_stem has no key, so no pattern built on key matches it.
      key_stem = "(" core "|[_-](pat|pwd))"
      key = "[a-z0-9_.-]*" key_stem qualifier
      # `(` and `[` open an argument or subscript list, so an assignment can
      # begin immediately after one (`wrap(secret_key=<secret>)`). `:` is here
      # for the serialized-log leaf a tool returns as JSON: in a
      # `{"log":"KEY=<value>"}` shape the only thing between the structure and
      # the key is `:`, so without it the whole class went unmatched (#178).
      # It must sit away from `[` in the class — `[:` opens a POSIX character
      # class and makes the whole regex invalid. The value gate
      # below stops treating a whole call expression as a single literal, so a
      # nested assignment has to be reachable on its own to stay masked.
      #
      # `\r` is a delimiter for the same reason it is edge whitespace on the
      # value side: a carriage return separates fields on screen but is not
      # part of either. Without it a CR before the key hid the assignment
      # completely — a curl or pip progress meter, a spinner, or classic-Mac
      # line endings all put one there, and `<meter>\rAPI_KEY=<secret>` leaked
      # in full and did not block at the prompt guard.
      equals_assignment = "(^[+]?|[ \t\r,:{;([])[\"'`]?" key "[\"'`]?[ \t]*="
      # A colon is ambiguous in prose. Accept it at the start of a YAML field,
      # after a JSON/map/argument delimiter, or after plain whitespace (log lines
      # such as `10:00:00 password: hunter2`); the loop below rejects the
      # whitespace form only when the preceding token is a known status word,
      # which marks a prose chain like `error: password: authentication is
      # disabled`.
      colon_assignment = "(^[+]?[ \t\r]*|[,{([][ \t\r]*|[ \t\r])[\"'`]?" key "[\"'`]?[ \t]*:"
      # In the copy scan_line reads, the quoted key of a JSON member whose
      # quotes were escaped inside a JSON string follows the colon and the
      # quote that open that string (`"text":"\"token\": ...`, #628).
      # find_quote_colon looks for it apart, so that a line without one
      # reads exactly as before.
      quote_colon_assignment = ":[\"'`][\"'`]" key "[\"'`][ \t]*:"
      # A colon key at the very start of a JSON string value follows the
      # colon and the quote that open that string
      # (`"text":"password: <secret>"`), the place an `=` key is read from
      # (#178, #657). The same quote right after the delimiter closes the
      # string on an empty value, and that line reads as before. In the copy
      # scan_line reads, the quote there can be an escaped one that opens the
      # value, so the copy takes it and emit_value reads what it holds.
      # find_leaf_colon looks for the key apart, as find_quote_colon does.
      leaf_colon_assignment = ":\"" key "[ \t]*:[ \t]*[^ \t\r\"]"
      leaf_colon_copy_assignment = ":\"" key "[ \t]*:[ \t]*[^ \t\r]"
      # Skipping after ANY colon-terminated token also let real structured log
      # lines through unmasked (`response: api_key: <secret>`), so only these
      # status words justify the skip. Deliberately short: an unlisted label
      # falls through to masking, and a false-positive mask of prose is far
      # cheaper than a displayed secret. Require the status word to stand alone
      # at line start or after whitespace; punctuation-bound suffixes such as
      # `response.error:` / `response/error:` are structured labels and must
      # not suppress masking. Matched against the lowercased line, so `Error:` /
      # `ERROR:` are covered too, including after a timestamp/log prefix.
      status_label = "(^|[ \t\r])(error|warning|info|note|debug|fatal|hint)[ \t]*:$"
      boundary = sprintf("%c", 30)
      escape = sprintf("%c", 31)
      pw_n = split("your my the a an api access auth bearer client app user id key keys pass password secret secrets token tokens value personal private refresh session here", pw_words, " ")
      for (pw_i = 1; pw_i <= pw_n; pw_i++) placeholder_word[pw_words[pw_i]] = 1
      type_n = split("string number boolean bigint symbol unknown any never void object buffer uint8array str int float bool bytes bytearray", type_words, " ")
      for (type_i = 1; type_i <= type_n; type_i++) type_word[type_words[type_i]] = 1
      root_n = split("this self opts options config cfg conf settings props params args ctx context env input data req request state app user process", root_words, " ")
      for (root_i = 1; root_i <= root_n; root_i++) root_word[root_words[root_i]] = 1
      # Subcommand words a credential-retrieval command takes inside `$(...)`.
      # Closed on purpose: any other bare argument may be the literal value.
      sub_n = split("token create get read show print generate new login auth value secret key decrypt export", sub_words, " ")
      for (sub_i = 1; sub_i <= sub_n; sub_i++) subcommand_word[sub_words[sub_i]] = 1
      # Modal and subordinator words that open a prose sentence about a value
      # (`client secret: must be rotated monthly`). Closed on purpose and
      # checked against passphrase wordlists: none is in the EFF large or
      # short lists, and none is a common config value. Words of three letters
      # or fewer, and `cannot`, already pass on their own.
      lead_n = split("must should shall will would might needs when", lead_words, " ")
      for (lead_i = 1; lead_i <= lead_n; lead_i++) prose_lead_word[lead_words[lead_i]] = 1
      # Credential words a key and an identifier can share, compared after
      # case and separators come off (`api_key`, `apiKey` -> `apikey`).
      # The closed list of words an identifier may add to the name of its
      # field (`hashedPassword`, `CredentialSchema`, `Promise<Token>`). Any
      # other word keeps masking, so no run of random letters can pass.
      ident_n = split("schema schemas input inputs output type types value values hash hashed hasher id ids name names strength length field fields ref refs provider providers service manager mgr config cfg options opts props params args state store storage data info dto model entity request req response res payload body encrypted decrypted plain raw new old current next prev previous last first user client server refresh auth http https db database default test mock fake dummy stub expected actual valid invalid is has get set with from to for of by env var file path url uri header headers cookie basic oauth jwt csrf validator validation verify verified generator generated create created update updated reset change confirm confirmation repeat check checker encoder policy rule rules error exception handler helper util utils factory builder context ctx form column attr attribute property prop element component view controller repository repo record row table index count size max min limit expiry expires expiration expired ttl at time date timestamp salt digest cipher algorithm encoded decoded string str text bytes buffer object obj map list array enum class interface struct optional nullable required masked redacted hidden label placeholder hint message msg title description promise async null undefined none nil this self override overrides source target temp tmp local remote global shared base parent child app application system internal external primary secondary ssh tls ssl rsa aws gcp sdk smtp imap ldap sso mfa otp totp proxy xml json html grpc rest api", ident_list, " ")
      for (ident_i = 1; ident_i <= ident_n; ident_i++) ident_word[ident_list[ident_i]] = 1
      # What may stand alone after an operator: a keyword or a builtin type.
      operand_n = split("null undefined none nil true false string str number int integer float bool boolean any unknown never void object optional", operand_list, " ")
      for (ident_i = 1; ident_i <= operand_n; ident_i++) operand_word[operand_list[ident_i]] = 1
      name_stem_n = split("password passwd passphrase secret token credential apikey accesskey privatekey signingkey encryptionkey sessionkey bearer webhook", name_stem, " ")
      # A Hangul syllable, U+AC00 to U+D7A3, as UTF-8 bytes.
      hangul = "(\352[\260-\277][\200-\277]|[\353\354][\200-\277][\200-\277]|\355[\200-\235][\200-\277]|\355\236[\200-\243])"
      # Running text for issue_reference, as UTF-8 bytes. Every printable
      # ASCII character is text: a token in it is told by its shape
      # (token_run), not by a digit or a symbol. A letter outside ASCII is a
      # character of a block that holds a script: U+00C0 to U+1FFF without
      # the two signs of Latin-1, U+2C00 to U+2DFF (Glagolitic to Ethiopic),
      # U+3040 to U+D7FF (kana to Hangul) without the enclosed and squared
      # symbols of U+3200 to U+33FF, the iteration marks of the CJK
      # punctuation block, the CJK ideographs of U+F900 to U+FAFF and of
      # planes 2 and 3, and halfwidth katakana. A mark outside ASCII is
      # visible punctuation or a symbol (P*, Sc, Sk, Sm, So by Unicode 17.0
      # category, and what Unicode has not assigned there): of Latin-1, of
      # U+2010 to U+205E, of the currency, letterlike, arrow, mathematical,
      # technical, box, shape, dingbat and enclosed CJK blocks (U+20A0 to
      # U+20BF, U+2100 to U+214F, U+2190 to U+245F, U+2500 to U+27FF, U+2900
      # to U+2BFF, U+3200 to U+33FF), of the CJK punctuation block with its
      # space, of the fullwidth and halfwidth forms and of the pictographs
      # of U+1F000 to U+1FAFF, each with the variation selector U+FE0F after
      # it or not.
      # Two tables refine the letter blocks by category. wide_not_text is
      # what a block holds besides text: every number (N*), the format
      # characters (Cf), the space (Zs), and the fillers and joiners that
      # show nothing (U+034F, U+115F, U+1160, U+17B4, U+17B5, U+180B to
      # U+180F, U+3164). wide_continues is what only continues a sentence:
      # the punctuation (P*), the combining marks (M*) and the symbols (S*)
      # of the blocks, so no sentence starts with one. A code point the
      # blocks hold that Unicode has not assigned reads as a letter.
      # Anything else outside ASCII is not text: a digit of any other kind
      # (of another script, fullwidth, circled, a fraction), a fullwidth or
      # styled letter, a control or format character, a space other than
      # the ideographic one, a Braille pattern, a letter of a script outside
      # the blocks, a private-use character, and every byte sequence that
      # is not UTF-8.
      wide_letter = "\303[\200-\226\230-\266\270-\277]|[\304-\337][\200-\277]|\340[\240-\277][\200-\277]|\341[\200-\277][\200-\277]|\342[\260-\267][\200-\277]|\343\200[\205\206\261-\265\273\274]|\343[\201-\207\220-\277][\200-\277]|[\344-\354][\200-\277][\200-\277]|\355[\200-\237][\200-\277]|\357[\244-\253][\200-\277]|\357\275[\246-\277]|\357\276[\200-\237]|\360[\240-\277][\200-\277][\200-\277]"
      sentence_mark = "(\302[\241-\251\253\254\256-\261\264\266-\270\273\277]|\303[\227\267]|\342[\207-\220\224-\234\237\244-\257][\200-\277]|\342\200[\220-\247\260-\277]|\342\201[\200-\236]|\342\202[\240-\277]|\342\204[\200\201\203-\206\210\211\224\226-\230\236-\243\245\247\251\256\272\273]|\342\205[\200-\204\212-\215\217]|\342\206[\220-\277]|\342\221[\200-\237]|\342\235[\200-\265]|\342\236[\224-\277]|\343[\213-\217][\200-\277]|\343\200[\200-\204\210-\240\260\266\267\275-\277]|\343\210[\200-\237\252-\277]|\343\211[\200-\207\220\240-\277]|\343\212[\212-\260]|\357\274[\201-\217\232-\240\273-\277]|\357\275[\200\233-\245]|\357\277[\240-\256]|\360\237[\200-\203\205-\253][\200-\277]|\360\237\204[\215-\277])(\357\270\217)?"
      wide_not_text = "\315\217|\330[\200-\205\234]|\331[\240-\251]|\333[\235\260-\271]|\334\217|\337[\200-\211]|\340[\245\251\253\263\267][\246-\257]|\340[\271\273][\220-\231]|\340\242[\220\221]|\340\243\242|\340\247[\246-\257\264-\271]|\340\255[\246-\257\262-\267]|\340\257[\246-\262]|\340\261[\246-\257\270-\276]|\340\265[\230-\236\246-\270]|\340\274[\240-\263]|\341[\202\255][\220-\231]|\341[\252\261][\200-\211\220-\231]|\341\201[\200-\211]|\341\205[\237\240]|\341\215[\251-\274]|\341\232\200|\341\233[\256-\260]|\341\236[\264\265]|\341\237[\240-\251\260-\271]|\341\240[\213-\231]|\341\245[\206-\217]|\341\247[\220-\232]|\341\256[\260-\271]|\342\263\275|\343\205\244|\343\206[\222-\225]|\352[\243\251][\220-\231]|\352\230[\240-\251]|\352\233[\246-\257]|\352\240[\260-\265]|\352\244[\200-\211]|\352\247[\220-\231\260-\271]|\352\257[\260-\271]"
      wide_continues = "\313[\202-\205\222-\237\245-\253\255\257-\277]|\314[\200-\277]|\315[\200-\216\220-\257\265\276]|\316[\204\205\207]|\317\266|\322[\202-\211]|\325[\232-\237]|\326[\211\212\215-\217\221-\277]|\327[\200-\207\263\264]|\330[\206-\233\235-\237]|\331[\213-\237\252-\255\260]|\333[\224\226-\234\236-\244\247-\255\275\276]|\334[\200-\215\221\260-\277]|\335[\200-\212]|\336[\246-\260]|\337[\253-\263\266-\271\275-\277]|\340[\246\250\252\254][\201-\203\274\276\277]|\340\240[\226-\231\233-\243\245-\247\251-\255\260-\276]|\340\241[\231-\233\236]|\340\242[\210\227-\237]|\340\243[\212-\241\243-\277]|\340\244[\200-\203\272-\274\276\277]|\340\245[\200-\217\221-\227\242-\245\260]|\340\247[\200-\204\207\210\213-\215\227\242\243\262\263\272\273\275\276]|\340\251[\200-\202\207\210\213-\215\221\260\261\265\266]|\340\253[\200-\205\207-\211\213-\215\242\243\260\261\272-\277]|\340\255[\200-\204\207\210\213-\215\225-\227\242\243\260]|\340\256[\202\276\277]|\340\257[\200-\202\206-\210\212-\215\227\263-\272]|\340\260[\200-\204\274\276\277]|\340\261[\200-\204\206-\210\212-\215\225\226\242\243\267\277]|\340\262[\201-\204\274\276\277]|\340\263[\200-\204\206-\210\212-\215\225\226\242\243\263]|\340\264[\200-\203\273\274\276\277]|\340\265[\200-\204\206-\210\212-\215\217\227\242\243\271]|\340\266[\201-\203]|\340\267[\212\217-\224\226\230-\237\262-\264]|\340\270[\261\264-\272\277]|\340\271[\207-\217\232\233]|\340\272[\261\264-\274]|\340\273[\210-\216]|\340\274[\201-\237\264-\277]|\340\275[\261-\277]|\340\276[\200-\207\215-\227\231-\274\276\277]|\340\277[\200-\214\216-\232]|\341\200[\253-\276]|\341\201[\212-\217\226-\231\236-\240\242-\244\247-\255\261-\264]|\341\202[\202-\215\217\232-\237]|\341\203\273|\341\215[\235-\250]|\341\216[\220-\231]|\341\220\200|\341\231[\255\256]|\341\232[\233\234]|\341\233[\253-\255]|\341\234[\222-\225\262-\266]|\341\235[\222\223\262\263]|\341\236[\266-\277]|\341\237[\200-\226\230-\233\235]|\341\240[\200-\212]|\341\242[\205\206\251]|\341\244[\240-\253\260-\273]|\341\245[\200\204\205]|\341\247[\236-\277]|\341\250[\227-\233\236\237]|\341\251[\225-\236\240-\274\277]|\341\252[\240-\246\250-\255\260-\277]|\341\253[\200-\235\240-\253]|\341\254[\200-\204\264-\277]|\341\255[\200-\204\216\217\232-\277]|\341\256[\200-\202\241-\255]|\341\257[\246-\263\274-\277]|\341\260[\244-\267\273-\277]|\341\261[\276\277]|\341\263[\200-\207\220-\250\255\264\267-\271]|\341\267[\200-\277]|\341\276[\275\277]|\341\277[\200\201\215-\217\235-\237\255-\257\275\276]|\342\263[\245-\252\257-\261\271-\274\276\277]|\342\265[\260\277]|\342\267[\240-\277]|\343\202[\231-\234\240]|\343\203\273|\343\206[\220\221\226-\237]|\343\207[\200-\245\257]|\344\267[\200-\277]|\352\222[\220-\277]|\352\223[\200-\206\276\277]|\352\230[\215-\217]|\352\231[\257-\276]|\352\232[\236\237]|\352\233[\260-\267]|\352\234[\200-\226\240\241]|\352\236[\211\212]|\352\240[\202\206\213\243-\254\266-\271]|\352\241[\264-\267]|\352\242[\200\201\264-\277]|\352\243[\200-\205\216\217\240-\261\270-\272\274\277]|\352\244[\246-\257]|\352\245[\207-\223\237]|\352\246[\200-\203\263-\277]|\352\247[\200-\215\236\237\245]|\352\250[\251-\266]|\352\251[\203\214\215\234-\237\267-\271\273-\275]|\352\252[\260\262-\264\267\270\276\277]|\352\253[\201\236\237\253-\261\265\266]|\352\255[\233\252\253]|\352\257[\243-\255]"
      starts_with_mark = "^(" wide_continues ")"
      issue_glued = "^(" wide_letter ")(" wide_letter "|[!-~]|" sentence_mark ")*$"
      issue_sentence = "^[0-9]*(" wide_letter "|[A-Za-z])(" wide_letter "|[\t -~]|" sentence_mark ")*$"
      issue_rest = "^(" wide_letter "|[\t -~]|" sentence_mark ")*$"
      # A generated passphrase is four to seven words of letters, so English
      # text after an exempt token reads as prose from this many words on.
      prose_tail_words = 8
      # An empty secret key standing as a word (`API_KEY=`, `client_secret:`):
      # parts of letters before the secret-bearing term, no qualifier after.
      empty_key = "^(([a-z]+[_.-])*(" core ")|([a-z]+[_.-])+(pat|pwd))[=:]$"
    }
    function quoted_end(raw, quote, i, slash_count, ch) {
      slash_count = 0
      for (i = 1; i <= length(raw); i++) {
        ch = substr(raw, i, 1)
        if (ch == "\\") {
          slash_count++
          continue
        }
        if (ch == quote && slash_count % 2 == 0) return i
        slash_count = 0
      }
      return 0
    }
    # A gsub replacement that holds a backslash differs between awks:
    # mawk 1.3.4 20200120 left a quote after a backslash unescaped. So a
    # value that holds a backslash is escaped one character at a time.
    function json_escape(value, i, ch, replacement) {
      if (index(value, "\\"))
        value = escape_each(escape_each(value, "\\"), "\"")
      else
        gsub(/"/, "\\\"", value)
      for (i = 1; i < 32; i++) {
        ch = sprintf("%c", i)
        replacement = sprintf("\\u%04x", i)
        gsub(ch, replacement, value)
      }
      return value
    }
    # value with a backslash put before each ch.
    function escape_each(value, ch,   out, i) {
      out = ""
      while ((i = index(value, ch)) > 0) {
        out = out substr(value, 1, i - 1) "\\" ch
        value = substr(value, i + 1)
      }
      return out value
    }
    function emit_framed(value, tag, i, ch) {
      printf "%s", tag
      for (i = 1; i <= length(value); i++) {
        ch = substr(value, i, 1)
        if (ch == escape) printf "%s%s", escape, escape
        else if (ch == boundary) printf "%s%s", escape, boundary
        else printf "%s", ch
      }
      printf "%s", boundary
    }
    function already_redacted(value, marker, tail, i, ch) {
      marker = "[REDACTED]"
      if (substr(value, 1, length(marker)) != marker) return 0
      tail = substr(value, length(marker) + 1)
      for (i = 1; i <= length(tail); i++) {
        ch = substr(tail, i, 1)
        if (ch != "}" && ch != "]" && ch != ")") return 0
      }
      return 1
    }
    # scan_line deliberately re-scans inside a quoted value after emit_secret
    # records that wider literal. A short inner assignment can then produce a
    # contextual mapping whose value span is the SAME occurrence already
    # covered by the outer secret. Applying it first strands the inner key
    # prefix. Suppress only that scanner occurrence; an identical short value
    # elsewhere still needs its own contextual mapping and must remain emitted.
    # text as the line had it, where text starts at position pos of the copy
    # scan_line reads: each quote the copy unescaped gets its backslash back.
    function line_text(text, pos,   out, i) {
      out = ""
      while ((i = index(text, "\"")) > 0) {
        out = out substr(text, 1, i - 1) \
          (((pos + i - 1) in copy_escaped) ? "\\\"" : "\"")
        pos += i
        text = substr(text, i + 1)
      }
      return out text
    }
    function emit_mapping(literal, replacement, value_start, value_length, \
                          source, prefix_length,   offset, begin, tail) {
      if (main_reading) {
        dry_found = 1
        return
      }
      # A mapping the copy scan_line reads made must match the line as it
      # was, so each quote the copy unescaped gets its backslash back. One
      # whose place in the copy is unknown is dropped.
      if (copy_reading && index(literal, "\"")) {
        offset = length(copy_line) - length(source)
        if (offset < 0 || substr(copy_line, offset + 1) != source) return
        begin = offset + value_start - prefix_length
        tail = length(replacement) - prefix_length - length("[REDACTED]")
        replacement = line_text(substr(literal, 1, prefix_length), begin) \
          "[REDACTED]" \
          line_text(substr(literal, length(literal) - tail + 1), \
                    begin + length(literal) - tail)
        literal = line_text(literal, begin)
      }
      if (line_seen("L" literal "\n" replacement)) return
      if (record_mode == "probe" || record_mode == "probe_raw") {
        if (!probe_found) print "x"
        probe_found = 1
      } else if (rescan_cover_end > 0 \
                 && value_start >= rescan_cover_start \
                 && value_start + value_length - 1 <= rescan_cover_end) {
        return
      } else if (record_mode == "framed") {
        emit_framed(literal, "L")
        emit_framed(replacement, "R")
      } else {
        print "{\"literal\":\"" json_escape(literal) \
          "\",\"replacement\":\"" json_escape(replacement) \
          "\",\"contextual\":true}"
      }
    }
    # A multiline capture keeps the newline that separated the label from the
    # value, so the global literal is `<newline><secret>` and a BARE recurrence
    # of the credential later in the output does not match it. Emit the trimmed
    # token as a second record so global masking still reaches those.
    # A guarded capture that fails the shape test must not be DISCARDED: it has
    # absorbed every following line of the leaf, and throwing that away drops
    # the assignments inside it. A status label whose value opens a quote that
    # never closes — an apostrophe in ordinary prose is enough — made every real
    # assignment on the lines below it stop masking, and stopped the prompt
    # guard blocking the same text. An earlier fix reached those lines because
    # the status label took an unconditional skip; the deferral has to reach
    # them too, so re-scan what was absorbed as ordinary input.
    #
    # guard_rescan makes that single-pass: during a re-scan the status path
    # falls back to the old skip instead of opening another capture, so this
    # cannot nest or loop.
    function guard_rescan_leaf(v, saved_tail, saved_source) {
      open_quote = ""
      open_value = ""
      open_guard = 0
      if (guard_rescan) return
      guard_rescan = 1
      # The capture began after an opening quote, so its first line does not
      # start a physical line (see key_line_start in scan_line).
      rescan_head = 1
      # The re-scan is a leaf of its own; the lines below the current one
      # still follow it once it returns.
      saved_tail = leaf_tail
      saved_source = key_scan_source
      scan_leaf(v)
      leaf_tail = saved_tail
      key_scan_source = saved_source
      rescan_head = 0
      guard_rescan = 0
    }
    # `\r` counts as edge whitespace: scan_leaf splits on `\n` and keeps the
    # preceding `\r`, so CRLF output left a carriage return glued to the value.
    # The capture then recorded `\r\n<secret>` as its literal and a bare
    # recurrence of the credential further down matched nothing.
    function edge_trim(v) {
      sub(/^[ \t\r\n]+/, "", v)
      sub(/[ \t\r\n]+$/, "", v)
      return v
    }
    # The benign checks below judge a value by its core: prose wraps a value
    # in backticks or quotes, follows it with a comma, or glues on a Korean
    # particle (`<token>`,`, `enabled가`). Only those come off, so a real
    # suffix (`true비밀`, `disabled.`, `dummy_password!`) still masks. Only the
    # judgement uses the core; an emitted literal keeps the full token.
    function prose_core(value, v) {
      v = tolower(edge_trim(value))
      sub(/[`'",]+$/, "", v)
      sub(/(가|이|은|는|을|를|의|도|에|에서|로|으로|와|과|만)$/, "", v)
      return v
    }
    # Keep the assignment heuristic aligned with the narrow, human-readable
    # documentation placeholders in gitleaks.toml. Match the complete core
    # only: decorated values and secrets that merely contain one of these
    # words must retain independent protection from the heuristic.
    # agent_guard_redacted is the word AGENT_GUARD_WRITE_SECRET_MODE=suggest
    # shows in place of a found value.
    function obvious_word_placeholder(value, v) {
      v = prose_core(value)
      return v ~ /^(example|dummy)[_-]?(token|key|secret|password)$/ \
          || v ~ /^not[-_ ]?a[-_ ]?real[-_ ]?(token|key|secret|password)$/ \
          || v ~ /^(redacted|value|agent_guard_redacted)$/ \
          || your_here_placeholder(v) \
          || angle_placeholder(v)
    }
    # A sample config writes `your-client-secret-here` or `your_api_key_here`
    # for a value to fill in. Every word between `your` and `here` must be a
    # known placeholder word, as in angle_placeholder, so a real value inside
    # the frame (`your-<value>-here`) or an unlisted word still masks.
    function your_here_placeholder(v, n, i, words) {
      if (v !~ /^your([-_][a-z]+)+[-_]here$/) return 0
      n = split(v, words, /[-_]/)
      for (i = 2; i < n; i++)
        if (!(words[i] in placeholder_word)) return 0
      return 1
    }
    # Heuristic only, gitleaks has no rule that matches it: `<token>` and
    # `<your-api-key>` stand for a value in prose. Every word must be a known
    # placeholder word, so an arbitrary word or passphrase in angle brackets
    # (`<correct-horse-battery>`) still masks.
    # A name before a placeholder noun (`<acme-pat>`) is still a placeholder:
    # the last word says it stands for a value. A phrase that ends in any other
    # word stays caught.
    function angle_placeholder(v, n, words) {
      if (v !~ /^<[a-z][a-z_ .-]*>$/) return 0
      n = split(substr(v, 2, length(v) - 2), words, /[-_ .]+/)
      if (n > 1 && words[n] ~ /^(pat|token|key|secret|password)$/) return 1
      return angle_placeholder_words(v)
    }
    # The stricter half of angle_placeholder: every word is a known
    # placeholder word. An unquoted `<your key>` is judged by this alone (see
    # emit_value), so a spaced phrase that merely ends in a placeholder noun
    # (`<correct horse key>`) is not exempted on the strength of that noun.
    function angle_placeholder_words(v, n, i, words) {
      if (v !~ /^<[a-z][a-z_ .-]*>$/) return 0
      n = split(substr(v, 2, length(v) - 2), words, /[-_ .]+/)
      for (i = 1; i <= n; i++)
        if (!(words[i] in placeholder_word)) return 0
      return n > 0
    }
    # A word without the quotes, brackets and punctuation on its edges.
    function word_core(w) {
      sub(/^[]`'"()[{}<>,.;:!?]+/, "", w)
      sub(/[]`'"()[{}<>,.;:!?]+$/, "", w)
      return w
    }
    # What prose puts around a word, for the checks that let a word read as
    # prose: one opening bracket or quote before it, and one closing one and
    # one sentence mark after it, in either order. Any other mark stays part
    # of the word, so a password with a symbol at its edge, or wrapped in
    # two brackets, is not a word of letters.
    function edge_core(w) {
      sub(/^[[(`'"{<]/, "", w)
      if (!sub(/[]`'")}>][.,;:]$/, "", w) && !sub(/[.,;:][]`'")}>]$/, "", w))
        sub(/[]`'")}>.,;:]$/, "", w)
      return w
    }
    # A word that could itself be a value: its core is credential shaped or
    # holds a run of ten digits, the numeric-secret test route_reference
    # uses.
    # Below the six characters credential_shaped needs, a short password of
    # letters and digits is still the value the old reading took.
    function value_word(w) {
      w = word_core(w)
      return credential_shaped(w) \
          || w ~ /[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]/ \
          || (length(w) >= 4 && w ~ /^[A-Za-z0-9]+$/ \
              && (w ~ /[0-9][A-Za-z]/ || w ~ /[A-Za-z][0-9]/))
    }
    # Whether text marks itself as prose about a value rather than a
    # passphrase: it holds a Korean word, or every word is from the
    # placeholder vocabulary or names an empty value (`your key here`,
    # `empty`). Any other English word, short or common, can be one word of
    # a generated passphrase, so it does not mark prose (#587).
    #
    # Residual, accepted: a passphrase that holds a Hangul word reads as
    # prose.
    function note_marked(text, n, words, i, w, hangul_word, other_word) {
      n = split(text, words, /[ \t\r]+/)
      hangul_word = 0
      other_word = 0
      for (i = 1; i <= n; i++) {
        w = tolower(edge_core(words[i]))
        if (w == "") continue
        if (w ~ hangul) hangul_word = 1
        else if (!(w in placeholder_word) && w !~ /^(empty|unset|blank)$/)
          other_word = 1
      }
      return hangul_word || !other_word
    }
    # The number of words in text, or -1 when any of them is a value word.
    # Punctuation alone, such as a list marker, is not a word.
    function prose_words(text, n, words, i, count) {
      n = split(text, words, /[ \t\r\n]+/)
      count = 0
      for (i = 1; i <= n; i++) {
        if (value_word(words[i])) return -1
        if (words[i] ~ /[A-Za-z0-9\200-\377]/) count++
      }
      return count
    }
    # prose_words for the text the old reading took whole as the value (a
    # closed-key span, a note, a sentence) and for the text after an exempt
    # token. Beyond the value words, every word must be a word of Latin
    # letters or Hangul syllables, a short dotted version (`3.13.0`) or a
    # short issue reference (`#587`); a mark standing alone is not a word.
    # So a password of digits, symbols, path characters or another script
    # keeps the old reading however short, and so does a hyphenated or
    # apostrophised word, which a passphrase can be as well.
    #
    # Residual, accepted: a secret shaped exactly like a short dotted
    # version or a short issue reference reads as prose there, and so do a
    # value of letters only with one sentence mark at its end (`word,`),
    # as a short password of letters does, and a value shaped like a path
    # whose parts are letters only (`word/word`).
    function span_words(text, n, words, i, w, k, count) {
      n = split(text, words, /[ \t\r\n]+/)
      count = 0
      for (i = 1; i <= n; i++) {
        # split leaves an empty field before leading whitespace.
        if (words[i] == "") continue
        if (value_word(words[i])) return -1
        if (prose_mark(words[i])) continue
        # The mask marker itself, as a document shows a masked result: one
        # quote or bracket around it, then sentence marks or a Korean
        # particle. It holds no value.
        k = words[i]
        sub(/^[(`'"{<]/, "", k)
        if (substr(k, 1, 10) == "[REDACTED]") {
          k = substr(k, 11)
          sub(/^[])`'"}>]/, "", k)
          sub(/^[.,;:!?]+/, "", k)
          if (k == "" || k ~ ("^(" hangul ")+$")) continue
        }
        # An empty secret key of its own (`API_KEY=`, a key on a line
        # below): the scan reads that key when it reaches it, with its own
        # exemption.
        k = words[i]
        sub(/^[[(`'"{<]/, "", k)
        sub(/[]`'")}>]$/, "", k)
        if (tolower(k) ~ empty_key) continue
        # A secret key with its own delimiter, where the scan reads one, is an
        # assignment of its own: the scan reaches it and judges its value by
        # that key, as emit_value_words leaves it.
        if (tolower(words[i]) ~ ("^[,:;{([]?[\"'`]?" key "[\"'`]?[=:]")) continue
        w = edge_core(words[i])
        if (w == "") return -1
        count++
        if (w ~ ("^([A-Za-z]|" hangul ")+$")) {
          # A word set off by a quote or a bracket (`(value)`, `"value",`)
          # can be a value quoted in the prose, so of those only a Korean
          # word, or a short word as in the residual above, reads as prose.
          if (words[i] ~ /[][(){}<>`'"]/ && w !~ hangul && length(w) > 6)
            return -1
          continue
        }
        # A source path or locator (`tests/run.sh`, `src/db.ts:12`): parts
        # of letters split by a slash, a dot or a hyphen, with a slash or a
        # dot among them. Digits appear only in a line and column at the
        # end, or in a known file extension.
        if (w ~ /[\/.]/ \
            && w ~ /^(\.\.?\/|\/)?[A-Za-z]+([\/.-][A-Za-z]+)*(\.(mp3|mp4|sha256|x509))?(:[0-9]+(:[0-9]+)?)?$/)
          continue
        # Three or four parts of one to three digits, or a number sign and
        # one to six digits; edge_core has already cut closing marks off.
        if (w ~ /^v?[0-9][0-9]?[0-9]?\.[0-9][0-9]?[0-9]?\.[0-9][0-9]?[0-9]?(\.[0-9][0-9]?[0-9]?)?$/) continue
        if (w ~ /^#[0-9][0-9]?[0-9]?[0-9]?[0-9]?[0-9]?$/) continue
        return -1
      }
      return count
    }
    # A mark that stands as a word of its own in prose: a single dash, a
    # bullet or an ellipsis. Any other run of symbols can be a value.
    function prose_mark(w) {
      return w == "-" || w == "*" || w == "..." \
          || w == "\342\200\223" || w == "\342\200\224" \
          || w == "\342\200\242" || w == "\342\200\246"
    }
    # Record the value words of text. Called only once the line has already
    # recorded a value of its own, so it masks more of a line that is masked
    # anyway and never blocks a line that passed. The value already recorded
    # and a key with the word after it are left out: the scan records those
    # itself when it reaches them.
    function emit_value_words(text, recorded, n, words, i, owned) {
      if (text == "") return
      n = split(text, words, /[ \t\r\n]+/)
      owned = 0
      for (i = 1; i <= n; i++) {
        if (tolower(words[i]) ~ ("^[[(`'\"{<]*" key "[\"'`]?[=:]")) {
          owned = (tolower(words[i]) ~ /[=:]$/)
          continue
        }
        if (owned) {
          owned = 0
          continue
        }
        if (value_word(words[i]) && word_core(words[i]) != recorded)
          emit_secret(word_core(words[i]))
      }
    }
    # text, and the lines below it in the leaf when a backquote is still open
    # at the end of the line: a code span the line leaves open closes on a
    # line below, and a value may stand inside it or right after it. The
    # reading that recorded the value may have paired that backquote with
    # another one, so the whole line is counted. A prompt is blocked for the
    # value already recorded, so only the masked output needs this (#847
    # reads the lines below the same way for a refused key span).
    function open_span_tail(text) {
      if (index(text, "\n") || gsub(/`/, "`", key_scan_source) % 2 == 0)
        return text
      return text "\n" leaf_tail
    }
    # A value ends where it is closed off from what follows: at the end of
    # the line, before a space or a tab, or after closing punctuation or a
    # Korean particle glued to it that is followed by one of those. A lone
    # carriage return counts only as the end of a CRLF line. Anything else
    # glued on (`,<value>`, `\r<value>`) belongs to the value.
    function closed_off(after, rest, ch) {
      rest = after
      if (match(rest, /^([,.;:)!?]|[\352-\355][\200-\277][\200-\277])+/))
        rest = substr(rest, RLENGTH + 1)
      ch = substr(rest, 1, 1)
      return rest == "" || rest == "\r" || ch == " " || ch == "\t"
    }
    # Whether the old reading takes a value from tail once the exempt token
    # before it is gone, so that tail follows the key and delimiter
    # directly. Every exemption is off and nothing is recorded: the probe
    # only notes that a record, or a quote left open, would have been made.
    function main_value(assignment, tail, \
                        s_quote, s_open, s_guard, s_span, s_start, s_end, \
                        s_strip, s_rstart, s_rlength, found) {
      s_quote = open_quote
      s_open = open_value
      s_guard = open_guard
      s_span = refused_span
      s_start = next_rescan_cover_start
      s_end = next_rescan_cover_end
      s_strip = strip_quote
      s_rstart = RSTART
      s_rlength = RLENGTH
      open_quote = ""
      main_reading = 1
      dry_found = 0
      emit_value(assignment tail, length(assignment) + 1, assignment, 0)
      found = dry_found || open_quote != ""
      main_reading = 0
      open_quote = s_quote
      open_value = s_open
      open_guard = s_guard
      refused_span = s_span
      next_rescan_cover_start = s_start
      next_rescan_cover_end = s_end
      strip_quote = s_strip
      RSTART = s_rstart
      RLENGTH = s_rlength
      return found
    }
    # Whether a value may follow an exempt token. The old reading took the
    # token as the value and blocked the prompt, which also covered anything
    # after it, so: text glued to the token is read as the old reading
    # would read it once the token is gone, and the rest of the line and the
    # lines below it in the leaf must each be prose_tail.
    function exempt_tail(assignment, tail, glued) {
      # One quote or bracket that closes around the token (a code span, a
      # note) comes off first: the old reading would not open a value there.
      # A second closer is not prose.
      glued = tail
      sub(/^[]`'")}>]/, "", glued)
      if (glued ~ /^[]`'")}>]/) return 1
      if (glued ~ /^[^ \t\r]/ && main_value(assignment, glued)) return 1
      return !prose_tail(glued) || !prose_tail(leaf_tail)
    }
    # Whether text after an exempt token, on its line or on the lines below,
    # is prose: no word fails span_words, and it holds a Korean word, at
    # least prose_tail_words words of letters, or no word of letters at all
    # (`#587`). A shorter English run can be a generated passphrase, so it
    # keeps the old reading.
    function prose_tail(text, letters) {
      if (span_words(text) < 0) return 0
      letters = prose_letters(text)
      return letters <= 0 || letters >= prose_tail_words
    }
    # -1 for text with a Korean word, else its count of words of letters.
    function prose_letters(text,   n, words, i, w, letters) {
      n = split(text, words, /[ \t\r\n]+/)
      letters = 0
      for (i = 1; i <= n; i++) {
        w = edge_core(words[i])
        if (w ~ hangul) return -1
        if (w ~ /^[A-Za-z]+$/) letters++
      }
      return letters
    }
    # A quote right after the delimiter can close a quote that opened before
    # the key instead of opening a value: `` `API_KEY=` is read at ... ``,
    # or a single-quoted `webhook secret:` before Korean prose. Reading it
    # as an opening quote made the
    # rest of the leaf, or the text up to the next such quote, the value.
    #
    # That reading also protected a value after the empty key, on its line or
    # a later one, so the empty reading needs: the same quote open before the
    # key, an odd number of times with its last one starting a word; no quote
    # closing the key; nothing glued to the closing quote; and no value word
    # or lone word from it through the line, or when the line has no other,
    # up to the next such quote in the leaf (or its end). Otherwise the old
    # reading stays, judged by prose_capture. Raw exec probes see one line,
    # so they keep it.
    #
    # Residual, accepted: a short all-lowercase password written after the
    # closed key among other words reads as prose, as credential_shaped
    # already accepts on the status-label path.
    function closed_key_quote(source, start, assignment, raw, quote, \
                              after, span, q, n, before, rest) {
      if (record_mode == "probe_raw") return 0
      if (assignment ~ /["'`][ \t]*[:=]$/) return 0
      # source is a tail of key_scan_source, so this is all of the line
      # before the value, not only the text after the last assignment.
      before = substr(key_scan_source, 1, \
                      length(key_scan_source) - length(source) + start - 1)
      # An apostrophe inside an English word is not a quote; the same length
      # keeps the positions. A quote glued to Korean text still counts.
      if (quote == "'")
        gsub(/[A-Za-z0-9]'[A-Za-z0-9]/, "a_a", before)
      if (!match(before, quote "[^" quote "]*$")) return 0
      span = substr(before, RSTART + 1)
      if (RSTART > 1 && substr(before, RSTART - 1, 1) !~ /[ \t([{*>]/) return 0
      if (gsub(quote, quote, before) % 2 == 0) return 0
      after = substr(raw, 2)
      if (!closed_off(after)) return 0
      # A code span that holds only a name and its equals sign, on a line
      # that then says it is empty (#655), is an empty value, and the lines
      # below are not read as its value.
      if (quote == "`" && span ~ /^[A-Za-z_][A-Za-z0-9_]*=$/ \
          && empty_statement(after))
        return 1
      # Sentence marks glued to the closing quote end the sentence the span
      # sits in, as closed_off read them; they are not a word.
      rest = after
      sub(/^[,.;:)!?]+/, "", rest)
      n = span_words(rest)
      # The old reading may take only the text up to the next quote; the
      # value words after it are masked along with it.
      if (n < 0 || exempt_tail(assignment, rest)) {
        span_refused = 1
        refused_span = after
        # The lines below hold value words of this span only when a quote on
        # this line is still open at its end.
        if (gsub(quote, quote, after) % 2) refused_span = after "\n" leaf_tail
        return 0
      }
      return n == 0 || n > 1
    }
    # Whether the rest of a line after an empty code span says the span is
    # empty and holds nothing else: every word is a sentence mark, a
    # connective (`and`, `or`, `then`), another empty code span, or a word for
    # an empty value (`empty`, `unset`, `blank`, `nothing`), and the last
    # word is one of the last kind. The name in another span is letters and
    # underscores and not a value word, so a value written as a name stays a
    # value. Any other word, or a line that ends on a connective, keeps the
    # old reading (#655).
    #
    # Residual, accepted: a value that stands on a line below such a line
    # with no key of its own is not read as the value of the empty span.
    function empty_statement(text, n, words, i, w, last, name) {
      n = split(text, words, /[ \t\r]+/)
      last = 0
      for (i = 1; i <= n; i++) {
        w = tolower(words[i])
        sub(/^[(]/, "", w)
        sub(/[,.;:!?)]+$/, "", w)
        if (w == "") continue
        if (w ~ /^(empty|unset|blank|nothing)$/) {
          last = 1
          continue
        }
        last = 0
        if (w ~ /^(and|or|then)$/) continue
        if (w !~ /^`[a-z_]+=`$/) return 0
        name = words[i]
        gsub(/^[(]?`|=`.*$/, "", name)
        if (value_word(name)) return 0
      }
      return last
    }
    # A note in brackets or parentheses after `=` that says the value is not
    # there: `API_KEY= [none]`, `API_KEY= (not set here, the deploy step
    # injects it)`. A single word inside passes when the bare word would
    # (`none`, `required`, `redacted`) or says the value is empty (`empty`,
    # `unset`, `blank`). Several words need a space after `=`, since
    # `NAME=(a b)` is a shell array, and pass when none is a value word and
    # note_marked finds one, so a bracketed passphrase stays a value.
    #
    # The old reading took the first word of the note as the value and
    # blocked the whole prompt, which also covered a value after the note.
    # So nothing may be glued to the closer, and the rest of the line and the
    # lines below may hold no value (exempt_tail). When one does, the old reading
    # stands and refused_span carries the text so its value words are
    # masked as well. Raw exec probes cannot see the next line and keep the
    # old reading.
    function empty_note(assignment, leading, raw, \
                        opener, closer, e, inner, after, marked) {
      if (main_reading || record_mode == "probe_raw" || assignment !~ /=$/)
        return 0
      opener = substr(raw, 1, 1)
      if (opener == "(") closer = ")"
      else if (opener == "[") closer = "]"
      else return 0
      e = index(raw, closer)
      if (e < 3) return 0
      inner = substr(raw, 2, e - 2)
      if (inner ~ /[][()]/ || inner ~ /^[ \t]/) return 0
      marked = 1
      if (inner ~ /[ \t]/) {
        if (leading == "") return 0
        marked = note_marked(inner)
      } else if (!(config_literal(inner) || prose_status_word(inner) \
                   || obvious_word_placeholder(inner) \
                   || masked_placeholder(inner) \
                   || tolower(inner) ~ /^(empty|unset|blank)$/)) {
        return 0
      }
      after = substr(raw, e + 1)
      if (marked && closed_off(after) && span_words(inner) >= 0 \
          && !exempt_tail(assignment, after))
        return 1
      refused_span = raw "\n" leaf_tail
      return 0
    }
    # A sentence after an unquoted key, a colon and a space
    # (`webhook secret: will be set by the deploy job`, `secret: 배포 단계에서
    # 넣는다 나중에`) is not a value. It needs three or more words, and
    # note_marked must find it marked: a Korean word, or only placeholder
    # words. An English sentence of other words blocks as it did before
    # #587, since a passphrase is such a sentence. A value
    # word anywhere on the rest of the line, a quoted key, a flow mapping or
    # argument list (`{key: ...}`) and a `#` or `//` comment keep the old
    # reading as well; a comment marks a config line whose first word is the
    # value (`password: <word> # it is set`).
    #
    # Residual, accepted: a short all-lowercase password followed by such a
    # sentence (`password: <word> is the default`) reads as prose.
    function prose_sentence(assignment, leading, raw, \
                            n, words, i, w, count, marker, found) {
      if (main_reading || assignment !~ /:$/ || assignment ~ /["'`]/) return 0
      if (substr(assignment, 1, 1) ~ /[,{([]/) return 0
      if (substr(leading, 1, 1) != " ") return 0
      n = split(raw, words, /[ \t\r]+/)
      count = 0
      marker = 0
      found = 0
      for (i = 1; i <= n; i++) {
        w = words[i]
        if (w ~ /^#/ || w == "//") return 0
        if (value_word(w)) found = 1
        # A word holds a Latin letter or a Hangul syllable; a number, a
        # dash or another symbol on its own is not one.
        if (w !~ /[A-Za-z\352-\355]/) continue
        count++
      }
      if (count < 3) return 0
      marker = note_marked(raw)
      # Not prose: the old reading takes the first word, and the value words
      # after it are masked along with it.
      if (!marker) {
        refused_span = raw
        return 0
      }
      # The first word is what the old reading takes as the value, so it
      # must be a word of letters: a password of digits or symbols, however
      # short, keeps that reading, which leaves the residual below.
      if (edge_core(words[1]) !~ ("^([A-Za-z]|" hangul ")+$")) found = 1
      # Every other word as in a closed-key span: a password of digits or
      # symbols later in the sentence keeps the old reading too.
      if (span_words(raw) < 0) found = 1
      # A sentence but for its value words: those are masked along with the
      # first word the old reading takes.
      if (found || exempt_tail(assignment, "")) {
        refused_span = raw "\n" leaf_tail
        return 0
      }
      return 1
    }
    # An angle-bracketed value with whitespace inside (`<set in deployment>`)
    # is a placeholder: brackets with a space inside stand for a phrase, not a
    # value. Accepted trade-off: a passphrase of plain words in angle brackets
    # (`<correct horse battery>`) passes. A word that could itself be a value
    # (prose_words: credential shaped, ten digits) keeps the value reading, as
    # does any angle value without a space. Only a quoted value can hold
    # Korean here; the unquoted span is ASCII.
    function spaced_angle(v) {
      if (main_reading) return 0
      if (v !~ /^<[A-Za-z\352-\355][A-Za-z0-9_ \t.\200-\277\352-\355-]*>$/ \
          || v !~ /[ \t]/)
        return 0
      return prose_words(substr(v, 2, length(v) - 2)) >= 0
    }
    # A markdown label such as `**Repo secret**: **cannot verify**` has a
    # secret-bearing key and a status word for a value. Whole core only, after
    # the emphasis marks come off, so `cannot123` still masks.
    function prose_status_word(value, v) {
      v = prose_core(value)
      sub(/^[*_]+/, "", v)
      sub(/[*_]+$/, "", v)
      return v ~ /^(cannot|unknown|missing|present|deleted|required|optional|n\/a)$/
    }
    # A boolean or null under a secret-bearing key (`api_token: true`) is a
    # config flag, not a credential. Emitting it made the word a global
    # literal, so every `true`/`false` in the same response was masked, and
    # the prompt guard blocked a prompt that only described such a config.
    # Whole core only, so `trueX1...` still masks.
    function config_literal(value) {
      return prose_core(value) ~ /^(true|false|yes|no|on|off|null|nil|none|undefined|enabled|disabled)$/
    }
    # A key-file path (`/run/secrets/api_token`, `~/.config/app/token`) says
    # where the value is read from. An absolute path starts at a filesystem
    # root directory, so a
    # password that only starts with a slash keeps masking, and a segment
    # that could itself be a value (`/run/secrets/<random>`) keeps masking.
    # A value to fill in that gitleaks.toml does not list: `your` and
    # placeholder words (`your-token`, `your_api_key`). An x run is a
    # lookalike that keeps masking (#235). Judged
    # in emit_value with path_tail, so a value after it still blocks.
    function fill_in_placeholder(value, v, n, i, words) {
      v = prose_core(value)
      if (v !~ /^your([-_][a-z]+)+$/) return 0
      n = split(v, words, /[-_]/)
      for (i = 2; i <= n; i++) if (!(words[i] in placeholder_word)) return 0
      return 1
    }
    # exempt_tail for the text after a key-file path or a fill-in placeholder,
    # with the bare fence lines that close a markdown code block left out:
    # such a value is usually quoted in one, and a bare fence holds no value.
    function path_tail(assignment, tail, saved, n, lines, i, kept, found) {
      saved = leaf_tail
      kept = ""
      n = split(leaf_tail, lines, "\n")
      for (i = 1; i <= n; i++)
        # Only a bare fence: a word after it can be a value.
        if (lines[i] !~ /^[ \t]*```[ \t\r]*$/ && !exempt_line(lines[i]))
          kept = kept (kept == "" ? "" : "\n") lines[i]
      leaf_tail = kept
      found = exempt_tail(assignment, tail)
      leaf_tail = saved
      return found
    }
    # scan_line judges such a line on its own, not as a value above (#668).
    function exempt_line(v, n) {
      sub(/[ \t\r]+$/, "", v)
      n = v
      if (!sub(/^[ \t]*(export[ \t]+)?[A-Za-z_][A-Za-z0-9_]*[ \t]*[=:][ \t]*/, "", v) \
          || tolower(substr(n, 1, length(n) - length(v))) !~ key_stem) return 0
      if (v ~ /^("[^"]*"|'[^']*')$/) v = substr(v, 2, length(v) - 2)
      return key_file_path(v) || fill_in_placeholder(v) || obvious_word_placeholder(v)
    }
    function key_file_path(value, n, parts, i) {
      if (value !~ /^(~|\.\.?)?\/[A-Za-z0-9._-]+(\/[A-Za-z0-9._-]+)*$/) return 0
      # A route (`/v1/providers`) is not a file location and stays a value.
      if (value ~ /^\// && value !~ /^\/(run|etc|var|home|Users|opt|srv|tmp|mnt|secrets|usr)\//) return 0
      n = split(value, parts, "/")
      for (i = 2; i <= n; i++)
        if (credential_shaped(parts[i]) || value_word(parts[i])) return 0
      return 1
    }
    # A field or parameter annotated with a bare type word (the TypeScript and
    # Python forms) names a type, not a value. Only a colon label and a bare
    # type word qualify; a type with brackets or a call is already a reference
    # above. A YAML scalar is the same words with nothing after them, so the
    # word must be followed by code: a semicolon, a comma, the closing paren of
    # a parameter list, or a union or default after a space. A bare word at the
    # end of the line stays masked.
    function type_annotation(assignment, value, token, term, tail) {
      if (assignment !~ /:$/ || !(tolower(value) in type_word)) return 0
      if (term == ";" || term == ",") return 1
      if (substr(token, length(value) + 1, 1) == ")") return 1
      if (term == " ") {
        sub(/^[ \t]+/, "", tail)
        return substr(tail, 1, 1) ~ /[|=]/
      }
      return 0
    }
    # An arrow function or function type after the key (`token = (id: T) =>`)
    # starts with its parameters, not a value: names with no digit, each with
    # an optional TypeScript type, then `=>`. arrow_end ends the arrow.
    function arrow_parameters(raw,   e, a, n, params, i) {
      if (substr(raw, 1, 1) != "(" || !(e = index(raw, ")")) \
          || !(a = index(substr(raw, e + 1), "=>")) \
          || !ts_type(substr(raw, e + 1, a - 1)))
        return 0
      arrow_end = e + a + 1
      n = split(substr(raw, 2, e - 2), params, ",")
      for (i = 1; i <= n; i++)
        if (!sub(/^[ \t]*(\.\.\.)?[A-Za-z_$]+\??/, "", params[i]) \
            || !ts_type(params[i]))
          return 0
      return 1
    }
    # A union is written as its leading members, then the last: mawk 1.3.4
    # fails a starred group that starts with a starred class after the first.
    function ts_type(t) {
      return t ~ /^[ \t]*(:[ \t]*([A-Za-z_$][A-Za-z_$.]*(<[A-Za-z_$.<> |]*>)?(\[\])*[ \t]*[|&][ \t]*)*[A-Za-z_$][A-Za-z_$.]*(<[A-Za-z_$.<> |]*>)?(\[\])*)?[ \t]*$/
    }
    # An object member whose value reads another object (a key, a colon, then
    # `config.` and a field name, then a comma) has the shape
    # looks_like_reference accepts after `=`: a lowercase head, a
    # dotted chain, an uppercase letter and no digits. The trailing comma is
    # what separates it from a YAML scalar; `term` is the character after the
    # token.
    #
    # A logical or nullish operator after a space (`??`, `||`, `&&`) is code
    # as well: a YAML or env scalar never continues with one. That form also
    # accepts an all-lowercase chain (`config.token`), because the operator,
    # not the case, is what shows source code there; the root head and the
    # segment rules below still apply. `process.env.` followed by an
    # environment-variable name reads a variable wherever the line ends, so it
    # needs no terminator at all.
    function member_reference(assignment, value, term, tail, \
                              seg_n, seg, seg_i, code_tail) {
      if (assignment !~ /:$/) return 0
      sub(/^[ \t]+/, "", tail)
      code_tail = (term == " " && tail ~ /^(\?\?|\|\||&&)/)
      if (term != "," && !code_tail \
          && value !~ /^process\.env\.[A-Z][A-Z_]*$/) return 0
      if (value !~ /^[a-z_$]+(\.[A-Za-z_$]+)+$/) return 0
      if (!code_tail) {
        if (value !~ /[A-Z]/) return 0
        # Two parts (`abc.Def`) look like a word pair, so only a camelCase
        # leaf (`cfg.secretId`) or an environment-variable name
        # (`env.API_KEY`) counts as a member read here.
        if (value !~ /\..*\./ && value !~ /\.[a-z_$][A-Za-z_$]*[A-Z]/ \
            && value !~ /\.[A-Z][A-Z_]+$/) return 0
      }
      # Letters, dots and a comma alone do not show source code: a passphrase of
      # words has that shape. The head must also be an object name that source
      # code commonly reads from, a closed list.
      if (!(substr(value, 1, index(value, ".") - 1) in root_word)) return 0
      # An underscore or dollar sign is a member name only in the shape of an
      # environment variable (capitals and underscores); a mixed-case segment
      # with one reads as a made-up secret, so it stays masked.
      seg_n = split(value, seg, ".")
      for (seg_i = 1; seg_i <= seg_n; seg_i++)
        if (seg[seg_i] ~ /[_$]/ && seg[seg_i] !~ /^[A-Z][A-Z_]*$/) return 0
      return accessor_chain(value)
    }
    # A code keyword that starts an expression (`await` or `new` before a
    # call, `typeof` before an operand) is the first word of source code, not
    # a value: the token cut at the space left only the keyword. The call or
    # operand after it must be there, so the bare word alone still masks.
    function keyword_expression(assignment, value, tail) {
      if (assignment !~ /([ \t]=|:)$/) return 0
      if (value == "await" || value == "new" || value == "yield")
        return tail ~ /^[ \t]+[A-Za-z_$][A-Za-z0-9_$.]*\(/
      if (value == "typeof")
        return tail ~ /^[ \t]+[A-Za-z_$][A-Za-z0-9_$.]*([ \t;,)]|$)/
      return 0
    }
    # A command substitution is a reference only when nothing inside it can be
    # a literal credential. One simple command, no quotes, expansions,
    # operators or redirections. The command is a plain name or path and not
    # one that prints its arguments (echo, printf, print); a bare command name
    # is a program that runs, not text that is the value. Every argument is an
    # option, a path with a slash, or a word from the closed subcommand list in
    # BEGIN (`token create`, `secret get`, ...), and no word is credential
    # shaped. An option that names a credential (`-p`, or a long option with
    # pass, token, secret, key, auth or cred in it) takes the next word as its
    # value, so any word after one keeps masking. Anything else, such as a
    # literal handed to echo or printf, or an unlisted word, keeps masking.
    function command_substitution_reference(value, inner, n, words, i, w, \
                                            value_option) {
      if (value !~ /^\$\([^()"'`$|;&<>\\]*\)$/) return 0
      inner = substr(value, 3, length(value) - 3)
      n = split(inner, words, /[ \t]+/)
      i = 1
      if (words[1] == "") i = 2
      if (i > n || words[i] !~ /^[A-Za-z0-9_.\/-]+$/) return 0
      w = words[i]
      sub(/^.*\//, "", w)
      if (w == "echo" || w == "printf" || w == "print" || w == "") return 0
      if (credential_shaped(w)) return 0
      value_option = 0
      for (i++; i <= n; i++) {
        w = words[i]
        if (w == "") continue
        if (credential_shaped(w)) return 0
        if (w ~ /^--?[a-z][a-z0-9-]*$/) {
          value_option = (w == "-p" \
            || (w ~ /^--/ && w ~ /(pass|token|secret|key|auth|cred)/))
          continue
        }
        if (value_option) return 0
        if (w ~ /\// && w ~ /^[A-Za-z0-9_.\/-]+$/) continue
        if (w in subcommand_word) continue
        return 0
      }
      return 1
    }
    # A quoted value made of nothing but one expansion or template reference
    # holds no credential text: a shell variable (in braces, or bare with an
    # environment-variable name; see operator_reference for one with an
    # operator), a command
    # substitution that passes the test
    # above, a GitHub Actions expression that reads a secret, variable
    # or input, or a Go/Helm template that reads a value (`.Values.x`) with
    # optional pipe functions. The unquoted branch already treats these as
    # references through their opener; inside quotes that test does not run.
    # Any literal text next to the reference, a quote inside a template, or a
    # lowercase or digit-bearing bare dollar word keeps masking.
    function interpolated_reference(value) {
      return only_interpolations(value) \
          || value ~ /^\$[A-Z]+(_[A-Z]+)*$/ \
          || command_substitution_reference(value) \
          || value ~ /^\$\{\{[ \t]*(secrets|vars|env|inputs)\.[A-Za-z_][A-Za-z0-9_]*[ \t]*\}\}$/ \
          || value ~ /^\{\{-?[ \t]*\.[A-Za-z_][A-Za-z0-9_.]*([ \t]*\|[ \t]*[A-Za-z_][A-Za-z0-9_]*)*[ \t]*-?\}\}$/
    }
    # One or more `${name}` or `${name.member}` with no text between them (a
    # template literal such as `${prefix}${suffix}`) joins variables and
    # holds no literal. Removed one at a time rather than matched as one
    # repeated group, which the awk variants do not all handle alike.
    function only_interpolations(value,   v) {
      v = value
      return v != "" && gsub(/\$\{[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_]*)*\}/, "", v) > 0 && v == ""
    }
    # A shell variable with an operator whose operand is empty (`${NAME:?}`,
    # `${NAME:-}`, `${NAME-}`) reads the variable and adds no default. The
    # old reading blocked the prompt for it, which also covered a value
    # after it, so emit_value asks exempt_tail about the text that follows.
    function operator_reference(value) {
      return value ~ /^\$\{[A-Za-z_][A-Za-z0-9_]*:?[-=?+]\}$/
    }
    # Helm charts name an existing Kubernetes Secret, and the data key inside
    # it, under `existingSecret` style keys. Those values are object names,
    # never the credential. Exempt only the reference names in that camelCase
    # family (the bare key, a Name suffix, or a suffix ending in Key or Ref;
    # a Password or Token suffix may hold the value itself) in a colon
    # field and a lowercase DNS-style name that is not credential shaped, so
    # a random or digit-mixed value under the same key still masks.
    function secret_object_name(assignment, value) {
      if (assignment !~ /(^|[^A-Za-z0-9_.-])["'`]?existingSecret(Name|([A-Z][A-Za-z]*)?(Key|Ref))?["'`]?[ \t]*:$/) return 0
      if (length(value) > 253 || value !~ /^[a-z0-9]([a-z0-9._-]*[a-z0-9])?$/) return 0
      return !credential_shaped(value)
    }
    # A value another tool already masked (`gh auth status` prints
    # `ghu_****`) carries no credential. Only the exact shapes below: a known
    # vendor prefix followed by nothing but mask characters, `<redacted>`, or a
    # bare run of mask characters. A real token keeps at least one non-mask
    # character after its prefix, so `ghu_****real` still masks. The bullet is
    # matched as bytes because awk runs under LC_ALL=C.
    function masked_placeholder(value, v, mask, star) {
      v = prose_core(value)
      star = "(\\*|\342\200\242)"
      mask = "(\\*|x|\342\200\242)"
      return v ~ /^<redacted>$/ \
          || v ~ ("^" star star star "+$") \
          || v ~ ("^(gh[pousr]_|github_pat_|glpat-|xox[abposr]-|sk-|npm_|akia|asia)" mask mask mask "+$")
    }
    # The short-value floor is about characters, but awk runs under LC_ALL=C
    # and length() counts bytes: a two-character word in a multibyte script
    # (six UTF-8 bytes) cleared the floor and became a global literal that
    # masked the same word across a whole document. Skip continuation bytes.
    function char_length(s, c) {
      c = s
      return length(s) - gsub(/[\200-\277]/, "", c)
    }
    function emit_captured(v, trimmed, recorded) {
      recorded = emit_secret(v)
      trimmed = edge_trim(v)
      if (trimmed != v && emit_secret(trimmed)) recorded = 1
      return recorded
    }
    # A value closed_key_quote refused as a code span (span_refused) runs to
    # the next such quote, often across sentences. When it reads as prose,
    # only its words span_words rejects are recorded; a shorter one may be a
    # passphrase and is recorded whole.
    function prose_capture(v) {
      return (v = prose_letters(v)) < 0 || v >= prose_tail_words
    }
    function emit_span_words(v,   n, words, i, w) {
      n = split(v, words, /[ \t\r\n]+/)
      for (i = 1; i <= n; i++) {
        if (words[i] == "" || span_words(words[i]) >= 0) continue
        w = edge_core(words[i])
        emit_secret(w == "" ? words[i] : w)
      }
    }
    # open_guard 2: a multiline span capture.
    function close_capture(v) {
      if (open_guard == 2 && prose_capture(v)) emit_span_words(v)
      else emit_captured(v)
    }
    # Returns 1 when the value was recorded, so a caller can add a wider
    # extent of the same occurrence only when the value itself qualified.
    function emit_secret(value, eligible_length) {
      if (already_redacted(value)) return 0
      if (obvious_word_placeholder(value)) return 0
      if (config_literal(value)) return 0
      if (prose_status_word(value)) return 0
      if (masked_placeholder(value)) return 0
      if (eligible_length == 0) eligible_length = char_length(value)
      if (eligible_length < 4 || length(value) == 0) return 0
      emit_record(value)
      return 1
    }
    # 1 when the copy scan_line reads makes a record the first reading of
    # the line made already. The first reading notes each of its records.
    function line_seen(record) {
      if (copy_reading) return (record in line_record)
      if (line_depth) line_record[record] = 1
      return 0
    }
    # A value the copy scan_line reads found, spelled as the line has it:
    # with the backslashes the copy removed, when that spelling is there.
    function line_spelling(value,   escaped) {
      if (!copy_reading || !index(value, "\"")) return value
      escaped = escape_each(value, "\"")
      return index(copy_source, escaped) ? escaped : value
    }
    function emit_record(value) {
      if (main_reading) {
        dry_found = 1
        return
      }
      value = line_spelling(value)
      if (line_seen("S" value)) return
      if (record_mode == "probe" || record_mode == "probe_raw") {
        if (!probe_found) print "x"
        probe_found = 1
        return
      }
      if (record_mode == "framed") emit_framed(value, "S")
      else print "\"" json_escape(value) "\""
    }
    # A wider extent of an occurrence whose own value was already recorded
    # (`[hidden]` after `[hidden`). Literals apply longest first, so a new
    # longer literal could consume the start of another secret that overlaps
    # it and leave the tail of that secret visible where it used to be masked.
    # An extent therefore never goes out as an ordinary literal here. JSON
    # records carry a flag, and bundle settlement (JQ_SETTLE_EXTENTS) keeps
    # the extent only when no literal from any detector can overlap it.
    # Framed records feed the exec raw path, which applies the bundle literals
    # afterwards where no settlement can see them, so they carry no extent and
    # mask exactly as before.
    function emit_extent(value) {
      if (main_reading || record_mode != "json") return
      value = line_spelling(value)
      if (line_seen("E" value)) return
      print "{\"literal\":\"" json_escape(value) \
        "\",\"replacement\":\"[REDACTED]\",\"agent_guard_extent\":true}"
    }
    # A credential-shaped KEY only tells us the assignment is interesting; it
    # says nothing about whether the right-hand side IS a credential. Source that
    # merely READS one (`process.env.API_KEY`, `os.environ["DB_PASSWORD"]`,
    # `config.apiKey`, `${API_KEY:?required}`) is a reference, so masking it
    # hides nothing and destroys ordinary code. Decide from the token SHAPE, not
    # from a list of known accessor spellings: an unfamiliar accessor is still
    # rejected, and an unfamiliar credential format is still masked.
    #
    # Only applies to the bare/unquoted branch. A quoted value is already a
    # literal, and trailing closers are stripped before this test so a value
    # such as `abc)evil` is still treated as a value.
    #
    # Tradeoff: an unquoted credential that itself contains an opener or an
    # embedded quote is no longer masked by this heuristic. gitleaks still
    # covers every format it knows, and the block/detect path is unaffected.
    # Where the uppercase sits separates an accessor from a passphrase that
    # happens to be dot-separated. An accessor reads a value OUT of lowercase
    # roots (`process.env`, `config`, `cfg`), so only its LEAF carries case; a
    # passphrase capitalizes whole words anywhere in the chain. Past two
    # segments a real chain ends in a constant or property — SCREAMING_SNAKE,
    # camelCase, or underscore-bearing — never a plain Capitalized word, which
    # is what separates `my.secret.Phrase` from `process.env.API_KEY`.
    #
    # Residual: a two-segment `head.Word` (`my.Secret`) is the same shape as the
    # Go/C# exported-field access it mimics (`cfg.Token`), so it still reads as
    # a reference. Narrowing that too would re-break the source code #169 is
    # about; gitleaks still covers every format it knows either way.
    function accessor_chain(v, parts, n, i, leaf) {
      n = split(v, parts, ".")
      for (i = 1; i < n; i++)
        if (parts[i] ~ /[A-Z]/) return 0
      leaf = parts[n]
      if (n > 2 && leaf !~ /_/ && leaf !~ /^[A-Z$]+$/ \
          && leaf !~ /^[a-z_$][A-Za-z_$]*[A-Z]/)
        return 0
      return 1
    }
    function looks_like_reference(value, assignment, leading, v, ch) {
      # An opener or an embedded quote: call, index, expansion or nested string.
      # An opener only counts past the first character, because a call, an index
      # and an expansion always follow the thing they apply to; a token that
      # BEGINS with a bracket (`[REDACTED]]evil`) is not a reference, so it stays
      # maskable. `$` alone is deliberately allowed so bcrypt-style `$2b$12$...`
      # values stay masked; `${...}` is caught by the brace.
      if (index(value, "(") > 1 || index(value, "[") > 1 \
          || index(value, "{") > 1 || index(value, "\"") \
          || index(value, "'") || index(value, "`"))
        return 1
      # A trailing `:` (a def/lambda suite ending the line) blocked the outer
      # closer strip, so `DEFAULT_PASSWORD):` still carries its closers here.
      # Normalize a local copy for classification only; masking, when it does
      # happen, still replaces the original extent.
      v = value
      sub(/:+$/, "", v)
      while (length(v) > 0) {
        ch = substr(v, length(v), 1)
        if (ch != "}" && ch != "]" && ch != ")") break
        v = substr(v, 1, length(v) - 1)
      }
      # Inside an argument or subscript list (`make(api_key=DEFAULT_API_KEY)`,
      # `def connect(password=None):`) a bare digit-free identifier or
      # identifier chain is a default or reference, not a literal. A digit
      # pushes the token back toward masking: real identifiers named as
      # defaults rarely carry digits, credential fragments usually do.
      ch = substr(assignment, 1, 1)
      if ((ch == "(" || ch == "[") && v ~ /^[A-Za-z_$]+(\.[A-Za-z_$]+)*$/)
        return 1
      # Dotted identifier chain (`process.env.API_KEY`, `config.apiKey`), and
      # only in a code-shaped assignment: whitespace on both sides of `=`, a
      # lowercase head segment (accessor roots are lowercase in the languages
      # this bug mangled), no digit in any segment, and at least one uppercase
      # character somewhere in the chain. Anything short of all four masks, so
      # dot-separated passphrases (`correct.horse.battery.staple`), dotted
      # env/YAML/INI values (`PASSWORD=a.b.c`, `password: a.b.c`) and dotted
      # version- or token-shaped values (`v1.0.x`) keep masking. Those four
      # still admit a capitalized passphrase (`my.Secret.phrase`), so where the
      # uppercase SITS has to decide as well; see accessor_chain.
      if (!(assignment ~ /[ \t]=$/ && leading != "" && v ~ /[A-Z]/ \
            && v ~ /^[a-z_$]+(\.[A-Za-z_$]+)+$/))
        return 0
      return accessor_chain(v)
    }
    # An unquoted shell variable with an environment-variable name
    # (`GITHUB_TOKEN=$GITHUB_TOKEN`) reads a value, as the same word in double
    # quotes does in interpolated_reference. The same shape only: a digit, a
    # lowercase letter, a second `$` (bcrypt `$2b$12$...`) or any text glued
    # to the name keeps masking.
    function bare_variable_reference(value) {
      return value ~ /^\$[A-Z]+(_[A-Z]+)*$/
    }
    # A key ending in `token` also names opaque version handles: an MCP page
    # read returns `"snapshotToken": "v:10"` for optimistic concurrency, and
    # masking it makes every update past version 9 fail as stale (#303). Only
    # that exact shape under a token key is exempt; any other value, and the
    # same value under password, secret or api_key keys, still masks. The
    # length cap keeps a long digit run, which can be a numeric credential,
    # masked.
    function version_reference(assignment, value) {
      if (value !~ /^v:[0-9]+$/ || length(value) > 11) return 0
      return tolower(assignment) ~ /token["'`]?[ \t]*[:=]$/
    }
    # A pagination cursor key (`nextPageToken`, `next_page_token`) carries an
    # opaque value the client has to send back verbatim, so masking it broke
    # every search result past the first page. Only the exact camel/snake
    # cursor names in a JSON/YAML `:` field are exempt, matched with case and
    # a key boundary: `PAGE_TOKEN=` and `FB_PAGE_TOKEN` name a real page
    # access token, and `homepage_token` or `next_page_token_id` are other keys.
    function page_cursor(assignment) {
      return assignment ~ /(^|[^A-Za-z0-9_.-])["'`]?((next|prev|previous)(PageToken|_page_token)|pageToken|page_token)["'`]?[ \t]*:$/
    }
    # A run of ASCII letters and digits that reads as a token, not a word:
    # twenty or more characters with a digit among them (a hex or base64
    # value, a key). A version, a count, a date, a short commit id and a
    # name with a digit in it are shorter; a long word has no digit. In a
    # glued word no space parts a value from the text around it, so there
    # the run is every ASCII character: the delimiters of a base64 value
    # belong to it.
    function token_run(text, glued, n, runs, i) {
      n = glued ? split(text, runs, /[^!-~]+/) : split(text, runs, /[^A-Za-z0-9]+/)
      for (i = 1; i <= n; i++)
        if (length(runs[i]) >= 20 && runs[i] ~ /[0-9]/) return 1
      return 0
    }
    # A prose line names a camel- or PascalCase setter or field ending in
    # Secret, then a colon, the issue-tracker id it tracks, and a sentence
    # (`setClientSecret: ABC-123 adds 2 checks`, `setClientSecret: ABC-123의
    # 조건 3개`). Exempt only that whole shape. The key is camelCase (a
    # lowercase letter or digit right before `Secret`), so a lowercase,
    # snake_case or uppercase key keeps masking. The id is an uppercase team
    # key of at most ten characters with a letter in it, a dash, and a number
    # of at most six digits with no leading zero. The sentence runs to the end
    # of the line, at most 4096 bytes. It starts with a letter, or with a
    # count glued to one (`2차 수정`, `3rd pass`): after a space, or glued to
    # the id by a letter outside ASCII where a language puts no space there.
    # After that it is letters of any script, ASCII digits, spaces and
    # punctuation or symbols, judged alike in every language: a version, a
    # count or `#12` is sentence text. What keeps masking is a token in it
    # (token_run), a digit or an invisible character outside ASCII, bytes
    # that are not UTF-8, a line that ends at the id, and a line that goes on
    # with a number alone or with punctuation (a flow mapping, a comment).
    # After a glued word too, an ASCII mark opens a comment or the next field.
    # When the key sits inside a string (an odd number of unescaped double
    # quotes comes before it on the line), the sentence ends where the string
    # ends it, at an escaped line break or at the closing quote; elsewhere a
    # quote or a backslash is a symbol like any other. Unquoted or in markdown
    # backticks only, and backticks hold the id alone, with the sentence after
    # them; the `=` form, a JSON string value, a lowercase or mixed-case id
    # and a longer digit run still mask. A bracket or quote that closed the
    # value token (closed) follows a glued sentence as written, so a flow
    # mapping that ends at a glued word keeps masking. source and start are
    # the text scan_line_once had left of its line and where the value starts
    # in it.
    function issue_reference(assignment, value, tail, source, start, closed, glued, dash, before, quotes, k, long, room) {
      if (assignment !~ /[a-z0-9]Secret`?[ \t]*:$/) return 0
      if (!match(value, /^[A-Z0-9]*[A-Z][A-Z0-9]*-[1-9][0-9]*/)) return 0
      dash = index(value, "-")
      if (dash > 11 || RLENGTH - dash > 6) return 0
      glued = substr(value, RLENGTH + 1)
      if (length(glued) > 4096) return 0
      sub(/[`,]+$/, "", glued)
      gsub(/[`\r]/, "", closed)
      if (glued != "") tail = closed tail
      sub(/^[ \t]+/, "", tail)
      # A sentence is short: reading at most this much of a long line, the
      # glued word counted in, keeps the work for each key on it the same,
      # and a sentence that has not ended by then keeps masking. The two
      # bytes past the limit show whether a string ends right there.
      room = 4096 - length(glued)
      long = length(tail) > room
      if (long) tail = substr(tail, 1, room + 2)
      if ((glued tail) ~ /[\\"]/) {
        # scan_line_once hands over what is left of its line: count from
        # the start of the line when that is where the value sits.
        k = 0
        if (issue_offset > 0 && substr(issue_line, issue_offset + 1, start - 1) == substr(source, 1, start - 1))
          k = issue_offset
        before = (k > 0) ? substr(issue_line, 1, k + start - 1) : substr(source, 1, start - 1)
        start += k
        gsub(/\\./, "", before)
        quotes = gsub(/"/, "", before)
        # The second reading of scan_line holds each escaped quote unescaped.
        if (copy_reading) for (k in copy_escaped) if (k + 0 < start) quotes--
        # Inside a string, what comes before its first escaped line break
        # or unescaped quote is the sentence. A backslash that ends a glued
        # word ends nothing: the word cut its escape.
        if (quotes % 2 == 1) {
          match(glued, /^([^\\"]|\\[^nr])*/)
          if (RLENGTH < length(glued)) {
            if (substr(glued, RLENGTH + 1) == "\\") return 0
            glued = substr(glued, 1, RLENGTH)
            tail = ""
            long = 0
          } else {
            match(tail, /^([^\\"]|\\[^nr])*/)
            if (RLENGTH < length(tail)) {
              tail = substr(tail, 1, RLENGTH)
              long = RLENGTH > room
            }
          }
        }
      }
      if (long) return 0
      sub(/\r$/, "", tail)
      if (token_run(glued, 1) || token_run(tail, 0)) return 0
      # Only text outside ASCII needs the two tables: busybox awk compiles
      # a pattern held in a variable each time it is used.
      if ((glued tail) ~ /[\200-\377]/) {
        if ((glued tail) ~ wide_not_text) return 0
        before = (glued == "") ? tail : glued
        sub(/^[0-9]+/, "", before)
        if (before ~ starts_with_mark) return 0
      }
      if (glued == "") return tail ~ issue_sentence
      if (tail ~ /^[!-\/:-@[-`{-~]/) return 0
      return glued ~ issue_glued && tail ~ issue_rest
    }
    # A prose line can describe a secret by the endpoint that sets it
    # (`client secret: `PUT /v1/providers/:id/client-secret``). An HTTP method
    # and a path, or a path of two or more segments, names a route, not a
    # value. Colon form only, unquoted or in backticks, like issue_reference.
    # Every segment is judged on its own, so a credential-shaped segment, or a
    # long digit run that can be a numeric secret, still masks the whole value.
    function route_reference(assignment, value, v, minimum, n, segs, i, s, count) {
      if (assignment !~ /:$/) return 0
      v = value
      minimum = 2
      if (v ~ /^(GET|HEAD|POST|PUT|PATCH|DELETE|OPTIONS) \//) {
        v = substr(v, index(v, " ") + 1)
        minimum = 1
      }
      if (v !~ /^(\/[A-Za-z0-9._~:{}-]+)+\/?$/) return 0
      n = split(substr(v, 2), segs, "/")
      count = 0
      for (i = 1; i <= n; i++) {
        s = segs[i]
        if (s == "") continue
        count++
        sub(/^:/, "", s)
        if (s ~ /^\{[^{}]+\}$/) s = substr(s, 2, length(s) - 2)
        if (credential_shaped(s) || s ~ /[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]/)
          return 0
      }
      return count >= minimum
    }
    # A prose line can say what happens to a secret instead of giving it
    # (`client secret: must be rotated monthly`). Colon form only, unquoted
    # only: the token is a word from the closed prose_lead_word list, and the
    # rest of the line is that word and at least two more lowercase ASCII words,
    # one space apart, with at most one final `.` before trailing whitespace.
    # A quoted key, a backticked or quoted value, a tab or a double space, a
    # digit, an uppercase letter or any other symbol anywhere in the tail keeps
    # masking. Each following word is judged on its own, like a route segment,
    # so a credential-shaped word masks the whole value.
    function prose_reference(assignment, value, raw, v, n, words, i) {
      if (assignment !~ /:$/ || assignment ~ /["']/) return 0
      if (!(value in prose_lead_word)) return 0
      v = raw
      sub(/[ \t\r]+$/, "", v)
      sub(/\.$/, "", v)
      if (v !~ /^[a-z]+ [a-z]+ [a-z]+( [a-z]+)*$/) return 0
      n = split(v, words, " ")
      for (i = 2; i <= n; i++)
        if (credential_shaped(words[i])) return 0
      return 1
    }
    # A draft read from a document tool returns a `d<n>:`-prefixed base64 snapshot
    # token for optimistic locking; the next update must echo it verbatim, so
    # masking it made every draft update fail. Exempt only that value shape
    # under the exact snapshot-token key in a JSON/YAML `:` field. The same
    # value under other keys, the env form, or any other shape still masks.
    function snapshot_handle(assignment, value) {
      if (value !~ /^d[0-9]+:[A-Za-z0-9+\/_-]+=*$/) return 0
      return assignment ~ /(^|[^A-Za-z0-9_.-])["'`]?(snapshotToken|snapshot_token)["'`]?[ \t]*:$/
    }
    # Value-side gate for the status-label colon path (#156). A status label on
    # its own cannot separate `error: password: authentication is disabled`
    # (prose, must not mask) from `error: password: hunter2-long-value`
    # (assignment, must mask): the label is identical in both, so the VALUE has
    # to decide. Mask only a token whose shape reads as a credential; an
    # ordinary word, path, number or timestamp stays visible, which is what
    # keeps the #145/#153 prose assertions green.
    #
    # Deliberately shape-based rather than a dictionary: an unfamiliar prose
    # word is still preserved and an unfamiliar credential format is still
    # masked. Residual: an all-lowercase alphabetic secret below the compound
    # threshold is indistinguishable from a prose word on this path and stays
    # visible. gitleaks still covers every format it knows regardless of the
    # label, and the block/detect path is unaffected either way.
    function credential_shaped(v) {
      if (length(v) < 6) return 0
      # A credential is a single token. The unquoted branch has already cut at
      # whitespace, so this only bites on a QUOTED value — where a multi-word
      # string behind a status label is a message, not a secret. Without it
      # `error: password: "must be at least 8 characters"` masks, because the
      # class tests below would find a letter and a digit somewhere in the
      # sentence and never ask whether they were part of the same token.
      if (v ~ /[ \t]/) return 0
      # Dates, timestamps and clock times are the ordinary log values that would
      # otherwise satisfy the mixed-class tests. Anchored at BOTH ends: a date
      # only tells us this value is a date when the value is nothing else, and a
      # prefix match let `2026-08-30-A1b2C3d4-token` through unmasked.
      if (v ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/) return 0
      if (v ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9][T][0-9][0-9]:[0-9][0-9](:[0-9][0-9])?([.][0-9]+)?(Z|[+-][0-9][0-9]:?[0-9][0-9])?$/) return 0
      if (v ~ /^[0-9]+:[0-9]+(:[0-9]+)?$/) return 0
      # Mixed character classes. The digit test requires the digit and the
      # letter to be ADJACENT: `hunter2-long-value` is a credential, `least 8
      # characters` and `expires in 3600 seconds` are prose that merely contain
      # both. An uppercase run must start past the first character, since a
      # leading capital alone is ordinary sentence case (`Authentication`).
      if (v ~ /[0-9][A-Za-z]/ || v ~ /[A-Za-z][0-9]/) return 1
      if (v ~ /[a-z]/ && substr(v, 2) ~ /[A-Z]/) return 1
      # A single-case alphabetic run longer than any ordinary word, joined by
      # `.`/`-`/`_` or not. Requiring a PURELY alphabetic value let a
      # delimiter-separated passphrase (`correct-horse-battery-staple`) through,
      # although it is far less prose-like than the bare-word residual below it.
      if (length(v) >= 24 && v ~ /^[A-Za-z]+([._-][A-Za-z]+)*$/) return 1
      return 0
    }
    # A credential-named field whose value is an identifier that repeats the
    # name of the field is source code naming the same thing again
    # (`credential: CredentialSchema,`, `credential: input.credential,`,
    # `credential=credential,`, `this.credential = credential;`), not a value.
    # Emitting it made the field name itself a global literal, so every
    # occurrence of the word in a diff was masked.
    # AGENT_GUARD_KEY_NAME_REDACT turns this exemption off.
    #
    # All of these must hold, so that a config literal keeps masking:
    # - The field starts its line (key_line_start, set by scan_line): only
    #   indentation, one diff marker and declaration keywords come before
    #   it, after an optional line locator as grep -n, cat -n and the like
    #   print one (`path:14:`).
    #   A key in the middle of a line is a log line, a table row, a flow
    #   mapping or a connection string, and keeps masking.
    # - Unquoted only, and the complete token is the value: a digit-free
    #   identifier or dotted chain of at most 80 bytes, with an optional
    #   leading `$` or one simple generic argument. A digit, a quote or any
    #   other symbol keeps masking. A dotted chain must start at an object
    #   name source code reads from (the closed root list member_reference
    #   uses), because letters and dots are also what a passphrase of words
    #   looks like.
    # - Code follows it and a `,` or `;` ends the line. After a colon field
    #   the value may first continue with union, logical, nullish or default
    #   operators, each followed by one digit-free identifier or chain
    #   (`Credential | null;`); any other text after the value keeps masking.
    #   A `self.`/`this.` member assigned with `=` may also end the line with
    #   nothing. A bare word at the end of any other line is what an env,
    #   YAML or INI file writes, and keeps masking.
    # - The value names the field. Names are compared after case, digits and
    #   separators come off. After `=` the last segment must be the field
    #   name (`api_key=self.api_key,`). After a colon a type or a schema is
    #   named after the field rather than equal to it, so it is enough that
    #   both share a credential word (`password: hashedPassword,`) when the
    #   value is also written as an identifier: a capital, an underscore or
    #   a dot past its first character. A plain word that is not the field
    #   name (`mypassword,`) keeps masking.
    # - Every word of the value, and of each operand after an operator, is a
    #   word of the field name or a word from a closed list (names_field).
    #   Letters that are not such words keep masking, so a random run cannot
    #   pass by carrying the key word (`SecretQzxvWplm`), and neither can a
    #   password built around it (`MyPassword`, `top_secret`).
    # Residual, accepted: at the start of a line and before a line-ending
    # `,` or `;`, a digit-free password that is its own key name in any
    # case (`PASSWORD=password;`), or one made only of the key word and
    # listed words (`password: userPassword,`), reads the same way, with or
    # without a leading `$`. So does such a password assigned to a
    # `self.`/`this.` key with nothing after it.
    #
    # ident_split: the lowercase words of an identifier in words[1..n].
    # Words end at a separator, where a capital follows a small letter and
    # where an acronym ends (`HTTPCredential` -> http credential).
    function ident_split(text, words,   i, ch, prev, out) {
      out = ""
      prev = ""
      for (i = 1; i <= length(text); i++) {
        ch = substr(text, i, 1)
        if (ch ~ /[A-Z]/ && (prev ~ /[a-z]/ \
            || (prev ~ /[A-Z]/ && substr(text, i + 1, 1) ~ /[a-z]/)))
          out = out " "
        out = out ch
        prev = ch
      }
      gsub(/[^A-Za-z]+/, " ", out)
      sub(/^ +/, "", out)
      sub(/ +$/, "", out)
      if (out == "") return 0
      return split(tolower(out), words, " ")
    }
    # 1 when every word of text is a word of the field name key (any word of
    # it, its plural or singular too) or a listed word, and, with need_named,
    # at least one is a word of the field name. Anything else, a random run
    # above all, is 0.
    # head without the key and delimiter it ends with: the cut that
    # sub(/["'`]?[A-Za-z0-9_.$-]+["'`]?[ \t]*[:=]$/, "", head) makes,
    # walked back from the end. That pattern is anchored only at its end, so
    # sub() tries it from every position of a run of name characters, which
    # is quadratic in the length of the run.
    function without_key_tail(head,   p, q, c) {
      p = length(head)
      c = substr(head, p, 1)
      if (c != ":" && c != "=") return head
      p--
      while (p > 0 && ((c = substr(head, p, 1)) == " " || c == "\t")) p--
      if (p > 0 && index("\"'`", substr(head, p, 1))) p--
      q = p
      while (p > 0 && substr(head, p, 1) ~ /^[A-Za-z0-9_.$-]$/) p--
      if (p == q) return head
      if (p > 0 && index("\"'`", substr(head, p, 1))) p--
      return substr(head, 1, p)
    }
    # Length of the line locator head starts with, or 0. It is the cut of
    # one pattern, ^((PATH:)?[0-9]+:|(PATH-)?[0-9]+-|[ \t]*[0-9]+\t), where
    # PATH is a run of path characters that does not start with `+` or `-`
    # and holds a letter. The forms are looked for one at a time, each in a
    # single pass: written as one pattern, mawk took quadratic time on a
    # long run of path characters, since `-` and digits are path characters
    # too and every split of the run had to be tried.
    function locator_length(head,   best, n, w, i, j) {
      best = 0
      if (match(head, /^[ \t]*[0-9]+\t/)) best = RLENGTH
      if (match(head, /^[0-9]+[:-]/) && RLENGTH > best) best = RLENGTH
      # The number and arrow the Read tool prints (U+2192 as UTF-8).
      if (match(head, /^[ \t]*[0-9]+\342\206\222/) && RLENGTH > best) best = RLENGTH
      if (!match(head, /^[A-Za-z0-9_.\/@~][A-Za-z0-9_.\/@+~-]*/)) return best
      n = RLENGTH
      w = substr(head, 1, n)
      if (w !~ /[A-Za-z]/) return best
      # `path:` with no line number, as rg --no-heading and grep without -n
      # print it, only for a file path: a slash, or a dot and an extension
      # that starts with a letter (#580, #628). A bare word (`note:`,
      # `label:`, `web-1:`) is not one.
      if (substr(head, n + 1, 1) == ":" && n + 1 > best \
          && (index(w, "/") || w ~ /[.][A-Za-z]/))
        best = n + 1
      # `path:14:`. A colon is not a path character, so the path is all of w.
      if (match(substr(head, n + 1), /^:[0-9]+:/) && n + RLENGTH > best)
        best = n + RLENGTH
      # `path-14-`. The last `-digits-` in w gives the longest cut; the path
      # is what precedes it, and a shorter path could not hold a letter that
      # the longest one lacks.
      for (i = n; i > 3; i--) {
        if (substr(w, i, 1) != "-") continue
        j = i - 1
        while (j > 0 && substr(w, j, 1) ~ /^[0-9]$/) j--
        if (j < i - 1 && j > 1 && substr(w, j, 1) == "-") {
          if (i > best && substr(w, 1, j - 1) ~ /[A-Za-z]/) best = i
          break
        }
        i = j + 1
      }
      return best
    }
    function names_field(text, key, need_named,   kw, kn, vw, vn, i, j, hit, named) {
      kn = ident_split(key, kw)
      vn = ident_split(text, vw)
      if (!kn || !vn) return 0
      named = 0
      for (i = 1; i <= vn; i++) {
        hit = 0
        for (j = 1; j <= kn; j++)
          if (vw[i] == kw[j] || vw[i] == kw[j] "s" || vw[i] "s" == kw[j]) hit = 1
        if (hit) named = 1
        else if (!(vw[i] in ident_word) && !(vw[i] in root_word)) return 0
      }
      return need_named ? named : 1
    }
    function self_named_reference(assignment, value, token, term, tail, \
                                  k, key, v, leaf, arg, i, n, operand) {
      if (!key_line_start) return 0
      sub(/\r$/, "", token)
      if (token != value || length(value) > 80) return 0
      if (value !~ /^\$?[A-Za-z_]+(\.[A-Za-z_]+)*(<[A-Za-z_.]+>)?$/) return 0
      key = assignment
      sub(/[ \t]*[:=]$/, "", key)
      gsub(/["'`]/, "", key)
      sub(/^.*[^A-Za-z0-9_-]/, "", key)
      if (term == "," || term == ";") {
        if (substr(tail, 2) !~ /^[ \t\r]*$/) return 0
      } else if (term == " " || term == "\t") {
        sub(/^[ \t]+/, "", tail)
        if (assignment !~ /:$/ \
            || tail !~ /^((\|\|?|\?\?|&&|=)[ \t]+[A-Za-z_$][A-Za-z_$.]*[ \t]*)+[,;][ \t\r]*$/)
          return 0
        # Each operand after an operator is a keyword or builtin type
        # (`| null;`, `= None,`) or names the field itself with known words
        # (`?? credentialOverride,`). A lone listed word does not qualify:
        # `password: Password ?? admin,` keeps masking.
        gsub(/[^A-Za-z_$.]+/, " ", tail)
        n = split(tail, operand, " ")
        for (i = 1; i <= n; i++)
          if (!(tolower(operand[i]) in operand_word) && !names_field(operand[i], key, 1)) return 0
      } else if (term != "" \
                 || assignment !~ /(^|[^A-Za-z0-9_.-])(self|this)\.[A-Za-z_]+[ \t]*=$/) {
        return 0
      }
      k = tolower(key)
      gsub(/[^a-z]/, "", k)
      v = value
      sub(/^\$/, "", v)
      arg = ""
      if (index(v, "<")) {
        arg = tolower(substr(v, index(v, "<") + 1))
        gsub(/[^a-z]/, "", arg)
        v = substr(v, 1, index(v, "<") - 1)
      }
      leaf = v
      sub(/^.*\./, "", leaf)
      leaf = tolower(leaf)
      gsub(/[^a-z]/, "", leaf)
      if (k == "" || leaf == "") return 0
      if (index(v, ".") && !(substr(v, 1, index(v, ".") - 1) in root_word))
        return 0
      # A generic argument belongs to a type, and a type name is capitalized.
      if (arg != "" && v !~ /^[A-Z]/) return 0
      if (leaf == k || arg == k) return names_field(value, key, 1)
      if (assignment !~ /:$/) return 0
      if (substr(v, 2) !~ /[A-Z_.]/) return 0
      v = tolower(v)
      gsub(/[^a-z]/, "", v)
      for (i = 1; i <= name_stem_n; i++)
        if (index(k, name_stem[i]) && index(v, name_stem[i])) return names_field(value, key, 1)
      return 0
    }
    # A digit-free identifier or member chain is a variable the code reads,
    # not a literal, when the line shows that it is one: a const, let or var
    # declaration assigns it and a `;` ends the line (`const password =
    # generated;`), or the last arrow function before the key takes its first
    # name as a parameter (`((same) => ({ password: same }))(`). The same bare
    # word is a literal in YAML, env and INI text, so without either it keeps
    # masking. key_line and key_offset hold the scanned line and the length
    # of the text before the key, which scan_line_once sets.
    # AGENT_GUARD_KEY_NAME_REDACT turns this exemption off.
    function code_reference(assignment, value, term, tail, \
                            before, p, q, c, name, n, param, i) {
      if (length(value) > 80 || value !~ /^[A-Za-z_$]+(\.[A-Za-z_$]+)*$/) return 0
      if (key_declared && assignment ~ /[ \t]=$/ && term == ";" \
          && substr(tail, 2) ~ /^[ \t\r]*$/)
        return 1
      name = value
      sub(/\..*$/, "", name)
      before = substr(key_line, 1, key_offset)
      # An arrow that binds the value sits close to it; the cap keeps the
      # walks below off a long line.
      if (length(before) > 1024) before = substr(before, length(before) - 1023)
      p = length(before) - 1
      while (p > 0 && substr(before, p, 2) != "=>") p--
      if (p < 1) return 0
      q = p - 1
      while (q > 0 && ((c = substr(before, q, 1)) == " " || c == "\t")) q--
      if (q < 1) return 0
      if (substr(before, q, 1) == ")") {
        p = q - 1
        while (p > 0 && (c = substr(before, p, 1)) != "(" && c != ")") p--
        if (p < 1 || c != "(") return 0
        n = split(substr(before, p + 1, q - p - 1), param, ",")
      } else {
        p = q
        while (p > 0 && substr(before, p, 1) ~ /^[A-Za-z0-9_$]$/) p--
        n = split(substr(before, p + 1, q - p), param, ",")
      }
      for (i = 1; i <= n; i++) {
        sub(/^[ \t]*(\.\.\.)?/, "", param[i])
        if (match(param[i], /^[A-Za-z_$][A-Za-z0-9_$]*/) \
            && substr(param[i], 1, RLENGTH) == name)
          return 1
      }
      return 0
    }
    function emit_value(source, start, assignment, require_credential, \
                        raw, leading, quote, end, \
                        value, token, trailing, ch, route, \
                        extent, wrap, lead, closer, rest, glued, glued_span) {
      next_rescan_cover_start = 0
      next_rescan_cover_end = 0
      refused_span = ""
      raw = substr(source, start)
      match(raw, /^[ \t]*/)
      leading = substr(raw, 1, RLENGTH)
      sub(/^[ \t]+/, "", raw)
      quote = substr(raw, 1, 1)
      if (quote == "\"" || quote == "'" || quote == "`") {
        span_refused = 0
        if (leading == "" && !main_reading \
            && closed_key_quote(source, start, assignment, raw, quote))
          return 0
        raw = substr(raw, 2)
        end = quoted_end(raw, quote)
        if (end == 0) {
          # Truncated or malformed output after an opening quote. Open the
          # multiline capture like every other path and DEFER the shape
          # decision to the close (or leaf end), carrying open_guard so the
          # status-label rule still applies there. Classifying the fragment
          # available on THIS line instead missed a value whose text begins on
          # the NEXT one — a status label, its key, an opening quote, then a
          # newline before the credential. There the fragment is empty, so it
          # failed the shape test, the capture never opened, and the
          # continuation line has no assignment key of its own to match.
          # Inside a re-scan the status path takes the pre-deferral skip, which
          # is what stops this from re-opening the capture it just failed.
          if (require_credential && guard_rescan) return 0
          open_quote = quote
          open_value = raw
          open_guard =require_credential ? 1 : (span_refused ? 2 : 0)
          return 1
        }
        # Text glued to the closing quote continues the value, as the shell
        # joins `KEY=''<value>` (#555). Read it as an unquoted value of the
        # same key, with every gate an unquoted value has.
        glued = start + length(leading) + end + 1
        if (substr(source, glued, 1) ~ /^[A-Za-z0-9_$]$/) {
          # A short tail maps in context, and the context must be the text
          # the line holds: the key, then the quotes before the tail.
          glued_prefix = substr(source, start, glued - start)
          # The text closed_key_quote refused stays the span of this value:
          # the glued reading starts a span of its own.
          glued_span = refused_span
          emit_value(source, glued, assignment, require_credential)
          glued_prefix = ""
          next_rescan_cover_start = 0
          next_rescan_cover_end = 0
          refused_span = glued_span
        }
        value = substr(raw, 1, end - 1)
        # Empty quotes glued to a word (`""<value>`) are one shell word, and
        # the word is its value, which the glued reading above has read.
        if (value == "" && substr(raw, end + 1) ~ /^[A-Za-z0-9]/) return 0
        # Classify an edge-trimmed copy, replace the original. A quoted value
        # with padding (`" <secret>"`) failed the whitespace-is-prose test on
        # its padding alone, on this single-line path as well as the multiline
        # one. Internal whitespace is untouched, so prose still reads as prose.
        if (require_credential && !credential_shaped(edge_trim(value))) return 0
        if (version_reference(assignment, value)) return 0
        if (quote == "`" && value !~ /[^A-Z0-9,-]/ && issue_reference(assignment, value, substr(raw, end + 1), source, start, "")) return 0
        if (quote == "`" && route_reference(assignment, value)) return 0
        if (page_cursor(assignment)) return 0
        if (snapshot_handle(assignment, value)) return 0
        if (interpolated_reference(value)) return 0
        # The old reading blocked the prompt for a path, which also covered a
        # value after it on the line or below, as for operator_reference.
        # Raw exec probes see one physical line and cannot check the lines
        # below, so they keep the old reading, as closed_key_quote does.
        if (record_mode != "probe_raw" \
            && (key_file_path(value) || fill_in_placeholder(value))) {
          if (!path_tail(assignment, substr(raw, end + 1))) return 0
          refused_span = substr(raw, end + 1) "\n" leaf_tail
        }
        if (!main_reading && operator_reference(value)) {
          if (!exempt_tail(assignment, substr(raw, end + 1))) return 0
          refused_span = substr(raw, end + 1) "\n" leaf_tail
        }
        if (secret_object_name(assignment, value)) return 0
        # The placeholder does not hide a value later on the line, which the
        # old reading blocked the prompt for.
        # A spaced angle that is refused still has its value words after it
        # masked, as a refused exemption does.
        if (value ~ /^<[^>]*[ \t][^>]*>$/)
          refused_span = substr(raw, end + 1) "\n" leaf_tail
        if (spaced_angle(value)) {
          # The line below too: the old reading blocked the prompt for a
          # value there as well.
          if (!exempt_tail(assignment, substr(raw, end + 1))) return 0
          refused_span = substr(raw, end + 1) "\n" leaf_tail
        }
      } else {
        if (arrow_parameters(raw)) {
          if (substr(raw, arrow_end + 1) ~ /^[ \t]*["'`]/)
            return emit_value(source, start + length(leading) + arrow_end, \
                              assignment, require_credential)
          return 0
        }
        if (empty_note(assignment, leading, raw)) return 0
        if (prose_sentence(assignment, leading, raw)) return 0
        value = raw
        sub(/[ \t,;].*$/, "", value)
        if (already_redacted(value)) return 0
        # An unquoted `<...>` with spaces inside (`<your key>`) is one value,
        # but the cut above keeps only its first word. That word never passed
        # the placeholder test, so a placeholder was half-masked
        # (`[REDACTED] key>`) and a real value showed every word after the
        # first (`<hunter2 Summer>`). Take the whole span only when it closes
        # before the token ends, and judge it with the all-placeholder-words
        # rule. Otherwise the first word still decides exactly as before, and
        # the span only widens what is masked. A tab separates the words as
        # well, but the placeholder test admits only spaces, so a tab-bearing
        # span is always masked whole.
        extent = ""
        if (substr(raw, 1, 1) == "<" \
            && match(raw, /^<[A-Za-z][A-Za-z0-9_ \t.-]*>/) \
            && substr(raw, 1, RLENGTH) ~ /[ \t]/) {
          refused_span = substr(raw, RLENGTH + 1)
          ch = substr(raw, RLENGTH + 1, 1)
          if (ch == "" || ch == "'" || index(" \t\r,;\"`)]}", ch)) {
            extent = substr(raw, 1, RLENGTH)
            # Closers and quotes may follow a placeholder (`<your key>)`),
            # but text after them is a value glued to it
            # (`<your key>)q7tail`), which the first word decided before and
            # still does.
            rest = substr(raw, RLENGTH + 1)
            sub(/[ \t\r,;].*$/, "", rest)
            gsub(/[)}"`]/, "", rest)
            gsub(/\]/, "", rest)
            gsub(/'/, "", rest)
            if (rest == "" && angle_placeholder_words(tolower(extent))) return 0
            # Any other spaced span is a placeholder too, unless a word in
            # it or after it on the line is a value word; then the first
            # word decides as before and those words are masked with it.
            if (rest == "" && spaced_angle(extent) \
                && !exempt_tail(assignment, refused_span))
              return 0
            refused_span = refused_span "\n" leaf_tail
          }
        }
        token = value
        end = length(value)
        strip_quote = 0
        while (end > 0) {
          # Re-test after every strip, because the strip can walk INTO the
          # redaction sentinel. `password=[REDACTED]"}` loses `}` and then the
          # quote, and the next closer taken is the `]` that belongs to the
          # marker itself. The pre-loop test passed (the tail held a quote),
          # and after that
          # `[REDACTED` no longer matches, so the fragment is re-emitted as a
          # secret and a stray `]` appended. That compounds on every pass
          # (`[REDACTED]]`, `[REDACTED]]]`) and makes the prompt guard BLOCK
          # text agent-guard itself redacted.
          if (already_redacted(substr(value, 1, end))) return 0
          ch = substr(value, end, 1)
          # `\r` is edge whitespace, not value: scan_leaf splits on `\n` and
          # keeps the preceding carriage return, so on CRLF output the token is
          # `…"}\r` and this loop stopped on the CR before it could reach the
          # quote or the closers — leaving the exact shape #178 is about
          # unmasked on Windows, PowerShell, Docker and CI logs. Stripping it
          # keeps the replacement extent at the value: the CR stays in the text.
          if (ch == "\r") { end--; continue }
          if (ch == "}" || ch == "]" || ch == ")") { end--; continue }
          # One trailing quote closes the string the assignment SITS INSIDE; it
          # is not part of the value. A tool returning a serialized log leaf
          # puts the JSON string terminator right after the credential, and
          # leaving it attached made the token carry a quote, which
          # looks_like_reference() reads as a nested string — so the whole class
          # went unmasked (#178). Exactly one, only at the very end, so an
          # interior quote still marks a reference and the accessor forms in
          # the #169 assertions stay preserved.
          #
          # A line-start quoted assignment needs the same strip. The re-scan of
          # an outer quoted value can then rediscover a narrower short token;
          # emit_mapping suppresses that record only when an already-emitted
          # secret literal covers its exact value span (#180).
          if (strip_quote == 0 \
              && (ch == "\"" || ch == "'" || ch == "`")) {
            strip_quote = 1
            end--
            continue
          }
          break
        }
        value = substr(value, 1, end)
        # The strip above also takes a closer whose opener STARTS the value, so
        # `[hidden]` was recorded as `[hidden` and left `[REDACTED]]`. Pair the
        # leading openers with the closers stripped right after the value,
        # innermost first. Only the masked extent grows: every check below
        # still judges the stripped value, as it did before.
        wrap = 0
        lead = 0
        while (lead < end - 1 && index("[({", substr(value, lead + 1, 1))) lead++
        while (wrap < lead) {
          ch = substr(value, lead - wrap, 1)
          closer = (ch == "[") ? "]" : ((ch == "(") ? ")" : "}")
          if (substr(token, end + wrap + 1, 1) != closer) break
          wrap++
        }
        if (wrap > 0) extent = value substr(token, end + 1, wrap)
        if (!key_name_redact && self_named_reference(assignment, value, token, substr(raw, length(token) + 1, 1), substr(raw, length(token) + 1))) return 0
        if (!key_name_redact && !main_reading && !strip_quote \
            && code_reference(assignment, value, substr(raw, length(token) + 1, 1), substr(raw, length(token) + 1))) return 0
        if (type_annotation(assignment, value, token, substr(raw, length(token) + 1, 1), substr(raw, length(token) + 1))) return 0
        if (member_reference(assignment, value, substr(raw, length(token) + 1, 1), substr(raw, length(token) + 1))) return 0
        if (keyword_expression(assignment, value, substr(raw, length(token) + 1))) return 0
        if (secret_object_name(assignment, value)) return 0
        if (looks_like_reference(value, assignment, leading)) return 0
        if (bare_variable_reference(value)) return 0
        if (version_reference(assignment, value)) return 0
        if (issue_reference(assignment, value, substr(raw, length(token) + 1), source, start, substr(token, length(value) + 1))) return 0
        if (route_reference(assignment, value)) return 0
        # The token stops at the first space, so an unquoted method sees only
        # its own word; judge it with the next token as one route.
        if (value == token && substr(raw, length(token) + 1, 1) == " ") {
          route = substr(raw, length(token) + 2)
          sub(/[ \t,;].*$/, "", route)
          if (route_reference(assignment, value " " route)) return 0
        }
        if (prose_reference(assignment, value, raw)) return 0
        if (page_cursor(assignment)) return 0
        if (snapshot_handle(assignment, value)) return 0
        if (config_literal(value)) return 0
        if (record_mode != "probe_raw" \
            && (key_file_path(value) || fill_in_placeholder(value))) {
          if (!path_tail(assignment, substr(raw, length(token) + 1))) return 0
          refused_span = substr(raw, length(token) + 1) "\n" leaf_tail
        }
        if (prose_status_word(value)) return 0
        if (masked_placeholder(value)) return 0
        if (require_credential && !credential_shaped(edge_trim(value))) return 0
        # Eligibility is based on the complete token. For short values, scope
        # replacement to the complete assignment token so an ordinary
        # one-character literal is not replaced throughout the response.
        #
        # The status-label path deliberately does NOT scope: a value that has
        # passed credential_shaped is masked globally, exactly like one found
        # behind any other label. Scoping it left a recurrence visible —
        # `error: password: <secret>` followed by `retrying with <secret>`
        # masked only the labelled line. The false positives that scoping would
        # contain (a version string or a resource name scrubbed from a later
        # line) are not specific to this path: `response: token: v1.2.3` already
        # scrubs every v1.2.3 in the response on main. Consistency with the
        # other paths is worth more here than containing a bad guess, because a
        # displayed secret costs more than a mangled log line.
        if (char_length(value) < 4 && char_length(token) >= 4) {
          trailing = substr(token, end + wrap + 1)
          emit_mapping(assignment glued_prefix leading token,
                       assignment glued_prefix leading "[REDACTED]" trailing,
                       start + length(leading),
                       length(value), source,
                       length(assignment glued_prefix leading))
          emit_value_words(open_span_tail(refused_span), value)
          return 0
        }
        if (emit_secret(value, char_length(token))) {
          if (extent != "") emit_extent(extent)
          emit_value_words(open_span_tail(refused_span), value)
        }
        return 0
      }
      # emit_captured records a padded value (`" <secret> "`) trimmed and
      # whole, as the multiline close does. The line of a refused span holds
      # the word that refused it.
      if (span_refused && prose_capture(value)) {
        emit_span_words(substr(refused_span, 1, index(refused_span "\n", "\n") - 1))
        emit_value_words(open_span_tail(refused_span), value)
      } else if (emit_captured(value))
        emit_value_words(open_span_tail(refused_span), value)
      # Coordinates are relative to this scan_line source. Once scan_line
      # advances past the assignment delimiter it translates them to the new
      # `rest`, allowing only mappings from this exact emitted value occurrence
      # to be suppressed. Mixed quotes elsewhere in the span stay scannable.
      next_rescan_cover_start = start + length(leading) + 1
      next_rescan_cover_end = start + length(leading) + length(value)
      return 0
    }
    # Set assignment_start/assignment_length to the leftmost assignment in
    # `low` for one delimiter (`=` or `:`), without depending on which match
    # the awk implementation reports. POSIX requires match() to return the
    # leftmost match, but mawk 1.3.4 can return a longer match further right
    # when the pattern opens with an alternation, which dropped the first of
    # two assignments on one line from the candidates.
    #
    # Each assignment pattern ends in its delimiter and cannot contain it
    # anywhere else, and neither pattern looks past its last character. Two
    # matches of one pattern therefore never overlap, and a match that starts
    # further left ends before the reported one starts and is still a match
    # when the string is cut there. So re-match the text before the reported
    # match until nothing is found: the last match found is the leftmost one,
    # whether match() prefers the leftmost or the longest candidate. Candidates
    # that end at the same delimiter differ only in where they start, so there
    # the longest is also the leftmost. Without the delimiter in the text
    # before the match there is nothing to re-match.
    #
    # The patterns stay literal globals at each match() call: gawk recompiles
    # a pattern that arrives through a function parameter on every call.
    function assignment_match(text, delimiter) {
      if (delimiter == "=") return match(text, equals_assignment)
      return match(text, colon_assignment)
    }
    # The leftmost such key, from the quote on, in
    # quote_start/quote_length (0 and -1 when there is none). The pattern
    # opens with the colon before the quote, not with an alternation, so
    # match() reports the leftmost match on every awk. find_assignment
    # never sees it, so its colon does not break the rule there.
    function find_quote_colon(low) {
      quote_start = 0
      quote_length = -1
      if (match(low, quote_colon_assignment)) {
        quote_start = RSTART + 1
        quote_length = RLENGTH - 1
      }
    }
    # The leftmost key that opens a JSON string value, from the quote
    # through its delimiter, in leaf_colon_start/leaf_colon_length (0 and -1
    # when there is none). A key holds no colon, so the delimiter is the
    # first one after the quote.
    function find_leaf_colon(low) {
      leaf_colon_start = 0
      leaf_colon_length = -1
      if (copy_reading ? match(low, leaf_colon_copy_assignment) \
                       : match(low, leaf_colon_assignment)) {
        leaf_colon_start = RSTART + 1
        leaf_colon_length = index(substr(low, RSTART + 1, RLENGTH - 1), ":")
      }
    }
    function find_assignment(low, delimiter, before) {
      assignment_start = 0
      assignment_length = -1
      if (!assignment_match(low, delimiter)) return
      do {
        assignment_start = RSTART
        assignment_length = RLENGTH
        before = substr(low, 1, assignment_start - 1)
      } while (index(before, delimiter) > 0 && assignment_match(before, delimiter))
      # colon_assignment takes one whitespace character before the key: taking
      # the whole run made each start position rescan it, quadratic on a long
      # run (#585). Walk back to the start of the run, where it used to begin.
      if (delimiter == ":")
        while (assignment_start > 1 && index(" \t\r", substr(low, assignment_start, 1)) &&
               index(" \t\r", substr(low, assignment_start - 1, 1))) {
          assignment_start--
          assignment_length++
        }
    }
    # The reading in scan_line_once misses a key glued to a line locator
    # (`config/app.yml:3:password: <value>`, `3<U+2192>API_KEY=<value>`, #580)
    # and a line whose quotes are escaped inside a JSON string
    # (`"text":"\"token\": \"<value>\""`, #628). A second reading of a copy
    # of the line, without the locator and with `\"` unescaped, finds them.
    # It only adds records, so what the first reading masks stays masked,
    # also where a dotted key looks like a locator
    # (`spring.datasource.password:`). The copy is a line of its own, so the
    # quote state of the leaf is set aside around it, and a record the first
    # reading made is not made again. Only a key can follow the locator, so a
    # date or a clock time (`2026-08-02`, `12:30:00`) is not read twice.
    function scan_line(line,   whole, n, copy, saved_quote, saved_open, saved_guard, \
                       k, j, p, parts) {
      if (line_depth) { scan_line_once(line); return }
      whole = (open_quote == "" && !rescan_head)
      line_depth = 1
      split("", line_record)
      scan_line_once(line)
      line_depth = 0
      if (!whole || probe_found) return
      # The copy holds no key the line does not hold, so without one the
      # second reading has nothing to add.
      if (tolower(line) !~ key_stem) return
      copy = line
      # A locator is short; the cap keeps locator_length off a long line.
      n = locator_length(substr(copy, 1, 1024))
      if (n > 0 && substr(copy, n + 1, 1) ~ /^[A-Za-z_"'`]$/) copy = substr(copy, n + 1)
      # Note where each unescaped quote lands in the copy, so that a quote
      # the line had all along still reads as the end of its string.
      split("", copy_escaped)
      if (index(copy, "\\\"")) {
        k = split(copy, parts, /\\"/)
        p = 0
        for (j = 1; j < k; j++) {
          p += length(parts[j]) + 1
          copy_escaped[p] = 1
        }
        gsub(/\\"/, "\"", copy)
      }
      if (copy == line) return
      copy_line = copy
      copy_source = line
      saved_quote = open_quote
      saved_open = open_value
      saved_guard = open_guard
      open_quote = ""
      open_value = ""
      open_guard = 0
      copy_reading = 1
      line_depth = 1
      scan_line_once(copy)
      line_depth = 0
      copy_reading = 0
      open_quote = saved_quote
      open_value = saved_open
      open_guard = saved_guard
    }
    function scan_line_once(line, rest, end, low, eq_start, eq_length, \
                       colon_start, colon_length, start, matched_length, \
                       chose_colon, skip, status_guard, first, expansion, \
                       closed_value, key_opener, advance, advanced, head) {
      rest = line
      advanced = rescan_head
      rescan_head = 0
      rescan_cover_start = 0
      rescan_cover_end = 0
      if (open_quote != "") {
        end = quoted_end(rest, open_quote)
        if (end == 0) {
          open_value = open_value "\n" rest
          return
        }
        closed_value = open_value "\n" substr(rest, 1, end - 1)
        # Classify the EDGE-trimmed capture: an indented continuation line
        # carries leading spaces into closed_value, and the whitespace test
        # would reject the credential before emit_captured could trim it.
        # Internal whitespace is untouched, so it still marks prose.
        if (open_guard != 1 || credential_shaped(edge_trim(closed_value))) {
          close_capture(closed_value)
          open_quote = ""
          open_value = ""
          open_guard = 0
          rest = substr(rest, end + 1)
          advanced = 1
        } else {
          # The capture scans forward for ANY matching quote, so the one it
          # closed on often belongs to something else entirely — typically the
          # OPENING quote of a credential further down. Re-scanning only what
          # was absorbed then leaves that credential stranded on the far side
          # of a quote the capture ate, with its key consumed too, so nothing
          # masks it. Hand the re-scan the absorbed text AND the rest of this
          # line starting at that quote, which reconstructs the original text
          # exactly, and consume the line here.
          guard_rescan_leaf(closed_value substr(rest, end))
          rest = ""
        }
      }
      # What closed_key_quote reads before a key: the line, without the
      # end of a value that opened on a line above.
      key_scan_source = rest
      while (length(rest) > 0) {
        low = tolower(rest)
        # No key, no assignment: the same exit as when no pattern matches,
        # without matching each pattern against the whole text.
        if (low !~ key_stem) break
        find_assignment(low, "=")
        eq_start = assignment_start
        eq_length = assignment_length
        find_assignment(low, ":")
        colon_start = assignment_start
        colon_length = assignment_length
        if (copy_reading) find_quote_colon(low)
        else quote_start = 0
        if (quote_start > 0 && (colon_start == 0 || quote_start < colon_start)) {
          colon_start = quote_start
          colon_length = quote_length
        }
        find_leaf_colon(low)
        if (leaf_colon_start > 0 && (colon_start == 0 || leaf_colon_start < colon_start)) {
          colon_start = leaf_colon_start
          colon_length = leaf_colon_length
        }

        start = eq_start
        matched_length = eq_length
        chose_colon = 0
        if (colon_start > 0 && (start == 0 || colon_start < start)) {
          start = colon_start
          matched_length = colon_length
          chose_colon = 1
        }
        if (start == 0) break

        # Whitespace-prefixed colon form: if the text before the whitespace run
        # is a known status label, this MAY be a prose chain (`error: password:
        # authentication is disabled`) rather than an assignment. The label
        # cannot settle it on its own, so hand the decision to the value-side
        # gate in emit_value instead of skipping outright (#156) — prose stays
        # visible, a credential-shaped value still masks. Any other
        # colon-terminated label (`response:`) is treated as structured output.
        # This also covers the chained shape (`response: error: api_key: ...`),
        # whose innermost label is a status word: the value decides there too.
        skip = 0
        status_guard = 0
        first = substr(rest, start, 1)
        # `:` joined the equals delimiter class only for a serialized string
        # leaf (`{"log":"API_KEY=<secret>"}`), where it is immediately followed
        # by the quote that opens the leaf. Without requiring that quote, valid
        # compact source such as the JavaScript labelled statement
        # `label:API_KEY=config.apiKey;` becomes newly reachable and the shared
        # prompt guard blocks it. Preserve the pre-widening behavior for an
        # unquoted key after a colon while keeping the quoted JSON form.
        if (!chose_colon && first == ":") {
          key_opener = substr(rest, start + 1, 1)
          if (key_opener != "\"" && key_opener != "'" && key_opener != "`")
            skip = 1
        }
        if (chose_colon && start > 1) {
          # `\r` belongs with space and tab here, or the guard misses the shape
          # the delimiter widening just made reachable: with a carriage return
          # between the label and the key (`error:\rpassword: <prose>`) the
          # colon assignment now matches AT the CR, this test saw a character
          # that was not space or tab, the status label went unrecognised, and
          # the prose chain the allowlist exists to protect was masked.
          if ((first == " " || first == "\t" || first == "\r") &&
              match(substr(low, 1, start - 1), status_label))
            status_guard = 1
          # `${NAME:-default}` / `${NAME:?message}` / `${NAME:=x}` / `${NAME:+x}`
          # is a shell parameter expansion, not an assignment: the operator makes
          # the trailing text a fallback, never the value of the variable. The
          # value gate above rejects the whole `${...}` token; without this
          # the inner `{NAME:` would still read as a JSON/map assignment.
          # Requiring the operator keeps `${password: value}` masked.
          else if (first == "{" && substr(rest, start - 1, 1) == "$") {
            expansion = substr(rest, start + matched_length, 1)
            if (expansion == "-" || expansion == "=" \
                || expansion == "?" || expansion == "+")
              skip = 1
          }
        }

        # Emit exactly the quoted value or the next unquoted token. Continuing
        # after the delimiter finds multiple assignments on one log line while
        # leaving adjacent status text untouched.
        next_rescan_cover_start = 0
        next_rescan_cover_end = 0
        # self_named_reference only applies to a field that starts its line.
        # Nothing of the line may have been consumed yet, and what precedes
        # the key is indentation, one diff marker and declaration keywords.
        # A line locator may come first, as grep -n, rg, git grep -n, cat -n
        # and nl print one: `path:14:`, `14:`, the context forms `path-14-`
        # and `14-`, a padded number and a tab, or a number and the Read arrow.
        # Without a line number it is a file path (`src/a.ts:`, as rg
        # --no-heading prints it), since a bare `name:` is a key of its own
        # (`user: bob`). Its
        # path part is made of file path characters only, so that the tail of
        # a connection string or of `key=value` log text is not one
        # (`Server=db;Database=app:1: Password=...`), and holds a letter,
        # since digits and dots alone are a clock time, a date or an address
        # (`12:34: password: ...`, `10.0.0.1:5432: ...`). It does not start
        # with `+` or `-`, which would be a diff marker glued to it. Both
        # separators are the same, as the tools print them: `web-1:` is a
        # host or pod name in front of a log line, not a locator.
        #
        # A field that starts its line has little in front of it, so when
        # its `:` or `=` ends more than 1024 bytes into the line the field is
        # in mid-line and none of this runs. Below the limit the key and the
        # locator are cut off by without_key_tail and locator_length, each in
        # one pass over the text: as patterns they took quadratic time on a
        # long run of name or path characters, and one 260 KB line took
        # minutes. The limit also bounds those walks under busybox awk, whose
        # substr() costs time in proportion to the string it reads from.
        key_line_start = 0
        key_declared = 0
        if (!key_name_redact && !advanced && !skip \
            && start + matched_length - 1 <= 1024) {
          head = without_key_tail(substr(rest, 1, start + matched_length - 1))
          head = substr(head, locator_length(head) + 1)
          key_line_start = (head ~ /^[+-]?[ \t\r]*((export|const|let|var|public|private|protected|readonly|static)[ \t]+)*$/)
          key_declared = (head ~ /^[+-]?[ \t\r]*(export[ \t]+)?(const|let|var)[ \t]+$/)
        }
        if (!skip) {
          key_line = line
          key_offset = length(line) - length(rest) + start - 1
          head = substr(rest, start, matched_length)
          # issue_reference counts the quotes before its key on the whole line.
          issue_offset = 0
          if (head ~ /Secret`?[ \t]*:$/) {
            issue_line = line
            issue_offset = length(line) - length(rest)
          }
          if (emit_value(rest, start + matched_length, head, status_guard)) break
        }
        advance = start + matched_length - 1
        if (next_rescan_cover_end > 0) {
          rescan_cover_start = next_rescan_cover_start - advance
          rescan_cover_end = next_rescan_cover_end - advance
        } else if (rescan_cover_end > 0) {
          rescan_cover_start -= advance
          rescan_cover_end -= advance
          if (rescan_cover_end < 1) {
            rescan_cover_start = 0
            rescan_cover_end = 0
          }
        }
        rest = substr(rest, advance + 1)
        advanced = 1
      }
    }
    # leaf_tail holds the lines of the leaf below the one scan_line reads,
    # so emit_value can check what follows an empty value
    # (closed_key_quote, empty_note).
    function scan_leaf(value, newline, line) {
      open_quote = ""
      open_value = ""
      open_guard = 0
      leaf_tail = value
      while ((newline = index(leaf_tail, "\n")) > 0) {
        line = substr(leaf_tail, 1, newline - 1)
        leaf_tail = substr(leaf_tail, newline + 1)
        scan_line(line)
      }
      line = leaf_tail
      leaf_tail = ""
      scan_line(line)
      # Truncated output can omit a closing quote. Redact the leaf remainder.
      if (open_quote != "") {
        if (open_guard != 1 || credential_shaped(edge_trim(open_value)))
          close_capture(open_value)
        else
          guard_rescan_leaf(open_value)
      }
      open_quote = ""
      open_value = ""
      open_guard = 0
    }
    {
      if (record_mode == "probe_raw") {
        # Raw invalid-byte output is one logical plaintext leaf even though awk
        # presents it as physical records. Keep quote state across records so a
        # sanitized-looking first line cannot hide a credential continuation.
        if (!probe_found) scan_line($0)
        if (probe_found) exit
        next
      }
      record_ended_at_boundary = 0
      # Split once rather than searching/copying the remaining line for every
      # span; dense escaped controls must not turn the fast path quadratic.
      split($0, frame_spans, /[\036\037]/)
      frame_span_index = 1
      frame_span_end = length(frame_spans[frame_span_index])
      for (i = 1; i <= length($0); i++) {
        ch = substr($0, i, 1)
        # Append ordinary bytes as one span. The byte state machine still owns
        # escapes and leaf boundaries, including escapes across physical lines.
        # Repeated single-byte concatenation is quadratic on BSD awk even for
        # a clean line if a newline or one escaped control byte defeats framing.
        if (!escaped && index(escape boundary, ch) == 0) {
          leaf = leaf substr($0, i, frame_span_end - i + 1)
          i = frame_span_end
          record_ended_at_boundary = 0
        } else if (escaped) {
          leaf = leaf ch
          escaped = 0
          record_ended_at_boundary = 0
        } else if (ch == escape) {
          escaped = 1
          record_ended_at_boundary = 0
        } else if (ch == boundary) {
          if (record_mode != "probe" || !probe_found) scan_leaf(leaf)
          leaf = ""
          record_ended_at_boundary = 1
          if (record_mode == "probe" && probe_found) exit
        } else {
          leaf = leaf ch
          record_ended_at_boundary = 0
        }
        if (i > frame_span_end) {
          frame_span_index++
          frame_span_end = i + length(frame_spans[frame_span_index])
        }
      }
      # awk removes physical newlines that came from a JSON leaf, so restore
      # those as data. A record-ending boundary is followed by a synthetic
      # transport newline; do not insert that separator into the next leaf.
      if (!record_ended_at_boundary) leaf = leaf "\n"
    }
    END {
      if (record_mode == "probe_raw") {
        # A truncated multiline quote is evaluated only after the complete raw
        # capture has been scanned. This mirrors scan_leaf without resetting
        # open_quote/open_value at every physical newline.
        # Same status-label gate as the scan_leaf termination above: without
        # it a >64 KiB invalid-UTF-8 capture ending in an unterminated prose
        # chain was replaced wholesale, contradicting the gate everywhere else.
        if (!probe_found && open_quote != "") {
          if (open_guard != 1 || credential_shaped(edge_trim(open_value)))
            close_capture(open_value)
          else
            guard_rescan_leaf(open_value)
        }
        exit
      }
      # Valid framed input always terminates each leaf with RS. Preserve a final
      # partial record conservatively if a producer ever ends without one.
      if (length(leaf) > 0) scan_leaf(leaf)
    }
AG_SECRETISH_AWK
}

# Set output_bytes to the byte length of $1. Returns 1 when wc yields no
# well-formed count; each caller decides what a malformed count means. The count
# is returned in a variable, not on stdout, so callers spawn no extra subshell.
output_byte_count() {
  output_bytes=$(printf '%s' "$1" | LC_ALL=C wc -c | tr -d '[:space:]')
  case "$output_bytes" in
    ''|*[!0-9]*) return 1 ;;
  esac
}

# Bind the live post-tool probe's replacement to this invocation's diagnostic
# log record. A report of "the sentinel came back masked" is otherwise a
# constant that can be produced without running anything; with the run id the
# reader can look the same invocation up in `agent-guard logs export` and see
# `hook-post-tool` finish as `masked`. The id proves that a PostToolUse rewrite
# happened here, not which tool route carried it - the log schema is metadata
# only and records no tool name. Empty whenever no verifiable record exists, and
# the sentinel then masks to the bare placeholder.
#
# This is the one place in the redaction path whose output differs between two
# otherwise identical runs, and the unpredictability is the point: a constant
# expected value can be reported without running anything. Nothing about WHICH
# values get masked varies - only this one sentinel's replacement text.
live_probe_run_id() {
  [ -n "$AG_AUDIT_FILE" ] || return 0
  audit_run_id_valid "$AG_AUDIT_ID" || return 0
  printf '%s' "$AG_AUDIT_ID"
}

# Record only that this audit invocation handled the public harmless sentinel.
# The empty private directory carries no tool output or other user content, and
# mkdir is atomic: a pre-existing file, directory, or symlink makes the marker
# fail closed and the replacement stays the bare placeholder.
audit_mark_live_probe() {
  [ -n "$AG_AUDIT_FILE" ] || return 1
  audit_run_id_valid "$AG_AUDIT_ID" || return 1
  live_probe_dir=$(audit_directory) || return 1
  [ "$AG_AUDIT_FILE" = "$live_probe_dir/event-$AG_AUDIT_ID" ] || return 1
  live_probe_marker="$live_probe_dir/live-probe-$AG_AUDIT_ID"
  (umask 077; mkdir "$live_probe_marker") 2>/dev/null || return 1
  if live_probe_marker_valid "$AG_AUDIT_ID" "$live_probe_dir"; then
    AG_LIVE_PROBE_MARKER=$live_probe_marker
    return 0
  fi
  rmdir "$live_probe_marker" 2>/dev/null || :
  return 1
}

response_drops_live_probe() {
  printf '%s' "$1" | jq -e --arg probe "$LIVE_POST_TOOL_PROBE" \
    'any(.. | strings; contains($probe)) | not' >/dev/null 2>&1
}

# A prior live-probe replacement may pass through another PostToolUse event. It
# is trusted only when its exact generated id resolves to both the private
# sentinel sidecar and a bounded metadata record proving that a post-tool
# invocation finished masked. Prefixes, id shape, and an ordinary masked record
# are not provenance: forged lookalikes stay subject to PII.
live_probe_audit_record_exists() {
  live_probe_id=$1
  live_probe_dir=$2
  audit_run_id_valid "$live_probe_id" || return 1
  live_probe_file="$live_probe_dir/event-$live_probe_id"
  [ -f "$live_probe_file" ] && [ ! -L "$live_probe_file" ] || return 1
  [ "$(file_stat access -P "$live_probe_file")" = "$(id -u):600" ] || return 1
  live_probe_marker_valid "$live_probe_id" "$live_probe_dir" || return 1
  live_probe_bytes=$(wc -c <"$live_probe_file" | tr -d '[:space:]')
  case "$live_probe_bytes" in ''|*[!0-9]*) return 1 ;; esac
  [ "$live_probe_bytes" -le 2048 ] || return 1
  jq -e --arg id "$live_probe_id" '
      select(type == "object"
             and .schema == 1
             and .run_id == $id
             and .command == "hook-post-tool"
             and (.host == "claude" or .host == "codex")
             and .phase == "finished"
             and .outcome == "masked")
      | true
    ' "$live_probe_file" >/dev/null 2>&1
}

# Return at most sixteen provenance-verified, whole-leaf replacements. The
# response itself is already capped before this path; the tighter candidate cap
# bounds filesystem work even for adversarial output containing many lookalikes.
trusted_live_probe_replacements() {
  live_probe_response=$1
  case "$live_probe_response" in
    *"$LIVE_POST_TOOL_REPLACEMENT_PREFIX"*) ;;
    *) printf '%s' '[]'; return 0 ;;
  esac
  live_probe_dir=$(audit_directory) || {
    printf '%s' '[]'
    return 0
  }
  live_probe_candidates=$(printf '%s' "$live_probe_response" \
    | jq -c --arg prefix "$LIVE_POST_TOOL_REPLACEMENT_PREFIX" \
        --arg run_id_re "$AUDIT_RUN_ID_JQ_REGEX" '
        [.. | strings
         | select(startswith($prefix))
         | .[($prefix | length):] as $id
         | select($id | test($run_id_re))]
        | unique | .[:16][]
      ' 2>/dev/null) || {
    printf '%s' '[]'
    return 0
  }
  [ -n "$live_probe_candidates" ] || {
    printf '%s' '[]'
    return 0
  }
  printf '%s\n' "$live_probe_candidates" \
    | while IFS= read -r live_probe_candidate; do
        live_probe_id=$(printf '%s' "$live_probe_candidate" \
          | jq -r --arg prefix "$LIVE_POST_TOOL_REPLACEMENT_PREFIX" \
              '.[($prefix | length):]' 2>/dev/null) || continue
        if live_probe_audit_record_exists "$live_probe_id" "$live_probe_dir"; then
          printf '%s\n' "$live_probe_candidate"
        fi
      done \
    | jq -sc 'unique' 2>/dev/null
}

# --- Known values from the project's own dotenv files (#445) ------------------
# A secret under a generic key (APP_SEED=...) has no vendor prefix and no
# secret-like key name, so no detector below can recognize it in output on its
# own. In AGENT_GUARD_DENY_READ_MODE=mask, where the user already lets Agent
# Guard's own process read protected files, the values of the root dotenv
# files are treated as known secrets: every exact occurrence in output becomes
# [REDACTED] through the same literal records as any other finding.
#
# The one switch point. In `block` mode (the default) no protected file is
# ever opened. AGENT_GUARD_KNOWN_VALUE_REDACT=off turns it off in mask mode;
# AGENT_GUARD_OUTPUT_REDACT=off never reaches the detector at all.
known_value_redact_enabled() {
  # deny_read_mode's own values, without a command substitution per event:
  # only an exact `mask` opts in; unset, `block` and invalid values do not.
  [ "${AGENT_GUARD_DENY_READ_MODE:-block}" = mask ] || return 1
  case "${AGENT_GUARD_KNOWN_VALUE_REDACT:-on}" in
    off) return 1 ;;
  esac
  return 0
}

# Print, one per line, the values of the dotenv files directly in the project
# directory and in its Git top level (no recursion). A file counts when its
# basename is a deny-read rule (with that rule's template and source-module
# exemptions, so `.env.example` is skipped) and mask-file reads it as dotenv.
# Symlinks are skipped. A file mask-file cannot read or parse (unreadable,
# over 64 KiB, outside its dotenv subset) contributes no values; masking by
# every other rule continues. Values shorter than 8 bytes, booleans, numbers,
# empty values and values with fewer than two of letters, digits and other
# characters (a plain word) are dropped. Nothing is written to disk or to stderr.
known_env_values() (
  kv_base=$ag_known_value_base
  [ -n "$kv_base" ] && [ -d "$kv_base" ] || kv_base=.
  kv_base=$(CDPATH= cd -- "$kv_base" 2>/dev/null && pwd -P) || exit 0
  [ -f "$DENY_READ_PATHS" ] || exit 0
  kv_top=
  if command -v git >/dev/null 2>&1; then
    kv_top=$(CDPATH= cd -- "$kv_base" && git rev-parse --show-toplevel 2>/dev/null) \
      || kv_top=
    if [ -n "$kv_top" ]; then
      kv_top=$(CDPATH= cd -- "$kv_top" 2>/dev/null && pwd -P) || kv_top=
    fi
    [ "$kv_top" != "$kv_base" ] || kv_top=
  fi
  kv_raw=$(
  for kv_dir in "$kv_base" ${kv_top:+"$kv_top"}; do
    for kv_file in "$kv_dir"/.[!.]* "$kv_dir"/..?* "$kv_dir"/*; do
      kv_name=${kv_file##*/}
      # A cheap superset of the dotenv names; the deny rules and mask-file
      # below make the actual decision.
      # Each pattern opens with a parenthesis: bash 3.2 cannot read a bare
      # closing one inside a command substitution.
      case $kv_name in
        (*env*|.dev.vars*) ;;
        (*) continue ;;
      esac
      [ -f "$kv_file" ] && [ ! -L "$kv_file" ] || continue
      [ "$(mask_file_format "$kv_file" 2>/dev/null)" = dotenv ] || continue
      DENY_SCAN_FAILED=0
      candidate_matches_deny "$kv_name" || continue
      # A character match that did not run (DENY_SCAN_FAILED) did not show
      # whether the file is on the list. It is not opened, and the values are
      # not known: status 2.
      [ "$DENY_SCAN_FAILED" -eq 0 ] || exit 2
      mask_file "$kv_file" values 2>/dev/null || :
    done
  done
  )
  # Any other status is a collection cut short, which leaves them unknown too.
  [ "$?" -eq 0 ] || exit 2
  printf '%s\n' "$kv_raw" | LC_ALL=C awk '
    length($0) < 8 { next }
    tolower($0) ~ /^(true|false|yes|no|on|off)$/ { next }
    /^[-+]?[0-9]+([.][0-9]+)?$/ { next }
    {
      # At least two of letters, digits and other characters, so a plain
      # word such as `development` or `localhost` is not a known value.
      k = ($0 ~ /[A-Za-z]/) + ($0 ~ /[0-9]/) + ($0 ~ /[^A-Za-z0-9]/)
      if (k >= 2) print
    }
  '
)

# JSON-string records for the known values that occur in the decoded output
# strings file $1. Only values present in the output become records, so a
# large dotenv file cannot push the bundle over its record cap. Literal
# index() matching: a value is never a regex. A matcher failure fails the
# detector, and the caller then masks conservatively. Callers check
# known_value_redact_enabled first, so `block` mode forks nothing here.
known_env_value_records() (
  [ -s "$1" ] || exit 0
  kv_values=$(known_env_values) || {
    # Status 2: the values are not known, which fails the detector too.
    [ "$?" -ne 2 ] || exit 1
    kv_values=
  }
  [ -n "$kv_values" ] || exit 0
  kv_found=$(printf '%s\n' "$kv_values" | LC_ALL=C awk '
    NR == FNR { if (!($0 in want)) { want[$0] = 1; n++ }; next }
    n > 0 {
      for (v in want)
        if (index($0, v)) { print v; delete want[v]; n-- }
    }
  ' - "$1") || exit 1
  [ -n "$kv_found" ] || exit 0
  printf '%s\n' "$kv_found" | jq -Rc 'select(length > 0)' 2>/dev/null
)

# mktemp_files VAR...: assign each named variable its own mktemp_file path. If
# an allocation fails, remove the files this call already made (in one rm) and
# return 1, so the caller fails closed with nothing left behind. Each path is
# still allocated through $(...): rundir_temp_file changes umask and noclobber
# in the shell that runs it. The arguments are fixed variable names in code,
# never input, which is what makes the eval safe. Allocated paths rotate onto
# the end of the positional list, so a failure can drop the names not yet
# assigned and pass exactly the allocated paths to rm.
mktemp_files() {
  mktemp_files_left=$#
  while [ "$mktemp_files_left" -gt 0 ]; do
    mktemp_files_path=$(mktemp_file) || {
      shift "$mktemp_files_left"
      [ "$#" -eq 0 ] || rm -f "$@"
      return 1
    }
    eval "$1=\$mktemp_files_path"
    shift
    set -- "$@" "$mktemp_files_path"
    mktemp_files_left=$((mktemp_files_left - 1))
  done
}

# Collect JSON-string records for the literal secrets present in the response
# JSON ($1): gitleaks findings plus the env-assignment heuristic and compact
# token rules. The env heuristic scans each string leaf independently so quote
# state can never cross a stdout/stderr or array boundary. $2 = findings keeps
# only the gitleaks findings, what blocks a file write.
# Materialize every detector stage before consuming its output. POSIX pipelines
# expose only their final command status, so a producer that writes a prefix and
# then fails must never be indistinguishable from a successful empty detector.
detect_output_secret_records() (
  response=$1
  env_records=${2:-yes}
  mktemp_files detector_input detector_strings detector_records \
    detector_work_a detector_work_b || exit 1
  detector_cleanup() {
    rm -f "$detector_input" "$detector_strings" "$detector_records" \
      "$detector_work_a" "$detector_work_b" ${detector_report:+"$detector_report"}
  }
  detector_fail() {
    detector_cleanup
    exit 1
  }

  : >"$detector_records" || detector_fail
  printf '%s' "$response" >"$detector_input" || detector_fail
  jq -rj 'if type == "string" then . else [.. | strings] | join("\n") end' \
    <"$detector_input" >"$detector_strings" 2>/dev/null || detector_fail

  gl=${GITLEAKS_READY_BIN:-}
  [ -n "$gl" ] && [ -x "$gl" ] || detector_fail
  [ -f "$GITLEAKS_CONFIG" ] || detector_fail
  if output_scan_input_exceeds_cap "$response"; then
      printf '%s\n' '{"agent_guard_whole_leaf":true}' \
        >>"$detector_records" || detector_fail
  else
      detector_report=$(mktemp_file) || detector_fail
      # gitleaks removes the report path and creates it again, so the file
      # takes the scanner's umask, not the mode mktemp gave it. The report
      # holds the found values unredacted: keep it private even when the
      # temp file had to land outside the run directory (#559).
      # Tool output is hook input: scanned from the private directory, so a
      # .gitleaksignore in the session's directory cannot drop a record, and
      # with GITLEAKS_HOOK_INPUT_FLAG, so neither can an allow comment in it.
      gitleaks_hook_scan_dir || {
        gitleaks_hook_scan_refusal "$?" "tool output"
        detector_fail
      }
      if gitleaks_helper_selected; then
        (
          ulimit -f 128 >/dev/null 2>&1 || exit 2
          umask 077
          gitleaks_exec "$GITLEAKS_HOOK_CWD" "$gl" stdin "$GITLEAKS_HOOK_INPUT_FLAG" --report-format json --report-path "$detector_report" \
            --no-banner --config "$GITLEAKS_HOOK_CONFIG" <"$detector_strings"
        ) >/dev/null 2>&1
      else
        (
          ulimit -f 128 >/dev/null 2>&1 || exit 2
          umask 077
          CDPATH= cd -P -- "$GITLEAKS_HOOK_CWD" || exit 2
          [ -O . ] && [ ! -e .gitleaksignore ] && [ ! -L .gitleaksignore ] || exit 2
          "$gl" stdin "$GITLEAKS_HOOK_INPUT_FLAG" --report-format json --report-path "$detector_report" \
            --no-banner --config "$GITLEAKS_HOOK_CONFIG" <"$detector_strings"
        ) >/dev/null 2>&1
      fi
      detector_status=$?
      case "$detector_status" in 0|1) ;; *) detector_fail ;; esac
      [ -s "$detector_report" ] || detector_fail
      # Validate and extract in one parser invocation. Partial records a
      # parser error leaves in the private records file are never printed:
      # detector_fail discards the file before the final cat.
      jq -sc 'if length == 0 or any(.[]; type != "array")
              then error("invalid scanner report") else .[] end
             | .[]? | (.Secret // empty)
             | select(type == "string" and length > 0)' \
        "$detector_report" >>"$detector_records" 2>/dev/null || detector_fail
      rm -f "$detector_report"
      detector_report=
  fi

  if [ "$env_records" = yes ]; then
    frame_json_string_leaves <"$detector_input" \
      >"$detector_work_a" 2>/dev/null || detector_fail
    secretish_env_values <"$detector_work_a" \
      >>"$detector_records" 2>/dev/null || detector_fail
  elif [ "$env_records" = findings ]; then
    cat "$detector_records"
    detector_status=$?
    detector_cleanup
    exit "$detector_status"
  fi

  # Bearer tokens land in work_b first, so one jq run prints the JWT records
  # and then the bearer records. grep -o and awk end every line they write,
  # so no line runs from one file into the next.
  grep -Eio 'bearer[[:blank:]]+[-A-Za-z0-9._~+/=]+' \
    <"$detector_strings" >"$detector_work_a" 2>/dev/null
  detector_status=$?
  case "$detector_status" in 0|1) ;; *) detector_fail ;; esac
  awk '{ tok = $2; if (length(tok) >= 8) print tok }' \
    <"$detector_work_a" >"$detector_work_b" 2>/dev/null || detector_fail
  grep -Eo 'eyJ[A-Za-z0-9_-]+\.eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+' \
    <"$detector_strings" >"$detector_work_a" 2>/dev/null
  detector_status=$?
  case "$detector_status" in 0|1) ;; *) detector_fail ;; esac
  jq -Rc 'select(length > 0)' "$detector_work_a" "$detector_work_b" \
    >>"$detector_records" 2>/dev/null || detector_fail

  if known_value_redact_enabled; then
    known_env_value_records "$detector_strings" \
      >>"$detector_records" 2>/dev/null || detector_fail
  fi

  cat "$detector_records"
  detector_status=$?
  detector_cleanup
  exit "$detector_status"
)

# Bound secret records before materializing them in a shell variable or passing
# the resulting JSON through exec argv. The raw-record cap is intentionally
# conservative: duplicates still count because stopping after a prefix cannot
# prove that later records contain no new secret. Callers fail closed when
# either cap is crossed.
bundle_secret_records() (
  mktemp_files bundle_input bundle_records bundle_output || exit 1
  if ! cat >"$bundle_input" \
    || ! LC_ALL=C awk '
        BEGIN {
          max_records = 256
          max_bytes = 65536
        }
        {
          record_count++
          record_bytes += length($0) + 1
          if (record_count > max_records || record_bytes > max_bytes) {
            print "{\"agent_guard_whole_leaf\":true}"
            exceeded = 1
            exit
          }
          records[record_count] = $0
        }
        END {
          if (!exceeded)
            for (i = 1; i <= record_count; i++) print records[i]
        }
      ' <"$bundle_input" >"$bundle_records" \
    || ! jq -sc "$JQ_SETTLE_EXTENTS"'
        if any(.[]; type == "object" and .agent_guard_whole_leaf == true)
        then {whole_leaf: true, secrets: []}
        else {whole_leaf: false, secrets: settle_extents}
        end
      ' <"$bundle_records" >"$bundle_output" 2>/dev/null; then
    rm -f "$bundle_input" "$bundle_records" "$bundle_output"
    exit 1
  fi
  cat "$bundle_output"
  bundle_status=$?
  rm -f "$bundle_input" "$bundle_records" "$bundle_output"
  exit "$bundle_status"
)

detect_output_secret_bundle() (
  bundle_response=$1
  mktemp_files bundle_raw bundle_json || exit 1
  if ! detect_output_secret_records "$bundle_response" "${2:-yes}" >"$bundle_raw" \
    || ! bundle_secret_records <"$bundle_raw" >"$bundle_json"; then
    rm -f "$bundle_raw" "$bundle_json"
    exit 1
  fi
  cat "$bundle_json"
  bundle_status=$?
  rm -f "$bundle_raw" "$bundle_json"
  exit "$bundle_status"
)

# Parse a completed detector bundle once. The jq output is staged privately and
# accepted only after successful completion, then decoded as two newline-bounded
# fields without invoking another parser that could fail after partial output.
classify_secret_bundle() {
  classify_bundle_value=$1
  BUNDLE_MODE=
  BUNDLE_SECRETS=
  # A scan with no findings: exactly what the parse below sets for it.
  case "$classify_bundle_value" in
    '{"whole_leaf":false,"secrets":[]}')
      BUNDLE_MODE=secrets
      BUNDLE_SECRETS='[]'
      return 0
      ;;
  esac
  mktemp_files classify_bundle_input classify_bundle_output || return 1
  if ! printf '%s' "$classify_bundle_value" >"$classify_bundle_input" \
    || ! jq -jr '
      if type != "object"
         or (.whole_leaf | type) != "boolean"
         or (.secrets | type) != "array"
         or any(.secrets[];
                ((type == "string")
                 or (type == "object"
                     and (.literal | type) == "string"
                     and (.replacement | type) == "string"
                     and ((.contextual // false) | type) == "boolean"))
                | not)
      then error("invalid secret bundle")
      elif .whole_leaf
      then "whole_leaf\n[]\n"
      else "secrets\n\(.secrets | tojson)\n"
      end
    ' <"$classify_bundle_input" >"$classify_bundle_output" 2>/dev/null; then
    rm -f "$classify_bundle_input" "$classify_bundle_output"
    return 1
  fi
  classify_bundle_lines=0
  while IFS= read -r classify_bundle_line; do
    classify_bundle_lines=$((classify_bundle_lines + 1))
    case "$classify_bundle_lines" in
      1) BUNDLE_MODE=$classify_bundle_line ;;
      2) BUNDLE_SECRETS=$classify_bundle_line ;;
      *)
        rm -f "$classify_bundle_input" "$classify_bundle_output"
        BUNDLE_MODE=
        BUNDLE_SECRETS=
        return 1
        ;;
    esac
  done <"$classify_bundle_output"
  rm -f "$classify_bundle_input" "$classify_bundle_output"
  [ "$classify_bundle_lines" -eq 2 ] || return 1
  case "$BUNDLE_MODE:$BUNDLE_SECRETS" in
    whole_leaf:'[]'|secrets:'['*']') return 0 ;;
  esac
  BUNDLE_MODE=
  BUNDLE_SECRETS=
  return 1
}

# Remove the four work files of detect_printenv_argument_secret_records.
printenv_detect_cleanup() {
  rm -f "$printenv_args_file" "$printenv_entries_file" \
    "$printenv_work_a" "$printenv_work_b"
}

# `printenv NAME` prints only the value, so the output loses the secret-bearing
# variable name that secretish_env_values needs as context. Reconstruct that
# context from simple variable-name arguments, then emit only the detected
# values for literal redaction of the original bare output. GNU printenv emits
# every present argument while BSD printenv emits only the first; compare the
# captured output with both models before deciding which requested values were
# actually emitted. This intentionally ignores options and invalid names; the
# normal gitleaks scan still covers them.
detect_printenv_argument_secret_records() {
  response=$1
  shift
  [ "$#" -gt 1 ] || return 0
  cmd_name=${1##*/}
  [ "$cmd_name" = printenv ] || return 0
  shift
  [ "${1:-}" = "--" ] && shift
  [ "$#" -gt 0 ] || return 0
  mktemp_files printenv_args_file printenv_entries_file \
    printenv_work_a printenv_work_b || return 1

  # Do not replay the complete printenv argument list into a second process
  # argv: the original command can fit while jq's extra argv entries cross
  # ARG_MAX. NUL is the only byte a process argument cannot contain, so this
  # preserves every argument boundary without reserving another sentinel.
  # jq 1.6 raw slurp drops a final NUL. Append a non-NUL terminal field so the
  # preceding argument delimiter survives, then validate/remove only that field.
  if ! { printf '%s\0' "$@" && printf '.'; } >"$printenv_args_file" \
    || ! jq -Rsc '
    def trim_trailing_newlines: sub("\n+$"; "");
    (split("\u0000")
     | if length > 1 and .[-1] == "." then .[:-1]
       else error("unterminated printenv argument stream")
       end) as $args
    | {entries:
         ($args
          | to_entries
          | map(.value as $name
                | {position: .key,
                   name: $name,
                   valid: ($name | test("^[A-Za-z_][A-Za-z0-9_]*$"))})),
       names:
         ($args
          | map(select(test("^[A-Za-z_][A-Za-z0-9_]*$")))
          | unique
          | map(. as $name
                | (env[$name] // "") as $value
                | ($value | trim_trailing_newlines) as $trimmed_value
                | {name: $name,
                   present: (env[$name] != null),
                   value: $value,
                   value_length: ($value | length),
                   trimmed_value: $trimmed_value,
                   trimmed_length: ($trimmed_value | length),
                   has_content: (($trimmed_value | length) > 0),
                   probe: ("agent_guard_printenv_probe_" + $name)}))}
  ' "$printenv_args_file" >"$printenv_entries_file" 2>/dev/null \
    || ! jq -c '
      [.names[] | select(.present) | (.name + "=" + .probe)]
    ' "$printenv_entries_file" >"$printenv_work_a" 2>/dev/null \
    || ! frame_json_string_leaves \
      <"$printenv_work_a" >"$printenv_work_b" 2>/dev/null \
    || ! secretish_env_values \
      <"$printenv_work_b" >"$printenv_work_a" 2>/dev/null \
    || ! jq -sc 'reduce .[] as $probe ({}; .[$probe] = true)' \
      "$printenv_work_a" >"$printenv_work_b" 2>/dev/null; then
    printenv_detect_cleanup
    return 1
  fi

  # Feed entries, recognized probes, and captured output as three JSON
  # documents. Generated JSON can expand far beyond Linux MAX_ARG_STRLEN even
  # though the original plaintext remains under the output cap.
  : >"$printenv_work_a" || {
    printenv_detect_cleanup
    return 1
  }
  if ! cat "$printenv_entries_file" >>"$printenv_work_a" \
    || ! printf '\n' >>"$printenv_work_a" \
    || ! cat "$printenv_work_b" >>"$printenv_work_a" \
    || ! printf '\n%s\n' "$response" >>"$printenv_work_a"; then
    printenv_detect_cleanup
    return 1
  fi

  jq -cs '
    .[0] as $metadata
    | .[1] as $recognized
    | .[2] as $output
    | $metadata.entries as $entries
    | ($metadata.names
       | map({key: .name, value: .})
       | from_entries) as $names
    | [$entries[]
       | select(.valid)
       | . as $entry
       | select($names[$entry.name].present)
       | {position: .position, name: .name}] as $emitted
    # Shell capture removes every trailing newline from GNU printenv output.
    # Therefore entries after the last content-bearing value cannot affect the
    # capture. Exclude them from both the length gate and materialization so
    # repeated empty/newline-only values cannot amplify the model.
    | ([$emitted[]
        | select($names[.name].has_content)]) as $gnu_content_entries
    | (($gnu_content_entries[-1] // null)) as $gnu_last_entry
    | (if $gnu_last_entry == null
       then 0
       else (reduce ($emitted[]
                     | select(.position <= $gnu_last_entry.position)) as $entry
               ({length: 0, count: 0};
                ($names[$entry.name]) as $name
                | .length +=
                    ((if $entry.position == $gnu_last_entry.position
                      then $name.trimmed_length
                      else $name.value_length
                      end)
                     + (if .count > 0 then 1 else 0 end))
                | .count += 1)
             | .length)
       end) as $gnu_output_length
    | (if $gnu_output_length == ($output | length)
       then (if $gnu_last_entry == null
             then ""
             else ($emitted
                   | map(select(.position <= $gnu_last_entry.position)
                         | if .position == $gnu_last_entry.position
                           then $names[.name].trimmed_value
                           else $names[.name].value
                           end)
                   | join("\n"))
             end)
       else null
       end) as $gnu_output
    | (if (($entries | length) > 0
             and $entries[0].valid
             and $names[$entries[0].name].present)
       then $names[$entries[0].name].trimmed_value
       else ""
       end) as $bsd_output
    | (($gnu_last_entry.position // -1)) as $gnu_last_position
    | $entries[]
    | . as $entry
    | select(.valid)
    | $names[$entry.name] as $name
    | select($name.present and $recognized[$name.probe] == true)
    | if ($output == $gnu_output and $output != $bsd_output)
      then (if .position == $gnu_last_position
            then $name.trimmed_value
            else $name.value
            end)
      elif ($output == $bsd_output and $output != $gnu_output)
      then select(.position == 0) | $name.trimmed_value
      else ($name.value, $name.trimmed_value)
      end
    | select(length >= 4)
    | select(. as $value | $output | contains($value))
  ' "$printenv_work_a" 2>/dev/null
  printenv_detect_status=$?
  printenv_detect_cleanup
  return "$printenv_detect_status"
}

detect_exec_secret_bundle() (
  exec_bundle_response=$1
  exec_bundle_invalid=$2
  shift 2
  mktemp_files exec_bundle_records exec_bundle_json || exit 1
  : >"$exec_bundle_records" || {
    rm -f "$exec_bundle_records" "$exec_bundle_json"
    exit 1
  }
  exec_detector_failed=0
  if [ -n "$exec_bundle_response" ]; then
    if [ "$exec_bundle_invalid" -eq 1 ]; then
      detect_output_secret_records "$exec_bundle_response" no \
        >>"$exec_bundle_records" 2>/dev/null || exec_detector_failed=1
    else
      detect_output_secret_records "$exec_bundle_response" \
        >>"$exec_bundle_records" 2>/dev/null || exec_detector_failed=1
    fi
  fi
  detect_printenv_argument_secret_records "$exec_bundle_response" "$@" \
    >>"$exec_bundle_records" 2>/dev/null || exec_detector_failed=1
  if [ "$exec_detector_failed" -ne 0 ]; then
    # The caller gets the mask and nothing else: say why when the reason is
    # the one a user can fix.
    [ -z "$exec_bundle_response" ] || gitleaks_hook_scan_dir || gitleaks_hook_scan_refusal "$?" "command output"
    printf '%s\n' '{"agent_guard_whole_leaf":true}' \
      >"$exec_bundle_records" || {
        rm -f "$exec_bundle_records" "$exec_bundle_json"
        exit 1
      }
  fi
  if ! bundle_secret_records <"$exec_bundle_records" >"$exec_bundle_json"; then
    rm -f "$exec_bundle_records" "$exec_bundle_json"
    exit 1
  fi
  cat "$exec_bundle_json"
  exec_bundle_status=$?
  rm -f "$exec_bundle_records" "$exec_bundle_json"
  exit "$exec_bundle_status"
)

# Invalid UTF-8 cannot round-trip through jq's env lookup, so its reconstructed
# printenv value cannot be matched byte-for-byte. Detect secret-bearing requested
# names without reading their values; exec then conservatively masks the captured
# output instead of risking a bare credential leak.
printenv_requests_secretish_name() {
  [ "$#" -gt 1 ] || return 1
  cmd_name=${1##*/}
  [ "$cmd_name" = printenv ] || return 1
  shift
  [ "${1:-}" = "--" ] && shift
  env_names_include_secretish "$@"
}

# Return 0 when an argument is a variable name the output masker treats as
# secret-bearing, 1 when none is, and 2 when the detector failed.
env_names_include_secretish() {
  [ "$#" -gt 0 ] || return 1
  sen_found=$({
    for sen_name do
      case "$sen_name" in
        ([A-Za-z_]*)
          case "$sen_name" in (*[!A-Za-z0-9_]*) continue ;; esac
          printf '%s=%s\n' "$sen_name" agent_guard_printenv_probe
          ;;
      esac
    done
  } \
    | frame_plaintext_leaf \
    | secretish_env_values framed) || return 2
  [ -n "$sen_found" ]
}

# Set rust_core to the native redactor redact_tool_response_json may run: an
# explicit AGENT_GUARD_RUST_CORE_BIN, the unsuffixed packaged helper, or the
# packaged helper for the running architecture when its shipped checksum
# matches. Empty when nothing is configured or no architecture helper
# qualifies; the caller runs it only when it is an absolute executable path.
select_rust_redactor() {
  rust_core=${AGENT_GUARD_RUST_CORE_BIN:-}
  if [ -z "$rust_core" ] && [ -n "${ROOT_DIR:-}" ]; then
    rust_core="$ROOT_DIR/libexec/agent-guard-redact"
  fi
  # Explicit developer overrides retain their trusted-executable contract.
  # Packaged helpers are selected only for the running architecture and must
  # match the checksum shipped inside the checksum-verified release archive.
  if [ -z "${AGENT_GUARD_RUST_CORE_BIN:-}" ] && [ -n "${ROOT_DIR:-}" ] \
      && [ -d "$ROOT_DIR/libexec" ] && [ ! -e "$rust_core" ]; then
    rust_target=
    case "$(uname -s):$(uname -m)" in
      Linux:x86_64|Linux:amd64) rust_target=x86_64-unknown-linux-musl ;;
      Linux:aarch64|Linux:arm64) rust_target=aarch64-unknown-linux-musl ;;
      # Intel macOS has no helper after v3.8.2; a leftover one stays unused.
      Darwin:arm64) rust_target=aarch64-apple-darwin ;;
    esac
    rust_name="agent-guard-redact-$rust_target"
    rust_core="$ROOT_DIR/libexec/$rust_name"
    if [ -n "$rust_target" ] && [ -f "$rust_core" ] && [ ! -L "$rust_core" ] \
        && [ -f "$rust_core.sha256" ] && [ ! -L "$rust_core.sha256" ] \
        && rust_expected=$(cat "$rust_core.sha256" 2>/dev/null) \
        && rust_actual=$(
          CDPATH='' cd -- "$ROOT_DIR/libexec" || exit 1
          # Avoid starting Perl for each Linux invocation. Both tools emit
          # the same SHA-256/name record; macOS keeps its system shasum.
          if command -v sha256sum >/dev/null 2>&1; then
            sha256sum "$rust_name" 2>/dev/null
          else
            shasum -a 256 "$rust_name" 2>/dev/null
          fi
        ) \
        && [ "$rust_expected" = "$rust_actual" ]; then
      :
    else
      rust_core=
    fi
    unset rust_target rust_name rust_expected rust_actual
  fi
}

# Replace every detected secret literal with a placeholder inside ANY string leaf
# of the tool_response JSON ($1), preserving the original shape exactly
# (updatedToolOutput must match the tool's native output shape). $2 is a JSON
# string array. Prints the redacted JSON, or nothing on failure.
redact_tool_response_json() {
  resp=$1
  secrets=$2
  [ -n "$secrets" ] || return 1
  # Prefer the qualified packaged helper. Explicit shell/empty selections keep
  # the established jq contract; failed/partial helper stdout is never published.
  if [ "${AGENT_GUARD_EXPERIMENTAL_REDACTOR-rust}" = rust ]; then
    select_rust_redactor
    case "$rust_core" in
      /*)
        if [ -x "$rust_core" ] && rust_result=$(
          printf '{"protocol":1,"response":%s,"secrets":%s}\n' "$resp" "$secrets" \
            | "$rust_core" redact-v1 2>/dev/null
        ) && printf '%s\n' "$rust_result" | jq -e -s 'length == 1' >/dev/null 2>&1; then
          printf '%s\n' "$rust_result"
          unset rust_result rust_core
          return 0
        fi
        ;;
    esac
    unset rust_result rust_core
  fi
  # Redacts string VALUES only; object KEYS are left untouched. Transforming keys
  # could collide two distinct keys onto one placeholder and silently drop an
  # entry; a secret appearing as a JSON key is a documented limitation (README).
  printf '%s' "$resp" | jq -c --argjson secrets "$secrets" \
    "$JQ_SHAPE_SAFE_WALK"'
    def specs($s):
      $s
      | map(if type == "string"
            then {literal: ., replacement: "[REDACTED]", contextual: false}
            elif (type == "object"
                  and (.literal | type) == "string"
                  and (.replacement | type) == "string")
            then (. + {contextual: (.contextual == true)})
            else empty
            end);
    def context_replace($literal; $replacement):
      if contains($literal)
      then (. / $literal) as $parts
           | reduce range(1; $parts | length) as $i ($parts[0];
               . + (if ($parts[$i] | test("^([ \t\n,;]|$)"))
                    then $replacement
                    else $literal
                    end)
                 + $parts[$i])
      else .
      end;
    def prepare_specs($specs):
      {contextual: ($specs | map(select(.contextual))
                    | sort_by(.literal | length) | reverse),
       ordinary: ($specs | map(select(.contextual | not))
                  | sort_by(.literal | length) | reverse)};
    def redact($plan):
      reduce $plan.contextual[] as $x (.;
          if ($x.literal | length) > 0
          then context_replace($x.literal; $x.replacement)
          else .
          end)
      | reduce $plan.ordinary[] as $x (.;
        if ($x.literal | length) > 0 and contains($x.literal)
        then ((. / $x.literal) | join($x.replacement))
        else .
        end);
    (specs($secrets)) as $specs
    | (reduce (.. | strings) as $leaf
         (0; . + ($leaf | length) + 1)) as $string_work
    # Literal replacement is proportional to spec-count × response size.
    # Bound that work below the host hook timeout. High-cardinality output is
    # still fail-closed in one tree walk by masking every nonempty string leaf.
    # Both walks are key-aware: a detected literal that happens to equal a
    # protocol token would otherwise break the response shape here for exactly
    # the reason JQ_SHAPE_SAFE_WALK describes, on the precise path too.
    | if ($specs | length) > 256
         or (($specs | length) * $string_work) > 8000000
      then shape_safe_walk(if type == "string" and length > 0
                           then "[REDACTED]" else . end)
      # Ordering belongs to the response, not each string leaf. Reuse one
      # immutable plan while preserving contextual-first, longest-first order.
      else prepare_specs($specs) as $plan
           | shape_safe_walk(if type == "string" and length > 0
                             then redact($plan) else . end)
      end
  ' 2>/dev/null
}

# Replace only the harmless live sentinel after ordinary secret and PII masking.
# The audit id is generated by this hook invocation, not taken from tool output,
# and is introduced only after the generic PII pass so its timestamp cannot be
# mistaken for a phone number. Attacker-controlled text receives no exemption.
redact_live_probe_response_json() {
  resp=$1
  run_id=${2:-}
  case "$resp" in
    *"$LIVE_POST_TOOL_PROBE"*) ;;
    *) printf '%s' "$resp"; return 0 ;;
  esac
  replacement='[REDACTED]'
  if [ -n "$run_id" ]; then
    replacement="$LIVE_POST_TOOL_REPLACEMENT_PREFIX$run_id"
  fi
  specs=$(jq -nc \
    --arg literal "$LIVE_POST_TOOL_PROBE" \
    --arg replacement "$replacement" \
    '[{literal: $literal, replacement: $replacement, contextual: false}]') \
    || return 1
  redact_tool_response_json "$resp" "$specs"
}

# POSIX shell variables cannot preserve NUL bytes. Keep NUL-bearing JSON leaves
# out of command substitution entirely and conservatively replace the whole leaf
# before the ordinary literal detector runs.
# jq 1.6 contains("\u0000") also matches strings without NUL. index() uses
# length-aware matching and preserves the same contract across jq versions.
redact_nul_response_json() {
  resp=$1
  { printf '%s' "$resp"; } 2>/dev/null | jq -c "$JQ_WALK"'
    walk(if type == "string" and (index("\u0000") != null)
         then "[REDACTED]" else . end)
  ' 2>/dev/null
}

# Large, high-cardinality assignment dumps can exhaust the host timeout while
# the ordinary detector collects every unique literal. Probe them in one
# streaming pass first; only a confirmed secret-bearing assignment takes the
# conservative whole-leaf path. Large clean output still uses normal detection,
# and so does a response whose size cannot be counted: this is only a precheck.
# $2 is the output_byte_count of $1 that output_scan_input_exceeds_cap took; a
# count that failed made that check true, so this one never runs on it. It is
# not recounted: that costs another full copy of a large output.
OUTPUT_LARGE_PROBE_BYTES=262144
large_response_has_secretish_assignment() {
  large_probe_response=$1
  [ "$2" -gt "$OUTPUT_LARGE_PROBE_BYTES" ] || return 1
  printf '%s' "$large_probe_response" \
    | frame_json_string_leaves 2>/dev/null \
    | secretish_env_values probe \
    | grep -q .
}

redact_nonempty_response_strings() {
  whole_leaf_response=$1
  { printf '%s' "$whole_leaf_response"; } 2>/dev/null \
    | jq -c "$JQ_SHAPE_SAFE_WALK"'
    shape_safe_walk(if type == "string" and length > 0
                    then "[REDACTED]" else . end)
  ' 2>/dev/null
}

redact_response_whole_leaf_fail_closed() {
  # rewrite_response_conservatively sets whole_leaf_response before forking this
  # command substitution; all transformations below keep their private output.
  whole_leaf_redacted=
  # A quote-free compact JSON value contains no strings. The primary string
  # transform would return it unchanged and then enter the same value fallback.
  # Avoid copying a large numeric array through that known identity transform.
  case "$whole_leaf_response" in
    *'"'*)
      if ! whole_leaf_redacted=$(redact_nonempty_response_strings "$whole_leaf_response"); then
        whole_leaf_redacted=
      fi
      ;;
  esac
  if [ -z "$whole_leaf_redacted" ] \
      || [ "$whole_leaf_redacted" = "$whole_leaf_response" ]; then
    whole_leaf_redacted=
    if ! whole_leaf_redacted=$(redact_response_values_awk_current); then
      whole_leaf_redacted=
    fi
  fi
  if [ -n "$whole_leaf_redacted" ] \
    && [ "$whole_leaf_redacted" != "$whole_leaf_response" ]; then
    printf '%s' "$whole_leaf_redacted"
    return 0
  fi
  return 1
}

rewrite_response_conservatively() {
  whole_leaf_response=$1
  rewrite_current_response_conservatively
}

rewrite_current_response_conservatively() {
  SAFE_REWRITE=
  if ! SAFE_REWRITE=$(redact_response_whole_leaf_fail_closed); then
    SAFE_REWRITE=
  fi
  if [ -z "$SAFE_REWRITE" ]; then
    # Some jq printers exit successfully after truncating deep JSON to a
    # non-JSON marker. The intermediate response then cannot be repaired.
    # Recover from the retained hook envelope, not the damaged serialization.
    # Recovery emits the complete host response; stop to avoid a second one.
    if recover_post_tool_validation_failure "${HOOK_INPUT:-}"; then
      finish_post_tool_output
    fi
    block_failed_output_rewrite
  fi
}

block_failed_output_rewrite() {
  audit_note error
  info "$PROGRAM: the tool output could not be serialized into a safe host replacement even with the conservative fallback"
  emit_secret_free_post_tool_replacement
  finish_post_tool_output
}

recover_post_tool_validation_failure() {
  recovery_input=$1
  recovery_response=
  if ! recovery_response=$(extract_post_tool_response_awk "$recovery_input"); then
    recovery_response=
    return 1
  fi

  # Primary JSON processing failed, so no scanner-dependent verdict is trustworthy.
  # Conservatively sanitize the entire response with the independent parser.
  recovery_output=
  if ! recovery_output=$(whole_leaf_response=$recovery_response; redact_response_values_awk_current); then
    recovery_output=
  fi
  if [ -z "$recovery_output" ]; then
    block_failed_output_rewrite
  fi

  audit_note masked
  [ -n "${WHOLE_MASK_REASON:-}" ] || WHOLE_MASK_REASON=error
  emit_post_tool_replacement "$recovery_output"
  info "$PROGRAM: replaced the complete tool output after the primary PostToolUse JSON processing failed"
  return 0
}

# Mask PII inside ANY string leaf of the tool_response JSON ($1), preserving the
# original shape. The regex patterns mirror pii_regex_adapter_filter (the CLI
# adapter) so the hook and `agent-guard pii-filter` mask the same things; Tier-2
# (credit card / KR resident reg. no. / SSN) is masked first so a Tier-1 pattern
# can't shadow it, and KR mobile before the generic phone pattern. Oniguruma
# lookaround stands in for the digit boundaries mask_re() checks by hand in awk,
# and the Luhn filter for cards is the same rule expressed as a conditional
# gsub replacement — both must change with PII_AWK_LIB. Like the
# secret redactor, this masks string VALUES only — object KEYS are left as-is
# (masking keys risks collapsing distinct keys onto one placeholder); PII in a
# JSON key is a documented limitation (README). Prints the masked JSON, or
# nothing on failure (e.g. a jq build without Oniguruma gsub, or one whose
# Oniguruma lacks the lookbehind the boundaries need) — the caller then leaves
# the response unmasked. Only masking degrades that way: the input hard-block
# gate is the awk path, which needs no regex features beyond POSIX ERE.
mask_pii_response_json() {
  resp=$1
  trusted=${2:-[]}
  pii_skip_set
  printf '%s' "$resp" \
    | jq -c --arg pii_skip "$PII_SKIP" --argjson trusted "$trusted" "$JQ_WALK"'
    def keep($type): ($pii_skip | contains(",\($type),")) | not;
    def luhn:
      ([gsub("[^0-9]"; "") | explode | .[] | . - 48] | reverse
       | to_entries
       | map(if .key % 2 == 1
             then (.value * 2 | if . > 9 then . - 9 else . end)
             else .value end)
       | add) as $sum
      | $sum != null and $sum % 10 == 0;
    def mask_card($re): gsub($re;
      if (.pan | luhn) then "[PII:CREDIT_CARD]" else .pan end);
    def mask_pii:
      mask_card("(?<![0-9])(?<pan>[0-9]{4}[ -]?[0-9]{4}[ -]?[0-9]{4}[ -]?[0-9]{4}[ -]?[0-9]{3})(?![0-9])")
      | mask_card("(?<![0-9])(?<pan>[0-9]{4}[ -]?[0-9]{4}[ -]?[0-9]{4}[ -]?[0-9]{4})(?![0-9])")
      | mask_card("(?<![0-9])(?<pan>3[47][0-9]{2}[ -]?[0-9]{6}[ -]?[0-9]{5})(?![0-9])")
      | gsub("(?<![0-9])[0-9]{6}-[0-9]{7}(?![0-9])"; "[PII:KR_RRN]")
      | gsub("(?<![0-9])[0-9]{3}-[0-9]{2}-[0-9]{4}(?![0-9])"; "[PII:SSN]")
      | (if keep("IP_ADDRESS")
         then gsub("(?<![0-9])(?<![0-9]\\.)(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])(\\.(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])){3}(?![0-9])(?!\\.[0-9])"; "[PII:IP_ADDRESS]")
         else . end)
      | (if keep("EMAIL")
         then gsub("[A-Za-z0-9_%+.-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}"; "[PII:EMAIL]")
         else . end)
      | (if keep("PHONE")
         then gsub("(?<![0-9])01[0-9][ -]?[0-9]{4}[ -]?[0-9]{4}(?![0-9])"; "[PII:PHONE]")
           | gsub("(?<![0-9])(\\+?[0-9][ .-]?)?(\\([0-9]{3}\\)|[0-9]{3})[ .-]?[0-9]{3}[ .-]?[0-9]{4}(?![0-9])"; "[PII:PHONE]")
         else . end);
    walk(if type == "string"
         then . as $value
              | if ($trusted | index($value)) == null then mask_pii else . end
         else . end)
  ' 2>/dev/null
}

# First match wins, so `.env.json` is json. npmrc is the ini dialect whose
# keys may contain ":".
mask_file_format() {
  mf_name=${1##*/}
  mf_parent=${1%/*}
  mf_parent=${mf_parent##*/}
  case $mf_name in
    *.json) printf json ;;
    *.yaml|*.yml) printf yaml ;;
    .npmrc) printf npmrc ;;
    *.ini|*.cfg|*.cnf|*.conf|.pypirc) printf ini ;;
    credentials|config)
      [ "$mf_parent" = .aws ] || return 1
      printf ini
      ;;
    # Only a shell reads these, and shell grammar is wider than the dotenv
    # subset in ways a line-wise check keeps missing.
    .envrc|*.envrc) return 1 ;;
    .env|.env.*|*.env|.flaskenv|.flaskenv.*|.dev.vars|.dev.vars.*) printf dotenv ;;
    *) return 1 ;;
  esac
}

# $1 = format, $2 = text|paths|reveal, $3 = the value marker, and for reveal
# $4 = the want file, $5 and $6 = the text around a shown value; reads the
# file on stdin.
mask_file_render() {
  case $1 in
    json)
      mr_want=
      [ "$2" != reveal ] || mr_want=$(cat "$4") || return 2
      if [ "$2" = paths ]; then
        jq -rs --arg mode paths --arg marker "$3" --arg reveal '' --arg open '' --arg close '' \
          "$JQ_WALK$MASK_FILE_JQ"
      else
        jq -s --arg mode "$2" --arg marker "$3" --arg reveal "$mr_want" --arg open "${5:-}" \
          --arg close "${6:-}" "$JQ_WALK$MASK_FILE_JQ"
      fi
      ;;
    dotenv|ini|npmrc|yaml)
      mr_colon=0
      [ "$1" != npmrc ] || mr_colon=1
      mr_prog=$MASK_FILE_AWK_INI
      case $1 in
        dotenv) mr_prog=$MASK_FILE_AWK_DOTENV ;;
        yaml) mr_prog=$MASK_FILE_AWK_YAML ;;
      esac
      LC_ALL=C awk -v mode="$2" -v marker="$3" -v colon_keys="$mr_colon" \
        -v want_file="${4:-}" -v show_open="${5:-}" -v show_close="${6:-}" "$MASK_FILE_AWK_LIB$mr_prog"
      ;;
    *) return 2 ;;
  esac
}

# Runs "$@" and prints a trailing x, keeping its exit status, so that
# v=$(capture_keep_newlines cmd) keeps cmd's final newlines once ${v%x} strips
# the x. Redirections on the call apply to cmd.
capture_keep_newlines() {
  "$@"
  ckn_status=$?
  printf x
  return "$ckn_status"
}

# Prints the masked view of file $1, or with $2 = paths the key path of every
# masked value, one per line: dotenv KEY, ini section.key (key outside a
# section), json and yaml keys joined by `.` with array indexes as numbers.
# Every failure exits non-zero with empty stdout and a fixed stderr line that
# names neither the path nor any content. $3 replaces the [MASKED] marker; it
# must not contain a backslash. $2 = reveal takes the arguments
# mask_file_render documents and is for masked_view only. $2 = values prints
# each dotenv value, one per line, and is for known_env_values only. A
# subshell, so its names and those resolve_path sets never reach the caller.
mask_file() (
  mf_mode=${2:-text}
  mf_marker=${3:-[MASKED]}
  case $mf_mode in text|paths|reveal|values) ;; *) die "mask-file: unsupported mode" ;; esac
  need_cmd awk
  need_cmd jq
  mf_path=$(resolve_path "$1")
  # resolve_path falls back to the name it was given; a symlink left over
  # means the name the format comes from is not the file's own.
  if [ -L "$mf_path" ] || [ ! -f "$mf_path" ] || [ ! -r "$mf_path" ]; then
    die_with_status 1 "mask-file: not a readable regular file"
  fi
  mf_format=$(mask_file_format "$mf_path") \
    || die_with_status 1 "mask-file: unsupported file format"
  [ "$mf_mode" != values ] || [ "$mf_format" = dotenv ] \
    || die_with_status 1 "mask-file: unsupported file format"
  mf_size=$(wc -c <"$mf_path" 2>/dev/null | tr -d ' \t')
  case $mf_size in
    ''|*[!0-9]*) die_with_status 1 "mask-file: cannot read the file size" ;;
  esac
  [ "$mf_size" -le "$MASK_FILE_MAX_BYTES" ] \
    || die_with_status 1 "mask-file: file is larger than 64 KiB"
  # Buffered so a failure partway through prints nothing; capture_keep_newlines
  # keeps $( ) from dropping final newlines. Parser stderr is dropped because jq
  # and awk may quote the input in their errors.
  mf_out=$(capture_keep_newlines \
    mask_file_render "$mf_format" "$mf_mode" "$mf_marker" "${4:-}" "${5:-}" "${6:-}" \
    2>/dev/null <"$mf_path") \
    || die_with_status 1 "mask-file: content is outside the supported $mf_format subset"
  printf '%s' "${mf_out%x}"
)

mask_file_usage() {
  cat >&2 <<'EOF'
Usage:
  agent-guard mask-file [--key-paths] [--] FILE

Prints FILE with every value replaced by [MASKED], keeping keys, comments and
structure. --key-paths prints the key path of each masked value instead.
Supported: json, yaml (block subset), ini and dotenv, chosen by file name.
Exits non-zero with no output when the file cannot be masked.
EOF
}

do_mask_file() {
  mf_cli_mode=text
  while [ $# -gt 0 ]; do
    case $1 in
      --key-paths) mf_cli_mode=paths; shift ;;
      -h|--help) mask_file_usage; exit 0 ;;
      --) shift; break ;;
      -*) mask_file_usage; exit 2 ;;
      *) break ;;
    esac
  done
  [ $# -eq 1 ] || { mask_file_usage; exit 2; }
  mask_file "$1" "$mf_cli_mode"
}

deny_read_mode() {
  case ${AGENT_GUARD_DENY_READ_MODE:-block} in
    block) printf block ;;
    mask) printf mask ;;
    *) return 1 ;;
  esac
}

deny_read_mode_notice() {
  case $1 in
    mask)
      case "${AGENT_GUARD_HOOK_HOST:-claude}" in
        codex) info "$PROGRAM: for a masked view, read the protected file alone with \`cat <path>\`" ;;
        *) info "$PROGRAM: for a masked view, read the protected file alone with the read tool or \`cat <path>\`" ;;
      esac
      ;;
    invalid) info "$PROGRAM: AGENT_GUARD_DENY_READ_MODE must be block or mask; no masked view" ;;
  esac
}

masked_view_scan() {
  ( scan_text_direct "masked view" "$1" ) >/dev/null 2>&1
}

masked_view_fits() {
  mv_size=$(printf '%s' "$1" | wc -c | tr -d ' \t')
  case $mv_size in ''|*[!0-9]*) return 2 ;; esac
  [ "$mv_size" -le "$MASKED_VIEW_MAX_BYTES" ]
}

# Prints the rules of file $2 labelled $1. With $3 = optional a missing file
# has no rules; any other file that cannot be read returns 1. Stops after one
# rule past the limit, which is enough for the check to refuse.
mask_rules_collect() {
  if [ "$3" = optional ] && [ ! -e "$2" ] && [ ! -L "$2" ]; then
    return 0
  fi
  [ -f "$2" ] && [ -r "$2" ] || return 1
  LC_ALL=C awk -v label="$1" -v max="$MASK_RULES_MAX" '
    { sub(/\r$/, "") }
    /^[ \t]*(#|$)/ { next }
    { print label "\t" FNR "\t" $0; if (++count > max) exit }
  ' "$2" 2>/dev/null
}

# Runs awk with stdout in file $1 under the rule timer. Returns awk's status,
# 137 when the timer killed it, or 125 when there is no timer.
mask_rules_awk() (
  mr_out=$1
  shift
  command -v sleep >/dev/null 2>&1 || exit 125
  LC_ALL=C awk "$@" >"$mr_out" 2>/dev/null &
  mr_pid=$!
  (
    mr_sleep=
    trap '[ -z "$mr_sleep" ] || kill -TERM "$mr_sleep" 2>/dev/null; exit 0' TERM
    sleep "$MASK_RULES_TIMEOUT_SECONDS" &
    mr_sleep=$!
    wait "$mr_sleep" 2>/dev/null || exit 0
    kill -KILL "$mr_pid" 2>/dev/null
  ) </dev/null >/dev/null 2>&1 &
  mr_dog=$!
  wait "$mr_pid"
  mr_status=$?
  kill -TERM "$mr_dog" 2>/dev/null
  wait "$mr_dog" 2>/dev/null
  exit "$mr_status"
)

# The last "label<TAB>line" announced in file $1, as "label line N".
mask_rules_culprit() {
  awk -F '\t' 'NF == 2 { c = $1 " line " $2 } END { if (c == "") exit 1; printf "%s", c }' "$1" 2>/dev/null
}

# Judges the rules in file $1 (mask_rules_collect output). Returns 0 when all
# are accepted, 1 with "label line N: reason" on stdout for the first refused
# one, or 2 when they could not be checked. Deciding what a refusal means is
# left to the caller.
mask_rules_check() (
  mc_out=$(LC_ALL=C awk -v max="$MASK_RULES_MAX" -v max_bytes="$MASK_RULES_MAX_BYTES" \
    "$MASK_RULES_AWK_LIB$MASK_RULES_AWK_SHAPE" "$1" 2>/dev/null) || exit 2
  [ -z "$mc_out" ] || { printf '%s' "$mc_out"; exit 1; }
  mc_log=$(mktemp_file) || exit 2
  mask_rules_awk "$mc_log" "$MASK_RULES_AWK_LIB$MASK_RULES_AWK_COMPILE" "$1"
  mc_status=$?
  mc_last=$(tail -n 1 "$mc_log" 2>/dev/null)
  mc_rule=$(mask_rules_culprit "$mc_log")
  rm -f "$mc_log"
  [ "$mc_status" -eq 0 ] && [ "$mc_last" = ok ] && exit 0
  [ -n "$mc_rule" ] || exit 2
  case $mc_status:$mc_last in
    0:empty) printf '%s: the rule matches empty text' "$mc_rule" ;;
    137:*) printf '%s: the rule took too long to check' "$mc_rule" ;;
    125:*) exit 2 ;;
    *) printf '%s: the rule is not a valid extended regular expression' "$mc_rule" ;;
  esac
  exit 1
)

# Applies checked rules in file $1 to the view in file $3 of format $2,
# rendered with marker $4 for each value. Prints the view with [MASKED], or
# returns 1 with "label line N: reason" when a rule matches outside values
# and comments or runs out of time, or 2.
mask_rules_apply() (
  ma_out=$(mktemp_file) || exit 2
  ma_log=$(mktemp_file) || { rm -f "$ma_out"; exit 2; }
  mask_rules_awk "$ma_out" -v format="$2" -v marker="$4" -v progress="$ma_log" \
    "$MASK_RULES_AWK_LIB$MASK_RULES_AWK_APPLY" "$1" "$3"
  ma_status=$?
  [ "$ma_status" -eq 0 ] && cat "$ma_out"
  ma_rule=$(mask_rules_culprit "$ma_log")
  rm -f "$ma_out" "$ma_log"
  [ "$ma_status" -eq 0 ] && exit 0
  [ -n "$ma_rule" ] || exit 2
  case $ma_status in
    3) printf '%s: the rule matches a key or other text outside values and comments' "$ma_rule" ;;
    137) printf '%s: the rule took too long to apply' "$ma_rule" ;;
    *) exit 2 ;;
  esac
  exit 1
)

# Prints the deny-value rules: the user file and the file
# AGENT_GUARD_MASK_DENY_VALUES names, together, so a repository setting can
# add rules but never empty the user's list. Returns 1 with a reason when one
# cannot be read.
mask_deny_rules() (
  md_list=
  if [ -n "${HOME:-}" ]; then
    md_list=$(mask_rules_collect mask-deny-values.txt \
      "$HOME/.config/agent-guard/mask-deny-values.txt" optional) \
      || { printf 'mask-deny-values.txt could not be read'; exit 1; }
  fi
  if [ -n "${AGENT_GUARD_MASK_DENY_VALUES:-}" ]; then
    md_env=$(mask_rules_collect AGENT_GUARD_MASK_DENY_VALUES \
      "$AGENT_GUARD_MASK_DENY_VALUES" required) \
      || { printf 'the file AGENT_GUARD_MASK_DENY_VALUES names could not be read'; exit 1; }
    [ -z "$md_env" ] || md_list=${md_list:+$md_list
}$md_env
  fi
  printf '%s' "$md_list"
)

# Sets mask_token to 24 hex digits from /dev/urandom, or returns 1. It sets a
# name rather than printing, so a caller needs no extra command substitution.
mask_random_token() {
  mask_token=$(od -An -N12 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')
  case $mask_token in
    ????????????????????????) return 0 ;;
    *) return 1 ;;
  esac
}

# Applies the deny-value rules to masked view $2 of file $1. With rules, the
# file is masked again with a random marker so text in it that reads
# "[MASKED]" cannot pass for a value. Prints the view, or a reason with no
# rule text and returns 1; the caller blocks on either.
mask_deny_values() (
  md_list=$(mask_deny_rules) || { printf '%s' "$md_list"; exit 1; }
  [ -n "$md_list" ] || { printf '%s' "$2"; exit 0; }
  md_failed='the mask-deny-values rules could not be checked'
  md_rules=$(mktemp_file) || { printf '%s' "$md_failed"; exit 1; }
  md_view=$(mktemp_file) || { rm -f "$md_rules"; printf '%s' "$md_failed"; exit 1; }
  printf '%s\n' "$md_list" >"$md_rules"
  md_out=$(mask_rules_check "$md_rules")
  md_status=$?
  if [ "$md_status" -eq 0 ]; then
    mask_random_token && md_marker="[MASKED:$mask_token]" || md_status=2
  fi
  if [ "$md_status" -eq 0 ]; then
    mask_file "$1" text "$md_marker" >"$md_view" 2>/dev/null || md_status=2
  fi
  if [ "$md_status" -eq 0 ]; then
    md_out=$(capture_keep_newlines \
      mask_rules_apply "$md_rules" "$(mask_file_format "$1")" "$md_view" "$md_marker")
    md_status=$?
    md_out=${md_out%x}
  fi
  rm -f "$md_rules" "$md_view"
  case $md_status in
    0) printf '%s' "$md_out" ;;
    1) printf '%s' "$md_out"; exit 1 ;;
    *) printf '%s' "$md_failed"; exit 1 ;;
  esac
)

mask_allow_warn() {
  info "$PROGRAM: $1; every value stays masked"
}

# Returns 1 when an access control list on $1 may let someone other than the
# owner in: on macOS any allow entry (a home directory carries deny entries),
# elsewhere any POSIX ACL, which ls marks with "+". Returns 2 when ls fails.
mask_allow_acl() (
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

# Prints the resolved path of allow file $1 when it may be used: outside every
# git work tree, outside workdir $2 (or the current directory) and its work
# tree, with the file and its directory owned by the current user and
# writable by no one else. Otherwise prints the reason and returns 1. $3 names
# the file in a reason (default mask-allow-keys.txt). With $4 = tree-only the
# workdir itself may hold the file; its work tree still may not.
mask_allow_source() (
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
  # Sets ma_owner and ma_perm for node $1 from one ls, after the ACL check of
  # mask_allow_acl on the same output, or prints the reason and returns 1.
  # Output that does not read as a numeric owner and a permission string is a
  # node that could not be checked. The owner and mode policy stays with each
  # caller.
  ma_node_facts() {
    case $ma_os in
      Darwin) ma_ls=$(LC_ALL=C ls -ldne -- "$1" 2>/dev/null) ;;
      *) ma_ls=$(LC_ALL=C ls -ldn -- "$1" 2>/dev/null) ;;
    esac || { printf '%s' "$ma_unchecked"; return 1; }
    ma_line=${ma_ls%%"$ma_nl"*}
    case $ma_os in
      Darwin) case $ma_ls in *"$ma_nl"*' allow '*) printf '%s' "$ma_acl"; return 1 ;; esac ;;
      *) case ${ma_line%% *} in ??????????+*) printf '%s' "$ma_acl"; return 1 ;; esac ;;
    esac
    # The fields before the name; a name cannot move them.
    set -f
    IFS=' '
    # shellcheck disable=SC2086
    set -- $ma_line
    [ "$#" -ge 3 ] || { printf '%s' "$ma_unchecked"; return 1; }
    ma_perm=$1 ma_owner=$3
    case $ma_perm in
      [-bcdlps][-r][-w][-xSs][-r][-w][-xSs][-r][-w][-xTt]) ;;
      [-bcdlps][-r][-w][-xSs][-r][-w][-xSs][-r][-w][-xTt][.+@]) ;;
      *) printf '%s' "$ma_unchecked"; return 1 ;;
    esac
    case $ma_owner in ''|*[!0-9]*) printf '%s' "$ma_unchecked"; return 1 ;; esac
  }
  # Succeeds when the group or others may write the node of ma_perm.
  ma_shared() {
    case $ma_perm in ?????w*|????????w*) return 0 ;; esac
    return 1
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
  ma_os=$(uname -s 2>/dev/null) || { printf '%s' "$ma_unchecked"; exit 1; }
  ma_nl='
'
  ma_acl="an access control list on $ma_label or a directory above it lets others write"
  for ma_node in "$ma_real" "$ma_dir"; do
    ma_node_facts "$ma_node" || exit 1
    [ "$ma_owner" = "$ma_uid" ] || {
      printf '%s or its directory is not owned by the current user' "$ma_label"
      exit 1
    }
    if ma_shared; then
      printf '%s or its directory is writable by group or others' "$ma_label"
      exit 1
    fi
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
    if ma_shared && [ ! -k "$ma_node" ]; then
      printf 'a directory above %s is writable by group or others' "$ma_label"
      exit 1
    fi
  done
  printf '%s' "$ma_real"
)

# Prints masked view $2 of file $1 with the values the allow list names shown,
# or returns 1 when it shows none. $3 is the hook workdir. Values are chosen
# by the key paths of one read and shown from another only where both agree,
# and a value whose key path is ambiguous is never shown.
mask_allow_keys() (
  [ -n "${HOME:-}" ] || exit 1
  ma_file="$HOME/.config/agent-guard/mask-allow-keys.txt"
  [ -e "$ma_file" ] || [ -L "$ma_file" ] || exit 1
  ma_src=$(mask_allow_source "$ma_file" "$3") || { mask_allow_warn "$ma_src"; exit 1; }
  ma_list=$(mask_rules_collect mask-allow-keys.txt "$ma_src" required) \
    || { mask_allow_warn 'mask-allow-keys.txt could not be read'; exit 1; }
  [ -n "$ma_list" ] || exit 1
  ma_failed='the mask-allow-keys.txt rules could not be applied'
  ma_deny_list=$(mask_deny_rules) || { mask_allow_warn "$ma_failed"; exit 1; }
  ma_tmp=
  trap 'rm -f $ma_tmp' 0
  for ma_name in rules paths want deny masked shows out; do
    ma_f=$(mktemp_file) || { mask_allow_warn "$ma_failed"; exit 1; }
    ma_tmp="$ma_tmp $ma_f"
    eval "ma_$ma_name=\$ma_f"
  done
  printf '%s\n' "$ma_list" >"$ma_rules"
  ma_why=$(mask_rules_check "$ma_rules")
  case $? in
    0) ;;
    1) mask_allow_warn "$ma_why"; exit 1 ;;
    *) mask_allow_warn 'the mask-allow-keys.txt rules could not be checked'; exit 1 ;;
  esac
  mask_file "$1" paths >"$ma_paths" 2>/dev/null || { mask_allow_warn "$ma_failed"; exit 1; }
  mask_rules_awk "$ma_want" -v rules_file="$ma_rules" -v probe="$MASK_ALLOW_PROBE_KEY" \
    "$MASK_RULES_AWK_LIB$MASK_ALLOW_AWK_SELECT" "$ma_rules" "$ma_paths"
  case $? in
    0) ;;
    3) mask_allow_warn "$(cat "$ma_want")"; exit 1 ;;
    *) mask_allow_warn "$ma_failed"; exit 1 ;;
  esac
  [ -s "$ma_want" ] || exit 1
  if [ -n "$ma_deny_list" ]; then
    printf '%s\n' "$ma_deny_list" >"$ma_deny"
    mask_rules_check "$ma_deny" >/dev/null || { mask_allow_warn "$ma_failed"; exit 1; }
  fi
  mask_random_token || { mask_allow_warn "$ma_failed"; exit 1; }
  ma_token=$mask_token
  ma_marker="[MASKED:$ma_token]"
  ma_open="[SHOW:$ma_token:"
  ma_close=":$ma_token:SHOW]"
  mask_file "$1" reveal "$ma_marker" "$ma_want" "$ma_open" "$ma_close" >"$ma_shows" 2>/dev/null \
    || { mask_allow_warn "$ma_failed"; exit 1; }
  printf '%s' "$2" >"$ma_masked"
  ma_json=0
  [ "$(mask_file_format "$1")" != json ] || ma_json=1
  mask_rules_awk "$ma_out" -v rules_file="$ma_deny" -v view_file="$ma_masked" \
    -v marker="$ma_marker" -v show_open="$ma_open" -v show_close="$ma_close" -v json="$ma_json" \
    "$MASK_RULES_AWK_LIB$MASK_ALLOW_AWK_MERGE" "$ma_deny" "$ma_masked" "$ma_shows" \
    || { mask_allow_warn "$ma_failed"; exit 1; }
  ! cmp -s "$ma_out" "$ma_masked" || exit 1
  cat "$ma_out"
)

# Rules that rewrite the view belong between the engine and the size cap, so
# the cap and the rescan always see the view that is returned. The cap also
# runs first: awk time on user rules grows with the view.
masked_view() (
  mv_view=$(capture_keep_newlines mask_file "$1" text 2>/dev/null) || exit 10
  mv_view=${mv_view%x}
  masked_view_fits "$mv_view"
  case $? in 0) ;; 1) exit 11 ;; *) exit 10 ;; esac
  mv_view=$(capture_keep_newlines mask_deny_values "$1" "$mv_view")
  mv_status=$?
  mv_view=${mv_view%x}
  [ "$mv_status" -eq 0 ] || { printf '%s' "$mv_view"; exit 14; }
  masked_view_fits "$mv_view"
  case $? in 0) ;; 1) exit 11 ;; *) exit 10 ;; esac
  # The view with allowed values shown gets the first of at most two scans;
  # the view with every value masked gets the second.
  if mv_shown=$(capture_keep_newlines mask_allow_keys "$1" "$mv_view" "${2:-}"); then
    mv_shown=${mv_shown%x}
    if ! masked_view_fits "$mv_shown"; then
      mask_allow_warn 'the view showing the mask-allow-keys.txt values is too large'
    elif ! masked_view_scan "$mv_shown"; then
      mask_allow_warn 'the view showing the mask-allow-keys.txt values contains secret-like text or could not be scanned'
    else
      printf '%s' "$mv_shown"
      exit 0
    fi
  fi
  masked_view_scan "$mv_view"
  case $? in
    0) ;;
    1) exit 12 ;;
    *) exit 13 ;;
  esac
  printf '%s' "$mv_view"
)

# $2 is the hook workdir; empty means the current directory.
deny_read_masked_block() {
  info "$PROGRAM: blocked sensitive file access: $1"
  dr_view=$(capture_keep_newlines masked_view "$1" "${2:-}")
  case $? in
    0)
      info "$PROGRAM: masked view follows (values replaced with [MASKED]; the file itself was not read by the tool)"
      printf '%s' "${dr_view%x}" >&2
      ;;
    11) info "$PROGRAM: no masked view: the file is too large for a masked view" ;;
    12) info "$PROGRAM: no masked view: the masked view still contains secret-like text" ;;
    13) info "$PROGRAM: no masked view: the secret scanner could not check the masked view" ;;
    14) info "$PROGRAM: no masked view: ${dr_view%x}" ;;
    *) info "$PROGRAM: no masked view: the file is not a readable json, yaml, ini or dotenv file within the supported subset and 64 KiB" ;;
  esac
  exit 2
}

# A relative file_path would resolve against the hook's cwd, which need not be
# the host's.
read_mask_target() (
  [ "$2" = Read ] || exit 1
  rt_path=$(json_value '.tool_input.file_path | strings' "$1")
  [ -n "$rt_path" ] || exit 1
  rt_path=$(normalize_path "$rt_path")
  case $rt_path in /*) ;; *) exit 1 ;; esac
  deny_path_match_is_confirmed "$rt_path" || exit 1
  rt_other=$(printf '%s' "$1" | jq -r '.tool_input | del(.file_path) | .. | strings') || exit 1
  printf '%s\n' "$rt_other" | {
    while IFS= read -r rt_value; do
      [ -n "$rt_value" ] || continue
      matches_deny_path "$rt_value" && exit 1
    done
    exit 0
  } || exit 1
  resolve_path "$rt_path"
)

CAT_MASK_PATH_CHARS='ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._/~+@-'
cat_mask_target() (
  ct_blank=$(printf ' \t')
  ct_cmd=$1
  case $ct_cmd in *'
'*) exit 1 ;; esac
  ct_cmd=${ct_cmd#"${ct_cmd%%[!$ct_blank]*}"}
  ct_cmd=${ct_cmd%"${ct_cmd##*[!$ct_blank]}"}
  case $ct_cmd in cat[$ct_blank]*) ;; *) exit 1 ;; esac
  ct_path=${ct_cmd#cat}
  ct_path=${ct_path#"${ct_path%%[!$ct_blank]*}"}
  ct_dashdash=0
  case $ct_path in
    --[$ct_blank]*)
      ct_dashdash=1
      ct_path=${ct_path#--}
      ct_path=${ct_path#"${ct_path%%[!$ct_blank]*}"}
      ;;
  esac
  case $ct_path in ''|*[!$CAT_MASK_PATH_CHARS]*) exit 1 ;; esac
  case $ct_path in
    -) exit 1 ;;
    -*) [ "$ct_dashdash" -eq 1 ] || exit 1 ;;
  esac
  # `~user`, `~+` and `~-` name other directories than HOME.
  case $ct_path in
    '~'|'~/'*) ;;
    '~'*) exit 1 ;;
  esac
  if [ -n "$2" ]; then
    CDPATH= cd -- "$2" 2>/dev/null || exit 1
  fi
  ct_path=$(normalize_path "$ct_path")
  deny_path_match_is_confirmed "$ct_path" || exit 1
  case $ct_path in
    /*) ;;
    *) ct_path=$(pwd -P)/$ct_path || exit 1 ;;
  esac
  resolve_path "$ct_path"
)

# Same shell, never $( ): the conservative rewrite may end the hook itself
# (recovery `exit 0` or block_failed_output_rewrite).
rewrite_out_conservatively() {
  rewrite_response_conservatively "$out"
  out=$SAFE_REWRITE
  conservative_done=1
}

# PostToolUse output guard. Applies, in one rewrite: secret-literal redaction
# (AGENT_GUARD_OUTPUT_REDACT, on by default) and PII masking
# (AGENT_GUARD_PII_HOOK_MODE=mask). Both transform the same tool_response and are
# emitted as a single updatedToolOutput, so they compose instead of racing for
# the one rewrite slot. Policy pack mask rules then apply to the result of
# both (policy_pack_mask_out). PostToolUse cannot retract a completed tool result with
# exit status alone, so mandatory masking has a dependency-independent,
# shape-preserving fallback and emits one host-valid replacement.
# $2 is the tool name the caller read from $1 with $JV_TOOL; there is no
# fallback read, because the only caller has it and re-reading costs a jq run
# on large outputs.
redact_tool_output() {
  input=$1
  REDACT_OUTPUT_EMITTED=0
  WHOLE_MASK_REASON= WHOLE_MASK_BYTES=
  # Validate the skip set here too: the masker reads it inside $( ), where a
  # die would only leave the response unmasked.
  pii_hook_mode
  pii_skip_set
  secrets_on=0; pii_on=0
  output_redact_enabled && secrets_on=1
  [ "$PII_HOOK_MODE" = mask ] && pii_on=1
  # A policy pack's mask rules run whatever these switches say.
  [ "$secrets_on" -eq 1 ] || [ "$pii_on" -eq 1 ] || [ -n "${POLICY_PACK_MASK:-}" ] \
    || { hook_input_file_release; return 0; }
  # The backstops let the input file go; the output reads below use it again.
  [ -n "$HOOK_INPUT_FILE" ] || hook_input_file_write
  redact_figma_tool=0
  if is_figma_mcp_tool "$2"; then
    redact_figma_tool=1
  fi
  ag_known_value_base=
  if [ "$secrets_on" -eq 1 ] && known_value_redact_enabled; then
    ag_known_value_base=$(hook_input_run jq -r '.cwd // empty' 2>/dev/null) \
      || ag_known_value_base=
  fi

  resp=
  if ! resp=$(hook_input_run jq -c '.tool_response // empty' 2>/dev/null); then
    hook_input_file_release
    resp=
    if recover_post_tool_validation_failure "$input"; then
      REDACT_OUTPUT_EMITTED=1
      return 0
    fi
    block_failed_output_rewrite
  fi
  hook_input_file_release
  case "$resp" in
    ''|null) return 0 ;;
  esac

  # A quote-free JSON value is ASCII and has no string or binary payload. Its
  # character count is its byte count. Above the existing cap it must take the
  # conservative path anyway; do so before another large copy and NUL walk.
  # The same validated fallback and failure recovery remain authoritative.
  #
  # Only quote-free oversized JSON enters this scope. Such a value has no
  # strings or binary payload and is ASCII; byte and character semantics agree.
  # Older macOS shells otherwise spend substantial CPU expanding these large
  # ASCII variables in a multibyte locale. Assign in this shell, then restore
  # the exact prior set/unset state. The temporary function-call environment
  # alone did not resolve the measured older-shell regression.
  if [ "$secrets_on" -eq 1 ]; then
    case "$resp" in
      *'"'*) ;;
      *)
        if [ "${#resp}" -gt "$OUTPUT_SCAN_MAX_BYTES" ]; then
          ag_output_lc_all_set=${LC_ALL+x}
          ag_output_lc_all_saved=${LC_ALL-}
          LC_ALL=C
          export LC_ALL
          redact_tool_output_response conservative
          ag_output_response_status=$?
          if [ "$ag_output_lc_all_set" = x ]; then
            LC_ALL=$ag_output_lc_all_saved
          else
            unset LC_ALL
          fi
          return "$ag_output_response_status"
        fi
        ;;
    esac
  fi
  redact_tool_output_response
}

# $1 = conservative when the caller found $resp quote-free and over the scan cap.
redact_tool_output_response() {
  resp_full=''
  conservative_done=0
  if [ "${1:-}" = conservative ]; then
    WHOLE_MASK_REASON=size WHOLE_MASK_BYTES=${#resp}
    whole_leaf_response=$resp
    rewrite_current_response_conservatively
    resp=$SAFE_REWRITE
    conservative_done=1
  fi
  # Image and PDF payloads are lifted out before every pass below and put back
  # afterwards: a text scanner cannot read pixels, the host forwards the bytes
  # rather than showing them to the model, and one screenshot alone crosses
  # the scan cap. Every pass preserves structure, so the paths collected here
  # are still valid on the rewritten result. The token gate spares large
  # high-cardinality output the path collection.
  case "$resp" in
    *base64*|*mimeType*)
      r=
      if r=$(printf '%s' "$resp" \
        | jq -c "$JQ_SHAPE_SAFE_WALK"'strip_binary_payloads' 2>/dev/null); then
        if [ -n "$r" ] && [ "$r" != "$resp" ]; then
          resp_full=$resp
          resp=$r
        fi
      else
        r=
        WHOLE_MASK_REASON=error
        rewrite_response_conservatively "$resp"
        resp=$SAFE_REWRITE
        conservative_done=1
      fi
      ;;
  esac

  out=$resp
  did_secret=0; did_pii=0

  [ "$conservative_done" -eq 1 ] && did_secret=1

  if [ "$secrets_on" -eq 1 ] && [ "$conservative_done" -eq 0 ]; then
    r=
    if ! r=$(redact_nul_response_json "$out"); then
      r=
      WHOLE_MASK_REASON=error
      rewrite_out_conservatively; did_secret=1
    elif [ -n "$r" ] && [ "$r" != "$out" ]; then
      out=$r
      did_secret=1
    fi
    if [ "$conservative_done" -eq 0 ] && output_scan_input_exceeds_cap "$out"; then
      WHOLE_MASK_REASON=size WHOLE_MASK_BYTES=$output_bytes
      rewrite_out_conservatively; did_secret=1
    elif [ "$conservative_done" -eq 0 ] \
        && large_response_has_secretish_assignment "$out" "$output_bytes"; then
      WHOLE_MASK_REASON=large WHOLE_MASK_BYTES=$output_bytes
      rewrite_out_conservatively; did_secret=1
    elif [ "$conservative_done" -eq 0 ]; then
      secret_bundle=
      secret_scan_view=$out
      if [ "$redact_figma_tool" -eq 1 ]; then
        secret_scan_view=$(figma_file_key_scan_view "$out")
      fi
      if ! secret_bundle=$(detect_output_secret_bundle "$secret_scan_view"); then
        secret_bundle=
        WHOLE_MASK_REASON=error
        rewrite_out_conservatively; did_secret=1
      elif [ -n "$secret_bundle" ]; then
        if ! classify_secret_bundle "$secret_bundle" \
            || [ "$BUNDLE_MODE" = whole_leaf ]; then
          whole_mask_bundle_reason "$secret_scan_view"
          rewrite_out_conservatively; did_secret=1
        elif [ "$BUNDLE_SECRETS" != '[]' ]; then
          secrets=$BUNDLE_SECRETS
          r=
          if ! r=$(redact_tool_response_json "$out" "$secrets"); then
            r=
          fi
          if [ -z "$r" ] || [ "$r" = "$out" ]; then
            WHOLE_MASK_REASON=replace
            rewrite_response_conservatively "$out"
            r=$SAFE_REWRITE
            conservative_done=1
          fi
          if [ -n "$r" ] && [ "$r" != "$out" ]; then out=$r; did_secret=1; fi
        fi
      fi
    fi
  fi

  if [ "$pii_on" -eq 1 ] && [ "$conservative_done" -eq 0 ]; then
    trusted=
    if ! trusted=$(trusted_live_probe_replacements "$out"); then
      trusted='[]'
    fi
    case "$trusted" in ''|null) trusted='[]' ;; esac
    r=
    if ! r=$(mask_pii_response_json "$out" "$trusted"); then
      r=
      WHOLE_MASK_REASON=error
      rewrite_out_conservatively; did_pii=1
    elif [ -n "$r" ] && [ "$r" != "$out" ]; then
      out=$r
      did_pii=1
    fi
  fi

  if [ "$secrets_on" -eq 1 ] && [ "$conservative_done" -eq 0 ]; then
    live_probe_id=
    if ! live_probe_id=$(live_probe_run_id); then
      live_probe_id=
    fi
    live_failed=0
    r=
    if ! r=$(redact_live_probe_response_json "$out" "$live_probe_id"); then
      r=
      live_failed=1
    elif [ -n "$r" ] && [ "$r" != "$out" ]; then
      if ! response_drops_live_probe "$r"; then
        r=''
        live_failed=1
      elif [ -n "$live_probe_id" ] && ! audit_mark_live_probe; then
        # Provenance could not be persisted. Recompute without an id so a failed
        # marker cannot produce a replacement that later appears trustworthy.
        r=
        if ! r=$(redact_live_probe_response_json "$out" ''); then
          r=
          live_failed=1
        elif [ -z "$r" ] || [ "$r" = "$out" ] \
            || ! response_drops_live_probe "$r"; then
          r=''
          live_failed=1
        fi
      fi
    fi
    if [ "$live_failed" -eq 1 ]; then
      WHOLE_MASK_REASON=error
      rewrite_out_conservatively; did_secret=1
    elif [ -n "$r" ] && [ "$r" != "$out" ]; then
      out=$r
      did_secret=1
    fi
  fi

  # Policy pack mask rules see only what every pass above left.
  did_pack=0
  if [ -n "${POLICY_PACK_MASK:-}" ] && [ "$conservative_done" -eq 0 ]; then
    policy_pack_mask_out
  fi

  [ "$did_secret" -eq 1 ] || [ "$did_pii" -eq 1 ] || [ "$did_pack" -eq 1 ] || return 0
  audit_note masked

  if [ -n "$resp_full" ]; then
    # Both documents ride stdin because the payloads are exactly the strings
    # that exceed Linux's ~128 KiB exec-argument limit. A bare "[REDACTED]"
    # fallback has no block to restore into and stands as-is.
    r=
    if r=$({ printf '%s\n%s\n' "$resp_full" "$out"; } 2>/dev/null \
      | jq -sc "$JQ_SHAPE_SAFE_WALK"'
          .[0] as $orig | .[1] | restore_binary_payloads($orig)
        ' 2>/dev/null); then
      [ -n "$r" ] && out=$r
    else
      r=
    fi
  fi

  emit_post_tool_replacement "$out"

  tool=
  if ! tool=$(hook_input_run jq -r '.tool_name // "tool"'); then
    tool=tool
  fi
  if [ "${POST_TOOL_SHAPE_KEPT:-}" = 0 ]; then
    info "$PROGRAM: replaced $tool output to hide sensitive values, but the replacement changes a field the host checks; the host may reject it and pass the original output unchanged"
  elif [ -n "$WHOLE_MASK_REASON" ]; then
    whole_mask_cause
    info "$PROGRAM: masked the whole $tool output $wm_cause"
  elif [ "$did_secret" -eq 1 ] && [ "$did_pii" -eq 1 ]; then
    info "$PROGRAM: masked secret-like values and PII in $tool output"
  elif [ "$did_pii" -eq 1 ]; then
    info "$PROGRAM: masked PII in $tool output"
  elif [ "$did_secret" -eq 1 ]; then
    info "$PROGRAM: masked secret-like values in $tool output"
  else
    info "$PROGRAM: masked text that policy pack rules name in $tool output"
  fi
  REDACT_OUTPUT_EMITTED=1
  return 0
}

AG_LIB_VERSION=3.22.1
