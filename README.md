<p align="center">
  <a href="https://github.com/94soon/agent-guard/releases"><img src="docs/assets/icon.png" alt="Agent Guard icon" width="128" height="128"></a>
</p>

<h1 align="center">Agent Guard</h1>

<p align="center">
  <a href="https://github.com/94soon/agent-guard/actions/workflows/ci.yml"><img src="https://github.com/94soon/agent-guard/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="https://github.com/94soon/agent-guard/releases/latest"><img src="https://img.shields.io/github/v/release/94soon/agent-guard" alt="Latest release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/94soon/agent-guard" alt="MIT license"></a>
  <a href="https://pickaplugin.com/p/agent-guard"><img src="https://pickaplugin.com/badge/agent-guard.svg" alt="Editor’s pick on PickAPlugin"></a>
</p>

English · [한국어](README.ko.md) · [日本語](README.ja.md)

**A local-first guardrail that keeps AI coding agents from leaking your secrets.**

> Blocks risky `.env` reads, masks secret-like output, and scans changes before they reach Git. No hosted account, no telemetry.

---

Agent Guard is a local-first guardrail for Claude Code, Codex, Git hooks,
GitHub Actions, and direct shell use. It blocks common secret-exposure paths
before a supported tool runs, redacts supported tool output, and scans changed
files after mutations. It uses `gitleaks` and portable shell; it has no hosted
account, telemetry collector, or developer service.

It is a defense-in-depth boundary. Keep GitHub Secret Scanning, Push
Protection, review, and normal credential management in place. Agent Guard is
not a vault, DLP system, EDR, or credential rotator.

![Agent Guard in Claude Code: the agent's Bash `cat` and Read of a .env holding a private key are blocked, and the user's own `! cat .env` prints the key as [REDACTED] (shell integration enabled)](docs/demo.gif)

## Keep secrets out of Git

A key that lands in a commit lives in history long after you delete the file.
Agent Guard puts a gitleaks scan in front of the commit routes it hooks, so a
detected API key, token, or `.env` value is stopped before it enters history,
with CI behind it as a backstop:

