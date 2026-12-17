# Operations

## Managed Claude Code rollout

Merge the Agent Guard keys into existing organization JSON, rather than replacing
unrelated settings. Use `/Library/Application Support/ClaudeCode/managed-settings.json`
on macOS and `/etc/claude-code/managed-settings.json` on Linux/WSL.

Start from [`deployment/claude-managed-settings.example.json`](../deployment/claude-managed-settings.example.json).
It pins the marketplace source to a release tag, force-enables the plugin,
restricts marketplace sources, and disables automatic refreshes. Pin a reviewed
release tag; marketplace `ref` accepts a branch or tag, not a commit SHA. The
release workflow updates the canonical JSON example linked above. Merge that
file from the release you reviewed, then add the rollout's environment settings.
Change the tag only through an intentional, reviewed rollout.

The example intentionally has no `env` block. The product defaults are
`AGENT_GUARD_INFRA_FAILURE_MODE` unset and `AGENT_GUARD_PII_HOOK_MODE=off`. The
metadata-only local support log is on by default.
Unset, a secret scan that could not run blocks and other infrastructure
failures warn and continue. For a rollout that also blocks those, use
`AGENT_GUARD_INFRA_FAILURE_MODE=closed`; `open` lets every failure continue
with a warning.
PII is opt-in; do not force an
endpoint-backed provider without a separate privacy review. Set
`AGENT_GUARD_LOG_MODE=off` only in a release that contains the log and where
the metadata-only local support log is not permitted. That setting also turns
off the local caches, so each hook runs gitleaks more often; add
`AGENT_GUARD_SCAN_CACHE=on` to keep the caches without the log (see
[PRIVACY.md](../PRIVACY.md) for what they store).

After policy delivery, each developer runs the host setup skill, approves any
dependency installation, restarts the host/session when asked, and completes
the live probes in [Verification](verification.md). Repeat this acceptance path
after every version or policy update.

In Claude Code, the user-facing sequence is:

```text
/agent-guard:setup-agent-guard
/agent-guard:setup-shell
/agent-guard:verify
```

The first skill resolves the installed plugin-local binary, so it remains
correct when a different standalone version is present on `PATH`. The last
command is a working-tree scan; it does not prove hook dispatch. Complete both
live probes after it.

`setup-agent-guard` diagnoses the plugin-local binary and its dependencies; it
does not install a second Agent Guard CLI on `PATH`. `setup-shell` adds one
line to the selected bash or zsh rc that sources `~/.agent-guard/shell-init.sh`,
which puts the plugin's stable `current/bin` directory on `PATH` (and the
private gitleaks directory, once `setup --install` has put a gitleaks there). After
restarting that shell, the same plugin-local executable is available as the
bare `agent-guard` command without Homebrew or the standalone bootstrap.

