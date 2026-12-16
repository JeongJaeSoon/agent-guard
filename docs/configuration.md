# Configuration

Agent Guard reads policy from its bundled configuration and selected environment
variables. Keep custom policy files reviewable and test them with
`agent-guard smoke-test` plus an appropriate live probe.

Read [Output masking coverage](integrations.md#output-masking-coverage) for
what `AGENT_GUARD_INFRA_FAILURE_MODE=closed` and output redaction reach per
event. In particular, exit status 2 from `PostToolUse` cannot undo a tool effect
that already happened, and a `closed` decision that misses the host timeout
never reaches the host. A Claude `PreToolUse` hook that times out or crashes
blocks the tool call in either mode (Claude Code 2.1.295 and later).

## Infrastructure policy

`AGENT_GUARD_INFRA_FAILURE_MODE` controls an unavailable dependency, policy, or
scanner error in a lifecycle hook:

| Value | Behavior |
| --- | --- |
| unset (default) | `closed` for a secret scan that did not run, `open` for every other infrastructure failure |
| `open` | Continue with a degraded-protection notice that names what is missing and repeats every 10 minutes |
| `closed` | Refuse the hook action with exit status 2. A Claude `PostToolUse` hook also withholds the output it could not check |

A secret scan that did not run means text nobody checked would cross the
agent's boundary, and text the agent has read cannot be taken back. That
covers:

- a hook that could not start its checks: gitleaks missing, older than the
  supported version, failing, or not answering its version check in time (see
  the retry and the readiness cache below), or jq, awk or a policy file
  missing, since then no check runs at all;
- a hook whose plugin binary cannot be found, is not executable, or ends with
  a status other than 0 or 2 before it finishes, for the hooks that carry text
  (PreToolUse, the prompt, PostToolUse and PostToolUseFailure). The hook
  launcher decides this without the binary, so it cannot withhold the output
  of a tool that already ran (see [integrations](integrations.md));
- the text that crosses the boundary in this event, which is PreToolUse tool
  input, the prompt and PostToolUse output: a scan of it that started and
  errored, or input over a scan cap, such as a prompt too large for the
  assignment check;
- the `git commit` and `git push` gate when gitleaks itself fails on the
  staged change. A push cannot be taken back, and the gate may be the only
  check before it.

Each default block names what failed and the fix: `agent-guard doctor` to see
the failure, `agent-guard setup` (which prints the `setup --install` command)
or the setup skill to install or repair gitleaks, a retry for a version check
that only timed out, or a smaller input for a scan cap. The block does not
name the setting that would let the call through, because the model reads it.

Every other infrastructure failure keeps the open default:

- the commit gate when the directory or arguments cannot be resolved, the
  directory is not a repository, or the staged change is over the scan cap;
- the disk backstops after a tool call and at Stop: changed files or a
  written file that could not be scanned, a written path that could not be
  determined, or git itself missing. Withholding the tool output would do
  nothing for a file already on disk, and a change over the scan cap would
  otherwise block every call in that work tree until it is split;
- a Bash file operand or `<` input of a reading program (`cat`, `head`,
  `sed`, `base64` and the like) that is built from a command substitution or
  a variable the protected-path check cannot resolve
  (`reason=bash_protected_path_unresolved_operand`). The open default runs the
  command with a notice that says to name the file literally; `closed`
  blocks it. An operand the check resolves, such as a literal assignment
  earlier in the same command or a `for` loop over literal words, is matched
  against the deny list and blocks in every mode when it names a protected
  file.

Set `closed` to block those too.

Under `open`, a session's first infrastructure failure produces the notice, and
it repeats at most once every 600 seconds while failures continue; the interval
is fixed. Every infrastructure notice in a session shares that interval, so a
degraded-dependency notice can wait behind another failure's notice, such as an
unresolved `git commit`. The unresolved read operand notice keeps its own
interval, so it never hides another notice; it is added to a notice published
in the same call. A `PostToolUse` git-backstop failure is reported on
stderr only, because that hook may still have to write its redaction response. In Claude Code the notice is a `systemMessage` shown to you on
`PreToolUse`, `PostToolUse`, `PostToolUseFailure`, `UserPromptSubmit`, and
`Stop`, and the model receives it as additional context. Codex receives it as
additional context, and on `Stop` only on stderr; whether Codex shows a
`systemMessage` from those events has not been verified, so none is sent there.
`SessionStart` reports degraded setup to both hosts on every start.

This is distinct from a secret finding, which blocks. An invalid value is read
as unset; set an explicit valid value in managed environments.

When jq, awk and both path and pattern policy files are ready but gitleaks or
its config is not, `open` still runs every PreToolUse check that needs no
scanner: the protected-path checks on Read, Grep, Glob, Bash and network tool
input, the Bash deny patterns, the `git commit`/`git push` hook-bypass refusal,
the broad Grep content refusal and the PII input gate. Only the secret scan is
skipped, so a secret that only gitleaks would find passes. The first notice of
the session that a passing call carries includes the degraded notice; a
blocked call carries only its block reason. `closed`, and the default, block
every PreToolUse call.

UserPromptSubmit needs only jq and awk for its PII input gate and its check for
secret-like `KEY=value` and `key: value` assignments, so under `open` both
still run when gitleaks is unavailable and a prompt they find is blocked. Only
the gitleaks rule scan is skipped: a secret that only gitleaks would find
passes, and stderr says on every such pass that the scan did not run, while the
notice keeps its interval. `closed`, and the default, block every prompt.
PostToolUse, PostToolUseFailure and Stop pass without running their checks
under `open` when gitleaks is unavailable. By default PostToolUse and Stop
block then, and PostToolUseFailure, which cannot block, reports the unchecked
failure on every call.

Every hook except SessionStart retries a gitleaks version probe that timed out
once before it treats gitleaks as unavailable, because a loaded machine can
miss the two-second deadline once. SessionStart probes once: its host timeout
is five seconds.

A probe that timed out does not make gitleaks unavailable when the readiness
cache still holds a verdict for the same gitleaks file that expired less than
ten minutes ago. A stalled machine holds the retry as long as it held the first
probe, so the hook takes the version from that verdict and scans without
probing again: the scan is then the proof that gitleaks runs, and a scan that
fails is reported as a failed scan. A probe that ran and failed is never
replaced this way. The cache lives in the private state directory, so with
`AGENT_GUARD_LOG_MODE=off` and no `AGENT_GUARD_SCAN_CACHE=on`, and for a
gitleaks that is a script or a version-manager shim, only the retry applies.

Non-empty malformed or non-object PreToolUse, PostToolUse, and Stop input is
also distinct from unavailable infrastructure. Agent Guard rejects one of
those events even if infrastructure mode is `open`.
PreToolUse and Stop can block their boundary action with exit status 2. Because
PostToolUse runs after the tool, Agent Guard first uses an independent portable
parser to recover and conservatively replace `tool_response` from a valid host
envelope that the primary validator could not handle. A non-empty malformed or
non-object PostToolUse envelope is reported with exit status 2, but that
diagnostic cannot retract a result the host already received. Malformed-input
diagnostics are not deduplicated with degraded-infrastructure notices.
Empty stdin is the documented exception: PreToolUse, PostToolUse, and Stop
return status 0 with no response. See [Output masking coverage](integrations.md#output-masking-coverage).

## Output and prompt handling

- `AGENT_GUARD_OUTPUT_REDACT=off` disables secret-like output masking. The
  default is masking. With `AGENT_GUARD_DENY_READ_MODE=mask` it also masks the
  values of the project's root dotenv files; see
  [Known dotenv values in output](#known-dotenv-values-in-output). It also
  turns off the Claude `PostToolUseFailure` check, which reports secret-like
  values in a failed tool's output but cannot mask them
  ([Integrations](integrations.md#output-masking-coverage)).
- A credential-like key name alone does not mask a value. The assignment
  heuristic (`password=...`, `token: ...`) still masks a quoted string and a
  bare value, whatever its entropy: `password=hunter2`, `password: admin`, a
  connection string segment. A diff marker in front of the key changes nothing:
  an added line (`+API_KEY=<value>`) is read as the line itself is. It leaves a
  value that is an identifier repeating
  the field name in a line of source code, because that names the field
  again and is not a credential:

  | Left readable | Still masked |
  | --- | --- |
  | `credential: Credential;`, `credential: Credential \| null;` | `credential: Credential` (nothing after it, as in YAML), `credential: Credential \| hunter2` |
  | `credential: CredentialSchema,`, `password: hashedPassword,` | `credential: mycredential,`, `password: SummerRain,`, `password: hashedPassword1,` |
  | `credential: input.credential,` | `credential: input.credential, port: 3306`, `password: winter.coldPassword,` |
  | `credential=credential,`, `api_key=self.api_key,` | `credential=myCredential,`, `api_key=other_key,` |
  | `self.credential = credential`, `this.credential = credential;` | `password = password`, `this.credential = "..."` |
  | `password: userPassword;` at the start of a line | `Server=db;Password=userPassword;`, `user: bob \| password: MyPassword \| host: db` |
  | `src/schema.ts:14:  credential: CredentialSchema,` (`grep -n` output), `src/schema.ts:  credential: CredentialSchema,` (`rg --no-heading` output) | `schema:  credential: CredentialSchema,` (a word, not a file path), `12:34: password: Password,` |
  | `password: HTTPSProxyPassword,`, `password: DATABASE_PASSWORD,` | `password: MyPassword,`, `secret: SecretQzxvWplm,`, `token: Promise<XkqWzp>;` (a word outside the list) |

  All of these must hold:
  - The field starts its line: only indentation, one diff marker (`+`, `-`)
    and declaration keywords such as `const` or `export` come before it. A
    field whose `:` or `=` ends more than 1024 bytes into its line is never
    one that starts it. The
    key itself may carry `-`, `.`, `$` or quotes, so `--password=...`,
    `spring.datasource.password=...` and `"password": ...` at the start of a
    line count as well. A line locator may come before all of that, as
    `grep -n`, `rg`, `git grep -n`, `cat -n` and `nl` print one:
    `src/schema.ts:14:`, `14:`, the context forms `src/schema.ts-14-` and
    `14-`, a padded number and a tab, or a number and the arrow the Read
    tool prints (`14→`). A path with no line number counts too
    (`src/schema.ts:`, as `rg --no-heading` prints it) when it holds a `/`
    or a dot and an extension that starts with a letter. The locator must
    start the line, with the same separator on both sides of the number. Its
    path part is made of letters, digits and `_ . / @ + ~ -` with at least
    one letter, and does not start with `+` or `-`.
    A bare word (`schema:`, `note:`), a clock time (`12:34:`), a date (`2024-01-15:`),
    an address and port (`10.0.0.1:5432:`), a host or pod name
    (`web-1:`), a line and column pair (`src/a.ts:14:9:`), a diff marker
    glued to the path (`+src/schema.ts:14:`) and the tail of other text
    (`Server=db;Database=app:1:`, `level=info|req=42:7:`) do not count.
  - The whole unquoted value is an identifier or a dotted chain of at most 80
    bytes with no digit; one leading `$` and one simple generic argument
    after a capitalized name (`Promise<Token>`) are allowed. A dotted chain starts at a common object
    name (`input`, `config`, `self`, `this`, ...).
  - Every word of the value is a word of the field name (`api` and `key`
    for `api_key`; its plural or singular too) or a word from a closed list
    of identifier words (`schema`, `input`, `hashed`, `user`, `promise`,
    `null`, ...), which includes the common object names a dotted chain may
    start at (`settings`, `conf`, `process`, ...). Words end at `_`, `.`, `$`, `<` and `>`, where a capital
    follows a small letter, and where an acronym ends (`HTTPCredential`).
    Any other word keeps the value masked, so random letters cannot pass by
    carrying the key word (`secret: SecretQzxvWplm,`), and neither can a
    password built around it (`password: MyPassword,`). Each operand after
    an operator is a keyword or builtin type (`null`, `undefined`, `None`,
    `string`, ...) or names the field itself with listed words
    (`?? credentialOverride,`); `password: Password ?? admin,` stays masked.
  - A `,` or `;` ends the line. After a colon field the value may first
    continue with `|`, `||`, `??`, `&&` or `=`, each followed by one more
    digit-free identifier (`Credential | null;`). A `self.` or `this.` member
    assigned with `=` may also end the line with nothing.
  - The value names the field, compared without case, digits and separators.
    After `=` the last segment of the value must be the field name. After a
    colon it is enough that both contain the same credential word when the
    value is also written as an identifier: a capital, an underscore or a
    dot past its first character.

  What this cannot tell apart, and so leaves readable: at the start of a line
  and before a line-ending `,` or `;`, a digit-free password that is its own
  key name in lower case, capitalized or all capitals (`PASSWORD=password;`,
  `password: Password,`; mixed case such as `PASSWORD=PaSsWoRd;` splits into
  other words and stays masked), or one made only of words of the field name
  and listed words (`password: userPassword,`, `password: defaultPassword;`),
  each with or without a leading `$` or a generic argument after a
  capitalized name. Lines that are not source code have this shape too when
  the key starts the line: `--password=password;`,
  `spring.datasource.password=password;`, `"password": Password,` and a YAML
  list item `- password: Password,` (read as a diff marker). A log line that
  opens like a locator has it as well (`db-host:22: password: Password,`,
  `2024-01-15T12:34: password: Password,`, and `web-1- password: Password,`,
  which reads as a context line of a file named `web`). The same goes for a value equal
  to its key name under a `self.` or `this.` key with nothing after it
  (`self.password = password`). In the other direction, an identifier with a
  word outside the list stays masked as before (`password: legacyPassword,`).
  gitleaks findings are masked regardless.
  `AGENT_GUARD_KEY_NAME_REDACT=on` turns this exemption off, so the left-hand
  column is masked again as it was before; any value other than unset, empty
  or `off` counts as `on` (including `0` and `false`). The prompt guard uses
  the same detector, so the same lines pass or block there.
- A tool result too large to scan is masked fail-closed: every nonempty string
  in it is replaced. Anthropic content-block discriminators (`type`,
  `source.type`, `media_type`) and the fields Claude Code checks in built-in
  tool output (`Read`'s `type` and page `mediaType`, `Write`'s `type`,
  `Grep`'s `mode`, `NotebookEdit`'s `cell_type`) survive that rewrite when
  the value is exactly a known protocol token, so the sanitized result still
  parses as the shape the host sent. Claude Code's other enum fields survive
  only at the top-level path the output schema gives them and only with a
  value that schema allows: `stoppedBy` and `neverRan` (`REPL`), `status`
  (`Skill`), `gitDiff.status` (`Write`, `Edit`), `provenance[].authority`
  (`Poll`), and `gitOperation.*.kind` and `.action` (`Bash`). The same
  key anywhere else, such as inside the value a Code Mode script returns, is
  ordinary data. Any other string is masked, including under those keys. On Claude Code, a `filePath` or `notebook_path` equal to
  the path in the tool input is kept too: the model wrote it. When a rewrite
  still changes a field the host checks, the hook does not report the output
  as masked, because Claude Code rejects such a replacement and passes the
  original output on unchanged. A
  portable secondary serializer preserves object keys, order, containers, and
  scalar types if the primary JSON rewrite cannot run; it neutralizes numeric
  and true-valued leaves while producing one host-valid replacement. This
  replacement is required because PostToolUse runs after the tool and exit
  status alone cannot retract the original result.
- Base64 image and PDF blocks (`media_type` of `image/png`, `image/jpeg`,
  `image/gif`, `image/webp` or `application/pdf`, in the Anthropic `source`
  shape, MCP's native `data`/`mimeType` shape, Claude Code's `Read` `file`
  shape or its PDF page images, `base64` with `mediaType`) are not inspected: the scanner cannot read pixels. Their payload is
  excluded from the size cap while text siblings in the same result are still
  scanned and masked. A normal rewrite restores the original binary bytes
  unchanged after scanning. If the final restore serializer fails, Agent Guard
  instead emits the stripped block with an empty `data`/`base64` payload; this
  is secret-safe but lossy and does not re-enter the whole-leaf or fixed-string
  fallback. A base64 block of a text media type (`text/plain`, `image/svg+xml`)
  is treated as text. See [Output masking coverage](integrations.md#output-masking-coverage).
- `AGENT_GUARD_PROMPT_GUARD_MODE=block` is the default. `warn` passes a prompt
  with a notice and `off` disables secret prompt scanning. Hosts currently do
  not provide safe prompt rewriting, so `mask` degrades to block.
- Claude Code also submits messages nobody typed through the same hook: a
  background task notification, a subagent hand-back, or another session's
  message. These are blocked like any other prompt. The block message names the
  message kind and detector (never the value), and the next prompt that passes
  carries a note telling the model what was blocked and how to recover it, for
  example by reading the task output file, where output masking applies. The
  hook input has no origin field, so the kind is read from the message frame
  and only changes the wording, never the verdict.
- Very large prompts skip the assignment heuristic to protect the host hook
  budget. Gitleaks still runs; the skipped heuristic follows the infrastructure
  policy.

## Secrets in file writes

A `Write`, `Edit`, `MultiEdit` or `NotebookEdit` call, or an `apply_patch`,
whose new text holds a secret-like value is blocked:
`proposed <tool> contains secret-like values`. That is the default,
`AGENT_GUARD_WRITE_SECRET_MODE=block`.

With `AGENT_GUARD_WRITE_SECRET_MODE=rewrite` in the
[personal settings file](#personal-settings) (an environment value cannot turn
it on), Claude Code 2.1.214 or newer gets the same call back instead, with
each value the scan found replaced by `AGENT_GUARD_REDACTED` in the new text
(`content`, `new_string`, every `edits[].new_string`, `new_source`). Quotes
and the rest of the input stay as they were. The reply sets no permission
decision, so your permission rules and prompts apply to the changed call as
to any other. You see `agent-guard: replaced N secret-like value(s) in the
write to <file name> with AGENT_GUARD_REDACTED; the file does not contain the
real value.`, and the model is told not to write the real value another way.
The placeholder is no gitleaks finding, and the assignment heuristic reads
exactly `AGENT_GUARD_REDACTED` as a placeholder, so output masking and the
prompt guard leave a rewritten line such as `api_key = "AGENT_GUARD_REDACTED"`
alone; a value that only contains the word is still read as a value.
The audit record has the outcome `rewrite` and the number of values, never a
value ([PRIVACY.md](../PRIVACY.md)). The policy pack and PII checks run on
the original call first, and a pack warning is added to the same reply.

The call is still blocked, with the reason after `not rewritten:`, when:

- the host is Codex, the Claude Code version is unknown or older than
  2.1.214, or the tool is `apply_patch`;
- a found value is in the text an edit replaces (`old_string` of `Edit` or of
  any `MultiEdit` edit) or already in the file on disk: the placeholder would
  overwrite a real value;
- the path is not absolute, or the file on disk is not a regular file you can
  read within the scan size limit;
- a found value is joined to more letters, digits, `_`, `+`, `/` or `-`, so it
  may be part of a longer secret;
- the scan still finds something in the rewritten text, or the values could
  not be listed or replaced exactly;
- a policy pack asks about the call, or a notice already answered it.

Limits:

- **Another hook can undo the rewrite.** When two `PreToolUse` hooks return
  changed input for the same call, Claude Code 2.1.337 used the input of the
  hook that finished last, whether it came from the same plugin, another
  plugin or a settings file. A hook that returns the original input (with or
  without its own change) after Agent Guard answered gets the real value
  written. Agent Guard cannot see other hooks. Turn the mode on only when no
  other hook changes the input of these tools. The post-write scan of the
  changed file still reports a value that reached the disk.
- In [auto mode](https://code.claude.com/docs/en/permission-modes.md),
  Claude Code can deny a call whose input a hook changed; its documentation
  lists `Edit`, `Write` and `NotebookEdit`, not `MultiEdit`, as tools a
  plugin hook can change without that denial.
- Only values the scan finds are replaced. An encoded copy or a kind of secret
  the rules do not know in the same text is written, where the block would
  have stopped the whole call.

`AGENT_GUARD_WRITE_SECRET_MODE=suggest` keeps the block, which no other hook
can undo, and adds the rewritten fields to its reason for the model to send
again, on any host: each changed field on a line of its own as a JSON string
(`content: "..."`, `new_string: "..."`, `new_source: "..."` or
`edits[N].new_string: "..."`), with the found values replaced by
`AGENT_GUARD_REDACTED`. The same checks decide whether there is a suggestion,
after the policy pack and PII checks, and a reason over 6,144 bytes has none.
The call sent again is scanned as any other. It protects no less than `block`,
so the environment can set it too.

## PII handling

PII hooks are off by default. The default `regex` provider is local.

| Setting | Meaning |
| --- | --- |
| `AGENT_GUARD_PII_HOOK_MODE=off` | No PII hook processing |
| `block` | Block recognized PII in supported inputs |
| `mask` | Mask PII in supported outputs and block Tier-2 input PII |

`AGENT_GUARD_PII_PROVIDER=http` and `pleno` send supplied text to the exact
user-configured endpoint. Review its privacy/retention terms before use. See
[Privacy](../PRIVACY.md) for the data boundary and controls.

`AGENT_GUARD_PII_SKIP` is available only with the local `regex` provider. It
accepts comma- or space-separated `EMAIL`, `PHONE`, and `IP_ADDRESS`. It cannot
skip Tier-2 values such as payment cards, US SSNs, or Korean resident numbers;
an unknown or Tier-2 type is an error. `AGENT_GUARD_PII_LANGUAGE` selects the
provider language where supported (default `en`; `pleno` accepts `en` or `ja`),
and `AGENT_GUARD_PII_TIMEOUT_SECONDS` must be a positive integer for
endpoint-backed providers (default `30`).

Mode values are checked. An unrecognized `AGENT_GUARD_PROMPT_GUARD_MODE` or
`AGENT_GUARD_PII_HOOK_MODE` is an error: the affected hook exits with status 2
and blocks until the value is fixed. An unrecognized `AGENT_GUARD_PII_PROVIDER`
is an error only where the provider is called: `pii-filter` and
`AGENT_GUARD_PII_HOOK_MODE=block`. `mask` mode does not call the provider, so
it ignores the value.
`AGENT_GUARD_INFRA_FAILURE_MODE` is the exception: an unrecognized value is read
as unset ([Infrastructure policy](#infrastructure-policy)). [Unrecognized
values](#unrecognized-values) compares the settings side by side.

## Masked file views

`agent-guard mask-file [--key-paths] FILE` prints a copy of a configuration file
with every value replaced by `[MASKED]`. Keys, section headers, comments, blank
lines and nesting stay as written. `--key-paths` prints the key path of each
masked value instead, one per line. With `AGENT_GUARD_DENY_READ_MODE=mask` the
hooks put this view in the reason of a blocked read (see below).

The format comes from the file name after symlinks are resolved, never from the
content. The first matching row wins:

| Format | File names |
| --- | --- |
| json | `*.json` |
| yaml | `*.yaml`, `*.yml` |
| ini | `*.ini`, `*.cfg`, `*.cnf`, `*.conf`, `.npmrc`, `.pypirc`, and `credentials` or `config` directly inside a `.aws` directory |
| dotenv | `.env`, `.env.*`, `*.env`, `.flaskenv`, `.flaskenv.*`, `.dev.vars`, `.dev.vars.*`, except a name ending in `.envrc` |

Each format accepts only a subset:

- dotenv: `KEY=value` and `export KEY=value` lines with optional spaces around
  `=`, keys matching `[A-Za-z_][A-Za-z0-9_.]*`, unquoted values, single- or
  double-quoted values that close on the same line, empty values, comment lines
  and blank lines. A comment after a value is masked with the value. Shapes a
  shell sourcing the file would continue onto the next line fail: a value ending
  in a backslash, a quote, backslash, backtick, `(` or `<` (a heredoc) in an
  unquoted value before its comment, and a backtick, `$(`, `${` or `$[` in a double-quoted
  value. Key path: `KEY`.
- ini: `[section]` headers, `key = value` split at the first `=`, `;` and `#`
  comment lines and blank lines. Keys may contain `/`; only in `.npmrc` may
  they contain `:` (as in `//registry.example/:_authToken`), because most other
  ini readers also split at `:`. Lines without `=`, indented lines and values
  ending in a backslash fail. Key path:
  `section.key`, or `key` before the first section.
- json: one object or array document parsed by `jq`; every string, number, boolean and null
  becomes `"[MASKED]"`, printed with `jq`'s default indentation. Key path: keys
  joined by `.`, array elements by index (`servers.0.host`).
- yaml: space-indented block mappings and sequences, one-line plain or quoted
  scalars, quoted keys, comments, blank lines and one leading `---`. A
  double-quoted key with a backslash escape fails, so a key path is always the
  key itself. Tabs in
  indentation, block scalars (`|`, `>`), flow collections (`{`, `[`), anchors,
  aliases, tags, merge keys (`<<`), complex keys (`?`), a second document
  (`---`, `...`), directives (`%`) and multi-line scalars fail. Key paths as for
  json.

In dotenv, ini and yaml an empty value stays empty and has no key path. Every
other case fails: a name
outside the table (`.envrc` and `*.envrc`, which only a shell reads, `*.pem`,
`*.key`, `.netrc`, `*.toml`, `*.tfvars`, an
extensionless `.kube/config`, and so on), content outside the format's subset, a
file over 64 KiB, or anything that is not a readable regular file. A failure
exits non-zero, prints nothing on stdout, and writes one fixed line to stderr
that quotes neither the path nor the content. A caller must treat any non-zero
status as "no masked view" and keep blocking.

### Masked view on a blocked read

`AGENT_GUARD_DENY_READ_MODE` is `block` (the default) or `mask`. In both modes
a read of a deny-listed file is blocked and the tool never reads it. In `mask`
mode the block reason also carries the masked view, so an agent can see the
keys and structure without the values:

```text
agent-guard: blocked sensitive file access: /home/me/project/.env
agent-guard: masked view follows (values replaced with [MASKED]; the file itself was not read by the tool)
DB_HOST=[MASKED]
DB_PASSWORD=[MASKED]
```

The path is the resolved file, so a `Read` and a `cat` of the same file give
the same reason byte for byte. The mode is checked only when a read is
blocked: any value other than `block` or `mask` blocks without a view, and the
reason names the variable, not its value.

Only two reads get a view:

- `Read` whose `file_path` is absolute and is the only deny-listed string in
  its input. `Grep`, `Glob`, `NotebookRead`, a relative `file_path` and a
  deny-listed path in another field block as in `block` mode.
- A shell command that is exactly `cat PATH` or `cat -- PATH` after leading and
  trailing spaces and tabs are trimmed, where `PATH` is one word made only of
  `A-Z a-z 0-9 . _ / ~ + @ -`, starts with `~` only as `~` or `~/`, and is not
  `-`. A relative path is resolved against the event's `workdir` or `cwd`. Any
  other command that names a deny-listed path (quotes, `$`, globs, several
  paths, pipes, redirections, `;`, `&&`, a newline, an environment prefix,
  `head`, `sed -n` and so on) blocks as in `block` mode, with one more line:
  "for a masked view, read the protected file alone with the read tool or
  `cat <path>`". On Codex, which reads files through shell commands, the
  line is "for a masked view, read the protected file alone with
  `cat <path>`".

Before the view is returned, the whole view is scanned again with gitleaks.
The read stays blocked with no view, whatever `AGENT_GUARD_INFRA_FAILURE_MODE`
says, when:

- the file cannot be masked (see the failures above);
- the view is over 6,144 bytes ("too large for a masked view"). It is never
  cut, and the limit keeps it below the size at which hosts move hook output
  to a file;
- the rescan finds something, such as a token left in a comment, or cannot
  run.

Keys and comments are shown as written. If key names are sensitive too, keep
`block`. The view covers the whole file; `Read`'s `offset` and `limit` are
ignored.

### Known dotenv values in output

A secret under a generic key name with no vendor prefix (`APP_SEED=...`) has
nothing that marks it as a secret, so the output detectors alone let it
through. In `mask` mode, output masking also replaces every exact occurrence of
a value from the project's root dotenv files with `[REDACTED]`, wherever it
appears: after its own key, bare in a log line, inside an argv list, or as a
URL password. Agent Guard's own process reads the files; the model never sees
them.

```text
$ printf 'worker started, seed %s\n' "$APP_SEED" | agent-guard exec -- cat
worker started, seed [REDACTED]
```

- It runs only with `AGENT_GUARD_DENY_READ_MODE=mask`, the mode in which you
  already let Agent Guard read protected files. In `block` (the default) and
  with any invalid mode value, Agent Guard never opens a dotenv file for
  output masking, and such a value stays unmasked.
- `AGENT_GUARD_KNOWN_VALUE_REDACT=off` turns it off in `mask` mode.
  `AGENT_GUARD_OUTPUT_REDACT=off` turns it off with the rest of output masking.
- It applies wherever the shared output masking runs: Claude and Codex
  `PostToolUse` and `agent-guard exec` / `agx`.
- Files: only those directly in the project directory (the event's `cwd`; for
  `exec`, its working directory) and in that directory's Git top level. No
  subdirectory is searched. A file counts only when its name is on the
  deny-read list and mask-file reads it as dotenv (the dotenv row of the table
  above), so templates such as `.env.example`, `.env.sample` and
  `.env.template`, and `.envrc`, are skipped. Symlinks are skipped.
- Values: the dotenv subset above. Quotes are removed, an unquoted value ends
  before a ` #` comment, and a trailing CR is dropped. Values shorter than 8
  bytes, `true`/`false`/`yes`/`no`/`on`/`off` in any case, numbers, empty
  values, and values that mix fewer than two of letters, digits and other
  characters (a plain word such as `development` or `localhost`) are not used.
  So a long secret made only of letters is not a known value. Matching is exact and literal: no regex, no encoded
  variants (base64, URL encoding, a changed case).
- A file that cannot be read or is outside the dotenv subset, or is over
  64 KiB, contributes no values. One line outside the subset (a `${VAR}`
  reference, a backtick, a value over several lines) is enough: that whole
  file then contributes no values, even from its other lines. This is not an infrastructure failure: masking by
  every other rule continues as before and no warning names the file. If the
  value matcher itself fails, the output is masked conservatively, as for any
  other detector failure.
- Values are held in memory for one hook or `exec` run only. They are never
  written to the audit log, a cache, a warning or an error message.
- A value that passes these filters is masked everywhere it appears in
  output, even where it is not used as a secret (for example a host name such
  as `db.example.com`).

A secret that is not in a root dotenv file (another file, the process
environment, a nested `.env`, a secret manager) is still not covered. Neither
is one in `block` mode.

### Deny-value rules

Text that must never show, such as your organization's token format, can be
added as rules. In `mask` mode every match is replaced with `[MASKED]`, in
comments too. Rules are read from both of these, together:

- `$HOME/.config/agent-guard/mask-deny-values.txt`
- the file named by `AGENT_GUARD_MASK_DENY_VALUES`

Neither replaces the other, so a repository that sets the variable to an empty
file still gets your rules. A missing user file means no rules from it.

Each line is one POSIX extended regular expression, matched by `awk` in the C
locale; lines whose first non-blank character is `#` and blank lines are
skipped (write `[#]` for a rule that starts with `#`). Interval support
(`{n,m}`) follows the system `awk`.

```text
# organization tokens
ORGTOK-[0-9a-f]{24}
```

The read stays blocked with no view when:

- a rule file that exists, or the file the variable names, cannot be read;
- any rule is refused: more than 64 rules across both files, a rule over 256
  bytes, a back-reference (`\1` to `\9`), a repetition of something that
  already repeats (`(a+)+`, `(.*)*`, `a**`), a repeated group that contains
  `|` (`(a|aa)*`), a repetition count over 255, an invalid expression, or a
  rule that matches empty text;
- a rule matches on a line that is not a comment, outside the `[MASKED]`
  values: in a key, a section name or other structure. Rewriting that text
  would change the key, so the view is refused instead;
- `awk` takes more than 2 seconds to check the rules or 2 seconds to apply
  them, which stops shapes that only some `awk` builds take exponential time
  on (`mawk` with a long run of `a?`).

The reason names the file (`mask-deny-values.txt` or
`AGENT_GUARD_MASK_DENY_VALUES`), the line and why, never the rule text:

```text
agent-guard: no masked view: mask-deny-values.txt line 4: the rule uses a back-reference
```

Rules apply before the 6,144-byte limit and the rescan, so both see the view
that is returned; a view over the limit is refused before the rules run.
`block` mode never reads the rules. The allow list below never overrides
them: text a deny-value rule matches stays masked.

### Values to show (allow list)

Values that are not secret, such as `LOG_LEVEL` or a port, can be shown in the
view. Each line of `$HOME/.config/agent-guard/mask-allow-keys.txt` is one
POSIX extended regular expression matched against key paths, with the same
`#` and blank-line rules as above. A value is shown when a rule matches its
whole key path; every other value stays `[MASKED]`.

```text
# values safe to show
^LOG_LEVEL$
^server\.port$
```

Key paths are the ones `mask-file --key-paths` prints: `KEY` for dotenv,
`section.key` for ini (`key` outside a section), and keys joined by `.` with
array indexes as numbers for json and yaml (`server.port`, `hosts.1`).

A `.` inside a key reads the same as the `.` between keys: `{"a.b": 1}` and
`{"a": {"b": 1}}` both have the key path `a.b`. So a value is never shown when
a key on its path contains `.`, is empty, or is a json or yaml key made only of
digits (it reads like an array index). Such a value stays masked whatever the
rules say.

This list widens what an agent sees, so where it comes from is checked:

- It is read only from that one file. `XDG_CONFIG_HOME` and every other
  variable are ignored, and there is no variable that names another file: a
  host's project settings, which a repository can commit, can set the
  variables the hook runs with, and the hook cannot tell who set them.
- The file is used only when its resolved path is inside no git work tree
  (no directory above it holds a `.git`), outside the hook's working
  directory (or the current directory when the host sends none) and that
  directory's work tree, and when the file and its directory belong to the
  current user and neither is writable by group or others. Every directory
  above them must belong to the current user or root, and one that group or
  others can write must be sticky (as `/tmp` is), so no other user can swap
  the file after the check. An access control list that may let others in
  also refuses the file: on macOS any `allow` entry on the file or a directory
  above it (the `deny` entries a home directory carries are fine), elsewhere
  any POSIX ACL. A symlink is
  followed before the check, so a file kept in a dotfiles repository and
  linked into `~/.config` is not used. When git fails in a working directory
  that has a `.git` above it, the file is not used. The first check does not
  depend on the working directory, which the agent chooses: a `HOME` moved
  into a repository is refused from anywhere. A `HOME` moved into a directory
  that is not a git work tree is caught only from inside that directory; a
  setting that can change the hook's environment can already point
  `AGENT_GUARD_DENY_READ_PATHS` at an empty file, so keep host settings you
  did not write out of the hook's environment either way.

The view with every value masked is used instead, with a warning, when:

- the file does not pass the checks above, or cannot be read;
- any rule is refused for the reasons deny-value rules are refused, or does
  not start with `^` and end with an unescaped `$`, or matches the fixed probe
  key `AGENT_GUARD_PROBE_KEY_7F3A` (as `^.+$` or `^[A-Z0-9_]+$` do), or
  matches empty text (as `.*`, `^.*$` and `^` do);
- `awk` takes more than 2 seconds to check or apply the rules.

Unlike deny-value rules, none of these blocks the read: the list is dropped
and every value stays masked. The warning names the line and why, never the
rule text or a value:

```text
agent-guard: mask-allow-keys.txt line 2: the rule matches empty text; every value stays masked
```

Deny-value rules and the secret scanner win over the list. A shown value that
a deny-value rule matches (on its line) stays masked. The view with shown
values is scanned first; if the scan finds something or cannot run, or that
view is over 6,144 bytes, the view with every value masked is scanned instead,
and a finding there blocks as before. The view is never scanned more than
twice. A missing file means no list and no warning, and `block` mode never
reads it.

## Containers other sessions own

A review session often runs next to sessions that own local container stacks,
such as a demo database. Agent Guard keeps a review session out of them. The
check applies to a Bash command only in:

- a session started with `AGENT_GUARD_SESSION_ROLE=review` in its environment;
- a Claude Code agent whose `agent_type` contains `review` (a reviewer
  subagent, or `claude --agent` with such a name).

`AGENT_GUARD_SESSION_ROLE` accepts only `review`; unset or empty means no
effect. Any other value, such as `Review` or `reveiw`, is an error that fails
closed: when the Bash hook reaches the container check, it refuses every
command that names `docker`, `podman` or `nerdctl`, even as a plain word or a
path (`reason=bash_container_session_role_invalid`), whatever the agent type, and
`agent-guard doctor` reports it and exits non-zero. The message names the
variable and the accepted values, never the value. Fix or unset the variable.

Any other session is not affected. A session that is only told to review in
its prompt carries neither marker; start it with
`AGENT_GUARD_SESSION_ROLE=review`. Nothing marks a Codex session by itself:
restrict what Codex may run with Codex's own command rules.

In those sessions a `docker`, `podman` or `nerdctl` command, their compose
forms included, is refused when:

- it names a stack listed in
  `$HOME/.config/agent-guard/protected-containers.txt`
  (`reason=bash_container_protected_stack`). Each line of the file is one
  literal name, such as a container name prefix or a compose project; blank
  lines and lines starting with `#` are ignored. A name counts when it appears
  in the command, in the directory the command runs in, or in the session's
  `COMPOSE_PROJECT_NAME`, and for any subcommand, not only `exec`. A missing
  file lists nothing. A file that exists but cannot be read refuses every
  container runtime command of these sessions
  (`reason=bash_container_policy_unreadable`).
- a container `exec` comes with a database client (`psql`, `pg_dump`,
  `mysql`, `mysqldump`, `mongosh`, `mongo`, `redis-cli`, `sqlite3`,
  `clickhouse-client` and their siblings), for any container
  (`reason=bash_container_db_client`).
- a container `exec` line holds a variable or a command substitution, or its
  target outside compose is made only of hexadecimal digits and so can be a
  container ID, so the stack it reaches cannot be read from the command
  (`reason=bash_container_unresolved_target`).

A quoted word that `grep`, `rg` or `git grep` only reads, or that `echo` only
prints, is not a command, so searching for or printing such text stays
possible.

```text
# $HOME/.config/agent-guard/protected-containers.txt
# the demo stack
demo-stack-20260101
```

This holds a command that is written out in the Bash call: the runtime, its
options, and `exec` with the container and what it runs. The check reads that
text only. It does not ask the container runtime which containers exist, and
it does not follow a command into a script, another program, or a name the
shell works out when the command runs. Quoting and shell syntax around the
runtime's own words are read through in their common forms, not in every form
a shell accepts. It guards ordinary use and is not a sandbox: a session that must not reach a stack should also be kept away from
that stack's network and credentials. A restricted session is read
conservatively, so some harmless commands are refused as well, such as any
variable on a container `exec` line or a database client named anywhere in a
call that has a container `exec`.

## Policy packs

Policy packs are opt-in rules kept as data: a tool call can be refused, put
to the user, warned about or recorded depending on what it is and who makes
it, and matched text can be hidden from a tool's output. With no pack
installed nothing changes and the engine does not run. This release
implements the input side (`PreToolUse`) and the `mask` effect on the output
side (`PostToolUse`); the other output effects come later and are listed
below as reserved.

### Where packs are read from

Every file in these directories whose name ends in `.json` and does not start
with a dot is one pack. Other names, such as a `README.md` or an editor's
`.#publish.json` lock, are ignored.

| Layer | Directory | Who can change it |
| --- | --- | --- |
| organization | `/Library/Application Support/agent-guard/policies/` and `/etc/agent-guard/policies/` (both are read when present) | root, for example a device-management profile |
| personal | `$HOME/.config/agent-guard/policies/` | the user |

No variable turns a layer on or points it elsewhere, `XDG_CONFIG_HOME`
included: a host's project settings, which a repository can commit, can set
the variables a hook runs with. The personal directory follows `HOME`, so
project settings that change `HOME` leave the personal layer unread. Put a
policy that must be enforced in the organization layer.

A pack is used only when where it comes from checks out:

- organization: the file is a regular file (not a symlink); the file and its
  directory belong to root and neither is writable by group or others; every
  directory above belongs to root and one that group or others can write is
  sticky; no access control list lets anyone else in (on macOS any `allow`
  entry, elsewhere any POSIX ACL). Every directory on the path as written,
  before its symlinks are followed, and on the way to each link's target in
  turn, gets the checks of a directory above, so a link that others could
  remove or replace does not carry a pack. More than 16 links stops the call.
- personal: the checks of [`mask-allow-keys.txt`](#values-to-show-allow-list)
  with one difference. The file must be outside every git work tree, owned by
  the current user and not writable by group or others, with the same rules
  for the directories above and for access control lists, and a symlink is
  followed first. Unlike `mask-allow-keys.txt`, a session working in `HOME`
  itself (not a work tree) may still use it.

A directory may hold at most 32 packs; more stops the call.

### Pack format

```json
{
  "id": "publish-guard",
  "version": 1,
  "description": "Keep document publishing in the main session",
  "classifiers": {
    "tool.kind=publish": [
      { "tool_name": "^mcp__example__publish$" },
      { "tool_input_matches": "\"visibility\":\"public\"" }
    ]
  },
  "rules": [
    {
      "id": "no-subagent-publish",
      "events": ["PreToolUse"],
      "when": { "all": [
        { "fact": "tool.kind", "eq": "publish" },
        { "fact": "agent.is_subagent", "eq": true }
      ] },
      "effect": "deny",
      "message": "publish from the main session"
    },
    {
      "id": "blocked-docs",
      "events": ["PreToolUse"],
      "when": { "fact": "tool.input.doc", "in_param": "blocked_docs" },
      "effect": "warn"
    }
  ],
  "params": { "blocked_docs": ["launch-plan"] }
}
```

- `id` (pack, rule, classifier name and param name) is 1 to 64 characters of
  `a-z`, `0-9`, `.`, `_` and `-`, starting with a letter or digit. Pack ids
  are unique within a layer, rule ids within a pack.
- `version` is the pack's own revision, a positive integer. It is recorded
  with each audit record.
- `mode` is `enforce` (the default) or `count`; see
  [Count mode](#count-mode).
- `classifiers` maps `tool.kind=<name>` to a list of conditions; a tool is of
  that kind when any of them holds. A classifier cannot test `tool.kind`.
- `rules` lists 1 to 128 rules. A rule other than an `allow` rule (see
  [Personal exceptions](#personal-exceptions)) has `id`, `events`, `when` and
  `effect`, and may have `message` (up to 200 characters, no control
  characters), `on_unknown`, `mode` and `description`. `events` lists
  `PreToolUse` or `PostToolUse`; a `deny`, `ask`, `warn` or `audit` rule
  lists only `PreToolUse`, and a `mask` rule lists only `PostToolUse` and
  has `match`; see [Masking output](#masking-output).
- `params` holds values a pack shares between rules, such as an
  organization's own ids, so the rest of the pack can be shared as it is.

A condition is one of:

| Form | Meaning |
| --- | --- |
| `{"all": [...]}`, `{"any": [...]}`, `{"not": {...}}` | 1 to 64 conditions; at most 16 levels deep |
| `{"fact": F, "eq": V}`, `"ne"` | equal or not; `V` is a string, number or boolean |
| `{"fact": F, "in": [...]}`, `"not_in"` | one of a list of 1 to 256 such values, or none |
| `{"fact": F, "matches": RE}` | a jq (Oniguruma) regular expression of up to 512 characters; a value that is not a string is matched as JSON text |
| `{"fact": F, "in_param": P}`, `"not_in_param"` | one of the list `params.P`, or none |
| `{"tool_name": RE}`, `{"tool_input_matches": RE}` | short for `matches` on `tool.name` and `tool.input` |

Facts:

| Fact | Value |
| --- | --- |
| `event` | `PreToolUse` or `PostToolUse` |
| `tool.name` | the tool name the host sends |
| `tool.input` | the tool input as compact JSON text |
| `tool.input.<a>.<b>` | a value inside the tool input, by object keys; a key that is not there reads as `null` |
| `tool.kind` | the classifiers that hold for the call; compare with `eq`, `ne`, `in` or `not_in` and a kind the pack defines |
| `agent.is_subagent` | `true` when the input carries an `agent_id` (a subagent). Without one: `false` on Claude Code when the hook sees `AI_AGENT` (Claude Code sends `agent_id` since 2.1.69, and `AI_AGENT` since 2.1.120); unknown on an older Claude Code, which a hook cannot tell from a main session, and on Codex |
| `agent.type` | the input's `agent_type`, or unknown |
| `host.name` | `claude` or `codex` |
| `host.os` | the lower-case kernel name, such as `darwin` or `linux` |
| `account.*`, `env.*`, `value.*` | reserved: always unknown in this release |

Any other fact name makes the pack invalid, so a typo does not read as unknown.

A condition is true, false or unknown. `all` is false when any part is false,
otherwise unknown when any part is unknown; `any` is true when any part is
true, otherwise unknown when any part is unknown; `not` leaves unknown as it
is. A rule whose `when` is unknown applies its `on_unknown` (`deny`, `ask`,
`warn`, `audit` or `skip`; `mask` or `skip` for a `mask` rule); without one it
applies its own effect, so a fact that cannot be read leads to the stricter
outcome.

### Effects

| Effect | Event | What happens |
| --- | --- | --- |
| `deny` | `PreToolUse` | The call is refused (exit status 2) with `agent-guard: blocked by policy pack <pack> rule <rule> (<layer> layer)` and the rule's message |
| `ask` | `PreToolUse` | Claude Code shows its permission prompt with `agent-guard: policy pack <pack> rule <rule> (<layer> layer) asks for confirmation` and the rule's message; the user decides. Where no one can be asked, the call is refused; see [Asking](#asking) |
| `warn` | `PreToolUse` | The call goes on; the warning reaches the model in `additionalContext` and, on Claude Code, the user as `systemMessage`, in the hook's one response |
| `audit` | `PreToolUse` | The call goes on and is recorded |
| `mask` | `PostToolUse` | The tool's output reaches the model with each text `match` finds replaced by `[REDACTED]`; the call is not blocked. See [Masking output](#masking-output) |
| `show`, `pass-by-ref` | reserved | Accepted and skipped: default masking applies. `sinks` and `ttl` are accepted on `pass-by-ref` only |
| `allow` | `PreToolUse`, `PostToolUse` | Personal packs only: lets one finding through a read or secret check; see [Personal exceptions](#personal-exceptions) |

Rules from both layers are evaluated together and the strictest effect of an
enforced rule wins: `deny`, then `ask`, then `warn`, then `audit`. A personal
pack can add to the organization's rules but cannot lift an organization
`deny` or turn it into `ask`. The packs are evaluated before the existing
checks (secret scans, protected paths, deny patterns): a pack `deny` refuses
the call at once, and after an `ask`, `warn` or `audit` the existing checks
run as before. Their block wins over a pack ask or warning, which is then not
shown, so an `ask` never turns a block into a prompt. When the hook already answered the call
with an infrastructure notice under the open policy, the warning goes to the
hook's standard error only.

With `AGENT_GUARD_NATIVE_HOOKS` unset, `on` or `ab`, the hook launcher also
offers a Claude `PreToolUse` call to the native core while packs are
installed. The core lists the packs as the binary does, with the same
ownership checks, and runs the binary's own pack program (read from the
`bin/agent-guard` it was built from) with `jq` on them. It answers only when
that program applies no rule and refuses no pack, and when no personal
exception for a secret finding is installed for a `Write` or `Edit`. It
checks a Claude `PostToolUse` call the same way, so a `mask` rule that
applies leaves the output to the binary. A
`deny`, `ask`, `warn`, `audit`, `mask` or count-mode match, a pack that cannot be used, a
pack or directory it cannot check as the binary would, and a program that
fails or runs past 1 second all leave the call to the binary, which then
decides it, prints its message and writes its audit records as it does
without a core.

Packs see only the tools a host sends to the hook. Claude Code sends the tools
in the plugin's `PreToolUse` matcher (file, search, shell, web, delegation and
`mcp__` tools); Codex sends `Bash`, `apply_patch`, `Agent`, `Task` and `mcp__`
tools. A rule about any other tool name never applies. A subagent's tool calls
and the delegation call (`Agent`, or `Task` on older hosts) go through the
same rules.

### Asking

An `ask` rule is for a call that is usually fine but that a person should
see first, such as publishing outside the machine:

```json
{
  "id": "ask-publish",
  "events": ["PreToolUse"],
  "when": { "tool_name": "^mcp__example__publish$" },
  "effect": "ask",
  "message": "publishing outside the machine"
}
```

The hook answers with `permissionDecision` `ask` only after every other check
passed, and only where it can tell that Claude Code will show the prompt.
Otherwise the call is refused with the ask text and the reason, for example
`...; blocked because no one can be asked: this is not an interactive Claude
Code terminal session`. The call is refused:

- on Codex, which continues a call whose hook answers `ask`;
- on Claude Code without `AI_AGENT`, or older than 2.1.214, whose reply
  format the hook cannot rely on;
- when `CLAUDE_CODE_ENTRYPOINT` is not `cli`: `claude -p` (`sdk-cli`), Agent
  SDK applications, IDE extensions and desktop apps, where the hook cannot
  tell whether a person sees the prompt;
- when the input's `permission_mode` is missing or not one of `default`,
  `plan`, `acceptEdits`, `auto`, `dontAsk` and `bypassPermissions`; in Claude
  Code 2.1.337 each of these showed the prompt, `bypassPermissions` and an
  allow rule for the tool included;
- when the hook already answered the call with an infrastructure notice under
  the open policy.

An `ask` hands the call to the host's approval path, not necessarily to a
person: a `PermissionRequest` hook or a mod the user installed can answer the
prompt. An interactive session with no one at the keyboard waits at the
prompt. Use `deny` for what must never run. The hook cannot see the answer,
so the audit record holds the rule's decision, not the user's.

### Masking output

A `mask` rule hides an organization's own identifiers, such as customer
numbers, that the built-in scans do not know, from what a tool hands back to
the model:

```json
{
  "id": "customer-ids",
  "events": ["PostToolUse"],
  "when": { "tool_name": "^(Bash|mcp__crm__.*)$" },
  "effect": "mask",
  "match": "CUST-[0-9]{6}"
}
```

- `match` is a jq (Oniguruma) regular expression of up to 512 characters that
  must not match empty text. It is checked when the pack is read: one that
  does not compile, or a `mask` rule without it, makes the pack invalid.
- `when` chooses the calls as for any rule. The output is not a fact; `match`
  is applied to every string in it.
- The built-in masking (secrets, then personal data) runs first, and `match`
  runs on its result as a second, separate pass, so a pack can only add to
  what the built-in masking hid. Each matched span becomes `[REDACTED]`;
  spans of several rules that overlap become one.
- On Claude Code the replacement keeps the output's shape: the fields Claude
  Code checks against the tool's output schema (such as `type`, `mode` and
  `encoding` of `Read`, `Grep` and the other built-in tools, and the file
  path it compares with the input) are left as they are, since a replacement
  the host rejects would show the original output. MCP outputs have no such
  check and are masked throughout. On Codex the output is withheld as by the
  built-in masking, and the masked copy reaches the model in
  `additionalContext`.
- More than 256 spans, or more than 64 KiB of matched text, in one output
  masks every string in it instead.
- An output that the mask rules could not check is never passed on: when
  the rules could not run or run past 5 seconds, an enforced rule masks
  every string, and when the hook stops before the rules ran, the output is
  withheld as for [a pack that cannot be used](#a-pack-that-cannot-be-used),
  whatever `AGENT_GUARD_INFRA_FAILURE_MODE` says.
- `AGENT_GUARD_OUTPUT_REDACT=off` turns off the built-in masking only; a
  `mask` rule still applies.
- In [count mode](#count-mode) the rule changes nothing and its audit record
  says how many spans it would have masked.

Masking reduces what the model sees; it does not block the tool, and the
tool's own effects (a file it wrote, a request it sent) are not undone. On
Claude Code the output of a failed tool call (`PostToolUseFailure`) cannot be
replaced, so a `mask` rule does not apply to it and the failure output
reaches the model unchanged ([Output masking
coverage](integrations.md#output-masking-coverage)).

### Count mode

To try a rule before it takes effect, like a web application firewall rule
in count mode, set `"mode": "count"` on the rule, or on the pack for every
rule in it:

```json
{
  "id": "publish-guard",
  "version": 2,
  "mode": "count",
  "rules": [
    {
      "id": "no-publish",
      "events": ["PreToolUse"],
      "when": { "tool_name": "^mcp__example__publish$" },
      "effect": "deny"
    },
    {
      "id": "no-subagent-publish",
      "events": ["PreToolUse"],
      "when": { "all": [
        { "tool_name": "^mcp__example__publish$" },
        { "fact": "agent.is_subagent", "eq": true }
      ] },
      "effect": "deny",
      "mode": "enforce"
    }
  ]
}
```

- `mode` is `enforce` or `count`; any other value, `null` included, makes the
  pack invalid. A rule's own `mode` wins over its pack's, so here
  `no-publish` is counted and `no-subagent-publish` is enforced. Without
  either, a rule is enforced.
- A counted rule is evaluated as usual, `on_unknown` included, and the effect
  it would have applied is recorded in the [audit records](#audit-records)
  with `"mode":"count"`. Nothing else happens: the call goes on as if the
  rule were not there, with no block and no warning, and the rule takes no
  part in the call's `decision`.
- `mode` belongs to the pack that holds the rule. A pack in one layer cannot
  change another pack's mode, even with the same pack and rule ids, so a
  personal pack can neither enforce nor lift an organization pack in count
  mode, and a personal count rule leaves an organization `deny` as it is.
- Count mode does not relax the checks below: a counted pack that cannot be
  used still refuses every call.
- With `AGENT_GUARD_LOG_MODE=off` nothing is recorded, so a counted rule
  leaves no trace.

### A pack that cannot be used

When any `*.json` name is in a policy directory, every call the hook checks is
refused until the problem is fixed if:

- a pack is not one JSON object or breaks the format above, including an
  unknown key, effect, event, fact or operator, or a regular expression that
  does not compile;
- a pack fails the checks of its layer, cannot be read, or is a link that
  points nowhere; a policy directory cannot be listed, or the nearest
  directory above it that exists cannot be searched;
- jq is missing, the hook input is empty or not one JSON object, or
  evaluating the packs takes more than 5 seconds (a regular expression that
  backtracks without end);
- a `PreToolUse` or `PostToolUse` call reaches no check of the packs: the
  hook launcher finds no installed binary, the binary does not start or ends
  without an answer, it cannot load its own files, or it cannot create its
  private temporary directory.

A refused `PostToolUse` call withholds the tool's output: on Claude Code
every string in it is replaced with `[REDACTED]`, and on Codex the output is
blocked.

The reason names the layer, the file and the problem, never pack text:

```text
agent-guard: policy packs could not be used: personal pack publish.json is not a valid policy pack: rule no-subagent-publish: unknown effect; blocking because a policy pack is installed
```

Dropping a pack that cannot be used would silently remove a protection that
someone turned on, so the call is refused instead, whatever
`AGENT_GUARD_INFRA_FAILURE_MODE` says. Remove or fix the file to recover.
Under `AGENT_GUARD_INFRA_FAILURE_MODE=open`, a plugin installation with no
hook launcher at all still lets the call through: the host's hook entry
answers without reading the policy directories. Packs apply only when a
binary of the release that added them, or a later one, answers the call: an
older binary, after a downgrade or a rollback, ignores them.

### Audit records

While the [metadata log](../PRIVACY.md#local-support-log) is on, each rule
that applied adds one line to `policy-audit.jsonl` in the same private state
directory (`${XDG_STATE_HOME:-~/.local/state}/agent-guard`, mode 0600). When
the file grows past 1 MiB it is moved to `policy-audit.jsonl.1`, replacing
the previous one; one hook at a time moves it, and the others keep appending.
A file that cannot be moved stops taking records at 2 MiB.

```json
{"schema":1,"time":1796000000,"run_id":"1796000000-Ab3dE6","host":"claude","event":"PreToolUse","tool":"mcp__example__publish","subagent":true,"layer":"personal","pack":"publish-guard","pack_version":1,"rule":"no-subagent-publish","effect":"deny","mode":"enforce","unknown":false,"decision":"deny"}
{"schema":1,"time":1796000000,"run_id":"1796000000-Ab3dE6","host":"claude","event":"PreToolUse","tool":"mcp__example__publish","subagent":true,"layer":"personal","pack":"publish-guard","pack_version":2,"rule":"no-publish","effect":"deny","mode":"count","unknown":false,"decision":"deny"}
```

`effect` is what the rule applied, or for a counted rule what it would have
applied; `mode` is `enforce` or `count`; `decision` is what the enforced rules
decided for the call (`deny`, `ask`, `warn`, `audit`, or `none` when only
counted rules applied; an `ask` that no one could answer is still recorded as
`ask`, and the hook's own record shows the block); and `unknown` says whether the rule's condition could not be
read. A tool name outside `A-Z`, `a-z`, `0-9`, `_`, `.`, `:` and `-` is recorded as
`other`. No tool input or value is recorded.

A `mask` rule is recorded only when its `match` found text in the output,
with the number of spans it found and never the text:

```json
{"schema":1,"time":1796000000,"run_id":"1796000000-Ab3dE6","host":"claude","event":"PostToolUse","tool":"Bash","subagent":false,"layer":"organization","pack":"crm","pack_version":1,"rule":"customer-ids","effect":"mask","mode":"enforce","unknown":false,"masked":2,"whole_output":false,"decision":"mask"}
```

`masked` is that number, or `null` when the rules could not run; `whole_output`
is `true` when the limits above made every string masked; `decision` is
`mask` when an enforced rule masked text, otherwise `none`. With
`AGENT_GUARD_LOG_MODE=off` nothing is written; deny and warn still apply.
`agent-guard logs export` does not include these records.

### Personal exceptions

A personal pack can let one known finding through a check that would block
it, with an `allow` rule. Two checks take an exception:

- `read`: a [deny-read-paths](#policy-files-and-shell-integration) entry on
  the path a file tool reads (`Read`, `NotebookRead` and the `path` of
  `Grep`);
- `secret`: a heuristic finding of the secret scan in what a file tool
  writes (`Write`, `Edit`, `MultiEdit` and `NotebookEdit` on
  `PreToolUse`, and on `PostToolUse` the one file such a call wrote when
  the working-tree backstop does not cover it).

```json
{
  "id": "werft-fixtures",
  "version": 1,
  "rules": [
    {
      "id": "test-uuid",
      "events": ["PreToolUse", "PostToolUse"],
      "effect": "allow",
      "check": "secret",
      "scope": {
        "repository": { "remote": "github.com/example-org/werft" },
        "path": "*.test.ts",
        "finding": { "rule": "generic-api-key", "value": "3f2a9c1e-7b4d-4e8a-9c21-5d7e0b6a4f13" }
      },
      "expires": "2027-06-30",
      "message": "fixed fixture id in the Werft tests"
    },
    {
      "id": "dummy-cert",
      "events": ["PreToolUse"],
      "effect": "allow",
      "check": "read",
      "scope": {
        "repository": { "root": "/Users/me/src/werft" },
        "path": "test/fixtures/dummy-*.pem",
        "deny_rule": "*.pem"
      }
    }
  ]
}
```

An allow rule has `id`, `events`, `effect`, `check` and `scope`, and may
have `expires`, `message` and `description`; it takes no `when` or `mode`.
Each part of `scope` must hold for the file:

- `repository`: the work tree that holds the file's real directory.
  `root` is the real absolute path of its top (`git rev-parse
  --show-toplevel`); only its last name may be a pattern, such as
  `/Users/me/src/werft-*` for sibling worktrees, and that name needs one
  character that is not `*`, `?` or a bracket expression. `remote` is
  `host/owner/repository` of the `origin` remote, read from the work tree's
  Git config. With both, both must match. A `read` exception needs `root`:
  the agent can change a remote, and a read exception has no value to pin.
- `path`: a shell pattern for the file's path in that work tree, in which
  `*` also matches `/`. It must not be absolute or hold a `.` or `..`
  part, and it needs one character that is not `*`, `?` or `/` outside a
  bracket expression, so `*` and `**` are refused.
- `finding` (`secret`): `rule` is the gitleaks rule id, and either
  `value`, the exact value the scanner reports, or `value_sha256`, its
  SHA-256 in lowercase hexadecimal, so the pack need not hold the value.
  Only the heuristic rules `generic-api-key` and
  `agent-guard-reference-id-concatenation` can be named. A provider rule
  (GitHub, AWS, Slack, private keys and every other one, including rules a
  later gitleaks adds) makes the pack invalid.
- `deny_rule` (`read`): one deny-read-paths entry, exactly as written in
  the list. When another entry also matches the path, that entry still
  blocks unless an exception names it too.

`expires` is a date, `YYYY-MM-DD`; the exception applies through the end of
that day in UTC. After it, the exception is not applied and the block says
`agent-guard: personal exception <pack>/<rule> expired on <date>`. An
exception applies to the `events` it lists, and a pack in count mode applies
none.

An exception is looked at only when a check is about to block, and only for
that check's finding:

- A pack `deny` refuses the call before any check runs, so an organization
  or personal `deny` always wins. An organization pack with
  `"personal_exceptions": "forbid"` at its top level turns every personal
  exception off; the block then says so. An `allow` rule in an
  organization pack, or `personal_exceptions` in a personal one, makes that
  pack invalid.
- `secret`: when an exception takes the file, the scan reads the scanner's
  report of the text it is given, in the private run directory, and lets the
  call through only when an exception names every finding by rule and value.
  One more finding keeps the usual block. `gitleaks:allow` comments and a
  repository's `.gitleaksignore` change nothing: hook input is scanned
  without them.
- `read`: the path must be the tool's own path field, as written, with no
  `..` part and only plain path characters; the path is placed in the
  event's working directory and its links are followed before the scope is
  compared.
- Each use adds an audit record with `"effect":"allow"`, the check, the
  pack, the rule, the finding's rule id and the expiry date, never a value
  or a path. The record is written first: when it cannot be written
  (`AGENT_GUARD_LOG_MODE=off`, an unusable state directory or audit file,
  or the 2 MiB limit), the exception is not applied. An expired or
  forbidden exception that took the file is recorded with `"decision"`
  `expired` or `forbidden`.

```json
{"schema":1,"time":1796000000,"run_id":"1796000000-Ab3dE6","host":"claude","event":"PreToolUse","tool":"Write","layer":"personal","pack":"werft-fixtures","pack_version":1,"rule":"test-uuid","effect":"allow","check":"secret","finding_rule":"generic-api-key","expires":"2027-06-30","decision":"allow"}
```

Exceptions do not reach the Bash command text, deny-bash-patterns, the
lines `apply_patch` adds, output masking, or the repository scans
(`scan-staged`, `scan-working-tree`, `scan-path`, the commit check and
CI). The `PostToolUse` working-tree backstop is one of those repository
scans: it reads the added lines of every changed file as one text and cannot
tell which file a finding came from, so it cannot hold a finding to a path.
A value an exception lets into a file of a Git work tree is therefore still
reported after the call, as `changed files contain secret-like values after
tool execution`, until the repository itself allows it, for example with a
`.gitleaksignore` entry or an allowlist in its gitleaks configuration. That
decision belongs to the repository, whose other contributors and CI scan the
same files; the commit check would stop the commit without it anyway. A
file the backstop does not cover, such as a gitignored path, gets the
exception on `PostToolUse` as well.

`agent-guard doctor` lists the exceptions it would read by pack and rule
name, those without an expiry date, those that have expired, and whether an
organization pack forbids them.

## Personal settings

Claude Code passes the `env` of user, project and local settings to every
hook alike, so a hook cannot tell a variable you set from one a repository's
`.claude/settings.json` set. For the commands an agent's tool calls reach (the
`hook-*` commands, `exec` and `check`), a setting in the environment may
therefore only make protection stricter. A looser value comes only from the
personal settings file, `~/.config/agent-guard/settings`. The `scan-*`
commands, the Git hook and the GitHub Action read the environment as before.

The file holds one `AGENT_GUARD_NAME=value` line per setting. Blank lines and
lines that start with `#` are skipped. There is no quoting, `export` or space
around `=`, and each name appears once. A path value is absolute.

```sh
# ~/.config/agent-guard/settings
AGENT_GUARD_INFRA_FAILURE_MODE=open
AGENT_GUARD_DENY_READ_MODE=mask
```

| Settings | Environment value |
| --- | --- |
| `AGENT_GUARD_DENY_READ_PATHS`, `AGENT_GUARD_DENY_BASH_PATTERNS`, `AGENT_GUARD_GITLEAKS_CONFIG`, `AGENT_GUARD_GITLEAKS_BIN`, `AGENT_GUARD_GITLEAKS_BIN_DIR`, `AGENT_GUARD_GITLEAKS_HELPER_TRACE`, `AGENT_GUARD_RUST_CORE_BIN`, `AGENT_GUARD_PII_PROVIDER`, `AGENT_GUARD_PII_REDACT_URL`, `AGENT_GUARD_PII_SKIP`, `AGENT_GUARD_BIN` | Ignored unless it equals the file's value; only the file sets these |
| `AGENT_GUARD_INFRA_FAILURE_MODE`, `AGENT_GUARD_PROMPT_GUARD_MODE`, `AGENT_GUARD_OUTPUT_REDACT`, `AGENT_GUARD_DENY_READ_MODE`, `AGENT_GUARD_KNOWN_VALUE_REDACT`, `AGENT_GUARD_TRACKED_FILE_EXCEPTION`, `AGENT_GUARD_PII_HOOK_MODE`, `AGENT_GUARD_GITLEAKS_HELPER`, `AGENT_GUARD_COMMAND_WRAPPING`, `AGENT_GUARD_WRITE_SECRET_MODE` | Used when it is at least as strict as the file's value, or the default without one; otherwise ignored |

The deprecated `AGENT_GUARD_BIN_DIR` is not read as a gitleaks directory by
these commands. An ignored environment value is not an error: the call runs
with the file's value or the default, and `SessionStart` names the ignored
settings, never their values. The hook launcher reads only
`AGENT_GUARD_INFRA_FAILURE_MODE=open` from the file when no binary can be
found, and a Claude `PreToolUse` call is not offered to the native core while
the file exists. The hook command's own fallback, which answers when no
launcher is found, reads no file and takes only `closed` from the environment.

The file and each policy file it names must be outside any Git work tree,
owned by you, not writable by group or others and without an ACL, under
directories owned by you or root (sticky when others can write to them), with
symbolic links resolved before the check. A file that fails a check, cannot be
read or holds a line it does not accept makes every one of those commands
refuse the call with exit status 2 (`reason=personal-settings`) until you fix
or remove it, and `agent-guard doctor` names the problem and exits 1. The
message names the line, never its value.

An agent's tool call cannot change `~/.config/agent-guard`: a `Write`,
`Edit`, `MultiEdit`, `NotebookEdit` or `apply_patch` aimed there is blocked
(`reason=personal-config-write`), as is a Bash command whose text names that
directory and writes to it. The Bash check reads the command text, so a
command that builds the path at run time is not caught; to make the directory
unwritable for agents, deny it in the host's sandbox.

## Environment reference

The settings are grouped by purpose. Most users need only the hook modes. What
happens to a mistyped value differs per setting; see
[Unrecognized values](#unrecognized-values). For hooks, `exec` and `check`,
a value that loosens protection is read only from the
[personal settings file](#personal-settings).

### Policy settings

Hook modes:

| Variable | Default / use |
| --- | --- |
| `AGENT_GUARD_INFRA_FAILURE_MODE` | Claude Code and Codex hook behavior (the native Git hook and the GitHub Action fail on an unavailable scan whatever the value) when a dependency, policy or scanner fails: unset (default), `open` or `closed`. Unset is `closed` for a secret scan that did not run and `open` for every other infrastructure failure. Not every event can or does block, and the plugin hook launcher has its own startup rules: see [Infrastructure policy](#infrastructure-policy) and [Integrations](integrations.md). The shell integration (wrapped commands and `agx`) reads it only when it cannot locate the CLI or `agent-guard check` fails: `closed` then refuses the command, and otherwise it runs unmasked. |
| `AGENT_GUARD_PROMPT_GUARD_MODE` | `block` (default), `warn`, `off`, or the currently blocking `mask` fallback. |
| `AGENT_GUARD_OUTPUT_REDACT` | Output secret masking; set `off` only with deliberate acceptance of the reduced protection. |
| `AGENT_GUARD_DENY_READ_MODE` | `block` (default) or `mask`; `mask` adds a masked view to the reason of a blocked `Read` or `cat` of a protected file. |
| `AGENT_GUARD_PII_HOOK_MODE` | `off` (default), `block`, or `mask`. |
| `AGENT_GUARD_WRITE_SECRET_MODE` | `block` (default), `suggest` (block, with the fields rewritten to `AGENT_GUARD_REDACTED` in the reason) or `rewrite` (only from the personal settings file: a Claude Code file write with a secret-like value is sent back with the value replaced instead of blocked). See [Secrets in file writes](#secrets-in-file-writes) for when they still only block and why another hook can undo a rewrite. |
| `AGENT_GUARD_LOG_MODE` | The metadata log is on by default; set `off` to opt out. `off` also turns off the local caches in the private state directory (the gitleaks readiness cache, the clean-scan cache below, and the shared protected-path regex cache, which is then rebuilt in every invocation) unless `AGENT_GUARD_SCAN_CACHE=on` is set explicitly. Without them every hook runs the gitleaks readiness check and scans a repeated Bash command again, usually one or two more gitleaks runs per hook. With `AGENT_GUARD_LOG_MODE=off` and `AGENT_GUARD_SCAN_CACHE=on`, the caches are written and no event record is. `off` without `AGENT_GUARD_SCAN_CACHE=on` also stops the hourly removal of stale run directories (`agent-guard-run.*` in the temporary directory, left when a host kills a hook with SIGKILL), because its marker lives in the private state directory; `agent-guard doctor` counts such directories without removing them. See [PRIVACY.md](../PRIVACY.md) for what each cache file holds. |

Replacement policy files ([Policy files](#policy-files-and-shell-integration)):

| Variable | Default / use |
| --- | --- |
| `AGENT_GUARD_DENY_READ_PATHS` | Override the deny-read policy file. Each rule is a shell pattern. Against the path a file tool is given, `?` and a bracket expression stand for one whole character, and a range such as `[a-z]` follows code point order, in every shell and locale. A named class such as `[[:digit:]]` is exact for ASCII characters and matches every other character. A bracket expression that holds an equivalence class such as `[=a=]`, a named collating symbol such as `[.hyphen.]`, or a class name that is not one of the POSIX classes, `ascii` or `word`, matches every character. |
| `AGENT_GUARD_DENY_BASH_PATTERNS` | Override the risky-shell-command policy file. |
| `AGENT_GUARD_GITLEAKS_CONFIG` | Override the gitleaks configuration file. Write an `[extend] path` in it as an absolute path in a plain `[extend]` table: hook input is scanned from a private directory (see [`.gitleaksignore`](#gitleaksignore)), where a relative one would name another file, so such a configuration is not used for hook input. |

Other settings:

| Variable | Default / use |
| --- | --- |
| `AGENT_GUARD_MASK_DENY_VALUES` | A file of extra deny-value rules for `mask` mode, used together with `$HOME/.config/agent-guard/mask-deny-values.txt`. |
| `AGENT_GUARD_SESSION_ROLE` | Set to `review` in the environment of a review session to hold it to the container boundary ([Containers other sessions own](#containers-other-sessions-own)). Unset or empty: no effect. Any other value is an error: container runtime commands are refused and `doctor` fails until it is fixed. |
| `AGENT_GUARD_COMMAND_WRAPPING` | `on` (default). The automatic wrappers of the shell integration act only inside Claude Code; `agx` works anywhere. `off`, `OFF`, `0`, `false`, `FALSE`, `no` or `NO` disables that wrapping for the current process. For `agent-guard update` and the bootstrap installer, a non-empty value overrides the choice recorded in the shell rc: one of those spellings installs with wrapping off, anything else with wrapping on. |
| `AGENT_GUARD_SCAN_INPUT_MAX_BYTES` | Positive integer `>= 10485760`; default `10485760` (10 MiB, split into thirds per producer, so `scan-staged` and each `scan-working-tree` component get 3495253 bytes by default). It can only raise the budget: smaller, non-numeric, or overlong (19+ digit) values keep the default. A larger budget scans more input; it never excludes anything from scanning. |
| `AGENT_GUARD_RELEASE_CHECK` | `on` (default) or `off`; `doctor`, `plugin status`, and the `plugin update` no-op skip the latest-release lookup when off. |
| `AGENT_GUARD_HOOK_TIMING` | Unset (default): off. `on` makes the hook launcher append one line per hook call to a file for the UTC day, `hook-timing-YYYY-MM-DD.log`, in the private state directory, keeping 14 days within 64 MiB ([PRIVACY.md](../PRIVACY.md) has the file layout and what is removed when): a format number (`2`), the end time, the host, the hook, which path ran (`shell`, `native`, or `none` when no binary ran), the exit status the host sees, the wall milliseconds from the launcher's policy decision until the background writer reads the clock (the host's own process start and the launcher's argument checks are not included; the writer's start adds about a fork, more on a saturated CPU), and the tool name. The launcher reads the hook input only for the native core (`AGENT_GUARD_NATIVE_HOOKS` unset, `on` or `ab`, on macOS arm64 with a core), so only those calls name their tool, and only a name of letters, digits, `_`, `.` and `-` up to 64 bytes; every other record has `-` there. A record written before the tool name was added is format `1` and ends at the milliseconds. With `AGENT_GUARD_NATIVE_HOOKS=ab` every record is format `3`, which adds the arm (`n`, `s` or `-`) and the core's answer (see that setting). It never records command text, tool input, prompts, file paths or session identifiers, and it does not depend on `AGENT_GUARD_LOG_MODE`. Only a hook that blocks when its check cannot run is timed (`PreToolUse`, `UserPromptSubmit`, `PostToolUse` and `PostToolUseFailure` under the default or `closed` policy): the launcher stays to see it end. Every other call (`Stop`, `SessionStart`, every hook under `AGENT_GUARD_INFRA_FAILURE_MODE=open`, and a call with an unsupported host or hook name) reads no clock and writes nothing, so timing never changes how such a hook ends. |
| `AGENT_GUARD_NATIVE_HOOKS` | Unset or empty (default) and `on`: a fast path for a Claude `PreToolUse` or `PostToolUse` call, and a Claude or Codex `UserPromptSubmit` call, that blocks when its check cannot run: on macOS arm64 (`uname -sm` answers `Darwin arm64`) the hook launcher first offers the call to the native core `libexec/agent-guard-hook` packaged in the plugin, when its `.sha256` file matches (checked with `sha256sum`, or `shasum -a 256` without it, on every call). `off` turns it off. The launcher offers a `PreToolUse` call only when its input could name `Read`, `Write`, `Edit` or `Bash`, the tools the core answers: it holds one of `"Read"`, `"Write"` or `"Edit"` as written, a `\u00` escape, or `"tool_name":"Bash"` as the host's compact JSON writes it, or `grep -F` cannot tell. Any other tool goes to the CLI with the saved input without starting the core, and under `ab` picks no arm. The core answers a `Bash` call only when it can show from the command text alone that the CLI would pass it with no output (anything with `$`, a backtick, a glob character, a here-document, a code word such as `sh -c` or `eval`, a protected-path name, a match of the deny-pattern list, or a `git` or `gh` use other than a read-only one is left to the CLI), the working directory is one `cd` enters, and the CLI would write nothing for it: both of its protected-path regex files for this release, list and locale already exist, and so does a fresh clean entry for the same command text in the `AGENT_GUARD_SCAN_CACHE` cache ([compatibility and hardening switches](#compatibility-and-hardening-switches)), so the first run of a command is always the CLI's. The core answers only with the exact `bin/agent-guard`, `bin/lib` files and deny list it was built from, and only a `Read` it can show the CLI would allow with no output, or a `Write` or `Edit` whose proposed text gitleaks (through the warm helper client when one is selected) scans clean with no output, or a prompt that gitleaks scans clean the same way and in which the CLI's own assignment check (its `awk` program, read from the embedded CLI) finds nothing and prints nothing, while no notice of a blocked injected message waits in the warning directory, or the output of a Claude tool other than `apply_patch` and a Figma `mcp__` tool whose strings gitleaks scans clean the same way, with the CLI's JSON report arguments and file size limit, and in whose string values the CLI's assignment check in its JSON mode finds nothing, after, for `Bash`, `Write`, `Edit`, `MultiEdit`, `NotebookEdit` and `mcp__` tools, the changed-file backstop run as the CLI runs it (the same `git` commands from the same directories, the lines the two diffs add and the untracked files each scanned clean from where the CLI scans them, and a file tool's target either absent or a file Git tracks or lists as untracked), writing the same audit event; beside a [policy pack](#policy-packs) it answers a `PreToolUse` call only when the CLI's own pack program applies no rule and refuses no pack (a pack does not apply to a prompt or to such a tool's output); for anything else it exits without output and the CLI runs as usual, as it does when the core is missing, does not match, crashes or has not ended within 3 seconds. The input is saved for that hand-over in a private run directory ([PRIVACY.md](../PRIVACY.md)). A `Write` to a lock file the CLI filters (`go.sum`, `package-lock.json`, `yarn.lock`, `Cargo.lock`, `uv.lock`), any other tool, a prompt that is empty, is not a string, or holds a control character other than tab, newline and carriage return, a tool output with a key or string that holds such a control character or names `base64`, `mimeType` or the CLI's live-probe sentinel, a string that holds `bearer` in any case or `eyJ`, or a compact JSON text that could pass 262,144 bytes, a `PostToolUse` call whose `tool_input` is not an object, a backstop whose working directory is not an absolute path without `.`, `..` or empty parts, whose `git` call fails or answers otherwise than expected, whose added lines or untracked files include a lock file the CLI filters, whose diff holds a NUL byte, whose untracked file name passes 200 bytes, or whose file tool target exists outside what the backstop covered (the CLI scans that file directly) or exists while the `realpath` on `PATH` is not `/bin/realpath`, and a scan or assignment check that finds something, prints anything, fails or runs past 1 second (it is then killed with its process group) are all left to the CLI, as is a call with an installed helper while the `uname` on `PATH` is not `/usr/bin/uname`, with any `UNAME_` variable set (it changes what `uname` answers the CLI), or with a relative `PWD`. A call made while the CLI has upkeep to do in its state directory is left to it too: creating the directory, the hourly check for leftover run directories, a gitleaks probe older than 10 minutes, or audit retention, which removes a batch at a time so that a full log leaves about one call in a hundred to the CLI. Any other `AGENT_GUARD_` setting can change what the CLI does or prints, so a call with one is left to the CLI too, except those this hook does not read or the core follows: this setting, `AGENT_GUARD_HOOK_TIMING`, `AGENT_GUARD_RELEASE_CHECK`, `AGENT_GUARD_GITLEAKS_HELPER` other than an absolute path (no helper client), `AGENT_GUARD_LOG_MODE=on`, `AGENT_GUARD_INFRA_FAILURE_MODE=closed`, and the `AGENT_GUARD_SHELL_INIT_VERSION` marker that the shell integration exports into every hook of a session started from such a shell. The hand-over changes no Agent Guard state; the helper's own state can change, because a scan the core ran before leaving a call to the CLI went through the helper client: the `gitleaks-helper` directory in the state directory, the `<key>.sock`, `<key>.lock`, `<key>.spawn` and `<key>.unsupported` entries in it (`<key>`: 20 lowercase hexadecimal characters), the helper daemon the client starts, and the time of its last request. With `AGENT_GUARD_HOOK_TIMING=on` a call the core answered is recorded with the path `native`. Only macOS arm64 has a core. Releases after 3.19.2 ship it in the plugin's `libexec` through the marketplace: the release tag is a commit beside `main` that adds it, and both catalogs fetch the plugin from that tag ([installation](installation.md)). A release candidate (a `vX.Y.Z-rc.N` tag and prerelease that `release-candidate.yml` cuts for measurement, never the latest release) carries it in the plugin's `libexec`; elsewhere build it with `scripts/build-hook-core.sh aarch64-apple-darwin <plugin root>/libexec`, which writes `agent-guard-hook` and its `.sha256` there, and refuses to build while `bin/agent-guard` or `bin/lib` differs from the release the core was reviewed against (`native/hook-core/reviewed-cli.sha256`). Without a core, and with `off` or any value other than `on` or `ab`, the launcher runs no extra command; on another platform it runs only `uname`, and the CLI answers before the input is saved. `ab` is a measurement mode that behaves as `on` unless `AGENT_GUARD_HOOK_TIMING=on`; with timing, each call offered to the core picks an arm from the parity of its start millisecond once its input is saved: even runs the core (arm `n`), odd skips it as a deferral would and the CLI answers (arm `s`). The record is format `3`: the timing fields, the arm (`-` when none was picked), and for arm `n` the core's answer read from a private `mktemp` file passed to the core alone as `AGENT_GUARD_NATIVE_TRACE` (unless already set) and deleted once the core ends: the first line that is not `helper`, after `helper ` when such lines came first, from the first 64 bytes, keeping only `a-z`, `0-9`, space and `-` (`-` when there is none). |

PII settings, used with [PII handling](#pii-handling):

| Variable | Default / use |
| --- | --- |
| `AGENT_GUARD_PII_PROVIDER` | `regex` (default), `http`, or `pleno`. |
| `AGENT_GUARD_PII_REDACT_URL` | Required user-controlled endpoint for the remote PII providers. |
| `AGENT_GUARD_PII_SKIP` | Local-regex opt-out for `EMAIL`, `PHONE`, and `IP_ADDRESS` only. |
| `AGENT_GUARD_PII_LANGUAGE` / `AGENT_GUARD_PII_TIMEOUT_SECONDS` | Provider language and positive timeout control (default `30` seconds). A hook request to the provider caps this transfer timeout at 5 seconds, whatever the value; `pii-filter` run directly uses the value. |

### Compatibility and hardening switches

Leave these unset unless you want stricter or earlier behavior, or need to turn
off one cache, check or masking rule.

| Variable | Default / use |
| --- | --- |
| `AGENT_GUARD_KEY_NAME_REDACT` | `off` (default) or `on`. `on` also masks, and blocks in a prompt, an identifier that repeats a credential-like field name (`credential: CredentialSchema,`); see [Output and prompt handling](#output-and-prompt-handling). Any value other than unset, empty or `off` counts as `on`. |
| `AGENT_GUARD_TRACKED_FILE_EXCEPTION` | `on` (default) or `off`. `on` lets a file committed to the current repository be read even when its name is on the deny-read list ([Committed files](#committed-files)). Any other value, an empty one included, counts as `off`. |
| `AGENT_GUARD_KNOWN_VALUE_REDACT` | `on` (default) or `off`. Only with `AGENT_GUARD_DENY_READ_MODE=mask`: output masking also masks the values of the project's root dotenv files ([Known dotenv values in output](#known-dotenv-values-in-output)). `off` skips it. |
| `AGENT_GUARD_SCAN_CACHE` | `on` (default) or `off`; with `AGENT_GUARD_LOG_MODE=off` the default is off and only an explicit `on` enables it. When on, the PreToolUse Bash command-text scan (the one that repeats, such as `ls -la` or `git status`) skips gitleaks only for a command that was already scanned clean within the last 10 minutes under the same gitleaks executable (a native binary, not a script shim), configuration file contents, `GITLEAKS_CONFIG`/`GITLEAKS_CONFIG_TOML`, scan flags, and agent-guard version. Prompts, file edits, patches, MCP and network input, and `scan-staged`/`scan-working-tree` are always scanned directly. Entries are SHA-256 hashes in the private state directory, at most 256 of them; the scanned text is never stored. Findings, scanner errors, and scans that could not run are never cached. The command-text scan runs from a private directory, so a repository [`.gitleaksignore`](#gitleaksignore) neither applies to it nor turns the cache off. A configuration that names `extend` anywhere except a plain `[extend]` table holding only `useDefault` and a one-line `disabledRules` with no multiline string before or inside it, a configuration with a double-quoted key or table name, `AGENT_GUARD_LOG_MODE=off` without an explicit `AGENT_GUARD_SCAN_CACHE=on`, no root-owned, non-writable `/usr/bin/sha256sum`, `/bin/sha256sum`, or `/usr/bin/shasum` (the hash tool is never taken from `PATH`) or one that fails a known-answer check, and any value other than `on` disable it. With logging on, `off` disables only this cache. With `AGENT_GUARD_LOG_MODE=off`, only an explicit `on` prepares the private state directory, under the same ownership, mode, and symlink checks, and enables this cache together with the readiness and protected-path regex caches; no event record is written. An `AGENT_GUARD_LOG_MODE` value other than `on` or `off` leaves all three caches off whatever this variable says. |
| `AGENT_GUARD_CODEX_TRUST_CHECK` | `on` (default) or `off`; when off, `doctor` and the Codex `plugin status`/`install`/`update` output skip the `codex app-server` hook-trust query and report it as unverified. |

### Scanner and native parts

These select or tune executables. An executable named here is trusted and run,
so point it only at one you built or verified.

| Variable | Default / use |
| --- | --- |
| `AGENT_GUARD_GITLEAKS_BIN` | Select a gitleaks executable. |
| `AGENT_GUARD_GITLEAKS_BIN_DIR` | Select the private gitleaks directory (default `$HOME/.agent-guard/bin`), where the CLI looks for gitleaks and `setup --install` puts it. `AGENT_GUARD_BIN_DIR` (the installer's [link directory](#installer-options)) is deprecated here: the CLI still uses it as the gitleaks directory, with a notice, only while this variable is unset and a gitleaks or warm helper is already in it. A later release stops reading it. |
| `AGENT_GUARD_GITLEAKS_HELPER` | Unset (default): use the [warm gitleaks helper](https://github.com/94soon/agent-guard/blob/main/docs/gitleaks-helper.md) when `agent-guard setup --install` or `agent-guard setup --install-gitleaks-helper` installed it. `off` (any value that is not an absolute path) never uses it, and `setup --install` run with the variable set does not install it. An absolute path selects your own built `agent-guard-scan`. Ignored when `AGENT_GUARD_GITLEAKS_BIN` is set or `AGENT_GUARD_LOG_MODE=off`. A helper failure runs the real gitleaks. |
| `AGENT_GUARD_GITLEAKS_HELPER_IDLE_SECONDS` / `AGENT_GUARD_GITLEAKS_HELPER_MAX_RSS_MIB` | Read when a warm helper starts: idle exit time (default `600`) and peak resident-memory cap (default `160` MiB, at least `96`). |
| `AGENT_GUARD_GITLEAKS_HELPER_TRACE` | Diagnosis: an absolute path to which the helper client appends fixed words, one per line; a scan that starts a helper writes two ([Warm gitleaks helper](https://github.com/94soon/agent-guard/blob/main/docs/gitleaks-helper.md)). |
| `AGENT_GUARD_EXPERIMENTAL_REDACTOR` | `rust` (default) uses a native redaction helper when one is available and falls back to shell/jq; `shell` turns native execution off ([Installation](installation.md)). |
| `AGENT_GUARD_RUST_CORE_BIN` | Absolute path of your own redaction helper, used only while the native redactor is on. It receives tool output and the secret values to mask. |

### Installer options

The bootstrap installer reads these. `AGENT_GUARD_COMMAND_WRAPPING` above also
applies to it.

| Variable | Default / use |
| --- | --- |
| `AGENT_GUARD_VERSION` | Release to install (default: the latest). |
| `AGENT_GUARD_HOME` | Install directory (default `$HOME/.agent-guard`). The CLI does not read it; `agent-guard update` passes its own install directory. |
| `AGENT_GUARD_BIN_DIR` | Directory of the `agent-guard` symlink (default `$HOME/.local/bin`). When unset, `agent-guard update` keeps the directory it was run from. The CLI's reading of it as a [gitleaks directory](#scanner-and-native-parts) is deprecated. |

### Internal names

Agent Guard's own parts pass these to each other. They are not policy settings;
set one only where a documented integration says so.

| Variable | Use |
| --- | --- |
| `AGENT_GUARD_HOOK_HOST` | Internal: the hook adapter names the host, `claude` (default) or `codex`. A manual hook registration sets it itself, as `examples/codex/hooks.json` does. |
| `AGENT_GUARD_SHELL_INIT_VERSION` | Internal: exported by the shell integration and read by `SessionStart`. |
| `AGENT_GUARD_BIN` | Internal: the `agent-guard` executable the shell integration tries first. |

### Unrecognized values

Values are case-sensitive. The settings do not share one rule for a value they
do not recognize, and an empty value is not always the same as unset.

| Setting | Recognized values | Any other value |
| --- | --- | --- |
| `AGENT_GUARD_INFRA_FAILURE_MODE` | `open`, `closed` | Read as unset, as an empty value is ([Infrastructure policy](#infrastructure-policy)) |
| `AGENT_GUARD_PROMPT_GUARD_MODE` | `block`, `warn`, `off`, `mask`; empty is `block` | Error: the prompt is blocked with exit status 2 |
| `AGENT_GUARD_PII_HOOK_MODE` | `off`, `block`, `mask`; empty is `off` | Error: the affected hook exits with status 2 |
| `AGENT_GUARD_PII_PROVIDER` | `regex`, `http`, `pleno`; empty is `regex` | Error where the provider is called ([PII handling](#pii-handling)) |
| `AGENT_GUARD_PII_SKIP` | Empty, or a comma- or space-separated list of `EMAIL`, `PHONE` and `IP_ADDRESS`, with the `regex` provider | Error, also for such a list with `http` or `pleno` |
| `AGENT_GUARD_PII_LANGUAGE` (`pleno`) | `en`, `ja`; empty is `en` | Error |
| `AGENT_GUARD_PII_TIMEOUT_SECONDS` (`http`, `pleno`) | A positive integer; empty is `30` | Error |
| `AGENT_GUARD_OUTPUT_REDACT` | `off` turns masking off | Masking stays on, also for `OFF`, `0` and `false` |
| `AGENT_GUARD_DENY_READ_MODE` | `block`, `mask`; empty is `block` | The read is blocked without a masked view |
| `AGENT_GUARD_WRITE_SECRET_MODE` | `block`, `suggest`, `rewrite`; empty is `block` | `block`; the personal settings file refuses it ([Personal settings](#personal-settings)) |
| `AGENT_GUARD_LOG_MODE` | `on`, `off`; empty is `on` | No event record and no local caches; stderr reports an invalid log mode |
| `AGENT_GUARD_SESSION_ROLE` | `review`; empty is unset (no effect) | Error, also for `Review` or `reviewer`: every container runtime command is refused and `doctor` fails ([Containers other sessions own](#containers-other-sessions-own)) |
| `AGENT_GUARD_COMMAND_WRAPPING` | `off`, `OFF`, `0`, `false`, `FALSE`, `no`, `NO` turn wrapping off | Installed wrappers stay active; no value restores wrappers that `setup-shell --no-command-wrapping` left out. The installer installs them for any other non-empty value and keeps the recorded choice for an empty one |
| `AGENT_GUARD_KEY_NAME_REDACT` | `off` or empty keeps the default | Counts as `on` (stricter), also `0` and `false` |
| `AGENT_GUARD_TRACKED_FILE_EXCEPTION` | `on`, or unset | Counts as `off` (stricter), also an empty value |
| `AGENT_GUARD_KNOWN_VALUE_REDACT` | `off` turns it off | Stays on |
| `AGENT_GUARD_SCAN_CACHE` | `on`; empty is the default | The cache is off |
| `AGENT_GUARD_RELEASE_CHECK` | `off` skips the lookup | The lookup runs |
| `AGENT_GUARD_HOOK_TIMING` | `on` | Off, also for `1`, `ON` and `yes` |
| `AGENT_GUARD_NATIVE_HOOKS` | `on` (also unset or empty), `ab` (A/B measurement), `off` | Off, also for `1`, `ON`, `AB` and `yes` |
| `AGENT_GUARD_CODEX_TRUST_CHECK` | `off` skips the query | The query runs |
| `AGENT_GUARD_GITLEAKS_HELPER` | An absolute path; empty is unset | The helper is off |
| `AGENT_GUARD_EXPERIMENTAL_REDACTOR` | `rust` or unset (native), `shell` | Shell redaction, also for an empty value |
| `AGENT_GUARD_GITLEAKS_HELPER_IDLE_SECONDS` | `1` to `86400` | The default, `600` |
| `AGENT_GUARD_GITLEAKS_HELPER_MAX_RSS_MIB` | `96` to `4096` | The default, `160` |
| GitHub Action input `require-checksum` | `true` (empty is `true`), `false` | Error: the step fails before it downloads anything, also for `True` or `yes` and when gitleaks is already installed. A `gitleaks-checksum` that is given is verified. Both inputs cover only the archive the Action downloads when no gitleaks is on `PATH`; they do not verify the executable that scans, which can be one already installed or selected by `AGENT_GUARD_GITLEAKS_BIN` |

## Policy files and shell integration

The bundled deny-read-paths, deny-Bash-patterns, and gitleaks files define the
default policy. Do not loosen them only to silence a false positive; first
confirm whether the operation is actually benign and use a structurally clear
alternative where possible.

Hooks need each of the three policy files, bundled or replaced, to exist and to
hold at least one line that is neither blank nor a comment. Otherwise `check`
fails, the hooks report degraded protection and the
[infrastructure policy](#infrastructure-policy) applies. The content is not
compared with the bundled file: a replacement with fewer rules is used as it
is, with no notice. The plugin hook launcher also needs the three bundled files in
the plugin directory to be readable, even when they are replaced; `check` with
replacement files does not test that.

The user files `mask-deny-values.txt`, `mask-allow-keys.txt` and
`protected-containers.txt`, and the personal [policy packs](#policy-packs) in
`policies/`, are read from `$HOME/.config/agent-guard/`.
`XDG_CONFIG_HOME` does not move that directory. Organization policy packs are
read only from `/Library/Application Support/agent-guard/policies/` and
`/etc/agent-guard/policies/`.

### `.gitleaksignore`

A `.gitleaksignore` belongs to the repository that holds it. It applies to
scans of that repository's own files and not to hook input.

| Scan | `.gitleaksignore` |
| --- | --- |
| `scan-staged`, `scan-working-tree`, `scan-path` (the GitHub Action), and the commit and changed-file checks a hook runs on the repository | Applied as gitleaks reads it: the file in the directory the scan runs in and, for `scan-path`, the one in the scanned directory |
| Hook input: shell command text, tool output, the content a tool is about to write, a file a tool wrote outside those checks, MCP and network input, prompts | Not applied |

Hook input is scanned from a private directory that holds no ignore file.
gitleaks' inline `gitleaks:allow` comment follows the same split: scans of
the repository's own files honor it, and hook input is scanned with
`--ignore-gitleaks-allow`, because the agent wrote that text itself.
To allow a value in hook input, add a gitleaks allowlist to the configuration
that `AGENT_GUARD_GITLEAKS_CONFIG` names. `agent-guard doctor` prints one line
when the current directory has a `.gitleaksignore`.

gitleaks resolves a relative `[extend] path` against its working directory,
so from the private directory it would name another file. A custom
configuration is therefore checked before hook input is scanned: it, and the
file it extends (gitleaks opens no extend path past that one), may extend
another file only by a one-line absolute `path` in a plain `[extend]` table (`useDefault` and `disabledRules` are not
affected). With a relative path, or an extend key in another TOML spelling (a
dotted key, an inline table, a quoted name) that cannot be checked, hook input
is not scanned: the hook names the reason and the
[infrastructure policy](#infrastructure-policy) applies (blocked by default).
Repository scans read the configuration as before. A relative
`AGENT_GUARD_GITLEAKS_CONFIG` itself still resolves from the hook's working
directory. Without a private run directory (`mktemp -d` failed) hook input is
not scanned and the [infrastructure policy](#infrastructure-policy) applies.

gitleaks itself starts in that private directory. A version-manager shim that
picks the gitleaks version from the project directory (a `.tool-versions`
file, for example) finds no version there, so hook input is not scanned. The
call is refused when the shim fails with status 1, which is also how gitleaks
reports a finding; with another status the
[infrastructure policy](#infrastructure-policy) applies. Either way the
message names the fix: set the version globally, or name the executable in
`AGENT_GUARD_GITLEAKS_BIN`.

### Committed files

A deny-read entry without a `/` (`*.env`, `secrets.yaml`, `*.key`) protects a
file by its name alone. A file that is committed to the repository an agent is
working in is already part of what that agent may read, so by default such an
entry does not block it. The exception applies only when all of these hold:

- the path is a regular file, not a symlink, written without a symlinked
  directory, `.` or `..` part, and inside the work tree of the repository
  that holds the event working directory;
- `git ls-files` reports it as tracked, and the file on disk is byte for byte
  the blob committed at `HEAD` under that path. A file that is untracked
  (ignored or not), only staged, or changed since the last commit stays blocked, so a
  file committed with placeholder values and filled in locally is not opened;
- no deny-read entry that names a directory matches it (`.aws/credentials`,
  `.ssh/id_*` and similar stay blocked wherever they are, tracked or not);
- for a shell command, the word is a literal operand of `cat`, `head`,
  `tail`, `wc`, `cut`, `nl`, `tac`, `sort`, `stat`, `file`, `grep`, `egrep` or
  `fgrep`: commands that open each file they are given, for reading, and no
  other file because of it. Every word of that command must
  be literal, with no redirection and no `&`, the whole line must hold no
  `$` expansion, and anything its output is piped to must be a plain text
  filter (`head`, `grep`, `sort`, `wc` and the like, without long options); its options must be plain flags
  from a short built-in table (`grep -r`, `grep -f`, `grep --include`,
  `sort -o`, `sort --files0-from`, `tail -f` and any long option keep the
  block); and the command must be the first on the
  line, or come right after one leading `cd ./DIR` or `cd /ABS/DIR` with a
  single operand and no `..` (a bare `cd DIR` can land elsewhere through
  `CDPATH`, so it keeps the block, as does a loop, a condition or any other
  command before the read). Any other command
  keeps the block: `git` (its operands also select revisions, the index and
  wildcard pathspecs), `diff` and `comm` (a directory operand makes them open
  a same-named file there), `uniq` (its second operand is written), `sed`
  and `jq` (their script word is program text that can name another file), a
  pager,
  a test runner, `ssh`, `docker exec`, `find`, `sudo`, an inline script. The
  `Read`, `NotebookRead` and `Grep` tools get the same exception for their
  own path field (`file_path`, `notebook_path`, `path`) only; a Grep `glob`
  stays checked by name, and so does a tool path with a `..` part, a
  `file://` prefix, a leading `~`, a blank or any character outside
  `A-Za-z0-9_./@%+,=-`.
- the directory relative paths are placed in is the event's own absolute
  `cwd`. A `workdir` or `cwd` inside `tool_input` counts only when the event
  has no `cwd` (the Codex shell shape) or names the same directory; for a
  shell command it must also be the directory the check itself runs in.
  Otherwise, and when the event names no directory, the block stands. On
  Codex the shell's working directory is chosen per command, so "the current
  repository" is the one that directory is in.

Git is asked only when a block is already pending, so a command that passes
costs what it did before. If git is missing or cannot answer, the block
stands.

What an agent can read this way is content the repository already holds at
`HEAD`. This adds no new way to reach a file an agent commits itself: a
command such as `git show HEAD` already prints whatever was just committed,
and the commit gate, not this exception, is what scans staged content. The
check describes the file at the moment the hook runs: a process started
earlier that replaces the file or a directory above it before the command
reads it is not seen. A tracked file inside a directory whose name matches a
name-only entry (`.env.d/notes.txt`) is opened too. A file whose working copy differs from the commit is blocked by its
name until the change is committed; the file is compared without git filters,
so a checkout that rewrites line endings or uses a clean/smudge filter keeps
the block. Set `AGENT_GUARD_TRACKED_FILE_EXCEPTION=off` to restore the
name-only block for committed files too; an empty value or anything other
than `on` does the same. With `AGENT_GUARD_DENY_READ_MODE=mask`, a file under
this exception is read as it is, not as a masked view.

`setup-shell` installs an explicit one-line shell-rc block that sources
`~/.agent-guard/shell-init.sh` (`shell-init-no-wrapping.sh` for the opt-out),
where the validating resolver lives. It offers command wrapping
and a non-blocking nudge for common credential-dump commands. The wrapping is
text-only and intentionally does not turn a shell integration into a complete
security boundary.