| Who commits | What stops the leak |
| --- | --- |
| An agent in Claude Code or Codex | Before the agent's `git commit` or `git push` runs, the plugin scans the staged added lines and blocks the command on a secret-like value. It also refuses the options that skip the repository's own Git hooks or signing on those commands: `--no-verify`, `--no-gpg-sign`, `git commit -n`, their abbreviations, and a `core.hooksPath` set for the command. |
| Any local commit, yours or an agent's | Once installed, the [native pre-commit hook](docs/integrations.md#native-git-hook) scans the staged added lines after Git has staged everything the commit will include, and aborts the commit on a finding or when the scan cannot run. Git skips it for `git commit --no-verify`; the plugin refuses that flag for agents, and CI covers the rest. |
| Anyone, after a push | The [GitHub Action](docs/integrations.md#github-actions) scans the checked-out files of each push or pull request it runs on, as the repository backstop. |

The plugin scans what the commit would contain. That covers the index and also
the tracked changes Git stages by itself for `git commit -a`, `--patch`, or a
pathspec such as `git commit <path>`, `--include`, or `--only`, and the
untracked files that `--interactive` can add. When an argument is only known at
run time, such as `git commit $FLAGS`, or the same command runs `git add` first,
the plugin scans every tracked change and untracked file, including ignored
files after `git add -f`. Shell code the command line passes to `bash -c`,
`sh -c`, a here-string, `env -S`, or `eval` is checked like the command
itself, and so is the git command a git alias expands to, read from the
configuration that command would read. When that code, the git subcommand, the
alias, or the working directory is only known at run time, the plugin cannot
tell what the command commits, and the infrastructure policy below decides.
That includes a `!` shell alias, a guess `help.autoCorrect` may run, and an
alias that an earlier part of the same command line may have changed; for
these the open policy still scans the staged changes of the directory the hook
runs in.
Git behind common wrappers such as `timeout`, `sudo`, `doas`, `env`, `nice`,
`nohup`, `stdbuf`, `flock`, or `xargs` is followed to the git command. A commit
or push behind a command the plugin does not follow, such as `find -exec`,
`ssh host git push`, `watch`, `su -c`, or `fish -c`, still has `--no-verify`
refused, and otherwise goes to the infrastructure policy; the open policy still
scans the staged changes of the directory the hook runs in. A git command inside one
quoted argument of such a command, as in `ssh host 'git push'`, is not seen.

The plugin scans the files as they are when the command starts. If an earlier
part of the same command writes a file, or changes into another repository,
the plugin does not see the result, so install the native hook as well. The
push gate checks what is staged, not commits that already exist. A secret
committed outside these hooks is caught by CI while it is still in the
checked-out tree.

A scan that could not run is not treated as clean. In the Claude Code and Codex
plugins, a secret scan that could not run blocks by default: the tool call or
prompt is refused with what failed and how to fix it, and a Claude Code
`PostToolUse` hook also withholds the output it could not check, because
unscanned text that reaches the agent cannot be taken back.
`AGENT_GUARD_INFRA_FAILURE_MODE=open` warns and continues instead; the warning
names what is missing and repeats every 10 minutes while the problem lasts (see
[Configuration](docs/configuration.md)). Under `open`, when only gitleaks or
its config is unavailable, the PreToolUse protected-path and deny-pattern
checks still run and only their secret scan is skipped; the other hooks pass
without their checks. Infrastructure failures that are not a missing secret
scan, such as a `git commit` whose directory cannot be resolved, still warn
and continue by default. The native hook and the Action fail on an
unavailable scan regardless of that setting. A Claude Code check that times
out or crashes before it decides blocks the tool call in either mode (Claude
Code 2.1.295 and later).

Output masking does not mask on a credential-like key name alone. A field
whose value is an identifier that repeats the field name, as in a diff line
`credential: CredentialSchema,`, stays readable; a quoted string or a bare
value such as `password=hunter2` is still masked. Set
`AGENT_GUARD_KEY_NAME_REDACT=on` to mask those identifiers as well (see
[Configuration](docs/configuration.md#output-and-prompt-handling)).

A session marked as a review (`AGENT_GUARD_SESSION_ROLE=review` in its
environment, or a Claude Code agent whose type names a review) is kept out of
containers that other sessions own. There, a `docker`, `podman` or `nerdctl`
command that names a stack listed in
`$HOME/.config/agent-guard/protected-containers.txt`, or that runs a database
client through a container `exec`, is refused. Any other session is not
affected (see
[Configuration](docs/configuration.md#containers-other-sessions-own)).

## Choose your path

| I need to… | Start here |
| --- | --- |
| Install a Claude Code or Codex plugin, CLI, Git hook, or Action | [Installation](docs/installation.md) |
| Understand host coverage and configure an integration | [Integrations](docs/integrations.md) |
| Know which tool routes output masking reaches and how hosts differ | [Output masking coverage](docs/integrations.md#output-masking-coverage) |
| Verify a setup and understand what the result proves | [Verification](docs/verification.md) |
| Configure policy, PII, redaction, or infrastructure behavior | [Configuration](docs/configuration.md) |
| Deploy for a managed team or troubleshoot an environment | [Operations](docs/operations.md); the [Korean/Japanese deployment guide](https://agent-guard-guide.jaesoon.chatgpt.site/) is a supplementary, currently published walkthrough |

## Quick use

After installing a plugin, run its guided setup:

```text
# Claude Code
/agent-guard:setup-agent-guard

# Codex
$setup-agent-guard
```

The setup flow checks local dependencies and runs synthetic checks. It does not
prove that your current host tool route dispatches hooks; complete the harmless
live probes in [Verification](docs/verification.md) before relying on a plugin
boundary.

For a direct repository check:

```sh
agent-guard scan-working-tree
agent-guard scan-staged
agent-guard scan-path .
```

## Support log

Save the metadata-only local support log with one command:

```sh
agent-guard logs export --output agent-guard-support.jsonl
```

The parent directory must already exist. Agent Guard creates a new mode-0600
file and refuses to replace an existing file or symlink. Use the plugin-local
executable printed by the setup skill when a plugin-only installation does not
provide `agent-guard` on `PATH`. See [Support](SUPPORT.md) for what to submit.

## Requirements and scope

Supported platforms are macOS on arm64 (Apple silicon) and Linux on x64 and
arm64. Intel Mac (x86_64) is not supported: releases ship no Intel native
helper and are not tested on Intel, so an existing Intel install keeps working
through the shell/jq fallback. Runtime dependencies
are `sh`, `awk`, `git`, `jq`, and gitleaks 8.30 or newer. Windows is not
currently supported. One of `setsid` (from `util-linux` on Linux) or Perl is
also required to run the gitleaks version probe in its own process group.
`agent-guard doctor` reports a missing isolation tool with the install command
for your platform.

Release archives and Homebrew packages use a prebuilt Rust helper for literal
replacement, with checksum verification and shell fallback. Rust is not a
runtime dependency; detection, policy and host adapters remain in shell.
Git marketplace plugins remain source-only. See [installation](docs/installation.md)
for platform requirements, explicit shell selection and prebuilt helper use.

Default processing is local and ephemeral. Read [Privacy](PRIVACY.md) before
enabling an endpoint-backed PII provider. Read [Security](SECURITY.md) for
responsible disclosure and [Support](SUPPORT.md) for safe reports.

## Project documents

- [Privacy and data handling](PRIVACY.md)
- [Security policy](SECURITY.md)
- [Support](SUPPORT.md)
- [Third-party notices](THIRD_PARTY_NOTICES.md)
- [Changelog](CHANGELOG.md)
- [Known limitations](docs/integrations.md#limits-and-backstops)

If Agent Guard keeps a secret out of a transcript for you, you can
[sponsor its development](https://github.com/sponsors/JeongJaeSoon).
