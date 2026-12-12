# Installing Agent Guard

English · [한국어](installation.ko.md) · [日本語](installation.ja.md)

Agent Guard has one policy CLI and separate Claude Code and Codex plugin
adapters. Choose the route that matches the boundary you want to protect:

| Route | Install | Update | Verify |
| --- | --- | --- | --- |
| Claude Code plugin | Add the Agent Guard marketplace and plugin through Claude Code | Run `agent-guard plugin update --host claude`; it prints the Claude Code marketplace commands that move to a newer release | Run the plugin-local `bin/agent-guard version` and a harmless host route |
| Codex plugin | Add the Agent Guard marketplace and plugin through Codex | Run `agent-guard plugin update --host codex`; it prints the Codex marketplace commands that move to a newer release | Run the plugin-local `bin/agent-guard version` and a harmless host route |
| Standalone CLI | Use the checksum-verified bootstrap command below | `agent-guard update` | `agent-guard version`, `agent-guard doctor`, and `agent-guard check` |
| Homebrew | Install the published tap formula | `brew upgrade JeongJaeSoon/tap/agent-guard` | `agent-guard version` |

The plugins are not replaceable by a PATH CLI: they translate Claude Code and
Codex events into the same CLI contract. A standalone installation adds the
CLI and optional shell integration; it does not register host hooks.

Without a standalone CLI, add the marketplace pinned to a release tag and
install the plugin with the host's own commands. Replace `vX.Y.Z` with the
release you reviewed:

```sh
claude plugin marketplace add JeongJaeSoon/agent-guard@vX.Y.Z --scope user
claude plugin install agent-guard@agent-guard --scope user

codex plugin marketplace add JeongJaeSoon/agent-guard@vX.Y.Z
codex plugin add agent-guard@agent-guard
```

After 3.19.2, both marketplace catalogs fetch the plugin from its release tag
(a `git-subdir` source with `ref` set to `vX.Y.Z`). That tag is a commit beside
`main` that adds the macOS arm64 hook core
(`libexec/agent-guard-hook` and its `.sha256`) to the reviewed release tree;
no branch holds the binary. The hooks use the core by default; set
`AGENT_GUARD_NATIVE_HOOKS=off` in the host's environment to turn it off
([configuration](configuration.md)). Other platforms, and a plugin without
the core, use the shell path with the same decisions. `main` names the latest release tag, so a marketplace added
without a tag installs that release. Between the merge of a release pull
request and its publication, `main` already names the new tag, and installing
from such a marketplace fails until the tag exists; a marketplace pinned to a
published tag is unaffected.

A plugin install does not put `agent-guard` on your `PATH`, so the
`agent-guard plugin update` route in the table needs a standalone or Homebrew
CLI. Without one, move to a newer release by removing the marketplace and
repeating the commands above with the new tag; removing the marketplace also
removes its installed plugin. Restart the host afterwards.

Because `agent-guard` is not on `PATH` after a plugin-only install, advice that
the plugin's CLI prints (for example from `update`, `check`, `doctor`, or the
SessionStart notice) names that executable by its quoted absolute path, such
as `"$HOME/.claude/plugins/cache/agent-guard/agent-guard/current/bin/agent-guard" setup`.
The advice keeps the short `agent-guard` name when the `agent-guard` on `PATH`
is the same installation, and for a standalone or Homebrew install whenever an
`agent-guard` is on `PATH`. A standalone CLI run by path while no `agent-guard`
is on `PATH` (for example `~/.agent-guard/bin/agent-guard` before `~/.local/bin`
is added) also names its own path.

<a id="optional-warm-gitleaks-helper"></a>

## Optional warm gitleaks helper

Each scan normally starts a new gitleaks process, and most of its time is
start-up. The warm helper keeps one compiled gitleaks 8.30.1 detector in
memory per user and config, shared by all sessions, and exits after ten idle
minutes. It is a separate release asset for Linux x64/arm64 and macOS arm64,
not part of the release archive, Homebrew package or plugin.

