use crate::common::*;
use crate::hooks::{hook_command, hook_event, key_block, Sandbox};
use serde_json::{json, Map, Value};
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;
use std::os::unix::process::ExitStatusExt;
use std::path::Path;

// What two runs of one build may differ in, and what is therefore left out of
// the comparison. Everything else is compared byte for byte.
const UNSTABLE: &[&str] = &[
    "audit events: run_id, time and duration_seconds, and the event file's name",
    "the CLI's cache files in the state directory (gitleaks-probe, gitleaks-clean, deny-path-regex): content, and in their names every run of digits and every run of 8 or more hexadecimal characters (times, file identities, hashes)",
    "the gitleaks helper's own state, which a call the native core defers after a scan may change too: the directory gitleaks-helper in the state directory and the <key>.sock, <key>.lock, <key>.spawn and <key>.unsupported entries in it (key: 20 lowercase hexadecimal characters); any other entry there is compared",
    "inside the repository's .git: content of the logs and the objects (the logs hold times; an object is named by its content), and the index beyond what git ls-files --stage -v lists (file times and sizes)",
    "the warning directory: the user number in its name, and a line of digits only in a marker (the time it was written)",
    "the scanner's hard link in the private gitleaks directory (home/.agent-guard/bin/gitleaks), checked instead to stay the scanner both sides share",
    "each side's own plugin root in output and in the helper stand-ins' record of calls, its logical and physical spellings each read as a placeholder; on a step where the candidate's native core started the helper client and then left the call to the CLI, that record holds the core's calls, which are the first of the baseline's in order and one for each time it started the client, then the baseline's calls",
    "in the helper stand-ins' record of calls, the one argument after --report-path when it names a file under the sandbox's TMPDIR (a mktemp name for the CLI, the run directory's report for the native core), read as a placeholder",
];

