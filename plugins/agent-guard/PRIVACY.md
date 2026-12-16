# Privacy and Data Handling

Last updated: 2026-11-23

Agent Guard is local by default. The project does not operate an Agent Guard
service, account system, telemetry collector, crash reporter, or analytics
endpoint. Default hook processing does not transmit inspected data. It does not
retain it after the hook or command finishes. It maintains a
default-on, metadata-only local support log; the log records no inspected
content.

## What the plugin processes

When enabled, Agent Guard registers hooks for `SessionStart`, `UserPromptSubmit`,
`PreToolUse`, `PostToolUse`, and `Stop`, plus `PostToolUseFailure` on Claude
Code.

| Surface | Data inspected | Purpose | Persistent storage |
|---|---|---|---|
| `UserPromptSubmit` | The full text of the prompt the user submits | Block (or, opt-in, warn about) secret-like values and opt-in PII classes before the prompt reaches the model or the transcript | None |
| `PreToolUse` | Matched tool names and inputs, including paths, proposed content, shell commands, URLs/search queries, and MCP arguments | Block deny-listed reads, credential-dumping commands, secret-like input, and opt-in PII classes before execution | None |
| `PostToolUse` | Matched tool outputs; after mutation tools, changed and untracked files in the current Git work tree | Mask secret-like output and opt-in PII; detect secrets written to the work tree | None |
| `PostToolUseFailure` (Claude Code) | The error text of a failed matched tool call | Detect secret-like values in failure output, which the host does not let a hook mask, and warn the model without repeating the value | None |
| `Stop` | Changed and untracked files in the current Git work tree | Final working-tree secret scan | None |
| `SessionStart` | Dependency availability and Agent Guard shell-integration version marker | Report degraded setup or version drift | None |
| CLI and shell wrappers | Only stdin, paths, or command output explicitly passed by the user | On-demand scan or masking | None |
| Local support log | Random local `run_id`, version, command/event category, host, start/finish time, exit status, and coarse outcome | Diagnose a local installation without retaining inspected data | Local metadata only; no content, paths, environment variables, host session IDs, or arbitrary tool names |

Temporary scan input, scan reports and provider responses are created under a
single per-invocation directory inside the operating system temporary directory and
removed by a cleanup trap when the operation exits — including on the
interrupting signals a host sends: SIGTERM when it ends a hook at its timeout,
SIGINT on Ctrl-C, and SIGHUP when the terminal closes. An un-trappable SIGKILL
(Codex ends a hook that reaches its timeout with one) leaves the directory
behind; a later Agent Guard run that has its local state directory removes
such a directory once it is more than 61 minutes old and the process that made
it has ended (a week old for a directory from an earlier version, whose name
does not record that process), checking at most once an hour. With
`AGENT_GUARD_LOG_MODE=off` and no `AGENT_GUARD_SCAN_CACHE=on` there is no
local state directory and nothing removes them. Nothing removes them either
from a relative temp path or from a temp directory where another user could
replace an entry (writable by others without the sticky bit, or through an
ACL); in each of these cases `agent-guard doctor` reports how many there are
and why, so they can be removed by hand. Agent Guard does not write inspected tool content to its own
log or database. The host application may independently retain tool inputs and
outputs under its own privacy policy.

## Local support log