`agent-guard setup --install` installs it together with gitleaks. It
downloads the helper when the gitleaks in use is the official gitleaks 8.30.1
release build, in the private directory or on `PATH`. If you installed gitleaks that way
before, run `agent-guard setup --install` again to get the helper; it
downloads nothing when this version's helper is already installed. A helper
that cannot be downloaded or does not match is a warning: gitleaks is
installed and the command does not fail. With any other gitleaks (another
build such as Homebrew's, another version, or one that
`AGENT_GUARD_GITLEAKS_BIN` selects) the command installs no helper and prints
one line saying why and what to do. When that gitleaks comes from `PATH` and
you pass the checksum for 8.30.1, the command installs the official build in
the private directory, which is used before `PATH`, says so, and names how to
go back (remove that file, or set `AGENT_GUARD_GITLEAKS_BIN` to the `PATH`
build); it never replaces a gitleaks already in the private directory, and
`doctor` never does this. On a
platform without a helper asset it says nothing. To skip the helper, set
`AGENT_GUARD_GITLEAKS_HELPER=off` when you run the command.

When the helper would answer your gitleaks but none is installed, a session
start shows one line saying that it makes hooks faster, with the command that
installs it. It is shown once per install: the state directory records it, so
there is no line with `AGENT_GUARD_LOG_MODE=off`, and none once the helper is
installed or `AGENT_GUARD_GITLEAKS_HELPER` is set.

One command installs only the helper, for a plugin, Homebrew or standalone
install alike, and fails if it cannot:

```sh
agent-guard setup --install-gitleaks-helper
```

Either command installs the helper only when both of its binaries match the
SHA-256 values built into this Agent Guard version, into `gitleaks-helper`
beside the private gitleaks (`~/.agent-guard/bin` by default). Once installed it is used
by default: no variable is needed, and a running host uses it from its next
scan. Run either command again after you update Agent Guard; a helper installed
for another version is not used. To turn it off:

```sh
export AGENT_GUARD_GITLEAKS_HELPER=off
```