struct Side {
    cli: String,
    root: String,
    shell: Option<String>,
    // AGENT_GUARD_* settings only this side runs with (--baseline-env,
    // --candidate-env), such as an experimental path under comparison.
    env: Vec<(String, String)>,
}
/// One thing a step changed: a label safe to publish, the name compared, the
/// permission bits, and the bytes compared (empty where only the name is).
type Change = (&'static str, String, u32, Vec<u8>);
/// An entry of the sandbox: its permission bits and what it holds.
type Entry = (u32, Vec<u8>);
struct Outcome {
    status: i32,
    stdout: Vec<u8>,
    stderr: Vec<u8>,
    state: Vec<Change>,
    // The same without the helper's own entries (helper_entry), compared
    // instead when the native core ran a scan and then left the call to the CLI.
    state_helper_excused: Vec<Change>,
    // The lines the native hook core traced for this step (AGENT_GUARD_NATIVE_TRACE).
    native: Vec<String>,
    // What the step added to the helper stand-ins' record of calls (appended).
    calls: Vec<u8>,
}

/// Replace the corpus placeholders. The text of a case is never echoed.
fn expand(value: &Value, vars: &[(&str, String)]) -> Result<Value> {
    Ok(match value {
        Value::String(text) => {
            let mut text = text.clone();
            for (name, replacement) in vars {
                text = text.replace(name, replacement);
            }
            ensure(!text.contains("{{"), "unknown placeholder")?;
            Value::String(text)
        }
        Value::Array(items) => Value::Array(
            items
                .iter()
                .map(|item| expand(item, vars))
                .collect::<Result<_>>()?,
        ),
        Value::Object(fields) => {
            let mut out = Map::new();
            for (key, item) in fields {
                out.insert(key.clone(), expand(item, vars)?);
            }
            Value::Object(out)
        }
        other => other.clone(),
    })
}

/// A file name without the parts that change from run to run.
fn stable_name(path: &str) -> String {
    let mut out = String::new();
    let mut run = String::new();
    let flush = |run: &mut String, out: &mut String| {
        if !run.is_empty() && (run.len() >= 8 || run.chars().all(|c| c.is_ascii_digit())) {
            out.push('#');
        } else {
            out.push_str(run);
        }
        run.clear();
    };
    for c in path.chars() {
        if c.is_ascii_hexdigit() {
            run.push(c);
        } else {
            flush(&mut run, &mut out);
            out.push(c);
        }
    }
    flush(&mut run, &mut out);
    out
}

/// Every entry of the sandbox but the scanner directory: the repository,
/// home, state and temporary directories and anything left beside them. A
/// directory is an entry of its own (named with a trailing slash): an empty
/// one can be state, and so can its permissions. Anything that cannot be read fails the
/// comparison; only an entry that vanished meanwhile is skipped.
fn tree(base: &Path) -> Result<BTreeMap<String, Entry>> {
    use std::os::unix::fs::PermissionsExt;
    fn gone<T>(result: std::io::Result<T>) -> Result<Option<T>> {
        match result {
            Ok(value) => Ok(Some(value)),
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(None),
            Err(error) => Err(format!("cannot read the state a step left: {error}").into()),
        }
    }
    fn walk(dir: &Path, prefix: &str, out: &mut BTreeMap<String, Entry>) -> Result<()> {
        let Some(entries) = gone(std::fs::read_dir(dir))? else {
            return Ok(());
        };
        for entry in entries {
            let Some(entry) = gone(entry)? else { continue };
            let file_name = entry.file_name();
            let file_name = file_name.to_string_lossy();
            // The scanner directory both sides share is watched apart.
            if prefix.is_empty() && file_name == "bin" {
                continue;
            }
            let name = if prefix.is_empty() {
                file_name.to_string()
            } else {
                format!("{prefix}/{file_name}")
            };
            if name == PRIVATE_SCANNER {
                continue;
            }
            let Some(meta) = gone(std::fs::symlink_metadata(entry.path()))? else {
                continue;
            };
            // With the type bits: a socket, a FIFO and a file differ.
            let mode = meta.permissions().mode();
            let kind = meta.file_type();
            if kind.is_dir() {
                out.insert(format!("{name}/"), (mode, Vec::new()));
                walk(&entry.path(), &name, out)?;
            } else if kind.is_file() {
                if let Some(bytes) = gone(std::fs::read(entry.path()))? {
                    out.insert(name, (mode, bytes));
                }
            } else if kind.is_symlink() {
                if let Some(target) = gone(std::fs::read_link(entry.path()))? {
                    out.insert(
                        name,
                        (0, format!("link to {}", target.display()).into_bytes()),
                    );
                }
            } else {
                out.insert(name, (mode, b"not a regular file".to_vec()));
            }
        }
        Ok(())
    }
    let mut out = BTreeMap::new();
    walk(base, "", &mut out)?;
    Ok(out)
}

/// One entry of a directory: name, size, mode and modification time.
type Listed = (String, u64, u32, i64, i64);
/// The entries of the scanner directory with what a write would change.
fn scanner_directory(bin: &Path) -> Result<Vec<Listed>> {
    use std::os::unix::fs::MetadataExt;
    let mut entries = Vec::new();
    for entry in std::fs::read_dir(bin)? {
        let entry = entry?;
        let meta = std::fs::symlink_metadata(entry.path())?;
        entries.push((
            entry.file_name().to_string_lossy().to_string(),
            meta.len(),
            meta.mode(),
            meta.mtime(),
            meta.mtime_nsec(),
        ));
    }
    entries.sort();
    Ok(entries)
}

/// How one path is compared, and the label the report may show for it.
fn change(path: &str, entry: &Entry) -> Change {
    const CACHES: [&str; 3] = [
        "s/agent-guard/gitleaks-probe",
        "s/agent-guard/gitleaks-clean/",
        "s/agent-guard/deny-path-regex-",
    ];
    // The logs hold times; an object is named by its content.
    const GIT_VOLATILE: [&str; 2] = ["repo/.git/logs/", "repo/.git/objects/"];
    let (mode, bytes) = (entry.0, entry.1.as_slice());
    let directory = path.ends_with('/');
    let (dir, name) = path.rsplit_once('/').unwrap_or(("", path));
    let warning = path
        .strip_prefix("t/agent-guard-warnings-")
        .filter(|rest| rest.starts_with(|c: char| c.is_ascii_digit()));
    // An audit event, and each policy pack audit record, without its time and
    // the run it names.
    let timeless = || -> Vec<u8> {
        let lines: Vec<String> = String::from_utf8_lossy(bytes)
            .lines()
            .map(|line| match parse(line.as_bytes()) {
                Ok(Value::Object(mut event)) => {
                    for key in ["run_id", "time", "duration_seconds"] {
                        event.remove(key);
                    }
                    Value::Object(event).to_string()
                }
                _ => line.to_owned(),
            })
            .collect();
        lines.join("\n").into_bytes()
    };
    let (label, name, bytes): (&'static str, String, Vec<u8>) =
        if path.starts_with("s/") && name.starts_with("event-") {
            ("audit-event", format!("{dir}/event"), timeless())
        } else if path == "s/agent-guard/policy-audit.jsonl" {
            ("policy-audit", path.to_owned(), timeless())
        } else if CACHES.iter().any(|cache| path.starts_with(cache)) {
            ("cache", stable_name(path), Vec::new())
        } else if let Some(rest) = warning {
            // The warning directory is named for the user, and a marker in it
            // holds the time it was written on a line of its own.
            let lines: Vec<&[u8]> = bytes
                .split(|byte| *byte == b'\n')
                .map(|line| {
                    if !line.is_empty() && line.iter().all(u8::is_ascii_digit) {
                        b"#".as_slice()
                    } else {
                        line
                    }
                })
                .collect();
            let marker = rest.trim_start_matches(|c: char| c.is_ascii_digit());
            let label = if directory {
                "temporary-directory"
            } else {
                "temporary-file"
            };
            (
                label,
                format!("t/agent-guard-warnings-#{marker}"),
                lines.join(&b'\n'),
            )
        } else if path == "s/agent-guard/rundir-reap" {
            // A line per temp directory, led by the time it was last reaped.
            let lines: Vec<Vec<u8>> = bytes
                .split(|byte| *byte == b'\n')
                .map(|line| {
                    let digits = line.iter().take_while(|byte| byte.is_ascii_digit()).count();
                    if digits == 0 {
                        line.to_vec()
                    } else {
                        [b"#".as_slice(), &line[digits..]].concat()
                    }
                })
                .collect();
            ("state-file", path.to_owned(), lines.join(&b'\n'))
        } else if path.starts_with("repo/.git/") {
            let volatile = GIT_VOLATILE.iter().any(|prefix| path.starts_with(prefix));
            (
                "git-internal",
                path.to_owned(),
                if volatile { Vec::new() } else { bytes.to_vec() },
            )
        } else {
            // Everything else is compared as it is, name and content.
            let label = match (path.split('/').next().unwrap_or_default(), directory) {
                ("s", true) => "state-directory",
                ("s", false) => "state-file",
                ("t", true) => "temporary-directory",
                ("t", false) => "temporary-file",
                ("repo", _) => "repository-file",
                ("home", _) => "home-file",
                _ => "sandbox-file",
            };
            (label, path.to_owned(), bytes.to_vec())
        };
    (label, name, mode, bytes)
}

/// An AGENT_GUARD_* setting a case or a side may run with. No path but one
/// that names nothing: a path could move the CLI's writes out of the sandbox
/// both sides are rebuilt from.
fn setting_ok(key: &str, value: &str) -> bool {
    key.starts_with("AGENT_GUARD_")
        && (!value.contains('/')
            || value.starts_with("/nonexistent/") && !value.split('/').any(|part| part == ".."))
}

/// The sandbox as a step leaves it. The index is read as Git lists it: its
/// bytes hold file times, its entries (mode, object, stage, flags) do not.
fn snapshot(sandbox: &Sandbox) -> Result<BTreeMap<String, Entry>> {
    let mut entries = tree(&sandbox.base)?;
    if let Some(index) = entries.get_mut("repo/.git/index") {
        let command = ["git", "-C", &sandbox.repo, "ls-files", "--stage", "-v"].map(String::from);
        let mut env = sandbox.env();
        env.insert("GIT_OPTIONAL_LOCKS".into(), "0".into());
        let (_, out) = invoke_isolated(&command, b"", &env, None, 30.0)?;
        index.1 = [format!("{}\n", out.status).into_bytes(), out.stdout].concat();
    }
    Ok(entries)
}

/// Remove whatever a side left in the sandbox beside the scanner directory.
fn clear(base: &Path) -> Result<()> {
    for entry in std::fs::read_dir(base)? {
        let entry = entry?;
        if entry.file_name() == "bin" {
            continue;
        }
        if entry.file_type()?.is_dir() {
            remove_tree(&entry.path())?;
        } else {
            std::fs::remove_file(entry.path())?;
        }
    }
    Ok(())
}

/// The private gitleaks directory where the CLI and the core look without a
/// personal settings file, which would leave every call to the CLI.
const PRIVATE_DIRECTORY: &str = "home/.agent-guard/bin";
/// The scanner there: a hard link to the one both sides share.
const PRIVATE_SCANNER: &str = "home/.agent-guard/bin/gitleaks";
/// What a case's helper field installs in PRIVATE_DIRECTORY/gitleaks-helper:
/// the helper stand-in it names, or with sums-only no client.
const HELPER_KINDS: [(&str, Option<usize>); 4] = [
    ("listed", Some(0)),
    ("unlisted", Some(1)),
    ("not-executable", Some(2)),
    ("sums-only", None),
];
/// The SHA256SUMS an install records beside the helper client. The copy of the
/// plugin tests/native-hook-differential.sh runs pins these too
/// (tests/fixtures/native-hook-helper-pins.sha256). Neither the CLI nor the
/// core hashes an installed helper again, so they are not the stand-ins' own.
const HELPER_SUMS: &str = "2658e7f2883e26c06fe55452777e1bd15b1f5a5837e56b5abb9704b3f7127f10  agent-guard-gitleaks-helper\nd6a5269b6ecece749e2cca6539d5d5e28109fcb24f3cd5e3e25f9e94320a44a2  agent-guard-scan\n";

/// The gitleaks helper's own state (its socket directory and, per key, the
/// socket, lock, spawn and unsupported marks): the helper client the native
/// core runs may change it before the core defers, and the CLI then runs the
/// client again. Nothing else the helper or a step leaves is excused.
const HELPER_DIRECTORY: &str = "s/agent-guard/gitleaks-helper/";
/// The helper stand-ins' record of each call: arguments, environment and input.
const HELPER_CALLS: &str = "s/agent-guard/helper-calls";

/// What a step added to the record of calls; a record that did not grow from
/// what it held is marked and given whole.
fn appended(before: &BTreeMap<String, Entry>, after: &BTreeMap<String, Entry>) -> Vec<u8> {
    let old = before.get(HELPER_CALLS).map(|entry| entry.1.as_slice());
    match (old, after.get(HELPER_CALLS)) {
        (None, None) => Vec::new(),
        (_, None) => b"removed\n".to_vec(),
        (old, Some((_, new))) => match new.strip_prefix(old.unwrap_or_default()) {
            Some(added) => added.to_vec(),
            None => [b"rewritten\n".as_slice(), new].concat(),
        },
    }
}

fn helper_owned(path: &str) -> bool {
    match path.strip_prefix("s/agent-guard/gitleaks-helper/") {
        Some("") => true,
        Some(name) => name.split_once('.').is_some_and(|(key, kind)| {
            key.len() == 20
                && key
                    .bytes()
                    .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
                && ["sock", "lock", "spawn", "unsupported"].contains(&kind)
        }),
        None => false,
    }
}

/// A helper-owned entry in the shape the helper leaves it: its directory
/// private, the socket a socket, each mark a private regular file. Any other
/// type or mode there is compared.
fn helper_entry(path: &str, entry: &Entry) -> bool {
    helper_owned(path)
        && entry.0
            == if path.ends_with('/') {
                DIRECTORY | 0o700
            } else if path.ends_with(".sock") {
                SOCKET | 0o600
            } else {
                REGULAR | 0o600
            }
}

// The type bits of a mode, as POSIX numbers them.
const DIRECTORY: u32 = 0o040000;
const REGULAR: u32 = 0o100000;
const SOCKET: u32 = 0o140000;

/// The candidate's core started the helper client and then left the call to
/// the CLI, whose scan starts it again: only then may the helper's own
/// entries differ.
fn helper_ran(native: &[String]) -> bool {
    native.iter().any(|line| line == "helper")
        && native.last().is_some_and(|line| line.starts_with("defer "))
}

/// The candidate's record of helper calls after its core ran the helper
/// CORE_CALLS times and deferred: those calls, the first of the baseline's in
/// order (the core stops at the first scan that is not clean), then all of
/// the baseline's from the CLI.
fn core_then_cli(baseline: &[u8], candidate: &[u8], core_calls: usize) -> bool {
    let Some(core) = candidate.strip_suffix(baseline) else {
        return false;
    };
    let calls = |record: &[u8]| {
        record
            .split_inclusive(|b| *b == b'\n')
            .filter(|line| *line == b"call\n")
            .count()
    };
    core_calls > 0
        && core.starts_with(b"call\n")
        && baseline.starts_with(core)
        && calls(core) == core_calls
        && (core.len() == baseline.len() || baseline[core.len()..].starts_with(b"call\n"))
}

/// How the lines that decided a step read against the line the corpus marks.
#[derive(Debug, PartialEq)]
enum Traced {
    Expected,
    Late,
    Slow,
    Unexpected,
}

/// `defer late` where the corpus marks `allow`: writing the audit event is the
/// core's last step, after every check passed, and past its time for that it
/// leaves the call to the CLI. That is the runner's speed, not another
/// decision, and the step is still compared like any other the core deferred.
/// `defer scan-timeout` on such a step is the same slow runner: the scanner
/// outran its limit and the core handed the call to the CLI, which is still
/// compared. It is counted apart (Slow). Any other line is unexpected, the
/// deadline and the git timeout included. `untraced` marks a call the launcher
/// must not offer the core: any line the core traced is unexpected.
fn traced(expected: &str, decided: &[String]) -> Traced {
    if decided == [expected] || expected == "untraced" && decided.is_empty() {
        Traced::Expected
    } else if expected == "allow" && decided == ["defer late"] {
        Traced::Late
    } else if expected == "allow" && decided == ["defer scan-timeout"] {
        Traced::Slow
    } else {
        Traced::Unexpected
    }
}

fn compared_state(outcome: &Outcome, helper_ran: bool) -> &Vec<Change> {
    if helper_ran {
        &outcome.state_helper_excused
    } else {
        &outcome.state
    }
}

/// What one step changed, in a fixed order; with excuse, leaving out the
/// helper's own entries (helper_entry) where the entry before the step, if
/// any, and after it, if any, both have the helper's shape.
fn transition(
    before: &BTreeMap<String, Entry>,
    after: &BTreeMap<String, Entry>,
    excuse: bool,
) -> Vec<Change> {
    let shaped = |path: &str| {
        [before.get(path), after.get(path)]
            .into_iter()
            .flatten()
            .all(|entry| helper_entry(path, entry))
    };
    // And only while the directory is there after the step with the helper's
    // shape before and after: the helper uses no other and never removes it.
    let excused = |path: &str| {
        excuse && shaped(path) && after.contains_key(HELPER_DIRECTORY) && shaped(HELPER_DIRECTORY)
    };
    let mut out: Vec<Change> = after
        .iter()
        .filter(|(path, entry)| !excused(path) && before.get(*path) != Some(entry))
        .map(|(path, entry)| change(path, entry))
        .collect();
    for (path, _) in before
        .iter()
        .filter(|(path, _)| !excused(path) && !after.contains_key(*path))
    {
        out.push(("removed", change(path, &(0, Vec::new())).1, 0, Vec::new()));
    }
    out.sort();
    out
}

/// What a host reads from a plugin manifest. The command of an event that a
/// step ran is left out: it was compared by running it. Every other command
/// is compared as text, so a change this corpus did not exercise still shows.
fn dispatch(root: &str, host: &str, ran: &[(String, String)]) -> Result<Value> {
    let file = if host == "codex" {
        "hooks.json"
    } else {
        "hooks/hooks.json"
    };
    let mut manifest = read_json(Path::new(root).join(file))?;
    let events = manifest["hooks"]
        .as_object_mut()
        .ok_or("invalid plugin manifest")?;
    for (event, groups) in events {
        let groups = groups.as_array_mut().ok_or("invalid plugin manifest")?;
        // Only the first command of an event is run here.
        ensure(
            groups.len() == 1
                && groups[0]["hooks"]
                    .as_array()
                    .is_some_and(|hooks| hooks.len() == 1),
            format!("the {host} manifest has more than one command for {event}"),
        )?;
        if ran.iter().any(|(h, e)| h == host && e == event) {
            groups[0]["hooks"][0]
                .as_object_mut()
                .ok_or("invalid plugin manifest")?
                .remove("command");
        }
    }
    Ok(manifest)
}

/// A fixed word for what the host is told: never a value from the output.
fn decision(status: i32, stdout: &[u8]) -> String {
    if status < 0 {
        return format!("signal-{}", -status);
    }
    if status == 2 {
        return "block".into();
    }
    if status != 0 {
        return format!("exit-{status}");
    }
    if stdout.is_empty() {
        return "allow".into();
    }
    let Ok(value) = parse(stdout) else {
        return "text".into();
    };
    let specific = &value["hookSpecificOutput"];
    let mut labels = Vec::new();
    if value["decision"] == "block" {
        labels.push("block");
    }
    match specific["permissionDecision"].as_str() {
        Some("allow") => labels.push("permission-allow"),
        Some("deny") => labels.push("permission-deny"),
        Some("ask") => labels.push("permission-ask"),
        Some(_) => labels.push("permission-other"),
        None => {}
    }
    if value["continue"] == false {
        labels.push("stop");
    }
    for (key, label) in [
        ("updatedToolOutput", "rewrite-output"),
        ("updatedInput", "rewrite-input"),
        ("additionalContext", "context"),
    ] {
        if !specific[key].is_null() {
            labels.push(label);
        }
    }
    if !value["systemMessage"].is_null() {
        labels.push("message");
    }
    if labels.is_empty() {
        "json".into()
    } else {
        labels.join("+")
    }
}

/// A side's plugin root as a placeholder, its physical spelling first when it
/// differs; every < already there, in the text and in the roots alike, is
/// doubled, so no text reads as one.
fn own_root(bytes: &[u8], root: &str, physical: &str) -> Vec<u8> {
    let double = |bytes: &[u8]| replace(bytes, b"<", b"<<");
    let bytes = double(bytes);
    let bytes = if physical.is_empty() || physical == root {
        bytes
    } else {
        replace(&bytes, &double(physical.as_bytes()), b"<cli-root-p>")
    };
    replace(&bytes, &double(root.as_bytes()), b"<cli-root>")
}

/// What an answered call counts under (--native-allow): its tool before the
/// tool runs, PostToolUse:<tool> after it, and its event when it names no tool
/// (a prompt).
fn allow_key(input: &Value) -> String {
    match (
        input["hook_event_name"].as_str(),
        input["tool_name"].as_str(),
    ) {
        (Some("PostToolUse"), Some(tool)) => format!("PostToolUse:{tool}"),
        (_, Some(tool)) => tool.to_owned(),
        (Some(event), None) => event.to_owned(),
        (None, None) => "other".to_owned(),
    }
}

/// The argument after --report-path in a record of calls, when it names a file
/// under the sandbox's TMPDIR, as a placeholder: the CLI's report is a mktemp
/// name, the native core's a file of its own run directory. Any other
/// argument, and a report anywhere else, is compared as it is. Applied after
/// own_root, so the text holds no single < to read as the placeholder.
fn report_path_placeholder(calls: &[u8], tmpdir: &str) -> Vec<u8> {
    let prefix = format!("  arg {}/", tmpdir.replace('<', "<<"));
    let mut out = Vec::with_capacity(calls.len());
    let mut after_flag = false;
    for line in calls.split_inclusive(|b| *b == b'\n') {
        if after_flag && line.starts_with(prefix.as_bytes()) && line.ends_with(b"\n") {
            out.extend_from_slice(b"  arg <report-path>\n");
        } else {
            out.extend_from_slice(line);
        }
        after_flag = line == b"  arg --report-path\n";
    }
    out
}

fn replace(bytes: &[u8], from: &[u8], to: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i..].starts_with(from) {
            out.extend_from_slice(to);
            i += from.len();
        } else {
            out.push(bytes[i]);
            i += 1;
        }
    }
    out
}