Agent Guard writes metadata-only JSONL records under
`$XDG_STATE_HOME/agent-guard` or, when that variable is unset,
`~/.local/state/agent-guard`. It creates a start record and completes it with
one of `pass`, `blocked`, `masked`, `rewrite`, `warned`, `degraded`, `error`, or `interrupted`.
A `rewrite` record (a file write sent back with secret-like values replaced,
[Secrets in file writes](https://github.com/94soon/agent-guard/blob/main/docs/configuration.md#secrets-in-file-writes))
also has a `count`: how many values were replaced, never a value or the file
name.
The `run_id` is a random local invocation-correlation value, not a host session
identifier.
`pass` only means the invocation returned without a block; it is not evidence
that every scanner or host route was clean.
A record of a blocked call may carry a fixed `reason` code: `secret-rule`,
`secret-assignment`, `pii`, `pii-detector-failure`, `infra-failure-closed`,
`policy-pack`, `personal-settings`, or `personal-config-write`. The code names
the check
that stopped the call, never the value, path, or rule text.

The default retention target is 1,000 invocations and seven days. Cleanup runs
once at invocation start, examines at most 2,000 top-level entries, and only
removes generated event names. It removes in batches: nothing is removed
until a record is older than seven days or more than 1,000 invocations would
be kept, and then the records within an hour of seven days and all but the
newest 900 invocations go together, so most invocations remove nothing.
Concurrent runs or externally populated storage
can exceed that target; cleanup remains bounded. No cleanup runs
on the signal/exit path. Logging is best-effort and never changes a guard decision.
`agent-guard logs status` reports
local log state and `agent-guard logs export` writes the safe metadata JSONL to
standard output. Neither command exports inspected content, file paths,
environment values, host session identifiers, or arbitrary tool names.

Only when a policy pack is installed (see
[Policy packs](https://github.com/94soon/agent-guard/blob/main/docs/configuration.md#policy-packs)), the same directory also
holds `policy-audit.jsonl` (and, past 1 MiB, the previous `policy-audit.jsonl.1`):
one line per pack rule that applied to a tool call, with the time, the `run_id`,
the host, the event, the tool name (`other` when it holds characters outside
`A-Z`, `a-z`, `0-9`, `_`, `.`, `:` and `-`), whether a subagent made the call,
the layer, the pack id and version, the rule id, the effect, whether the rule
was enforced or only counted, and the decision; for a rule that masks output,
also how many spans it matched and whether the whole output was masked.
It never holds tool input, tool output or a value. `agent-guard logs export` does not include
it, and nothing is written to it with `AGENT_GUARD_LOG_MODE=off`.

The same directory holds three local caches. They make repeated hooks faster
and never stand in for a scan:

- `gitleaks-probe` records, after a successful readiness check, the resolved
  gitleaks path, that file's identity (device, inode, size, modification and
  change times), the minimum supported gitleaks version, the time of the check,
  and the gitleaks version, so invocations within ten minutes can skip
  rerunning `gitleaks version`. Every invocation still runs its own scan.
  For ten more minutes the record lets a hook whose `gitleaks version` timed
  out scan with the recorded version instead of reporting gitleaks as
  unavailable.
- `gitleaks-clean/` holds at most 256 entries for repeated Bash command scans
  that finished clean within the last ten minutes. An entry is named by a
  SHA-256 of the scanned command text together with the Agent Guard version,
  the scan flags, the gitleaks path, file identity and version, and the values
  of `GITLEAKS_CONFIG` and `GITLEAKS_CONFIG_TOML`. It holds a format number, the
  SHA-256 of the gitleaks configuration file, and the time of the scan. Each
  `config-<SHA-256>` marker holds only the Agent Guard version and a format
  number. The scanned text is never stored.
- `deny-path-regex-<mode>-<key>` files hold the regular expressions built from
  the protected-path deny list. The name holds the Agent Guard version, the
  file identity of the deny list and of the `agent-guard` script, and the
  values of `LC_ALL`, `LC_CTYPE`, and `LANG`. Once more than six pile up for a
  mode, every file of that mode except the current one is removed.

The caches are used only when the directory path is absolute, contains no
control characters, is reached without a symlink, and the directory is owned by
the current user with mode 0700; their files are created with mode 0600. Otherwise each invocation runs without them.

Set `AGENT_GUARD_LOG_MODE=off` to opt out of the log. By default that also
turns the caches off, so nothing is written to this directory. Every
invocation then runs the gitleaks readiness check, and a repeated Bash
command is scanned again: usually one or two more gitleaks runs per hook. To
keep the caches without the log, set `AGENT_GUARD_SCAN_CACHE=on` explicitly
as well; the caches above are then written, and no event record is.

With `AGENT_GUARD_HOOK_TIMING=on` (off by default), the hook launcher also
appends one tab-separated line to a day file in the same directory for
each call of a hook that blocks when its check cannot run, whatever
`AGENT_GUARD_LOG_MODE` says: a format number, the end time, the host
(`claude` or `codex`), the hook subcommand, which path ran,
the exit status, the wall time in milliseconds, and the tool name (such as
`Read`, or the name of an MCP tool) of a call offered to the native core
below, `-` for every other call. It holds no command text,
tool input, prompt, file path, or session identifier. Each UTC day has its
own file, `hook-timing-YYYY-MM-DD.log`, whose first line is `W`, the time the
file started, and the time since which no record has been removed. A day
takes at most 16 MiB and then ends with one `X` line and the time, dropping
the day's later records. When a day's file starts, day files older than the
13 days before it are removed, then the oldest of the rest while they hold
over 48 MiB, so 14 days stay within 64 MiB; a report can compare the `W`
line's second time with the period it covers to tell whether records were
removed. Files are written with mode 0600 only under the directory checks above
(an ACL on the directory or file counts as not private), and an existing file
is used only when it is a regular file with mode 0600, one link, and the
current user as owner. A background writer appends the record after the hook
has ended. Writers take turns through a `hook-timing.lock` directory: one that
cannot take it within about three seconds drops its record, and a lock older
than a minute is removed, as is a second lock used to remove it safely. The
`hook-timing.log` and `hook-timing.log.1` files that earlier versions wrote
are left as they are; delete them, and the day files, when the measurement
is done.

With `AGENT_GUARD_NATIVE_HOOKS=ab` as well (an A/B measurement of the native
core below; without timing it is the same as `on`), each record adds two
fields: the arm (`n` when the core ran, `s` when the call was picked to skip
it, `-` when no arm was picked) and the core's answer (such as `allow`,
`defer scan-finding`, or `helper allow` when the gitleaks helper ran), at
most 64 bytes holding only lowercase letters, digits, spaces and `-`, or `-`
when there is none. To read that answer the launcher creates one more file
in `TMPDIR` (`agent-guard-trace.<random>`, by `mktemp`, mode 0600), passes its
name to the core alone as `AGENT_GUARD_NATIVE_TRACE` unless that is already
set, and deletes it once the core ends. The core writes only its answer
there, never call content.

On macOS arm64 with the hook core in the plugin, and unless
`AGENT_GUARD_NATIVE_HOOKS` is `off` (or any value other than `on` or `ab`),
the hook launcher saves the hook input of a Claude `PreToolUse` call, which
can hold file paths and content, of a Claude `PostToolUse` call, which also
holds the tool's output, or of a Claude or Codex `UserPromptSubmit` call,
which holds the prompt, once in a new run directory under `TMPDIR`
(`agent-guard-run.<pid>.<random>`, created by `mktemp -d` with mode 0700,
holding one file created with mode 0600 that never replaces an existing
name). It opens the file twice and deletes the file and the directory before
the native core starts, so the input stays readable only through those open
descriptors: one for the core, one for the CLI if the core leaves the call to
it. Before deleting it the launcher runs `grep -F` over the file to tell
whether a `PreToolUse` call could name a tool the core answers; a call that
cannot goes to the CLI the same way without starting the core. A directory
left by a launcher that was killed in between is removed by the CLI's
run-directory cleanup, as for its own scan input files.

For a `Write` or `Edit` call the native core scans the proposed text
itself, and for a prompt the prompt: it writes the text to a file created
with mode 0600 in its own run directory (made like the CLI's, mode 0700) and
deletes the name before gitleaks or the helper client starts, which reads it
on standard input; the scanner's output goes to a second file handled the
same way. The prompt's assignment check (`awk` on `PATH`) then reads the
prompt from a new file made and deleted the same way, as the CLI's does. For
a tool's output the core scans its strings the same way and then runs the
assignment check over them; gitleaks writes its JSON report, which holds any
value it found in full, to a third file in that run directory, under a 0077
umask and the CLI's file size limit, and the core deletes it once read.
After a `Bash`, `Write`, `Edit`, `MultiEdit`, `NotebookEdit` or MCP tool, the
core first runs the CLI's changed-file backstop itself: it reads the lines Git
reports added and the untracked files of the work tree, as the CLI does, and
scans each the same way from the directory the CLI scans it in. The run
directory is removed when the core exits.

## Optional warm gitleaks helper

Used once `agent-guard setup --install` or
`agent-guard setup --install-gitleaks-helper` has installed it, or
when `AGENT_GUARD_GITLEAKS_HELPER` names your own build;
`AGENT_GUARD_GITLEAKS_HELPER=off` keeps it unused. With it, scanned text is sent
over a private Unix domain socket (a 0700 directory beside the support log,
socket mode 0600, peer uid checked by the kernel) to one local helper process
per user and config that outlives a single hook. The helper writes no
scanned content to disk or logs and makes no network connections; it starts
with no environment variables. It overwrites its own request buffer after each
scan, but copies gitleaks keeps as Go strings are freed without being
overwritten, so scanned bytes can stay in the helper's memory until reused or
until it exits, about `AGENT_GUARD_GITLEAKS_HELPER_IDLE_SECONDS` (default ten
minutes, checked every 15 seconds) after the last scan. See
[the helper guide](https://github.com/94soon/agent-guard/blob/main/docs/gitleaks-helper.md).

## Network behavior

Normal lifecycle hooks and the built-in `regex` PII provider make no outbound
network calls. Web and MCP tool inputs are inspected locally before the host
decides whether to execute those tools; Agent Guard does not forward them.

The following explicit actions use the network:

- `agent-guard checksum` fetches the published gitleaks checksum list from
  GitHub Releases. It sends no project or tool content.
- Approval-gated `agent-guard setup --install` downloads a versioned gitleaks
  archive from GitHub Releases and requires its SHA-256. When the gitleaks in
  use is the one it installs and `AGENT_GUARD_GITLEAKS_HELPER` is not set, it
  also downloads the warm gitleaks helper archive of the next item. It sends
  no project or tool content.
- `agent-guard setup --install-gitleaks-helper` downloads this version's warm
  gitleaks helper archive for the running platform from this project's GitHub
  Releases page and installs it only when it matches the SHA-256 values built
  into the CLI. It sends no project or tool content.
- The standalone `bootstrap.sh` install path downloads Agent Guard's release
  archive and checksum from this project's GitHub Releases page.
  `agent-guard update` first downloads that `bootstrap.sh` from the latest
  release.
- `agent-guard doctor`, `agent-guard plugin status`, and `agent-guard plugin
  update` can send one `HEAD` request to this project's GitHub
  `releases/latest` URL to learn the newest version. It sends no project or
  tool content. Set `AGENT_GUARD_RELEASE_CHECK=off` to skip it.
- `agent-guard plugin install` and `agent-guard plugin update` run the Claude
  Code or Codex plugin manager, which fetches this project's marketplace from
  GitHub.
- If the user selects the experimental `AGENT_GUARD_PII_PROVIDER=http` adapter
  or the `AGENT_GUARD_PII_PROVIDER=pleno` adapter, `agent-guard pii-filter`
  sends the complete text provided on stdin to the exact URL in
  `AGENT_GUARD_PII_REDACT_URL`. In
  `AGENT_GUARD_PII_HOOK_MODE=block`, supported tool-input text is sent to that
  same endpoint to determine whether it contains PII, and so is the complete
  text of every prompt the user submits. A prompt is not a tool input: it
  carries whatever the user typed or pasted, including material unrelated to
  the project. The endpoint's operator, not Agent Guard, controls its
  collection, retention, and deletion practices.

PII hook handling defaults to `off`; the default provider is the local `regex`
adapter. `mask` mode performs input Tier-2 detection and output masking locally,
even if an endpoint-backed adapter is configured. Agent Guard never chooses or
enables a remote PII endpoint on the user's behalf.

## User controls

- Disable or uninstall the plugin to stop all Agent Guard lifecycle hooks.
- Keep `AGENT_GUARD_PII_HOOK_MODE=off` to disable PII processing in hooks.
- Use `AGENT_GUARD_PII_PROVIDER=regex` to keep `pii-filter` local.
- Set `AGENT_GUARD_OUTPUT_REDACT=off` to disable secret-like output masking.
  This reduces protection and is not recommended.
- Decline the guided setup installation prompt to prevent software downloads.

For vulnerabilities, use the private channel in [SECURITY.md](SECURITY.md).
For questions and support, see [SUPPORT.md](SUPPORT.md).