The CLI still makes every decision; any helper failure runs the real gitleaks,
so it is never treated as a clean scan. The helper is skipped when
`AGENT_GUARD_GITLEAKS_BIN` is set or `AGENT_GUARD_LOG_MODE=off`, and it
answers only for the official gitleaks 8.30.1 release binary, which
`agent-guard setup --install` installs; a gitleaks built with Go's `regexp`
(Homebrew, `go install`) is always run for real. `agent-guard setup` and
`agent-guard doctor` say in one line when an installed helper will not answer,
and what to do: the selected gitleaks is another build or version, the state
directory is so deep that the helper's socket path would pass 103 bytes or is
not a private (0700, your own) plain absolute directory, the helper was installed for another Agent Guard version or platform, or one of those two
variables is set. They compare the gitleaks file with the official build's
SHA-256 that this version records, and start or install nothing. To
use your own source build instead, set
`AGENT_GUARD_GITLEAKS_HELPER` to the absolute path of its `agent-guard-scan`.
The [warm gitleaks helper guide (English)](https://github.com/JeongJaeSoon/agent-guard/blob/main/docs/gitleaks-helper.md) covers
equivalence, failure handling, memory and privacy.

## Runtime dependencies

Release archives and Homebrew packages include Rust literal-replacement
helpers for Linux x64/arm64 and macOS arm64. No Rust compiler is needed. The CLI uses
the matching checksum-verified helper by default and falls back to shell/jq if
it is absent or fails. Detection, policy, PII and host adapters remain in shell;
the dependencies below are still required. To explicitly use shell:

```sh
export AGENT_GUARD_EXPERIMENTAL_REDACTOR=shell
```

Linux helpers use static musl and do not require glibc; actual execution is
tested on Ubuntu 24.04. The macOS helper targets macOS 14+ and is tested on
macOS 15 arm64. Intel Mac (x86_64) is not supported: releases ship no Intel
helper and are not tested on Intel, so an Intel install uses the shell/jq
fallback. The standalone installer prints this notice on Intel and removes a
leftover Intel helper on update. The last release with an Intel helper is
3.8.2; to stay on it, run the installer with `AGENT_GUARD_VERSION=3.8.2`. A deployment target does not prove every older OS/kernel
works; unsupported environments retain the shell fallback. Packaged checksums
detect corruption, not a malicious replacement of both the binary and checksum.

Source archives contain no binaries, and host-managed Git marketplace plugins
hold only the hook core described above, not this helper. Both therefore use
shell for redaction unless a trusted prebuilt helper is configured through
the `AGENT_GUARD_RUST_CORE_BIN` override. The standalone installation can
supply that helper without editing host caches: install the standalone release
of the same version, verify its helper, then set the override in the
environment that launches the host. Pick the target for your platform
(`x86_64-unknown-linux-musl`, `aarch64-unknown-linux-musl` or
`aarch64-apple-darwin`); this example is Linux x64:

```sh
target=x86_64-unknown-linux-musl
native_root="$HOME/.agent-guard/libexec"
(cd "$native_root" && shasum -a 256 -c "agent-guard-redact-$target.sha256") &&
  export AGENT_GUARD_RUST_CORE_BIN="$native_root/agent-guard-redact-$target"
```

For Homebrew the helper directory is `$(brew --prefix agent-guard)/libexec/libexec`.
Restart the host with that environment; this does not register or replace its
hooks. The override must be an absolute path to an executable and is not
rechecked against its checksum on every request, so point it only at a trusted
installation. Unset it to return to the packaged helper, or set
`AGENT_GUARD_EXPERIMENTAL_REDACTOR=shell` to turn native execution off.

The runtime on macOS and Linux needs `sh`, `awk`, `git`, `jq`, and gitleaks
8.30 or newer. It also needs one of `setsid` or Perl to run the gitleaks version
probe in its own process group, which is what bounds the probe's time limit and
cleans up its child processes. On Linux install `setsid` with
`sudo apt-get install -y util-linux` or `sudo dnf install -y util-linux`. The
Homebrew formula installs Perl alongside the CLI. A manual macOS install that
has neither can use `brew install perl`.

`agent-guard setup`, `doctor`, and `check` exit non-zero when no isolation tool
is present. `setup --install` checks for one before downloading anything: with
no isolation tool it does not download or overwrite gitleaks, prints the install
command for the missing tool, and re-checks full gitleaks readiness after the
install. Runtime hooks do not treat this state as a clean scan; they apply the
policy of `AGENT_GUARD_INFRA_FAILURE_MODE`, which blocks by default when the
secret scan cannot run. Under `open`, the PreToolUse protected-path and
deny-pattern checks still run without gitleaks and only their secret scan is
skipped; the other hooks still pass without their checks.

If `agent-guard` is already installed as a standalone or Homebrew command, it
can delegate plugin installation to the official host managers:

```sh
agent-guard plugin status --host all
agent-guard plugin install --host claude
agent-guard plugin install --host codex
```

Use `--host all` to install both in one command. If `--host` is omitted,
exactly one of `claude` or `codex` must be available. Claude Code supports
`--scope user|project|local` and defaults to `user`; Codex supports user scope
only. Each marketplace is pinned to the release tag matching the CLI that
performs the installation (`v<CLI version>`). Repeating `install` is a
no-op when the pinned marketplace and installed plugin already match that CLI,
and never updates them implicitly. If an installed plugin is disabled, `status`
reports that state and `install` asks you to enable it through the host manager.
Updates and removals remain explicit:

```sh
agent-guard plugin update --host all
agent-guard plugin uninstall --host claude
```

`plugin status` exits 0 even when versions disagree, so existing scripts keep
working. Add `--check` to make drift detectable: `agent-guard plugin status
--check --host all` exits 1 when the marketplace pin or the installed plugin
version differs from this CLI, which is the same drift `status` prints. `--check`
applies to `status` only. `plugin update` exits 2 when user action is needed:
for example, a marketplace pinned to another release must be removed and
re-added with the host manager, and the command prints the exact steps.

These commands use the remote `JeongJaeSoon/agent-guard@v<CLI version>` marketplace
and call the host CLIs directly. They do not write plugin caches or host
configuration files themselves, do not invoke `sudo`, and do not bypass host
confirmation prompts. Restart each changed host before verifying its hooks.

`status` reports installed plugin version drift separately from marketplace
state. Claude Code exposes the configured marketplace ref in its JSON status;
Codex 0.153.4 does not, so Codex status conservatively labels the pin
unverified. Before `install` or `update` reuses an existing Codex marketplace,
the CLI asks Codex to add the same pinned source again. Codex treats that as an
idempotent no-op only for the same ref and rejects an unpinned or different ref
without changing state.

The CLI will not silently replace an unpinned marketplace, a marketplace pinned
to another release, or a same-name marketplace from another source. Remove the
marketplace with the official host manager, then rerun `agent-guard plugin
install --host HOST`. Marketplace removal also removes plugins installed from
that marketplace, so treat those two commands as one recovery operation. If
marketplace registration or plugin installation fails partway through, the CLI
reports which host-managed state remains and the exact command that is safe to
retry.

The CLI plugin lifecycle is for self-managed installations. It detects an
installed Claude plugin with `managed` scope and also reads Agent Guard entries
from the administrator-owned `managed-settings.json` and
`managed-settings.d/*.json` files on macOS and Linux. This covers the initial
state where the managed marketplace is declared but its plugin has not yet been
downloaded. `status` identifies that state as managed; `install`, `update`, and
`uninstall` refuse to change it. Files are merged in Claude's base-then-sorted-
drop-in order before the Agent Guard keys are evaluated. An unreadable or
malformed file, or a path that does not resolve to a regular file, makes these
commands fail closed because ownership cannot be determined safely. Empty files
and valid files that contain only unrelated settings do not block self-managed
use. If a valid `policyHelper` is declared, its result replaces the file-based
settings at runtime; the CLI does not execute the helper and therefore also
fails closed. This CLI check helps prevent accidental lifecycle changes; the
Claude managed-settings deployment remains the administrative enforcement
boundary. On Jamf or another managed deployment, change the reviewed release tag
in managed settings instead; do not add a user or project installation over the
managed policy. See [Operations](operations.md#managed-claude-code-rollout).

## Standalone CLI

Install the current release:

```sh
curl -fsSL https://github.com/JeongJaeSoon/agent-guard/releases/latest/download/bootstrap.sh | sh
```

The bootstrapper downloads a versioned release archive and its SHA-256 file,
checks the archive before changing the installed payload, installs under
`~/.agent-guard`, and links `agent-guard` in `~/.local/bin`. It then reports
dependency status and installs the default shell integration. Ensure
`~/.local/bin` is on `PATH`, then run:

```sh
agent-guard version
agent-guard doctor
agent-guard check
```

`check` verifies dependencies and policy availability; it is not evidence that
a host hook was dispatched. Verify a host adapter separately with a harmless
command on the route you plan to use.

To pin a release, enter the reviewed published version (without the `v`
prefix). Choose a version containing the capabilities your rollout requires.
Change the destinations below only when you want an isolated installation:

```sh
printf 'Reviewed release version (X.Y.Z): '
IFS= read -r guard_version
curl -fsSL "https://github.com/JeongJaeSoon/agent-guard/releases/download/v${guard_version}/bootstrap.sh" | \
  AGENT_GUARD_VERSION="$guard_version" \
  AGENT_GUARD_HOME="$HOME/.agent-guard" \
  AGENT_GUARD_BIN_DIR="$HOME/.local/bin" sh
```

Set `AGENT_GUARD_COMMAND_WRAPPING=off` only when installing if you want the
shell integration without command wrapping.

`agent-guard update` and a later bootstrap run keep that choice. When
`AGENT_GUARD_COMMAND_WRAPPING` is unset, they ask the installed CLI with
`agent-guard setup-shell --print-command-wrapping`, which prints `on` or `off`
from the managed block in the rc files a bare `setup-shell` would rewrite (both
`~/.bashrc` and `~/.zshrc` for fish). If those files have no block, as after
`setup-shell --rc FILE`, an opt-out resolver file without a default one beside
it reads as `off`. Set `AGENT_GUARD_COMMAND_WRAPPING=on` or `off` for the update
to change the choice. Releases without this check turned command wrapping back
on during `agent-guard update`; if that already happened, rerun
`agent-guard setup-shell --no-command-wrapping` once. A bootstrap run that pins
such an older release with `AGENT_GUARD_VERSION` also installs it with
wrapping on unless you set `AGENT_GUARD_COMMAND_WRAPPING=off`.

Update a standalone installation with:

```sh
agent-guard update
agent-guard version
agent-guard doctor
agent-guard check
```

The updater is intentionally unavailable from a plugin cache: the binary lives
in the cache that a marketplace removal deletes, so it cannot re-pin the
marketplace itself. Run `agent-guard plugin update --host claude` (or `--host codex`) instead.
When the installed plugin already matches the CLI, it looks up the latest
GitHub release and prints the exact host-manager `marketplace remove`,
`marketplace add ...@vX.Y.Z`, and plugin install commands that move forward;
`agent-guard doctor` and `agent-guard plugin status` report the same release
staleness. Set `AGENT_GUARD_RELEASE_CHECK=off` to skip the lookup.

When Codex is on `PATH`, `agent-guard doctor` also asks a short-lived
`codex app-server` (`hooks/list`) whether Codex will run the agent-guard hooks
for the current directory. Codex trusts each hook by its entry and by the
plugin's content, so a plugin update can leave every agent-guard hook needing
review even when `hooks.json` is unchanged, and Codex skips those hooks until
they are trusted again.

When Codex reports an agent-guard hook as needing review or turned off,
`doctor` exits 1 and prints these steps:

1. Start `codex` in that directory.
2. Choose **Review hooks** at **Hooks need review**.
3. Trust each hook only after checking that its Source is
   `agent-guard@agent-guard` and its command is expected.
4. Restart running Codex sessions.

The expected command is one line that runs the plugin's `hooks/launch.sh`
with `codex` and the event's hook subcommand. Only that subcommand differs
between the agent-guard hooks. For `Stop` it is:

```sh
sh -c 'r=${PLUGIN_ROOT:-}; [ -n "$r" ] && for q in "$r" "${r%/*}/current" "${r%/*}"/[0-9]*.[0-9]*.[0-9]*; do [ -f "$q/hooks/launch.sh" ] && exec sh "$q/hooks/launch.sh" codex hook-stop "$r"; done; while read -r l; do :; done; m=${AGENT_GUARD_INFRA_FAILURE_MODE:-}; case $m:hook-stop in closed:*) ;; *:hook-s*) m=open ;; *) m=unset ;; esac; a=blocking; [ $m = open ] && a=continuing; echo "agent-guard: PLUGIN_ROOT env not set or no hook launcher was found; $a because AGENT_GUARD_INFRA_FAILURE_MODE=$m" >&2; [ $m = open ] && exit 0; exit 2'
```

The other hooks use `hook-pre-tool`, `hook-post-tool`, `hook-session-start`,
and `hook-user-prompt`. The launcher is part of the plugin content Codex
trusts. It checks that the selected version is complete before it runs
`bin/agent-guard`, and applies `AGENT_GUARD_INFRA_FAILURE_MODE` when no binary
can be found; it takes a value other than `closed` only from the
[personal settings file](configuration.md#personal-settings).

`plugin status`, `plugin install`, and `plugin update` for Codex print the same
check without changing
their exit status. A reply that cannot be read is reported as unverified, never
as ok, and ok describes the configuration a fresh Codex process reads, not
observed hook dispatch. The check starts Codex's app server, which may contact
the network and refresh Codex's own caches as any Codex start does; set
`AGENT_GUARD_CODEX_TRUST_CHECK=off` to skip it.

`setup-shell` adds this block to the shell rc and writes the validating
resolver to `~/.agent-guard/shell-init.sh`:

```sh
# >>> agent-guard shell-init >>>
[ ! -r ~/.agent-guard/shell-init.sh ] || . ~/.agent-guard/shell-init.sh
# <<< agent-guard shell-init <<<
```

When the file is missing, the line does nothing and still exits 0. Both
resolve through the cache's `current` link, so `setup-shell` does not need to
be rerun after a plugin update. Rerunning it replaces an older block in place
with this one.

These three lines are all that Agent Guard keeps in an rc file. The resolver
file also puts the private gitleaks directory (`~/.agent-guard/bin` by
default) on `PATH` when a gitleaks is in it, once, however often the rc is
loaded. `setup --install` therefore writes no rc line: hooks and scans use the
private gitleaks without `PATH`. Earlier releases told you to add an
`export PATH="…/.agent-guard/bin:$PATH"` line after `setup --install`;
`setup-shell` removes that line together with the
`# gitleaks installed by agent-guard setup --install` comment directly above
it, and leaves every other line, including that export line on its own.

Before it changes an existing rc file, `setup-shell` copies it to
`<rc>.agent-guard-backup-<time>.<random>` beside it and prints that path. To
undo, restore that file, or delete the three-line block. A rerun that would
change nothing leaves the file and makes no copy.

`setup --install` also updates the rc files that already have this block:
when `~/.zshrc` or `~/.bashrc` still has the inline block, its resolver file
is missing or older, or the two gitleaks lines are there, it reruns
`setup-shell` for that file, keeping a recorded `--no-command-wrapping`, with
the same backup. It never adds a block to an rc file that has none, since
that turns on command wrapping; for such a file with the two gitleaks lines
it prints a line saying you can delete them or run `setup-shell`. Hooks and
SessionStart never edit an rc file.

The resolver file is a copy made when `setup-shell` ran, and its first line
records its format. `agent-guard doctor` prints a `shell integration:` line
when `~/.zshrc` or `~/.bashrc` still has an inline block written by an
earlier `setup-shell` or the two gitleaks lines above, or when a
`~/.agent-guard/shell-init*.sh` file has no format line or an older one.
Rerun `setup-shell` as the line says to replace the block with the one line
above, remove the two lines, and rewrite the file. These lines do not
change the exit status of `doctor`, and `doctor` does not edit either file.
The old forms still load until then. `doctor` does not check an rc file
chosen with `--rc`.

Standalone updates are staged beside the current installation before replacement.
Checksum, extraction and commit failures leave or restore the previous install;
unrelated local files are preserved. If power loss or an unhandled termination
interrupts the final directory replacement, preserve the sibling
`.agent-guard-update.*/previous` backup and restore it to the original installation
path before retrying. Keep enough disk space for the old and new payloads.

## Homebrew

Install the released formula from the project tap:

```sh
brew tap JeongJaeSoon/tap
brew install JeongJaeSoon/tap/agent-guard
agent-guard version
```

Upgrade and verify it with:

```sh
brew upgrade JeongJaeSoon/tap/agent-guard
agent-guard version
```

The formula pins the release tarball’s SHA-256. Homebrew owns this installation;
do not run `agent-guard update` over it.

If this CLI also installed a Claude Code or Codex plugin, upgrading the CLI does
not silently move that host marketplace to a new release. After `agent-guard
update` or `brew upgrade`, synchronize each self-managed host explicitly:

```sh
agent-guard plugin status --host all
agent-guard plugin update --host all
```

When the existing marketplace is pinned to the previous release, `plugin
update` stops before mutation and prints the exact official host-manager remove
and reinstall commands. Follow that recovery sequence, restart the host, rerun
the plugin-local setup and acceptance checks, and re-trust changed Codex hooks.
Use only the hosts installed on that machine. For Jamf-managed Claude Code,
advance the managed marketplace tag through the administrator rollout instead.

## Removing an installation

Remove each route through the manager that owns it: use the Claude Code or
Codex plugin manager for a host plugin, and `brew uninstall
JeongJaeSoon/tap/agent-guard` for Homebrew. For a standalone install, first
remove the managed shell-integration block from the shell rc file selected by
`agent-guard setup-shell` and the `~/.agent-guard/shell-init*.sh` files it
sourced, then remove the public symlink and the installation
directory only after confirming their paths:

```sh
command -v agent-guard
readlink "$(command -v agent-guard)"
```

Before removing the executable, remove the native Git hook from each
repository where you ran `install.sh git-hooks`. The hook names the executable
by absolute path, so once that file is gone the hook blocks every commit in that
repository:

```sh
cd <each-repository-with-the-hook>
git config --get core.hooksPath   # prints githooks while the hook is active
git config --unset core.hooksPath
rm githooks/pre-commit
```

Unsetting `core.hooksPath` makes Git run `.git/hooks` again, so a hook that was
there before the install (the agent-guard hook chained it) runs on its own
again. If `githooks/` holds other hooks you still use, keep `core.hooksPath` and
delete only `githooks/pre-commit`. A hook left behind keeps failing closed: it
exits 1 and prints the missing path and these commands. Hooks installed by an
earlier release print only `exec: ... not found`; rerun `install.sh git-hooks`
from a current release in that repository to add the message.

Do not delete a plugin-manager cache by hand: the host manages its lifecycle.
After removal, open a new shell and verify `command -v agent-guard` resolves as
expected. If another installation remains, run its `version`, `doctor`, and
`check` commands.