/// Equality, sizes and the first differing offset: never the bytes.
fn compared(a: &[u8], b: &[u8]) -> Value {
    let first = a
        .iter()
        .zip(b)
        .position(|(x, y)| x != y)
        .or((a.len() != b.len()).then(|| a.len().min(b.len())));
    json!({"equal": a == b, "bytes": [a.len(), b.len()], "first_difference": first})
}

const CORPUS: &str = "tests/fixtures/cli-differential.json";

/// The report of a comparison that could not start or finish says so; an
/// earlier report at the same path never outlives a failed run.
pub fn differential(args: &Args) -> Result<()> {
    use std::os::unix::fs::MetadataExt;
    let out_path = std::path::PathBuf::from(args.get("--out")?);
    // The report never replaces a file the comparison reads.
    let identity = |path: &Path| std::fs::metadata(path).ok().map(|m| (m.dev(), m.ino()));
    if let Some(out) = identity(&out_path) {
        let mut inputs: Vec<String> = [
            "--baseline",
            "--candidate",
            "--scanner",
            "--corpus",
            "--baseline-shell",
            "--candidate-shell",
        ]
        .iter()
        .filter_map(|option| args.get(option).ok())
        .collect();
        inputs.extend(
            root()
                .ok()
                .map(|root| root.join(CORPUS).display().to_string()),
        );
        inputs.extend(version(&["sh", "-c", "command -v gitleaks"]).ok());
        // The code modules either CLI sources are read too.
        for option in ["--baseline", "--candidate"] {
            if let Some(sources) = args
                .get(option)
                .ok()
                .and_then(|cli| cli_sources(Path::new(&cli)).ok())
            {
                inputs.extend(sources.iter().map(|path| path.display().to_string()));
            }
        }
        ensure(
            !inputs
                .iter()
                .any(|input| identity(Path::new(input)) == Some(out)),
            "--out names a file the comparison reads",
        )?;
    }
    match std::fs::remove_file(&out_path) {
        Err(error) if error.kind() != std::io::ErrorKind::NotFound => return Err(error.into()),
        _ => {}
    }
    if let Some(parent) = out_path.parent().filter(|p| !p.as_os_str().is_empty()) {
        std::fs::create_dir_all(parent)?;
    }
    let result = compare(args, &out_path);
    if let (Err(error), false) = (&result, out_path.exists()) {
        write_json(
            &out_path,
            &json!({"tool": "cli-differential", "complete": false, "aborted": {"case": null, "error": error.to_string()}}),
        )?;
    }
    result
}

/// The commands a report may name; any other first argument is "other".
const COMMANDS: [&str; 12] = [
    "hook-pre-tool",
    "hook-post-tool",
    "hook-post-tool-failure",
    "hook-stop",
    "hook-user-prompt",
    "hook-session-start",
    "scan-staged",
    "scan-working-tree",
    "scan-path",
    "exec",
    "pii-filter",
    "version",
];