For Codex, hooks are reviewed by their exact current definition. A changed hook
must be reviewed/trusted again before it runs. See official [Codex Hooks](https://learn.chatgpt.com/docs/hooks).

## Troubleshooting

| Symptom | Meaning and next action |
| --- | --- |
| `DEGRADED` | A dependency or policy could not be verified. Run `doctor`, then setup; it is not a clean scan. |
| `setup ok (dependencies only)` | Local dependencies are available. Run the live route probes. |
| Probe prints its raw marker | The tested route did not dispatch the expected hook. Check trust, restart, and retain Git/CI backstops. |
| `codex exec` prints only `hook: UserPromptSubmit Blocked` and no reason | `codex exec` prints the hook status but not the reason the hook wrote on stderr. Run `agent-guard logs export` and read `reason` on the latest `hook-user-prompt` record with outcome `blocked` or `degraded`. |
| Post-tool probe reports `[REDACTED]` with a `run_id` | A PostToolUse rewrite produced that replacement. Resolve the same `run_id` in `agent-guard logs export` before accepting the report; an id with no record is a failed probe. |
| A benign command is blocked as a protected path | The shell matcher saw path-shaped text. The search pattern of a plain `grep`, `egrep` or `fgrep` command (unless `GREP_OPTIONS` is set in the hook's environment), a `git grep` command, an `rg` command (with `--no-config`, or while `RIPGREP_CONFIG_PATH` is unset or empty in the hook's environment), unless the command line names `GREP_OPTIONS` or `RIPGREP_CONFIG_PATH`, a name that `find` leaves out (`-not -path '…'`, `! -name '…'`, in an expression with no `-o`, parenthesis or action) or a grep `--exclude=` or `--exclude-dir=` option names, the search words of a `gh issue list`, `gh pr list` or `gh search` query, and the not-yet-existing `-out`/`-keyout` path of `openssl req`, `genrsa`, `genpkey` or `ecparam`, are not counted. Neither is a file committed to the current repository when a plain read command or file tool opens it and only a name pattern matches ([Committed files](configuration.md#committed-files)). In the program text of `jq` or `gojq` (and the `--jq` value of a built-in `gh` query; also over several lines), `sed`, `awk` and a one-line `python -c`, `node -e`, `perl -e` or `ruby -e` script, only what can name a file is counted: jq field names, python and node member names outside string literals, the regexes of a sed script made of `s` and print commands, the regexes of a `perl -pe` or `perl -ne` program made only of `s` statements (no `e` flag, code block or interpolated variable; no option but `-l`, `-0` and `-C`), and, in a program that cannot open or list files or run a command, a key-file suffix that is only mentioned (`endswith(".p8")`, `/\.key$/`, a longer sentence) are not; a string literal that names a file, a suffix literal the program could build a name from (`name + ".key"`), file operands, `-f` files, redirections and substitutions still are. A `grep` pattern is also left out behind a read-only `gh` query (`gh run view --log | grep …`), a `git ls-files` before it or a `git diff` that feeds it, inside a `for`, `while` or `if` whose every command qualifies, and with an operand under a variable the same command set to a plain path (`A=src; grep … $A/file`). Program text is read the same way after a `cd` to a home-relative path (`cd ~/logs`, not `~user`) and with a `grep`, `sed` or `jq` file operand that is only a variable the same command set once to a plain or home-relative path (`L=~/logs/app.log; grep … $L | sed -E …`), while `$HOME` is one plain absolute word; the value is then checked where the variable stands. Inside quoted text, a dotted name glued to empty parentheses (`cert.pem()`) is a method call and is not counted either; a call with an argument (a zsh glob qualifier), a blank before the parentheses, unquoted text, a call on an environment object (`Deno.env.toObject()`), and a name or quoted word that is an existing file still are. These readings need every command the pipeline feeds to be a plain text filter without long options, and happen only when the command would otherwise be blocked. Anything else, including those commands behind a wrapper, an expansion, an unlisted option, another multi-line script, or after a command or redirection that may change what a later command name runs (`hash`, `read`, or anything that may write a file, such as `git`, `touch` or `>`), still is. BSD grep reads `GREP_OPTIONS` and ripgrep reads the config file `RIPGREP_CONFIG_PATH` names; either can turn the pattern into a file, and a value exported only inside the agent's shell profile is not visible to the hook. Do not reword the command to get past the match: text that no longer looks like a path can still open the file. The block names the tool for each job instead: on Claude, `Read`, `Edit` or `Write` for an ordinary file, `Glob` for file names and `Grep` for contents, outside protected paths; on Codex, `apply_patch` and a shell command on that file alone. A protected file that is not under that exception stays blocked for `Read` too (with `AGENT_GUARD_DENY_READ_MODE=mask`, `Read` shows only a masked view), and checking whether one exists or reading its metadata is not supported (in mask mode, beyond a masked view); if that is needed, the user runs the command. |
| `a git commit or push may run ... that could not be resolved safely` on a command that runs a CLI through a variable | The commit/push gate reads `$NAME` as that command only when the same command line assigns NAME once, at top level, to plain words that are not git or a shell. It stays unknown, and the closed policy blocks, when the line also runs git or a shell, calls a function that runs `"$@"`, sets a `trap`, or uses `eval`, `source` or `read` as a command. A script file given to a shell through a variable (`S=./run.sh; for n in 1 2; do bash "$S" $n; done`) is read as that file when the line assigns S once, at top level, to one plain word, even though the line runs a shell; the gate does not read the script's contents, as with `bash ./run.sh`. Write the CLI name out instead of the variable, or split such a script into separate commands. |
| The same message on a here-document or a `git -C $DIR` read | A body behind a quoted delimiter (`<<'EOF'`, `<<"EOF"`, `<<\EOF`) is text when `cat`, `tee`, `python`, `gh` (other than `gh alias set --shell`) or `git commit` reads it and nothing else on that line can: no pipe, subshell, process substitution, background job, a shell or a path that runs a file the line names elsewhere (in any letter case, or through a glob). Behind an unquoted delimiter the body is text too, but its `$(...)`, backticks and `$((...))` substitutions run as code. An unquoted `$NAME` git argument is the word NAME was set to when the line assigns it once, at top level, to one plain word (`~/x` and `$HOME/x` expand to HOME); a space, a glob, a brace next to `$NAME`, or code for a shell or a git alias keeps it unknown. Quote the delimiter, or write the path out. |
| `blocked git command that may disable hooks: an unquoted git -C value ...` on a read such as `git -C $DIR grep -n` or `git -C $(pwd) log -n 3` | An unquoted `-C` value only known at run time may split into more words, and one of them may be the subcommand `commit`, which reads the later `-n` as `--no-verify`. Both policies block it. Quote the value (`git -C "$DIR"`), or write the path out. Behind such a value, or a git subcommand or option only known at run time, a `-c` or `--config-env` of git itself that moves the hooks or turns signing off is refused as on plain git, up to the first literal word that may be the subcommand. |
| The message ends with a reason in parentheses | It names the part that stayed unknown: a command name only known at run time, a `cd` after a command that may create or relink paths (named, such as git `clone`), a `cd` to a directory only known at run time, an unquoted variable in a git option, or an option before the git subcommand that git does not list (the word after it may be its value or the subcommand). Run the commit or push as its own Bash call, as `git -C <absolute path>` with literal arguments. |
| The same message on a `git commit` or `git push` behind another command, with a reason such as ``git commit or push runs through `watch`, whose arguments or code the scan does not follow`` | The gate follows git behind the wrappers it knows (`env`, `command`, `sudo`, `doas`, `nice`, `nohup`, `time`, `timeout`, `xargs`, `stdbuf`, `ionice`, `setsid`, `chronic`, `flock`, `taskset`, `caffeinate`, `unbuffer`, `exec`, `busybox`) and in `sh -c`, `bash -c` and `eval` code. Behind any other command name (`find -exec`, `ssh host git push`, `docker exec`, or a command called through a path such as `"$DIR/runner"`), or in code that a code runner (`su -c`, `script -c`, `watch`, `parallel`, `fish -c`, `nu -c`, `pwsh -c`) or another command's `-c`/`--command` value runs, it refuses `--no-verify` and `--no-gpg-sign` as on plain git, and otherwise leaves the command to the infrastructure policy: `AGENT_GUARD_INFRA_FAILURE_MODE=closed` blocks it; open, the default, warns and still scans the staged changes of the directory the hook runs in. The same holds when a wrapper runs git under another root or directory (`chroot`, `nsenter`, `sudo -R`/`-D`, `env -iC`), or takes an option or operand only known at run time (`timeout $T`). A git command inside one quoted argument of an unknown command (`ssh host 'git push'`) is not seen. Run the git command as its own Bash call. |
| The same message on a command that runs no git, with a variable right before the word `commit` or `push` (`adb -s "$SERIAL" push app.apk /sdcard/`) | Among the arguments of a command the gate does not know, a word only known at run time may be git. The gate reads it as git when the next word is a literal `commit` or `push`, past only the options git itself takes before a subcommand (`-C <dir>`, `-c <name>=<value>`, `--no-pager`), and leaves the command to the infrastructure policy as in the row above. A quoted word that names its file (`"$DIR/tool"`) is that file, a word that starts as an option or as `NAME=` (`make "TAG=$TAG" push`) names no program, and a variable followed by another variable or by any other word is not read as git. Write the value out (`adb -s emulator-5554 push …`). The word `=git` (zsh runs the `git` on `PATH` for it) and a `git-commit` or `git-push` file called directly are judged as `git`, `git commit` and `git push`. A word the shell builds is read the same way when it may be git: a file name pattern that can match a file named git (`cp * push`), a brace list that can yield git (`cp file{git,push} dest`), and the value of an option written `--name=git`, each right before a literal `commit` or `push`. Quote marks around a pattern character do not change this, since the gate reads the word without them. A text command such as `echo`, `ls` or `cat` keeps its arguments as text by its bare name or in a system directory (`/bin`, `/usr/bin`, `/usr/local/bin`, `/opt/homebrew/bin`, `/sbin`, `/usr/sbin`); called by any other path (`./echo git push`) it is a command the gate does not know. |
| `a git commit or push runs in a directory that does not exist or is not a git repository when the hook runs` | The command creates the repository it commits in (`git init`, `git clone`), so there is nothing to scan before it runs. Create the repository in one Bash call, then commit or push in the next. |
| `reason=bash_protected_path_unresolved_operand` | A reading program (`cat`, `head`, `sed`, `base64` and the like) opens a file, or reads `<` input, whose name is built from `$(...)` or a variable the protected-path check cannot resolve, so it was not checked against the deny list. By default the command runs with this notice; `AGENT_GUARD_INFRA_FAILURE_MODE=closed` blocks it. Name the file literally, or assign it literally earlier in the same command, to have it checked. A resolved name that matches the deny list blocks in every mode. |
| `awk failed while reading the command variables` | The resolver itself failed, so the command name was not decided either way. Run `doctor` and check which `awk` is first on `PATH`. |
| Post-write scan is unavailable | Treat it as infrastructure failure under the configured policy; do not claim the file was clean. |
| `exceeded the scan input limit of N bytes` | One pending change (often a regenerated lockfile) is larger than the scan budget. Split it, or set `AGENT_GUARD_SCAN_INPUT_MAX_BYTES` higher; a larger budget scans more, it never skips input. |
| `git diff failed` followed by `git: <line>` | git itself failed before the scan ran. The second line is git's first stderr line, truncated; act on it (bad revision, corrupt index) rather than on the scanner. |

## Claude shell integration

The plugin install and `setup-agent-guard` alone do not put `agent-guard` on
`PATH`. In Claude Code, run `/agent-guard:setup-shell`; it resolves the
plugin-local executable and
requests approval before changing the shell rc. If the host cannot approve that
write, run the exact plugin-local command shown by the skill in a terminal. Do
not substitute an unrelated standalone binary on `PATH`.

The following bare commands apply to a standalone install or to a bash/zsh
terminal restarted after `setup-shell`:

```sh
agent-guard setup-shell
agent-guard setup-shell --no-command-wrapping
```

Restart the shell and every Claude Code session launched from it. The default
installs command wrapping; `--no-command-wrapping` is the persistent opt-out and
`AGENT_GUARD_COMMAND_WRAPPING=off` is a runtime opt-out. `agent-guard update`
keeps the persistent opt-out (see `setup-shell --print-command-wrapping` in
[Installing Agent Guard](installation.md#standalone-cli)). The integration is
text-only and does not make interactive shell escapes a complete security
boundary.

### fish

`shell-init` emits POSIX shell code, so fish cannot evaluate it. A standalone
install can use `agent-guard exec -- <command>` directly. For a plugin-only
installation, use the stable plugin-cache resolver path printed by
`/agent-guard:setup-shell`; its normal shape is
`$HOME/.claude/plugins/cache/agent-guard/agent-guard/current/bin/agent-guard`.

```fish
function agx
    if type -q agent-guard
        command agent-guard exec -- $argv
        return $status
    end

    set -l _ag "$HOME/.claude/plugins/cache/agent-guard/agent-guard/current/bin/agent-guard"
    if not test -x "$_ag"
        printf 'agent-guard: plugin binary not found; rerun /agent-guard:setup-shell and use the fish executable path it prints\n' >&2
        return 127
    end
    command "$_ag" exec -- $argv
end
funcsave agx
```

The `current/bin/agent-guard` path is refreshed by plugin execution. If the
plugin cache is elsewhere, use the executable path printed by setup instead.