fn compare(args: &Args, out_path: &Path) -> Result<()> {
    let timeout: f64 = args.opt("--timeout", "60").parse()?;
    ensure(
        timeout.is_finite() && timeout > 0.0,
        "timeout must be positive",
    )?;
    let entry = args.opt("--entry", "direct");
    ensure(
        ["direct", "manifest"].contains(&entry.as_str()),
        "entry must be direct or manifest",
    )?;
    let manifest = entry == "manifest";
    let side = |name: &str| -> Result<Side> {
        let cli = absolute(args.get(&format!("--{name}"))?)?;
        let root = Path::new(&cli)
            .parent()
            .and_then(Path::parent)
            .ok_or("the CLI has no plugin root")?
            .display()
            .to_string();
        let shell = args.get(&format!("--{name}-shell")).ok();
        ensure(
            !manifest || shell.is_none(),
            "a manifest command chooses its own shell",
        )?;
        let mut env = Vec::new();
        for setting in args.all(&format!("--{name}-env")) {
            let (key, value) = setting
                .split_once('=')
                .filter(|(key, value)| setting_ok(key, value))
                .ok_or(
                    "a side setting is AGENT_GUARD_NAME=VALUE, with no path but /nonexistent/",
                )?;
            ensure(
                key != "AGENT_GUARD_NATIVE_TRACE",
                "the native trace is the harness's own file (--candidate-native)",
            )?;
            env.push((key.to_owned(), value.to_owned()));
        }
        Ok(Side {
            cli,
            root,
            shell,
            env,
        })
    };
    let mut sides = [side("baseline")?, side("candidate")?];
    // --candidate-native: the candidate runs the native hook core, which traces
    // each call into a file only this run owns, outside the compared sandbox.
    let native = args.flag("--candidate-native");
    let trace_dir = tempfile::tempdir()?;
    if native {
        sides[1]
            .env
            .push(("AGENT_GUARD_NATIVE_HOOKS".into(), "on".into()));
        sides[1].env.push((
            "AGENT_GUARD_NATIVE_TRACE".into(),
            trace_dir.path().join("trace").display().to_string(),
        ));
    }
    // Every other side runs the CLI alone, since the launcher offers a call
    // to an installed core by default; a side's own setting comes later.
    for (index, side) in sides.iter_mut().enumerate() {
        if !(native && index == 1) {
            side.env
                .insert(0, ("AGENT_GUARD_NATIVE_HOOKS".into(), "off".into()));
        }
    }
    let scanner = absolute(args.opt(
        "--scanner",
        version(&["sh", "-c", "command -v gitleaks"]).unwrap_or_default(),
    ))?;
    let corpus_path = match args.get("--corpus") {
        Ok(path) => path,
        Err(_) => root()?.join(CORPUS).display().to_string(),
    };
    let corpus = read_json(&corpus_path)?;
    let selected = args.all("--case");
    // The locale every hook runs in; without the option they get none. One
    // this system lacks would leave both sides in the C locale without a
    // word, so the name has to be one that `locale -a` lists.
    let locale = match args.get("--locale") {
        Ok(name) => {
            ensure(
                !name.is_empty()
                    && name
                        .chars()
                        .all(|c| c.is_ascii_alphanumeric() || "_.@-".contains(c)),
                "locale must be a locale name",
            )?;
            // The name this system lists is the one a hook gets: another
            // spelling can pass here and still not be a locale to the C library.
            let plain = |name: &str| name.to_ascii_lowercase().replace('-', "");
            let installed = version(&["locale", "-a"])?
                .lines()
                .find(|listed| plain(listed) == plain(&name))
                .map(str::to_owned)
                .ok_or(format!("this system has no locale {name}"))?;
            Some(installed)
        }
        Err(_) => None,
    };

    let sandbox = Sandbox::new()?;
    eprintln!("sandbox {}", sandbox.base.display());
    // Outside the directories a reset rebuilds, so both sides run one file.
    let bin = sandbox.base.join("bin");
    std::fs::create_dir(&bin)?;
    std::fs::copy(&scanner, bin.join("gitleaks"))?;
    // Stand-ins for the gitleaks helper client a case installs (HELPER_KINDS):
    // each records a call in a file of the
    // helper's state directory, then runs the gitleaks it was given. The
    // listed one writes a file the helper owns; the unlisted one a file it
    // does not, which a comparison must show; the last cannot be run.
    let mut stubs = Vec::new();
    for (name, file, mode) in [
        ("helper-listed", "0123456789abcdef0123.spawn", 0o755),
        ("helper-unlisted", "other", 0o755),
        ("helper-not-executable", "0123456789abcdef0123.spawn", 0o644),
    ] {
        use std::os::unix::fs::PermissionsExt;
        let path = bin.join(name);
        let calls = sandbox.base.join(HELPER_CALLS).display().to_string();
        ensure(
            !calls.contains(['\'', '\\']),
            "the sandbox path cannot be written into the helper stand-in",
        )?;
        std::fs::write(
            &path,
            HELPER_STUB
                .replace("{FILE}", file)
                .replace("{CALLS}", &calls),
        )?;
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(mode))?;
        stubs.push(path.display().to_string());
    }
    let installed = scanner_directory(&bin)?;
    // Asked before any step: a side may leave no repository to ask from.
    let scanner_version =
        sandbox.version(&[&bin.join("gitleaks").display().to_string(), "version"])?;
    let digest = |label: &str| format!("{:x}", Sha256::digest(label));
    let filler = |length: usize| -> String {
        "plain words of a long note
"
        .chars()
        .cycle()
        .take(length)
        .collect()
    };
    let vars = [
        ("{{REPO}}", sandbox.repo.clone()),
        ("{{KEY_BLOCK}}", key_block()),
        (
            "{{TOKEN}}",
            format!("{}{}", "ghp_", &digest("synthetic token")[..36]),
        ),
        ("{{HEX}}", digest("synthetic value")[..40].to_owned()),
        // Long plain texts of an exact length, for the size limits of a hook input.
        ("{{TEXT_65536}}", filler(65536)),
        ("{{TEXT_65537}}", filler(65537)),
        ("{{TEXT_250000}}", filler(250_000)),
        ("{{TEXT_270000}}", filler(270_000)),
    ];
    // The whole corpus is checked before anything runs.
    let mut cases = Vec::new();
    for case in corpus.as_array().ok_or("the corpus is not an array")? {
        let name = case["name"].as_str().ok_or("a case has no name")?;
        let invalid = |what: &str| format!("case {name}: {what}");
        let case = expand(case, &vars).map_err(|error| invalid(&error.to_string()))?;
        ensure(
            ["claude", "codex"].contains(&case["host"].as_str().unwrap_or("claude")),
            invalid("unknown host"),
        )?;
        let steps = case["steps"].as_array().filter(|steps| !steps.is_empty());
        for step in steps.ok_or_else(|| invalid("no steps"))? {
            let args = step["args"].as_array().filter(|args| !args.is_empty());
            ensure(
                args.is_some_and(|args| args.iter().all(Value::is_string))
                    && (step["stdin"].is_string() != step.get("input").is_some()),
                invalid("a step needs args and either input or stdin"),
            )?;
            ensure(
                step.get("deny").is_none_or(|deny| {
                    deny.is_boolean()
                        || deny.as_str().is_some_and(|reason| {
                            !reason.is_empty() && reason.bytes().all(|b| b.is_ascii_graphic())
                        })
                }),
                invalid("deny is true, false or the reason the native core defers"),
            )?;
            ensure(
                step.get("native").is_none_or(|native| {
                    native.as_str().is_some_and(|line| {
                        !line.is_empty() && line.bytes().all(|b| b.is_ascii_graphic() || b == b' ')
                    })
                }),
                invalid("native is the line the native core traces: allow or defer REASON"),
            )?;
        }
        for (field, key_ok) in [("env", true), ("settings", true), ("files", false)] {
            let fields = case.get(field).map(|v| v.as_object().ok_or(()));
            let ok = match fields {
                None => true,
                Some(Err(())) => false,
                Some(Ok(fields)) => fields.iter().all(|(key, value)| {
                    value.is_string()
                        && if key_ok {
                            let value = value.as_str().unwrap_or_default();
                            setting_ok(key, value)
                        } else {
                            !key.starts_with('/') && !key.split('/').any(|part| part == "..")
                        }
                }),
            };
            ensure(ok, invalid(&format!("invalid {field}")))?;
        }
        ensure(
            case.get("helper")
                .is_none_or(|helper| HELPER_KINDS.iter().any(|(kind, _)| helper == kind)),
            invalid("helper is listed, unlisted, not-executable or sums-only"),
        )?;
        if selected.is_empty() || selected.iter().any(|s| s == name) {
            cases.push(case);
        }
    }
    for name in &selected {
        ensure(
            cases.iter().any(|case| case["name"] == name.as_str()),
            format!("unknown case: {name}"),
        )?;
    }
    ensure(!cases.is_empty(), "the corpus has no case")?;
    let run_case = |case: &Value, side: &Side| -> Result<Vec<Outcome>> {
        clear(&sandbox.base)?;
        sandbox.reset()?;
        let private = sandbox.base.join(PRIVATE_DIRECTORY);
        {
            use std::os::unix::fs::DirBuilderExt;
            std::fs::DirBuilder::new()
                .recursive(true)
                .mode(0o700)
                .create(&private)?;
            std::fs::hard_link(bin.join("gitleaks"), sandbox.base.join(PRIVATE_SCANNER))?;
            if let Some(kind) = case["helper"].as_str() {
                // Where setup --install-gitleaks-helper puts the warm helper.
                let helper = private.join("gitleaks-helper");
                std::fs::DirBuilder::new().mode(0o700).create(&helper)?;
                std::fs::write(helper.join("SHA256SUMS"), HELPER_SUMS)?;
                let index = HELPER_KINDS
                    .iter()
                    .find(|(name, _)| *name == kind)
                    .and_then(|k| k.1);
                if let Some(index) = index {
                    std::fs::copy(&stubs[index], helper.join("agent-guard-scan"))?;
                }
            }
        }
        let private_installed = scanner_directory(&private)?;
        let repo = Path::new(&sandbox.repo);
        if let Some(files) = case["files"].as_object() {
            for (path, content) in files {
                let path = repo.join(path);
                std::fs::create_dir_all(path.parent().ok_or("invalid file path")?)?;
                std::fs::write(path, content.as_str().unwrap_or_default())?;
            }
        }
        if case["stage"] == true {
            sandbox.git(&["add", "-A"])?;
        }
        let host = case["host"].as_str().unwrap_or("claude");
        let mut outcomes = Vec::new();
        for step in case["steps"].as_array().unwrap() {
            let args: Vec<String> = step["args"]
                .as_array()
                .unwrap()
                .iter()
                .map(|arg| arg.as_str().unwrap().to_owned())
                .collect();
            let mut env = sandbox.env();
            // No locale of the caller's reaches a hook: the option sets the only one.
            env.retain(|name, _| name != "LANG" && !name.starts_with("LC_"));
            if let Some(locale) = &locale {
                env.insert("LC_ALL".into(), locale.clone());
            }
            env.insert(
                "XDG_STATE_HOME".into(),
                sandbox.base.join("s").display().to_string(),
            );
            // settings are the personal settings file's, and the environment's
            // too for a CLI from before the file; env is the environment alone.
            for field in ["settings", "env"] {
                if let Some(extra) = case[field].as_object() {
                    for (name, value) in extra {
                        env.insert(name.clone(), value.as_str().unwrap_or_default().to_owned());
                    }
                }
            }
            for (name, value) in &side.env {
                env.insert(name.clone(), value.clone());
            }
            // A case without settings keeps the file a step of its own wrote.
            if let Some(settings) = case["settings"].as_object() {
                let mut personal = env.clone();
                personal.retain(|name, _| settings.contains_key(name));
                personal_settings(&mut personal, &sandbox.base.join("home"))?;
            }
            let trace = side
                .env
                .iter()
                .find(|(name, _)| name == "AGENT_GUARD_NATIVE_TRACE")
                .map(|(_, path)| std::path::PathBuf::from(path));
            if let Some(trace) = &trace {
                match std::fs::remove_file(trace) {
                    Err(error) if error.kind() != std::io::ErrorKind::NotFound => {
                        return Err(error.into())
                    }
                    _ => {}
                }
            }
            let mut command = if args.len() == 1 && args[0].starts_with("hook-") {
                hook_command(&side.cli, manifest, host, &args[0], &mut env)?
            } else {
                env.insert("AGENT_GUARD_HOOK_HOST".into(), host.into());
                let mut command = vec![side.cli.clone()];
                command.extend(args);
                command
            };
            if let Some(shell) = &side.shell {
                command.insert(0, shell.clone());
            }
            let input = match step["stdin"].as_str() {
                Some(text) => text.as_bytes().to_vec(),
                None => serde_json::to_vec(&step["input"])?,
            };
            let mut before = snapshot(&sandbox)?;
            let (_, out) = invoke_isolated(&command, &input, &env, Some(repo), timeout)?;
            let mut after = snapshot(&sandbox)?;
            // The record of calls is compared call by call; as state, only
            // its mode and whether it is there.
            let calls = appended(&before, &after);
            for entries in [&mut before, &mut after] {
                if let Some(entry) = entries.get_mut(HELPER_CALLS) {
                    entry.1.clear();
                }
            }
            let state = transition(&before, &after, false);
            let state_helper_excused = transition(&before, &after, true);
            // The scanner is shared by both sides and every case.
            ensure(
                scanner_directory(&bin)? == installed,
                "a build changed the scanner directory, which no hook writes to",
            )?;
            ensure(
                same_file(&bin.join("gitleaks"), &sandbox.base.join(PRIVATE_SCANNER))
                    && scanner_directory(&private)? == private_installed,
                "a step changed the private gitleaks directory, which no hook writes to",
            )?;
            let physical = std::fs::canonicalize(&side.root)
                .map(|path| path.display().to_string())
                .unwrap_or_default();
            let own = |bytes: &[u8]| own_root(bytes, &side.root, &physical);
            // The sandbox's own TMPDIR, whatever a case sets.
            let tmpdir = sandbox.base.join("t").display().to_string();
            let native = match &trace {
                Some(trace) => std::fs::read_to_string(trace)
                    .unwrap_or_default()
                    .lines()
                    .map(str::to_owned)
                    .collect(),
                None => Vec::new(),
            };
            outcomes.push(Outcome {
                // A signal is its negative number: never a status a program exits with.
                status: out
                    .status
                    .code()
                    .unwrap_or_else(|| -out.status.signal().unwrap_or(0)),
                stdout: own(&out.stdout),
                stderr: own(&out.stderr),
                state,
                state_helper_excused,
                native,
                calls: report_path_placeholder(&own(&calls), &tmpdir),
            });
        }
        Ok(outcomes)
    };

    let mut rows = Vec::new();
    let mut different = Vec::new();
    // Steps the candidate's native core answered, and the reasons it deferred.
    let mut native_allow = 0;
    let mut native_defer: BTreeMap<String, usize> = BTreeMap::new();
    // Steps the baseline blocked on a deny-read-paths match, and what the
    // candidate's native core did with each: every one must be deferred.
    let mut deny_steps = 0;
    let mut deny_deferred = 0;
    let mut deny_decided = 0;
    let mut deny_untraced = 0;
    // Steps the corpus marks "deny": the baseline must block each on a deny
    // match, so a rule or fixture that stops matching fails instead of
    // dropping out of the counts above.
    let mut expected_deny = 0;
    let mut deny_missed = 0;
    let mut deny_unchecked = 0;
    let mut deny_reasons: BTreeMap<String, usize> = BTreeMap::new();
    // Steps the corpus marks "native" with the line the core must trace, and
    // those where it traced another.
    let mut native_expected = 0;
    let mut native_unexpected = 0;
    // And those marked allow where the core ran out of time instead (traced).
    let mut native_late = 0;
    let mut late_cases: Vec<&str> = Vec::new();
    // And those marked allow where the scan timed out (defer scan-timeout).
    let mut native_slow = 0;
    let mut slow_cases: Vec<&str> = Vec::new();
    // Calls the core answered, by tool, and those the baseline did not pass
    // cleanly (any status but 0, or any output): an answer is only ever a
    // silent pass.
    let mut allow_by_tool: BTreeMap<String, usize> = BTreeMap::new();
    let mut allowed_unclean = 0;
    // A step that cannot run ends the comparison; the report then says it is
    // incomplete instead of leaving an earlier result in place.
    let mut aborted = Value::Null;
    for case in &cases {
        let name = case["name"].as_str().unwrap();
        let both = run_case(case, &sides[0])
            .and_then(|baseline| Ok((baseline, run_case(case, &sides[1])?)));
        let (baseline, candidate) = match both {
            Ok(both) => both,
            Err(error) => {
                eprintln!("ABORTED {name}");
                aborted = json!({"case": name, "error": error.to_string()});
                break;
            }
        };
        let mut steps = Vec::new();
        let mut equal = true;
        for (index, (a, b)) in baseline.iter().zip(&candidate).enumerate() {
            let decisions = [decision(a.status, &a.stdout), decision(b.status, &b.stdout)];
            // The lines that decided, without the mark of a helper start.
            let decided: Vec<String> = b
                .native
                .iter()
                .filter(|line| *line != "helper")
                .cloned()
                .collect();
            let helper_ran = helper_ran(&b.native);
            let labels = |o: &Outcome| {
                let mut counts = BTreeMap::new();
                for (label, _, _, _) in compared_state(o, helper_ran) {
                    *counts.entry(*label).or_insert(0) += 1;
                }
                json!(counts)
            };
            // After the candidate's core called the helper, the CLI did too:
            // the core's calls are the first of the CLI's.
            let calls_equal = if helper_ran {
                let core_calls = b.native.iter().filter(|line| *line == "helper").count();
                core_then_cli(&a.calls, &b.calls, core_calls)
            } else {
                a.calls == b.calls
            };
            let same = calls_equal
                && a.status == b.status
                && a.stdout == b.stdout
                && a.stderr == b.stderr
                && compared_state(a, helper_ran) == compared_state(b, helper_ran);
            equal &= same;
            let matched = a.status == 2 && DENY_MATCH.iter().any(|mark| contains(&a.stderr, mark));
            // true: the native core reaches its protected-path check and
            // defers there (read-deny); a string names an earlier reason.
            let expected = match &case["steps"][index]["deny"] {
                Value::Bool(true) => Some("read-deny"),
                Value::String(reason) => Some(reason.as_str()),
                _ => None,
            };
            if let Some(reason) = expected {
                expected_deny += 1;
                deny_missed += usize::from(!matched);
                if native {
                    if decided == [format!("defer {reason}")] {
                        *deny_reasons.entry(reason.to_owned()).or_insert(0) += 1;
                    } else {
                        deny_unchecked += 1;
                    }
                }
            }
            if matched {
                deny_steps += 1;
                if decided.is_empty() {
                    deny_untraced += 1;
                } else if decided.iter().all(|line| line.starts_with("defer ")) {
                    deny_deferred += 1;
                } else {
                    deny_decided += 1;
                }
            }
            if let Some(line) = case["steps"][index]["native"].as_str() {
                native_expected += 1;
                match traced(line, &decided) {
                    Traced::Expected => {}
                    Traced::Late => {
                        native_late += 1;
                        if !late_cases.contains(&name) {
                            late_cases.push(name);
                        }
                    }
                    // A call the baseline blocked on a deny match is never
                    // excused by the runner's speed.
                    Traced::Slow if !matched => {
                        native_slow += 1;
                        if !slow_cases.contains(&name) {
                            slow_cases.push(name);
                        }
                    }
                    Traced::Slow | Traced::Unexpected => native_unexpected += 1,
                }
            }
            if decided.iter().any(|line| line == "allow") {
                let input = &case["steps"][index]["input"];
                *allow_by_tool.entry(allow_key(input)).or_insert(0) += 1;
                allowed_unclean +=
                    usize::from(a.status != 0 || !a.stdout.is_empty() || !a.stderr.is_empty());
            }
            for line in &decided {
                match line.strip_prefix("defer ") {
                    Some(reason) => *native_defer.entry(reason.to_owned()).or_insert(0) += 1,
                    None if line == "allow" => native_allow += 1,
                    None => *native_defer.entry(format!("unknown: {line}")).or_insert(0) += 1,
                }
            }
            // The changes one side made and the other did not.
            let only = |own: &Outcome, other: &Outcome| -> Vec<Change> {
                compared_state(own, helper_ran)
                    .iter()
                    .filter(|c| !compared_state(other, helper_ran).contains(c))
                    .cloned()
                    .collect()
            };
            let only = [only(a, b), only(b, a)];
            if args.flag("--names") {
                // Names can hold a session identifier: standard error only,
                // and only when asked, for a synthetic corpus.
                for (side, changes) in ["baseline", "candidate"].iter().zip(&only) {
                    for (label, name, _, _) in changes {
                        eprintln!("  only {side}: {label} {name}");
                    }
                }
            }
            let count = |changes: &[Change]| {
                let mut counts = BTreeMap::new();
                for (label, _, _, _) in changes {
                    *counts.entry(*label).or_insert(0) += 1;
                }
                json!(counts)
            };
            steps.push(json!({
                "command": COMMANDS
                    .iter()
                    .find(|known| case["steps"][index]["args"][0] == **known)
                    .unwrap_or(&"other"),
                "equal": same,
                "status": [a.status, b.status],
                "decision": decisions,
                "stdout": compared(&a.stdout, &b.stdout),
                "stderr": compared(&a.stderr, &b.stderr),
                "state": {
                    "equal": compared_state(a, helper_ran) == compared_state(b, helper_ran),
                    "helper_excused": helper_ran,
                    "changes": {"baseline": labels(a), "candidate": labels(b)},
                    // Each side's changes the other lacks, and whether every
                    // one is in the helper's directory: a fixed name, no session's.
                    "differing": {
                        "baseline": count(&only[0]),
                        "candidate": count(&only[1]),
                        "in_helper_directory": only.iter().flatten().all(|(_, name, _, _)| {
                            name.starts_with(HELPER_DIRECTORY)
                        }),
                    },
                },
                "calls": {"equal": calls_equal},
                "native": [a.native, b.native],
            }));
        }
        eprintln!("{} {name}", if equal { "same" } else { "DIFFERENT" });
        if !equal {
            different.push(name);
        }
        rows.push(json!({"name": name, "host": case["host"].as_str().unwrap_or("claude"), "equal": equal, "steps": steps}));
    }
    // Manifest commands a step ran were compared by running them; the rest
    // of each manifest, the other commands included, is compared as text.
    let mut commands_run = Vec::new();
    if manifest && aborted.is_null() {
        let mut ran: Vec<(String, String)> = Vec::new();
        for case in &cases {
            let host = case["host"].as_str().unwrap_or("claude");
            for step in case["steps"].as_array().unwrap() {
                let args = step["args"].as_array().unwrap();
                if let (1, Some(event)) = (args.len(), args[0].as_str().and_then(hook_event)) {
                    if !ran.iter().any(|(h, e)| h == host && e == event) {
                        ran.push((host.to_owned(), event.to_owned()));
                    }
                }
            }
        }
        for (host, name) in [
            ("claude", "manifest-dispatch-claude"),
            ("codex", "manifest-dispatch-codex"),
        ] {
            if dispatch(&sides[0].root, host, &ran)? != dispatch(&sides[1].root, host, &ran)? {
                eprintln!("DIFFERENT {name}");
                different.push(name);
            }
        }
        commands_run = ran
            .iter()
            .map(|(host, event)| format!("{host} {event}"))
            .collect();
        commands_run.sort();
    }
    let describe = |side: &Side| -> Result<Value> {
        let settings: Vec<&String> = side.env.iter().map(|(name, _)| name).collect();
        // A module that cannot be read is named in the report, not a lost report.
        let sha256 =
            cli_digest(Path::new(&side.cli)).unwrap_or_else(|error| format!("unreadable: {error}"));
        Ok(json!({"sha256": sha256, "shell": side.shell, "settings": settings}))
    };
    let report = json!({
        "tool": "cli-differential",
        "platform": version(&["uname", "-a"])?,
        "entry": entry,
        "locale": locale,
        "baseline": describe(&sides[0])?,
        "candidate": describe(&sides[1])?,
        "scanner_version": scanner_version,
        "scanner_sha256": hash(bin.join("gitleaks"))?,
        "corpus_sha256": hash(&corpus_path)?,
        "compared": "exit status, decision, standard output and standard error byte for byte, audit events and the files each step left",
        "not_compared": UNSTABLE,
        "manifest_commands_run": commands_run,
        "case_count": rows.len(),
        "complete": aborted.is_null(),
        "aborted": aborted,
        "differences": different.len(),
        "different_cases": different,
        "native": {"allow": native_allow, "allow_by_tool": allow_by_tool, "allowed_unclean": allowed_unclean, "defer": native_defer},
        "native_expected": {"steps": native_expected, "unexpected": native_unexpected},
        "native_late": {"steps": native_late, "cases": late_cases},
        "native_slow": {"steps": native_slow, "cases": slow_cases},
        "native_on_deny_matches": {"steps": deny_steps, "deferred": deny_deferred, "decided": deny_decided, "untraced": deny_untraced},
        "expected_deny": {"steps": expected_deny, "missed": deny_missed, "not_deferred_as_expected": deny_unchecked, "native_reasons": deny_reasons},
    });
    // The report is stored first: a closed standard output must not lose it.
    let mut full = report.clone();
    full["cases"] = json!(rows);
    write_json(out_path, &full)?;
    {
        use std::io::Write;
        let mut text = serde_json::to_string_pretty(&report)?;
        text.push('\n');
        let _ = std::io::stdout().write_all(text.as_bytes());
    }
    ensure(
        report["complete"] == true,
        "the comparison did not finish; see aborted",
    )?;
    ensure(
        report["differences"] == 0,
        "the two builds differ; see different_cases",
    )?;
    ensure(
        deny_missed == 0,
        "a step the corpus marks deny was not blocked on a deny match by the baseline",
    )?;
    if native {
        ensure(
            deny_unchecked == 0,
            "the native core did not defer a step the corpus marks deny for the reason it names",
        )?;
        ensure(
            deny_decided == 0,
            "the native core answered a call the baseline blocked on a deny-read-paths match",
        )?;
        // A core that never ran (missing, wrong checksum, no trace) would
        // pass every comparison above by falling back each time.
        ensure(
            native_allow > 0,
            "the native core answered no call; it may not have run",
        )?;
        ensure(
            deny_untraced == 0,
            "a call the baseline blocked on a deny match left no native trace",
        )?;
        ensure(
            allowed_unclean == 0,
            "the native core answered a call the baseline did not pass silently",
        )?;
        ensure(
            native_unexpected == 0,
            "the native core traced another line than a step marks native",
        )?;
        // Each tool named must have been answered at least once: a corpus
        // where only Read is answered must not pass for Write.
        for tool in args.all("--native-allow") {
            ensure(
                allow_by_tool.get(&tool).is_some_and(|n| *n > 0),
                format!("the native core answered no {tool} call"),
            )?;
        }
    }
    Ok(())
}

/// The helper client stand-in: each call in the record of calls ({CALLS},
/// HELPER_CALLS in the sandbox), then a line in {FILE} of the helper's
/// directory, then the given gitleaks scans. Perl, not a shell: a shell would change the
/// environment it records before reading it.
const HELPER_STUB: &str = r#"#!/usr/bin/perl
# A call is each argument, each environment variable with its value (PWD's,
# the run directory, a fresh name each run, left out) and the bytes on
# standard input, one line each with backslash and newline escaped. The
# harness reads each side's plugin root as a placeholder; the sandbox and the
# scanner are at the same paths on both sides.
use strict;
use warnings;
sub line {
    my ($tag, $text) = @_;
    $text =~ s/\\/\\\\/g;
    $text =~ s/\n/\\n/g;
    return "  $tag $text\n";
}
sub append {
    my ($path, @lines) = @_;
    open(my $out, '>>', $path) or exit 2;
    chmod 0600, $path or exit 2;
    binmode $out;
    print $out @lines or exit 2;
    close $out or exit 2;
}
# Every call is recorded first, one the stand-in then refuses too.
binmode STDIN;
my $text = do { local $/; <STDIN> } // '';
# But the two variables the harness sets for the candidate alone.
my @names = sort grep { !/^AGENT_GUARD_NATIVE_(?:HOOKS|TRACE)\z/ } keys %ENV;
append('{CALLS}', "call\n", map(line('arg', $_), @ARGV),
    map(line('env', $_ eq 'PWD' ? $_ : "$_=$ENV{$_}"), @names), line('stdin', $text));
my ($bin, $state);
while (@ARGV) {
    my $arg = shift @ARGV;
    if ($arg eq '--gitleaks') { $bin = shift @ARGV }
    elsif ($arg eq '--gitleaks-version') { shift @ARGV }
    elsif ($arg eq '--state-dir') { $state = shift @ARGV }
    elsif ($arg eq '--') { last }
    else { exit 2 }
}
exit 2 unless defined $bin && defined $state;
# In the shape the helper leaves its own entries.
my $dir = "$state/gitleaks-helper";
if (!-d $dir) { mkdir $dir or exit 2; chmod 0700, $dir or exit 2 }
append("$dir/{FILE}", "call\n");
open(my $scan, '|-', $bin, @ARGV) or exit 2;
binmode $scan;
print $scan $text;
close $scan;
exit($? & 127 ? 128 + ($? & 127) : $? >> 8);
"#;

fn same_file(a: &Path, b: &Path) -> bool {
    use std::os::unix::fs::MetadataExt;
    match (std::fs::metadata(a), std::fs::symlink_metadata(b)) {
        (Ok(a), Ok(b)) => a.dev() == b.dev() && a.ino() == b.ino(),
        _ => false,
    }
}

/// What the CLI prints when a deny-read-paths match blocks a call; the tests
/// of the read path expect the first.
const DENY_MATCH: [&[u8]; 2] = [
    b"agent-guard: blocked sensitive file access: ",
    b"agent-guard: deny-read-paths scan failed",
];

fn contains(haystack: &[u8], needle: &[u8]) -> bool {
    haystack.windows(needle.len()).any(|w| w == needle)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn the_differential_plugin_pins_the_recorded_helper_sums() {
        let pins = include_str!("../../../tests/fixtures/native-hook-helper-pins.sha256");
        let wanted: Vec<String> = HELPER_SUMS
            .lines()
            .map(|line| line.replacen("  ", "  aarch64-apple-darwin/", 1))
            .collect();
        assert_eq!(pins.lines().collect::<Vec<_>>(), wanted);
    }
    #[test]
    fn only_late_on_a_step_marked_allow_is_not_unexpected() {
        let lines =
            |lines: &[&str]| -> Vec<String> { lines.iter().map(|l| l.to_string()).collect() };
        assert_eq!(traced("allow", &lines(&["allow"])), Traced::Expected);
        assert_eq!(
            traced("defer scan-finding", &lines(&["defer scan-finding"])),
            Traced::Expected
        );
        assert_eq!(traced("untraced", &lines(&[])), Traced::Expected);
        assert_eq!(traced("allow", &lines(&[])), Traced::Unexpected);
        assert_eq!(
            traced("untraced", &lines(&["defer tool"])),
            Traced::Unexpected
        );
        assert_eq!(traced("allow", &lines(&["defer late"])), Traced::Late);
        assert_eq!(
            traced("allow", &lines(&["defer scan-timeout"])),
            Traced::Slow
        );
        // A scan timeout is excused only on a step marked allow.
        assert_eq!(
            traced("defer read-deny", &lines(&["defer scan-timeout"])),
            Traced::Unexpected
        );
        assert_eq!(
            traced("defer scan-finding", &lines(&["defer scan-timeout"])),
            Traced::Unexpected
        );
        assert_eq!(
            traced("allow", &lines(&["defer scan-timeout", "allow"])),
            Traced::Unexpected
        );
        // Every other defer on such a step, those that are about time too.
        for reason in [
            "deadline",
            "git-timeout",
            "scan-finding",
            "state-missing",
            "late-audit",
            "",
        ] {
            assert_eq!(
                traced("allow", &lines(&[&format!("defer {reason}")])),
                Traced::Unexpected,
                "{reason}"
            );
        }
        // No line, more than one, or late where the corpus names a reason.
        assert_eq!(traced("allow", &[]), Traced::Unexpected);
        assert_eq!(
            traced("allow", &lines(&["defer late", "allow"])),
            Traced::Unexpected
        );
        assert_eq!(
            traced("allow", &lines(&["defer late", "defer late"])),
            Traced::Unexpected
        );
        assert_eq!(
            traced("defer scan-finding", &lines(&["defer late"])),
            Traced::Unexpected
        );
        assert_eq!(traced("defer late", &lines(&["allow"])), Traced::Unexpected);
    }
    #[test]
    fn settings_name_no_path_outside_the_sandbox() {
        assert!(setting_ok("AGENT_GUARD_NATIVE_HOOKS", "on"));
        assert!(setting_ok("AGENT_GUARD_X", "/nonexistent/a"));
        assert!(!setting_ok("AGENT_GUARD_X", "/tmp/a"));
        assert!(!setting_ok("AGENT_GUARD_X", "/nonexistent/../tmp"));
        assert!(!setting_ok("AGENT_GUARD_X", "rel/a"));
        assert!(!setting_ok("HOME", "x"));
    }

    #[test]
    fn only_the_helpers_own_entries_are_excused() {
        for path in [
            "s/agent-guard/gitleaks-helper/",
            "s/agent-guard/gitleaks-helper/0123456789abcdef0123.sock",
            "s/agent-guard/gitleaks-helper/0123456789abcdef0123.lock",
            "s/agent-guard/gitleaks-helper/0123456789abcdef0123.spawn",
            "s/agent-guard/gitleaks-helper/0123456789abcdef0123.unsupported",
        ] {
            assert!(helper_owned(path), "{path}");
        }
        for path in [
            "s/agent-guard/gitleaks-helper/other",
            "s/agent-guard/gitleaks-helper/0123456789ABCDEF0123.sock",
            "s/agent-guard/gitleaks-helper/0123456789abcdef012.sock",
            "s/agent-guard/gitleaks-helper/0123456789abcdef0123.log",
            "s/agent-guard/gitleaks-helper/0123456789abcdef0123.sock/x",
            "s/agent-guard/gitleaks-helper",
            "s/agent-guard/event-1",
            "t/gitleaks-helper/0123456789abcdef0123.sock",
        ] {
            assert!(!helper_owned(path), "{path}");
        }
        // Excused only in the shape the helper leaves them, its type included.
        let dir = "s/agent-guard/gitleaks-helper/";
        let sock = "s/agent-guard/gitleaks-helper/0123456789abcdef0123.sock";
        let mark = "s/agent-guard/gitleaks-helper/0123456789abcdef0123.spawn";
        let other = b"not a regular file".to_vec();
        const FIFO: u32 = 0o010000;
        assert!(helper_entry(dir, &(DIRECTORY | 0o700, Vec::new())));
        assert!(helper_entry(sock, &(SOCKET | 0o600, other.clone())));
        assert!(helper_entry(mark, &(REGULAR | 0o600, b"x".to_vec())));
        assert!(!helper_entry(dir, &(DIRECTORY | 0o755, Vec::new())));
        assert!(!helper_entry(dir, &(REGULAR | 0o700, Vec::new())));
        assert!(!helper_entry(sock, &(REGULAR | 0o600, other.clone())));
        assert!(!helper_entry(sock, &(FIFO | 0o600, other.clone())));
        assert!(!helper_entry(sock, &(SOCKET | 0o644, other.clone())));
        assert!(!helper_entry(mark, &(REGULAR | 0o644, b"x".to_vec())));
        assert!(!helper_entry(mark, &(FIFO | 0o600, other)));
        let before = BTreeMap::new();
        let after: BTreeMap<String, Entry> = [
            (dir.to_owned(), (DIRECTORY | 0o700, Vec::new())),
            (mark.to_owned(), (REGULAR | 0o600, b"x".to_vec())),
            (
                "s/agent-guard/gitleaks-helper/other".to_owned(),
                (REGULAR | 0o600, b"x".to_vec()),
            ),
        ]
        .into();
        assert_eq!(transition(&before, &after, false).len(), 3);
        assert_eq!(transition(&before, &after, true).len(), 1);
        // A change to an entry another shape held before is compared, and so
        // is the removal of one; the helper's own replacement is not.
        let odd: BTreeMap<String, Entry> =
            [(mark.to_owned(), (REGULAR | 0o644, b"x".to_vec()))].into();
        let kept: BTreeMap<String, Entry> =
            [(mark.to_owned(), (REGULAR | 0o600, b"x".to_vec()))].into();
        let rewritten: BTreeMap<String, Entry> =
            [(mark.to_owned(), (REGULAR | 0o600, b"y".to_vec()))].into();
        assert_eq!(transition(&odd, &kept, true).len(), 1);
        assert_eq!(transition(&kept, &odd, true).len(), 1);
        assert_eq!(transition(&odd, &BTreeMap::new(), true).len(), 1);
        let with_dir = |mode: u32, map: &BTreeMap<String, Entry>| {
            let mut map = map.clone();
            map.insert(dir.to_owned(), (DIRECTORY | mode, Vec::new()));
            map
        };
        assert_eq!(
            transition(&with_dir(0o700, &kept), &with_dir(0o700, &rewritten), true).len(),
            0
        );
        assert_eq!(
            transition(
                &with_dir(0o700, &kept),
                &with_dir(0o700, &BTreeMap::new()),
                true
            )
            .len(),
            0
        );
        // The directory's removal is compared.
        assert_eq!(
            transition(&with_dir(0o700, &BTreeMap::new()), &BTreeMap::new(), true).len(),
            1
        );
        // Without the directory, or with one the helper would not use, its
        // entries are compared.
        assert_eq!(transition(&kept, &rewritten, true).len(), 1);
        assert_eq!(
            transition(&with_dir(0o755, &kept), &with_dir(0o755, &rewritten), true).len(),
            1
        );
        assert_eq!(
            transition(&with_dir(0o700, &kept), &with_dir(0o755, &rewritten), true).len(),
            2
        );
    }
    #[test]
    fn the_helper_is_excused_only_after_it_ran_and_the_core_deferred() {
        let lines = |lines: &[&str]| {
            lines
                .iter()
                .map(|line| line.to_string())
                .collect::<Vec<_>>()
        };
        assert!(helper_ran(&lines(&["helper", "defer scan-finding"])));
        assert!(helper_ran(&lines(&["helper", "defer late"])));
        assert!(!helper_ran(&lines(&["defer scan-finding"])));
        assert!(!helper_ran(&lines(&["helper", "allow"])));
        assert!(!helper_ran(&lines(&["helper"])));
        assert!(!helper_ran(&[]));
    }
    #[test]
    fn the_cores_helper_calls_are_the_first_of_the_clis() {
        let a = b"call\n  arg x\n  stdin 1\ncall\n  arg y\n  stdin 2\n".as_slice();
        let first = b"call\n  arg x\n  stdin 1\n".as_slice();
        assert!(core_then_cli(a, &[a, a].concat(), 2));
        assert!(core_then_cli(a, &[first, a].concat(), 1));
        // One call for each time the core started the client.
        assert!(!core_then_cli(a, &[first, a].concat(), 2));
        assert!(!core_then_cli(a, &[a, a].concat(), 1));
        assert!(!core_then_cli(a, a, 0));
        // Not the CLI's first call, or not a whole call.
        assert!(!core_then_cli(
            a,
            &[b"call\n  arg y\n  stdin 2\n".as_slice(), a].concat(),
            1
        ));
        assert!(!core_then_cli(
            a,
            &[b"call\n  arg x\n".as_slice(), a].concat(),
            1
        ));
        assert!(!core_then_cli(a, &[first, first].concat(), 1));
        assert!(!core_then_cli(b"", b"call\n", 1));
    }
    #[test]
    fn only_the_plugin_root_reads_as_a_placeholder() {
        let root = "/r/plugin";
        let own = |text: &str| own_root(text.as_bytes(), root, "/p/plugin");
        assert_eq!(own("/r/plugin/config"), b"<cli-root>/config");
        assert_eq!(own("/p/plugin/config"), b"<cli-root-p>/config");
        assert_ne!(own("<cli-root>/config"), own("/r/plugin/config"));
        assert_ne!(own("<</r/plugin"), own("<<cli-root>"));
        let own = |text: &str| own_root(text.as_bytes(), "/r<<copy/plugin", "");
        assert_eq!(own("/r<<copy/plugin/config"), b"<cli-root>/config");
        assert_ne!(own("/r<copy/plugin/config"), b"<cli-root>/config");
    }
    #[test]
    fn only_a_report_path_under_tmpdir_is_a_placeholder() {
        let read = |text: &str| report_path_placeholder(text.as_bytes(), "/s/t");
        let call = |path: &str, rest: &str| {
            format!("call\n  arg stdin\n  arg --report-path\n  arg {path}\n  arg --no-banner\n{rest}  stdin x\n")
        };
        // Two report names under TMPDIR read alike.
        let cli = read(&call("/s/t/agent-guard-run.1/tmp.Ab12", ""));
        assert_eq!(
            cli,
            read(&call("/s/t/agent-guard-501-x/native-scan-report", ""))
        );
        assert_eq!(cli, call("<report-path>", "").into_bytes(),);
        // A report elsewhere, a prefix that is not the directory, and any
        // other argument or line still differ.
        for (a, b) in [
            (call("/s/t/r", ""), call("/tmp/r", "")),
            (call("/s/t/r", ""), call("/s/tt/r", "")),
            (call("/s/t/r", ""), call("/s/t/r", "  arg --config\n")),
            (call("/s/t/r", ""), call("/s/t/r", "  env A=1\n")),
        ] {
            assert_ne!(read(&a), read(&b), "{a:?} {b:?}");
        }
        // Only the argument right after the flag.
        let config = "call\n  arg --config\n  arg /s/t/a\n";
        assert_eq!(read(config), config.as_bytes());
        let env = "call\n  arg --report-path\n  env TMPDIR=/s/t/a\n";
        assert_eq!(read(env), env.as_bytes());
        let twice = "  arg --report-path\n  arg --report-path\n  arg /s/t/a\n";
        assert_eq!(
            read(twice),
            b"  arg --report-path\n  arg --report-path\n  arg <report-path>\n"
        );
        // A < in the record was doubled by own_root and is no placeholder.
        let doubled = "  arg --report-path\n  arg <<report-path>\n";
        assert_eq!(read(doubled), doubled.as_bytes());
    }

    #[test]
    fn answered_calls_count_by_tool_and_event() {
        let key = |v: Value| allow_key(&v);
        assert_eq!(
            key(json!({"hook_event_name": "PreToolUse", "tool_name": "Read"})),
            "Read"
        );
        assert_eq!(key(json!({"tool_name": "Write"})), "Write");
        assert_eq!(
            key(json!({"hook_event_name": "PostToolUse", "tool_name": "Read"})),
            "PostToolUse:Read"
        );
        assert_eq!(
            key(json!({"hook_event_name": "UserPromptSubmit"})),
            "UserPromptSubmit"
        );
        assert_eq!(key(json!({})), "other");
    }

    #[test]
    fn a_step_adds_calls_to_the_record() {
        let record = |text: &str| -> BTreeMap<String, Entry> {
            [(
                HELPER_CALLS.to_owned(),
                (REGULAR | 0o600, text.as_bytes().to_vec()),
            )]
            .into()
        };
        let none = BTreeMap::new();
        assert_eq!(appended(&none, &none), b"");
        assert_eq!(appended(&none, &record("call\n")), b"call\n");
        assert_eq!(appended(&record("a\n"), &record("a\nb\n")), b"b\n");
        assert_eq!(appended(&record("a\n"), &record("b\n")), b"rewritten\nb\n");
        assert_eq!(appended(&record("a\n"), &none), b"removed\n");
    }
    #[test]
    fn a_snapshot_keeps_each_entry_type() {
        let base = tempfile::tempdir().unwrap();
        std::fs::write(base.path().join("file"), b"not a regular file").unwrap();
        let fifo = std::ffi::CString::new(base.path().join("fifo").display().to_string()).unwrap();
        assert_eq!(unsafe { libc::mkfifo(fifo.as_ptr(), 0o600) }, 0);
        let _socket = std::os::unix::net::UnixListener::bind(base.path().join("socket")).unwrap();
        let entries = tree(base.path()).unwrap();
        let kind = |name: &str| entries[name].0 & 0o170000;
        assert_eq!(kind("file"), REGULAR);
        assert_eq!(kind("socket"), SOCKET);
        assert_eq!(kind("fifo"), 0o010000);
    }
    #[test]
    fn names_lose_only_what_changes_between_runs() {
        for (path, stable) in [
            (
                "s/agent-guard/gitleaks-probe",
                "s/agent-guard/gitleaks-probe",
            ),
            (
                "s/agent-guard/gitleaks-clean/17e87020352c6b96dec6906e458c6db6",
                "s/agent-guard/gitleaks-clean/#",
            ),
            (
                "s/agent-guard/deny-path-regex-literal-3.13.9:16777230:1795711893.046232510:L::",
                "s/agent-guard/deny-path-regex-literal-#.#.#:#:#.#:L::",
            ),
            (
                "t/agent-guard-warnings-501/infrastructure-parity",
                "t/agent-guard-warnings-#/infrastructure-parity",
            ),
            ("t/feed/decade", "t/feed/decade"),
        ] {
            assert_eq!(stable_name(path), stable);
        }
    }
    #[test]
    fn decisions_are_fixed_words() {
        for (status, stdout, word) in [
            (2, "", "block"),
            (0, "", "allow"),
            (7, "partial", "exit-7"),
            (0, "plain text", "text"),
            (
                0,
                r#"{"decision":"block","hookSpecificOutput":{"additionalContext":"x"}}"#,
                "block+context",
            ),
            (
                0,
                r#"{"hookSpecificOutput":{"permissionDecision":"deny"}}"#,
                "permission-deny",
            ),
            (
                0,
                r#"{"hookSpecificOutput":{"permissionDecision":"a value"}}"#,
                "permission-other",
            ),
            (
                0,
                r#"{"hookSpecificOutput":{"updatedToolOutput":{"stdout":"x"}}}"#,
                "rewrite-output",
            ),
            (0, r#"{"systemMessage":"x"}"#, "message"),
            (0, "{}", "json"),
        ] {
            assert_eq!(decision(status, stdout.as_bytes()), word);
        }
    }
    #[test]
    fn a_step_is_what_it_changed_without_times_and_identities() {
        let files = |rows: &[(&str, &str)]| -> BTreeMap<String, Entry> {
            rows.iter()
                .map(|(path, text)| (path.to_string(), (0o600, text.as_bytes().to_vec())))
                .collect()
        };
        let event = |id: &str, time: u32, outcome: &str| {
            format!(
                r#"{{"schema":1,"run_id":"{id}","time":{time},"command":"hook-pre-tool","outcome":"{outcome}","duration_seconds":{}}}"#,
                time % 3
            )
        };
        let before = files(&[("s/agent-guard/gitleaks-probe", "old"), ("t/gone", "x")]);
        let step = |id: &str, time: u32, outcome: &str, marker: &str, notice: &str| {
            transition(
                &before,
                &files(&[
                    ("s/agent-guard/gitleaks-probe", "new"),
                    (
                        &format!("s/agent-guard/event-{time}-{id}"),
                        &event(id, time, outcome),
                    ),
                    ("t/agent-guard-warnings-501/infrastructure-s1", marker),
                    ("t/agent-guard-warnings-501/blocked-injection-1", notice),
                ]),
                false,
            )
        };
        let a = step(
            "1795713608-FzTsrM",
            1795713608,
            "blocked",
            "1795713608
",
            "notice text
",
        );
        assert_eq!(
            a,
            step(
                "1795713609-2dTrm2",
                1795713609,
                "blocked",
                "1795713609
",
                "notice text
"
            )
        );
        assert_ne!(
            a,
            step(
                "1795713608-FzTsrM",
                1795713608,
                "pass",
                "1795713608
",
                "notice text
"
            )
        );
        assert_ne!(
            a,
            step(
                "1795713608-FzTsrM",
                1795713608,
                "blocked",
                "1795713608
",
                "other text
"
            )
        );
        let names: Vec<_> = a
            .iter()
            .map(|(label, name, _, _)| (*label, name.as_str()))
            .collect();
        assert_eq!(
            names,
            [
                ("audit-event", "s/agent-guard/event"),
                ("cache", "s/agent-guard/gitleaks-probe"),
                ("removed", "t/gone"),
                (
                    "temporary-file",
                    "t/agent-guard-warnings-#/blocked-injection-1"
                ),
                (
                    "temporary-file",
                    "t/agent-guard-warnings-#/infrastructure-s1"
                ),
            ]
        );
    }

    #[test]
    fn a_policy_audit_record_is_compared_without_its_time_and_run() {
        let record = |id: &str, time: u32, decision: &str| {
            format!(
                r#"{{"schema":1,"time":{time},"run_id":"{id}","pack":"p","rule":"r","decision":"{decision}"}}"#
            )
        };
        let log = |id: &str, time: u32, decision: &str| {
            change(
                "s/agent-guard/policy-audit.jsonl",
                &(0o600, record(id, time, decision).into_bytes()),
            )
        };
        let a = log("1795713608-FzTsrM", 1795713608, "audit");
        assert_eq!(a, log("1795713609-2dTrm2", 1795713609, "audit"));
        assert_ne!(a, log("1795713608-FzTsrM", 1795713608, "deny"));
        assert_eq!(
            (a.0, a.1.as_str()),
            ("policy-audit", "s/agent-guard/policy-audit.jsonl")
        );
    }

    #[test]
    fn what_is_compared_depends_on_where_a_file_is() {
        let entry = |mode: u32, text: &str| (mode, text.as_bytes().to_vec());
        // Content counts everywhere but in caches and where Git keeps times.
        for (path, compared) in [
            ("s/agent-guard/gitleaks-clean/17e87020352c6b96", false),
            ("s/agent-guard/deny-path-regex-literal-3.13.9:1:2", false),
            ("s/agent-guard/pending-notice", true),
            ("t/agent-guard-warnings-501/blocked-injection-1", true),
            ("home/left-behind", true),
            ("repo/notes.md", true),
            // The index arrives here as Git lists it, without file times.
            ("repo/.git/index", true),
            ("left-behind", true),
            ("repo/.git/logs/HEAD", false),
            ("repo/.git/objects/ab/cdef", false),
            ("repo/.git/HEAD", true),
            ("repo/.git/config", true),
            ("repo/.git/refs/heads/main", true),
        ] {
            assert_eq!(
                change(path, &entry(0o600, "one")) != change(path, &entry(0o600, "two")),
                compared,
                "{path}"
            );
            // Permission bits count everywhere, caches included.
            assert_ne!(
                change(path, &entry(0o600, "one")),
                change(path, &entry(0o644, "one")),
                "{path}"
            );
        }
        assert_eq!(
            change("t/left-empty/", &entry(0o700, "")).0,
            "temporary-directory"
        );
        assert_eq!(change("home/x", &entry(0o600, "")).0, "home-file");
    }
    #[test]
    fn the_reap_marker_loses_only_its_times() {
        let marker = |text: &str| {
            change(
                "s/agent-guard/rundir-reap",
                &(0o600, text.as_bytes().to_vec()),
            )
        };
        assert_eq!(
            marker("1795700000 /sandbox/t\n1795700001 /tmp\n"),
            marker("1795700042 /sandbox/t\n1795700043 /tmp\n")
        );
        assert_ne!(
            marker("1795700000 /sandbox/t\n"),
            marker("1795700000 /tmp\n")
        );
        assert_ne!(
            marker("1795700000 /sandbox/t\n"),
            marker("1795700000 /sandbox/t\n1795700000 /tmp\n")
        );
        assert_eq!(marker("1795700000 /sandbox/t\n").0, "state-file");
    }
    #[test]
    fn a_signal_is_not_an_exit_status() {
        assert_eq!(decision(-15, b""), "signal-15");
        assert_ne!(decision(-15, b""), decision(-9, b""));
        assert_eq!(decision(143, b""), "exit-143");
    }
}
