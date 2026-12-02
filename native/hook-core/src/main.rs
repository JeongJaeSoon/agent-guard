//! Experimental native fast path for agent-guard hooks (AGENT_GUARD_NATIVE_HOOKS=on).
//!
//! It answers only when it can prove the shell CLI would allow the call with
//! no output and the same state change: one finished audit event. Anything
//! else exits 3 before any state changes, and the launcher runs the shell CLI
//! on a second copy of the same input. It never blocks and never runs the
//! shell itself.
//!
//! Soundness rule for the deny-read match: every approximation errs towards
//! "matches", which defers. Exceptions (tracked files, env templates) are not
//! applied, so a path the shell would allow by exception also defers.

use serde_json::Value;
use std::ffi::{CString, OsStr, OsString};
use std::fs::{self, OpenOptions};
use std::io::{ErrorKind, Read, Write};
use std::os::raw::{c_char, c_int};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::{DirBuilderExt, MetadataExt, OpenOptionsExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::process::exit;
use std::sync::Mutex;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

// The CLI this core was reviewed against, byte for byte, and the bundled deny
// list it reads. A different bin/agent-guard or deny list defers every call.
const CLI_BIN: &[u8] = include_bytes!("../../../plugins/agent-guard/bin/agent-guard");
const CLI_VERSION: &str = release_named_in(CLI_BIN);
// The files of bin/lib the CLI sources (its AG_LIB_FILES, in order): they
// decide its checks as much as bin/agent-guard does.
const CLI_LIB: &[(&str, &[u8])] = &[
    (
        "data-lockfiles.sh",
        include_bytes!("../../../plugins/agent-guard/bin/lib/data-lockfiles.sh"),
    ),
    (
        "data-doctor-settings.sh",
        include_bytes!("../../../plugins/agent-guard/bin/lib/data-doctor-settings.sh"),
    ),
    (
        "data-inert-commands.sh",
        include_bytes!("../../../plugins/agent-guard/bin/lib/data-inert-commands.sh"),
    ),
    (
        "data-shell-names.sh",
        include_bytes!("../../../plugins/agent-guard/bin/lib/data-shell-names.sh"),
    ),
    (
        "setup.sh",
        include_bytes!("../../../plugins/agent-guard/bin/lib/setup.sh"),
    ),
    (
        "prompt.sh",
        include_bytes!("../../../plugins/agent-guard/bin/lib/prompt.sh"),
    ),
    (
        "gitleaks.sh",
        include_bytes!("../../../plugins/agent-guard/bin/lib/gitleaks.sh"),
    ),
    (
        "masking.sh",
        include_bytes!("../../../plugins/agent-guard/bin/lib/masking.sh"),
    ),
    (
        "bash-paths.sh",
        include_bytes!("../../../plugins/agent-guard/bin/lib/bash-paths.sh"),
    ),
];
const GITLEAKS_MIN_VERSION: &str = "8.30.0";
const DENY_READ_PATHS: &[u8] =
    include_bytes!("../../../plugins/agent-guard/config/deny-read-paths.txt");

// The release the embedded CLI names on its first VERSION= line: the release
// bump rewrites that line, so audit events name the same release as the CLI's.
// A missing or unusual value fails the build: it goes into JSON unescaped.
const fn release_named_in(bin: &[u8]) -> &str {
    const KEY: &[u8] = b"VERSION=";
    let mut start = 0;
    while start < bin.len() {
        let mut end = start;
        while end < bin.len() && bin[end] != b'\n' {
            end += 1;
        }
        let mut k = 0;
        while k < KEY.len() && start + k < end && bin[start + k] == KEY[k] {
            k += 1;
        }
        if k == KEY.len() {
            let (_, value) = bin.split_at(end).0.split_at(start + k);
            let mut i = 0;
            while i < value.len() {
                if !value[i].is_ascii_digit() && value[i] != b'.' {
                    panic!("VERSION= in bin/agent-guard is not digits and dots");
                }
                i += 1;
            }
            match std::str::from_utf8(value) {
                Ok(v) if !v.is_empty() => return v,
                _ => panic!("VERSION= in bin/agent-guard is empty"),
            }
        }
        start = end + 1;
    }
    panic!("bin/agent-guard has no VERSION= line");
}

const INPUT_LIMIT: usize = 262_144;
const DEADLINE: Duration = Duration::from_secs(2);
const JQ_LIMIT: Duration = Duration::from_secs(1);
// No audit event is written this late: the launcher kills the core at 3 s and
// runs the CLI, which writes its own.
const COMMIT_BY: Duration = Duration::from_millis(1500);
const EXIT_DEFER: i32 = 3;
const STATE_CACHE_TTL_SECONDS: u64 = 600;
const RUNDIR_REAP_INTERVAL_SECONDS: u64 = 3600;
const AUDIT_RETENTION_SECONDS: u64 = 604_800;
const AUDIT_KEEP: usize = 999;
const AUDIT_LIST_LIMIT: usize = 2000;

extern "C" {
    fn geteuid() -> u32;
    fn access(path: *const c_char, mode: c_int) -> c_int;
}

type Step<T> = Result<T, &'static str>;

// O_NOFOLLOW | O_NONBLOCK as each kernel numbers them: on aarch64 Linux the
// x86_64 value of O_NOFOLLOW is O_LARGEFILE, which follows a link. Any other
// platform does not build rather than guess.
#[cfg(target_os = "macos")]
const O_NOFOLLOW_NONBLOCK: i32 = 0x0100 | 0x0004;
#[cfg(all(target_os = "linux", target_arch = "x86_64"))]
const O_NOFOLLOW_NONBLOCK: i32 = 0o400000 | 0o4000;
#[cfg(all(target_os = "linux", target_arch = "aarch64"))]
const O_NOFOLLOW_NONBLOCK: i32 = 0o100000 | 0o4000;
#[cfg(not(any(
    target_os = "macos",
    all(
        target_os = "linux",
        any(target_arch = "x86_64", target_arch = "aarch64")
    )
)))]
compile_error!("no O_NOFOLLOW and O_NONBLOCK values for this platform");

// committed: the audit event is written, so the deadline no longer defers.
static COMMIT: Mutex<bool> = Mutex::new(false);
static RUNDIR: Mutex<Option<PathBuf>> = Mutex::new(None);
static START: std::sync::OnceLock<std::time::Instant> = std::sync::OnceLock::new();

fn main() {
    START.get_or_init(std::time::Instant::now);
    std::thread::spawn(|| {
        std::thread::sleep(DEADLINE);
        // Held through exit: a commit cannot land between the check and exit.
        let committed = COMMIT.lock();
        if !matches!(committed.as_deref(), Ok(true)) {
            cleanup();
            trace("defer deadline");
            exit(EXIT_DEFER);
        }
    });
    let args: Vec<OsString> = std::env::args_os().collect();
    let code = match run(&args) {
        Ok(()) => {
            trace("allow");
            0
        }
        Err(reason) => {
            cleanup();
            trace(&format!("defer {reason}"));
            EXIT_DEFER
        }
    };
    exit(code);
}

fn cleanup() {
    if let Ok(mut guard) = RUNDIR.try_lock() {
        if let Some(dir) = guard.take() {
            let _ = fs::remove_dir(dir);
        }
    }
}

// AGENT_GUARD_NATIVE_TRACE names an absolute file that receives one line per
// call; tests and the differential harness use it to see which side decided.
fn trace(line: &str) {
    let Some(path) = std::env::var_os("AGENT_GUARD_NATIVE_TRACE") else {
        return;
    };
    if !path.as_bytes().starts_with(b"/") {
        return;
    }
    // Non-blocking and regular files only: a FIFO with no reader must not
    // hold a committed answer past the launcher's watchdog.
    #[cfg(target_os = "macos")]
    const O_NONBLOCK: i32 = 0x0004;
    #[cfg(not(target_os = "macos"))]
    const O_NONBLOCK: i32 = 0o4000;
    if let Ok(mut f) = OpenOptions::new()
        .append(true)
        .create(true)
        .mode(0o600)
        .custom_flags(O_NONBLOCK)
        .open(&path)
    {
        if f.metadata().is_ok_and(|m| m.is_file()) {
            let _ = writeln!(f, "{line}");
        }
    }
}

struct Env {
    home: String,
    path: Vec<u8>,
    state_dir: String,
    tmpdir: String,
    // GITLEAKS_PRIVATE_BIN_DIR; AGENT_GUARD_BIN_DIR and AGENT_GUARD_GITLEAKS_BIN
    // defer instead.
    gitleaks_dir: String,
}

fn run(args: &[OsString]) -> Step<()> {
    if args.len() != 4 || args[2] != "claude" || args[3] != "hook-pre-tool" {
        return Err("unsupported-call");
    }
    if !cfg!(target_os = "macos") {
        // The stat formats and probe-cache identity below are the BSD ones.
        return Err("platform");
    }
    let env = read_env()?;
    let start = now()?;

    let mut input = Vec::new();
    std::io::stdin()
        .take(INPUT_LIMIT as u64 + 1)
        .read_to_end(&mut input)
        .map_err(|_| "stdin")?;
    if input.is_empty() || input.len() > INPUT_LIMIT {
        return Err("input-size");
    }
    let leaves = read_leaves(&input)?;

    let root = plugin_root(&args[1])?;
    let patterns = deny_patterns(&root)?;
    for tool in ["awk", "mktemp", "date", "id", "uname"] {
        path_lookup(&env.path, tool)?;
    }
    jq_accepts(&path_lookup(&env.path, "jq")?, &input)?;
    if path_lookup(&env.path, "stat")? != Path::new("/usr/bin/stat") {
        return Err("stat-not-bsd");
    }
    let uid = unsafe { geteuid() };
    state_dir_ok(&env.state_dir, uid)?;
    audit_prune_idle(&env.state_dir, start)?;
    let key = make_rundir(&env.tmpdir, uid)?;
    rundir_reap_idle(&env.state_dir, &key, start)?;
    let gitleaks = resolve_gitleaks(&env)?;
    probe_cache_fresh(&env.state_dir, &gitleaks, start)?;
    for leaf in &leaves {
        deny_read_clear(leaf, &env.home, &patterns)?;
    }
    commit(&env.state_dir, uid, start)?;
    cleanup();
    Ok(())
}

fn now() -> Step<u64> {
    let secs = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_err(|_| "clock")?
        .as_secs();
    if secs == 0 {
        return Err("clock");
    }
    Ok(secs)
}

fn printable_ascii(s: &[u8]) -> bool {
    s.iter().all(|b| (0x20..0x7f).contains(b))
}

fn read_env() -> Step<Env> {
    let mut home = None;
    let mut path = None;
    let mut xdg = None;
    let mut tmpdir = None;
    let mut gitleaks_dir = None;
    for (key, value) in std::env::vars_os() {
        let k = key.as_bytes();
        let v = value.as_bytes();
        if let Some(name) = k.strip_prefix(b"AGENT_GUARD_") {
            // Every other setting can change what the CLI does or prints.
            let ok = match name {
                b"HOOK_HOST" => v == b"claude",
                // Read by the launcher, the gitleaks helper client, or only by
                // commands other than this hook.
                b"NATIVE_HOOKS"
                | b"HOOK_TIMING"
                | b"NATIVE_TRACE"
                | b"RELEASE_CHECK"
                | b"GITLEAKS_HELPER"
                | b"GITLEAKS_HELPER_TRACE" => true,
                b"GITLEAKS_BIN_DIR" => {
                    gitleaks_dir = Some(v.to_vec());
                    true
                }
                b"LOG_MODE" => v.is_empty() || v == b"on",
                b"INFRA_FAILURE_MODE" => v.is_empty() || v == b"closed",
                _ => false,
            };
            if !ok {
                return Err("env-setting");
            }
            continue;
        }
        match k {
            // Imported by bash acting as sh, and able to change how it parses.
            b"SHELLOPTS" | b"BASHOPTS" => return Err("env-shell"),
            b"HOME" => home = Some(v.to_vec()),
            b"PATH" => path = Some(v.to_vec()),
            b"XDG_STATE_HOME" => xdg = Some(v.to_vec()),
            b"TMPDIR" => tmpdir = Some(v.to_vec()),
            _ => {}
        }
    }
    if std::env::var_os("AGENT_GUARD_HOOK_HOST").as_deref() != Some(OsStr::new("claude")) {
        return Err("env-host");
    }
    // The CLI runs under set -u and reads $HOME unguarded.
    let home = home.ok_or("env-home")?;
    let path = path.ok_or("env-path")?;
    for v in [
        Some(&home),
        Some(&path),
        xdg.as_ref(),
        tmpdir.as_ref(),
        gitleaks_dir.as_ref(),
    ]
    .into_iter()
    .flatten()
    {
        if !printable_ascii(v) {
            return Err("env-bytes");
        }
    }
    let home = String::from_utf8(home).map_err(|_| "env-bytes")?;
    let gitleaks_dir = match gitleaks_dir.map(String::from_utf8) {
        Some(Ok(dir)) if !dir.is_empty() => dir,
        Some(Err(_)) => return Err("env-bytes"),
        _ => format!("{home}/.agent-guard/bin"),
    };
    let xdg = xdg
        .map(|v| String::from_utf8(v).unwrap_or_default())
        .unwrap_or_default();
    let base = if xdg.is_empty() {
        format!("{home}/.local/state")
    } else {
        xdg
    };
    let tmpdir = tmpdir
        .map(|v| String::from_utf8(v).unwrap_or_default())
        .unwrap_or_default();
    let tmpdir = if tmpdir.is_empty() {
        "/tmp".to_string()
    } else {
        tmpdir
    };
    Ok(Env {
        home,
        path,
        state_dir: format!("{base}/agent-guard"),
        tmpdir,
        gitleaks_dir,
    })
}

// The string leaves of tool_input, as check_sensitive_reads reads them with
// jq -r: a leaf with a newline would be several candidates, so any control
// character, like any byte outside printable ASCII, defers.
fn read_leaves(input: &[u8]) -> Step<Vec<String>> {
    let value: Value = serde_json::from_slice(input).map_err(|_| "json")?;
    let obj = value.as_object().ok_or("json-object")?;
    if obj.get("tool_name").and_then(Value::as_str) != Some("Read") {
        return Err("tool");
    }
    let tool_input = obj.get("tool_input").ok_or("tool-input")?;
    if !tool_input.is_object() {
        return Err("tool-input");
    }
    let mut leaves = Vec::new();
    let mut stack = vec![tool_input];
    while let Some(v) = stack.pop() {
        match v {
            Value::String(s) => {
                if !printable_ascii(s.as_bytes()) {
                    return Err("leaf-bytes");
                }
                if !s.is_empty() {
                    leaves.push(s.clone());
                }
            }
            Value::Array(items) => stack.extend(items.iter()),
            Value::Object(map) => stack.extend(map.values()),
            _ => {}
        }
    }
    Ok(leaves)
}

// ROOT_DIR as the CLI computes it from its own path, and the release it holds.
fn plugin_root(arg: &OsStr) -> Step<PathBuf> {
    let bin = Path::new(arg).join("bin/agent-guard");
    let bin = fs::canonicalize(bin).map_err(|_| "root")?;
    // The CLI loads bin/lib only when it runs as <its resolved dir>/agent-guard:
    // a link to a file of another name makes it refuse the call.
    if bin.file_name() != Some(OsStr::new("agent-guard")) {
        return Err("root-bin");
    }
    let root = bin
        .parent()
        .and_then(Path::parent)
        .ok_or("root")?
        .to_path_buf();
    if fs::read(&bin).map_err(|_| "root-bin")? != CLI_BIN {
        return Err("root-bin");
    }
    // The CLI reads bin/lib beside its resolved path, refusing a linked
    // directory or file; the core answers only beside the exact files.
    let lib = bin.with_file_name("lib");
    let before = fs::symlink_metadata(&lib).map_err(|_| "root-lib")?;
    if !before.is_dir()
        || !CLI_LIB
            .iter()
            .all(|(name, bytes)| lib_matches(&lib.join(name), bytes))
    {
        return Err("root-lib");
    }
    // A bin/lib swapped while it was read may have supplied other files.
    let after = fs::symlink_metadata(&lib).map_err(|_| "root-lib")?;
    if !after.is_dir() || (after.dev(), after.ino()) != (before.dev(), before.ino()) {
        return Err("root-lib");
    }
    for policy in ["config/gitleaks.toml", "config/deny-bash-patterns.txt"] {
        policy_usable(&root.join(policy))?;
    }
    Ok(root)
}

// [ -f ] && [ ! -L ] then source, checked on one opened file: no link is
// followed, and the type and the bytes come from the same file. Non-blocking,
// so a FIFO in its place is refused instead of holding the call.
fn lib_matches(path: &Path, bytes: &[u8]) -> bool {
    let Ok(mut file) = OpenOptions::new()
        .read(true)
        .custom_flags(O_NOFOLLOW_NONBLOCK)
        .open(path)
    else {
        return false;
    };
    let mut text = Vec::new();
    file.metadata().is_ok_and(|m| m.is_file())
        && file.read_to_end(&mut text).is_ok()
        && text == bytes
}

// policy_file_has_active_rule, read conservatively: a line counts only when
// its first non-blank byte is ASCII and not '#'.
fn policy_usable(path: &Path) -> Step<()> {
    let text = fs::read(path).map_err(|_| "policy")?;
    let active = text.split(|b| *b == b'\n').any(|line| {
        line.iter()
            .find(|b| !matches!(b, b' ' | b'\t' | b'\r' | 0x0b | 0x0c))
            .is_some_and(|b| b.is_ascii() && *b != b'#' && !b.is_ascii_control())
    });
    if active {
        Ok(())
    } else {
        Err("policy")
    }
}

fn deny_patterns(root: &Path) -> Step<Vec<Vec<u8>>> {
    let text = fs::read(root.join("config/deny-read-paths.txt")).map_err(|_| "deny-file")?;
    if text != DENY_READ_PATHS {
        return Err("deny-file");
    }
    let mut patterns = Vec::new();
    for line in text.split(|b| *b == b'\n') {
        if line.is_empty() || line[0] == b'#' {
            continue;
        }
        // Bracket expressions and escapes follow the shell and locale; the
        // matcher below handles only '*', '?' and literal bytes.
        if line.iter().any(|b| matches!(b, b'[' | b'\\')) || !printable_ascii(line) {
            return Err("deny-rule");
        }
        patterns.push(line.to_vec());
    }
    if patterns.is_empty() {
        return Err("deny-file");
    }
    Ok(patterns)
}

fn executable(path: &Path) -> bool {
    let Ok(c) = CString::new(path.as_os_str().as_bytes()) else {
        return false;
    };
    unsafe { access(c.as_ptr(), 1) == 0 }
}

// command -v: the first regular file on PATH. dash does not require it to be
// executable, so a first match that is not executable defers, and so does any
// relative or empty entry met before it.
fn path_lookup(path: &[u8], name: &str) -> Step<PathBuf> {
    for dir in path.split(|b| *b == b':') {
        if dir.first() != Some(&b'/') {
            return Err("path-relative");
        }
        let candidate = Path::new(OsStr::from_bytes(dir)).join(name);
        if let Ok(meta) = fs::metadata(&candidate) {
            if meta.is_file() {
                return if executable(&candidate) {
                    Ok(candidate)
                } else {
                    Err("path-not-executable")
                };
            }
        }
    }
    Err("path-missing")
}

// The CLI validates the input with jq first, and a jq that cannot run blocks
// the call as an infrastructure failure; finding one on PATH is not enough.
fn jq_accepts(jq: &Path, input: &[u8]) -> Step<()> {
    let mut child = std::process::Command::new(jq)
        .args(["-e", "type == \"object\""])
        .stdin(std::process::Stdio::piped())
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .spawn()
        .map_err(|_| "jq")?;
    // A writer thread, so a jq that never reads cannot hold this one past
    // JQ_LIMIT; a jq still running then is killed and reaped.
    let mut stdin = child.stdin.take().ok_or("jq")?;
    let input = input.to_vec();
    let feeder = std::thread::spawn(move || stdin.write_all(&input).is_ok());
    let started = std::time::Instant::now();
    let status = loop {
        match child.try_wait() {
            Ok(Some(status)) => break status,
            Ok(None) if started.elapsed() < JQ_LIMIT => {
                std::thread::sleep(Duration::from_millis(1))
            }
            _ => {
                let _ = child.kill();
                let _ = child.wait();
                return Err("jq-timeout");
            }
        }
    };
    let fed = feeder.join().unwrap_or(false);
    if fed && status.success() {
        Ok(())
    } else {
        Err("jq")
    }
}

fn bsd_mode_owner_ok(meta: &fs::Metadata, uid: u32, mode: u32) -> bool {
    meta.uid() == uid && meta.mode() & 0o777 == mode
}

// audit_directory without create: plain_absolute_path, then private_dir_ok.
fn state_dir_ok(dir: &str, uid: u32) -> Step<()> {
    let rest = dir.strip_prefix('/').ok_or("state-path")?;
    let mut prefix = String::new();
    for part in rest.split('/') {
        if part.is_empty() || part == "." || part == ".." {
            return Err("state-path");
        }
        prefix.push('/');
        prefix.push_str(part);
        match fs::symlink_metadata(&prefix) {
            Ok(meta) if meta.file_type().is_symlink() => return Err("state-path"),
            Ok(_) => {}
            // The CLI would create it: a state change this core does not make.
            Err(_) => return Err("state-missing"),
        }
    }
    let meta = fs::symlink_metadata(dir).map_err(|_| "state-missing")?;
    if !meta.is_dir() || !bsd_mode_owner_ok(&meta, uid, 0o700) {
        return Err("state-private");
    }
    Ok(())
}

// event-<1..12 digits>-<6 alphanumerics>, the names audit_prune selects.
fn event_time(name: &str) -> Option<u64> {
    let mut fields = name.split('-');
    let (a, b, c) = (fields.next()?, fields.next()?, fields.next()?);
    if fields.next().is_some() || a != "event" {
        return None;
    }
    if b.is_empty() || b.len() > 12 || !b.bytes().all(|x| x.is_ascii_digit()) {
        return None;
    }
    if c.len() != 6 || !c.bytes().all(|x| x.is_ascii_alphanumeric()) {
        return None;
    }
    b.parse().ok()
}

// Defers when audit_prune would remove anything this run.
fn audit_prune_idle(dir: &str, start: u64) -> Step<()> {
    let cutoff = start.saturating_sub(AUDIT_RETENTION_SECONDS);
    let mut entries = 0usize;
    let mut kept = 0usize;
    for entry in fs::read_dir(dir).map_err(|_| "prune-list")? {
        let entry = entry.map_err(|_| "prune-list")?;
        entries += 1;
        if entries > AUDIT_LIST_LIMIT {
            return Err("prune-many");
        }
        let name = entry.file_name();
        let Some(time) = name.to_str().and_then(event_time) else {
            continue;
        };
        if time < cutoff {
            return Err("prune-due");
        }
        kept += 1;
        if kept > AUDIT_KEEP {
            return Err("prune-due");
        }
    }
    Ok(())
}

fn random_suffix() -> Step<String> {
    const ALNUM: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789";
    let mut bytes = [0u8; 6];
    fs::File::open("/dev/urandom")
        .and_then(|mut f| f.read_exact(&mut bytes))
        .map_err(|_| "random")?;
    Ok(bytes
        .iter()
        .map(|b| ALNUM[*b as usize % ALNUM.len()] as char)
        .collect())
}

// The CLI's run directory: mktemp -d in TMPDIR. Where that fails it falls back
// to /tmp, which rundir_reap tracks under another key, so this defers instead.
// Returns the key rundir_reap uses: the run directory's parent, spelled as
// TMPDIR is.
fn make_rundir(tmpdir: &str, uid: u32) -> Step<String> {
    if !tmpdir.starts_with('/') {
        return Err("tmpdir-relative");
    }
    let mut guard = RUNDIR.lock().map_err(|_| "rundir")?;
    let dir = format!(
        "{tmpdir}/agent-guard-run.{}.{}",
        std::process::id(),
        random_suffix()?
    );
    fs::DirBuilder::new()
        .mode(0o700)
        .create(&dir)
        .map_err(|_| "rundir")?;
    *guard = Some(PathBuf::from(&dir));
    let meta = fs::symlink_metadata(&dir).map_err(|_| "rundir")?;
    if !meta.is_dir() || meta.uid() != uid {
        return Err("rundir");
    }
    Ok(tmpdir.to_string())
}

// Defers unless rundir_reap would return without a change: its marker line for
// this TMPDIR is under an hour old. A missing marker would be created.
fn rundir_reap_idle(state_dir: &str, key: &str, start: u64) -> Step<()> {
    let marker = format!("{state_dir}/rundir-reap");
    let meta = match fs::symlink_metadata(&marker) {
        Ok(meta) => meta,
        Err(_) => return Err("reap-marker-missing"),
    };
    if meta.file_type().is_symlink() || !meta.is_file() {
        // rundir_reap leaves such a marker alone.
        return Ok(());
    }
    let text = fs::read(&marker).map_err(|_| "reap-marker")?;
    if text.contains(&0) {
        return Err("reap-marker");
    }
    let mut last = None;
    // read(1) in a loop drops a final line with no newline.
    let complete = match text.iter().rposition(|b| *b == b'\n') {
        Some(end) => &text[..end],
        None => &text[..0],
    };
    if !text.is_empty() && text.contains(&b'\n') {
        for line in complete.split(|b| *b == b'\n') {
            let (time, rest) = match line.iter().position(|b| *b == b' ') {
                Some(i) => (&line[..i], &line[i + 1..]),
                None => (line, line),
            };
            if time.is_empty()
                || time[0] == b'0'
                || time.len() > 12
                || !time.iter().all(u8::is_ascii_digit)
            {
                continue;
            }
            if rest == key.as_bytes() {
                last = std::str::from_utf8(time)
                    .ok()
                    .and_then(|t| t.parse::<u64>().ok());
            }
        }
    }
    match last {
        Some(t) if t <= start && start - t < RUNDIR_REAP_INTERVAL_SECONDS => Ok(()),
        _ => Err("reap-due"),
    }
}

// resolve_gitleaks: the private directory first, then PATH.
fn resolve_gitleaks(env: &Env) -> Step<String> {
    let private = format!("{}/gitleaks", env.gitleaks_dir);
    let candidate = if fs::symlink_metadata(&private).is_ok() {
        PathBuf::from(private)
    } else {
        path_lookup(&env.path, "gitleaks")?
    };
    if !executable(&candidate) {
        return Err("gitleaks-not-executable");
    }
    let dir = candidate.parent().ok_or("gitleaks-path")?;
    let name = candidate.file_name().ok_or("gitleaks-path")?;
    let dir = fs::canonicalize(if dir.as_os_str().is_empty() {
        Path::new(".")
    } else {
        dir
    })
    .map_err(|_| "gitleaks-path")?;
    let bin = dir.join(name);
    let bin = bin.to_str().ok_or("gitleaks-path")?.to_string();
    if !printable_ascii(bin.as_bytes()) {
        return Err("gitleaks-path");
    }
    Ok(bin)
}

// gitleaks_probe_cache_lookup: defers unless the cached probe answers.
fn probe_cache_fresh(state_dir: &str, bin: &str, start: u64) -> Step<()> {
    let mut real = bin.to_string();
    let mut hops = 0;
    while fs::symlink_metadata(&real)
        .map(|m| m.file_type().is_symlink())
        .unwrap_or(false)
    {
        hops += 1;
        if hops > 8 {
            return Err("probe-link");
        }
        let link = fs::read_link(&real).map_err(|_| "probe-link")?;
        let link = link.to_str().ok_or("probe-link")?;
        real = if link.starts_with('/') {
            link.to_string()
        } else {
            let parent = match real.rfind('/') {
                Some(i) => &real[..i],
                None => real.as_str(),
            };
            format!("{parent}/{link}")
        };
    }
    if real.rsplit('/').next() != Some("gitleaks") {
        return Err("probe-shim");
    }
    let meta = fs::metadata(&real).map_err(|_| "probe-shim")?;
    if !meta.is_file() {
        return Err("probe-shim");
    }
    let mut head = [0u8; 2];
    let n = fs::File::open(&real)
        .and_then(|mut f| f.read(&mut head))
        .map_err(|_| "probe-shim")?;
    if n == 2 && head == *b"#!" {
        return Err("probe-shim");
    }
    let id = fs::metadata(bin).map_err(|_| "probe-id")?;
    if id.mtime() < 0 || id.ctime() < 0 {
        return Err("probe-id");
    }
    let key = format!(
        "1 {GITLEAKS_MIN_VERSION} {}:{}:{}:{}.{:09}:{}.{:09} {bin}",
        id.dev(),
        id.ino(),
        id.size(),
        id.mtime(),
        id.mtime_nsec(),
        id.ctime(),
        id.ctime_nsec()
    );
    let cache = format!("{state_dir}/gitleaks-probe");
    let meta = fs::symlink_metadata(&cache).map_err(|_| "probe-cache")?;
    if !meta.is_file() {
        return Err("probe-cache");
    }
    let text = fs::read(&cache).map_err(|_| "probe-cache")?;
    let mut lines = text.split(|b| *b == b'\n');
    let (Some(k), Some(t), Some(v)) = (lines.next(), lines.next(), lines.next()) else {
        return Err("probe-cache");
    };
    // The third read needs its newline too.
    if text.iter().filter(|b| **b == b'\n').count() < 3 {
        return Err("probe-cache");
    }
    if k != key.as_bytes() {
        return Err("probe-key");
    }
    if !version_at_least(v, GITLEAKS_MIN_VERSION.as_bytes()) {
        return Err("probe-version");
    }
    if t.is_empty() || t[0] == b'0' || t.len() > 12 || !t.iter().all(u8::is_ascii_digit) {
        return Err("probe-time");
    }
    let t: u64 = std::str::from_utf8(t)
        .ok()
        .and_then(|t| t.parse().ok())
        .ok_or("probe-time")?;
    if t > start || start - t >= STATE_CACHE_TTL_SECONDS {
        return Err("probe-stale");
    }
    Ok(())
}

// semver_at_least on plain dotted numbers; any other shape defers.
fn version_at_least(a: &[u8], b: &[u8]) -> bool {
    fn fields(v: &[u8]) -> Option<[u64; 3]> {
        let mut out = [0u64; 3];
        for (i, part) in v.split(|c| *c == b'.').enumerate() {
            if part.is_empty() || part.len() > 9 || !part.iter().all(u8::is_ascii_digit) {
                return None;
            }
            if i < 3 {
                out[i] = std::str::from_utf8(part).ok()?.parse().ok()?;
            }
        }
        Some(out)
    }
    match (fields(a), fields(b)) {
        (Some(x), Some(y)) => x >= y,
        _ => false,
    }
}

// Shell case matching for '*', '?' and literal bytes.
fn glob(p: &[u8], s: &[u8]) -> bool {
    let (mut pi, mut si) = (0usize, 0usize);
    let mut star: Option<(usize, usize)> = None;
    while si < s.len() {
        if pi < p.len() && p[pi] == b'*' {
            star = Some((pi, si));
            pi += 1;
        } else if pi < p.len() && (p[pi] == b'?' || p[pi] == s[si]) {
            pi += 1;
            si += 1;
        } else if let Some((sp, ss)) = star {
            pi = sp + 1;
            si = ss + 1;
            star = Some((sp, ss + 1));
        } else {
            return false;
        }
    }
    while pi < p.len() && p[pi] == b'*' {
        pi += 1;
    }
    pi == p.len()
}

// A candidate or any directory above it matching a rule as "rule" or "*/rule".
fn path_matches(candidate: &[u8], patterns: &[Vec<u8>]) -> bool {
    let mut checks = vec![candidate];
    for (i, b) in candidate.iter().enumerate() {
        if *b == b'/' && i > 0 {
            checks.push(&candidate[..i]);
        }
    }
    patterns.iter().any(|p| {
        let mut nested = b"*/".to_vec();
        nested.extend_from_slice(p);
        checks.iter().any(|c| glob(p, c) || glob(&nested, c))
    })
}

fn normalize(value: &str, home: &str) -> String {
    let mut c = value.strip_prefix("file://").unwrap_or(value).to_string();
    let home = if home.is_empty() { "/" } else { home };
    if c == "~" {
        c = home.to_string();
    } else if let Some(rest) = c.strip_prefix("~/") {
        c = format!("{home}/{rest}");
    }
    while let Some(rest) = c.strip_prefix("./") {
        c = rest.to_string();
    }
    c
}

// matches_deny_path, over-approximated: the normalized path, its canonical
// form, and for a missing file the canonical parent joined with the name (GNU
// realpath resolves that far; BSD realpath keeps the input).
fn deny_read_clear(value: &str, home: &str, patterns: &[Vec<u8>]) -> Step<()> {
    let normalized = normalize(value, home);
    let mut candidates = vec![normalized.clone()];
    if !normalized.is_empty() {
        let path = Path::new(&normalized);
        match fs::symlink_metadata(path) {
            Ok(_) => {
                let real = fs::canonicalize(path).map_err(|_| "read-resolve")?;
                candidates.push(real.to_str().ok_or("read-resolve")?.to_string());
            }
            Err(e) if e.kind() == ErrorKind::NotFound => {
                if let (Some(parent), Some(name)) = (path.parent(), path.file_name()) {
                    let parent = if parent.as_os_str().is_empty() {
                        Path::new(".")
                    } else {
                        parent
                    };
                    if let Ok(real) = fs::canonicalize(parent) {
                        let joined = real.join(name);
                        candidates.push(joined.to_str().ok_or("read-resolve")?.to_string());
                    }
                }
            }
            Err(_) => return Err("read-resolve"),
        }
    }
    for c in &candidates {
        if !printable_ascii(c.as_bytes()) {
            return Err("read-bytes");
        }
        if path_matches(c.as_bytes(), patterns) {
            return Err("read-deny");
        }
    }
    Ok(())
}

fn audit_record(
    run_id: &str,
    time: u64,
    phase: &str,
    outcome: &str,
    exit: &str,
    duration: u64,
) -> String {
    format!(
        "{{\"schema\":1,\"run_id\":\"{run_id}\",\"time\":{time},\"version\":\"{CLI_VERSION}\",\"command\":\"hook-pre-tool\",\"host\":\"claude\",\"phase\":\"{phase}\",\"outcome\":\"{outcome}\",\"exit_code\":{exit},\"duration_seconds\":{duration},\"reason\":null}}\n"
    )
}

// The one state change of an allowed call: the audit event audit_begin and
// audit_finish would leave. A failure removes the file and defers.
fn commit(state_dir: &str, uid: u32, start: u64) -> Step<()> {
    let mut committed = COMMIT.lock().map_err(|_| "commit")?;
    if START.get().is_some_and(|start| start.elapsed() > COMMIT_BY) {
        return Err("late");
    }
    let run_id = format!("{start}-{}", random_suffix()?);
    let path = format!("{state_dir}/event-{run_id}");
    let mut file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&path)
        .map_err(|_| "audit-create")?;
    let written = (|| -> Step<()> {
        file.set_permissions(fs::Permissions::from_mode(0o600))
            .map_err(|_| "audit-mode")?;
        let meta = fs::symlink_metadata(&path).map_err(|_| "audit-mode")?;
        if !meta.is_file() || !bsd_mode_owner_ok(&meta, uid, 0o600) {
            return Err("audit-mode");
        }
        let end = now()?.max(start);
        let mut text = audit_record(&run_id, start, "started", "pending", "null", 0);
        text.push_str(&audit_record(
            &run_id,
            end,
            "finished",
            "pass",
            "0",
            end - start,
        ));
        // One write and no fsync, as the CLI appends its records: nothing
        // here waits on the disk once the file exists.
        file.write_all(text.as_bytes()).map_err(|_| "audit-write")
    })();
    if let Err(reason) = written {
        let _ = fs::remove_file(&path);
        return Err(reason);
    }
    *committed = true;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    // A new private directory only this test created: a shared temporary
    // directory may already hold an entry under a predictable name.
    fn fresh_dir(tag: &str) -> PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir =
            std::env::temp_dir().join(format!("agent-guard-{tag}-{}-{nanos}", std::process::id()));
        fs::DirBuilder::new().mode(0o700).create(&dir).unwrap();
        dir
    }

    #[test]
    fn glob_matches_shell_case() {
        assert!(glob(b"*.env", b".env"));
        assert!(glob(b"*.env", b"a/b.env"));
        assert!(glob(b"id_?sa", b"id_rsa"));
        assert!(!glob(b"id_?sa", b"id_rrsa"));
        assert!(glob(b"*", b""));
        assert!(!glob(b".env", b"x.env"));
        assert!(glob(b"*/.env", b"/a/.env"));
    }

    #[test]
    fn ancestors_are_checked() {
        let p = vec![b".ssh".to_vec()];
        assert!(path_matches(b"/home/u/.ssh/config", &p));
        assert!(path_matches(b".ssh/x", &p));
        assert!(!path_matches(b"/home/u/ssh/config", &p));
    }

    #[test]
    fn bundled_rules_have_no_shell_specific_syntax() {
        for line in DENY_READ_PATHS.split(|b| *b == b'\n') {
            if line.is_empty() || line[0] == b'#' {
                continue;
            }
            assert!(!line.iter().any(|b| matches!(b, b'[' | b'\\')));
            assert!(printable_ascii(line));
        }
    }

    #[test]
    fn version_compare() {
        assert!(version_at_least(b"8.30.1", b"8.30.0"));
        assert!(version_at_least(b"8.30.0", b"8.30.0"));
        assert!(!version_at_least(b"8.29.9", b"8.30.0"));
        assert!(!version_at_least(b"8..1", b"8.30.0"));
        assert!(version_at_least(b"9", b"8.30.0"));
    }

    #[test]
    fn event_names() {
        assert_eq!(event_time("event-1796090452-AbC123"), Some(1796090452));
        assert_eq!(event_time("event-1796090452-AbC12"), None);
        assert_eq!(event_time("event-1-AbC123-x"), None);
        assert_eq!(event_time("hook-timing.log"), None);
    }

    #[test]
    fn a_jq_that_cannot_run_defers() {
        let dir = fresh_dir("hook-test");
        let broken = dir.join("jq");
        fs::write(&broken, "#!/bin/sh\nexit 126\n").unwrap();
        fs::set_permissions(&broken, fs::Permissions::from_mode(0o755)).unwrap();
        assert_eq!(jq_accepts(&broken, b"{}"), Err("jq"));
        let working = dir.join("ok");
        fs::write(&working, "#!/bin/sh\ncat >/dev/null\n").unwrap();
        fs::set_permissions(&working, fs::Permissions::from_mode(0o755)).unwrap();
        assert_eq!(jq_accepts(&working, b"{}"), Ok(()));
        // Never reads an input larger than a pipe buffer, and never exits.
        let hung = dir.join("hung");
        fs::write(&hung, "#!/bin/sh\nexec sleep 30\n").unwrap();
        fs::set_permissions(&hung, fs::Permissions::from_mode(0o755)).unwrap();
        let started = std::time::Instant::now();
        assert_eq!(jq_accepts(&hung, &vec![b' '; 300_000]), Err("jq-timeout"));
        assert!(started.elapsed() < JQ_LIMIT + Duration::from_millis(500));
        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_trace_fifo_without_a_reader_does_not_block() {
        let dir = fresh_dir("trace");
        let fifo = dir.join("trace");
        let made = std::process::Command::new("mkfifo")
            .arg(&fifo)
            .status()
            .unwrap();
        assert!(made.success());
        std::env::set_var("AGENT_GUARD_NATIVE_TRACE", &fifo);
        let started = std::time::Instant::now();
        trace("allow");
        std::env::remove_var("AGENT_GUARD_NATIVE_TRACE");
        assert!(started.elapsed() < Duration::from_secs(1));
        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn only_the_embedded_cli_passes_the_root_check() {
        let repo = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../plugins/agent-guard");
        let root = fresh_dir("root");
        fs::create_dir_all(root.join("bin")).unwrap();
        fs::create_dir_all(root.join("config")).unwrap();
        for policy in ["config/gitleaks.toml", "config/deny-bash-patterns.txt"] {
            fs::copy(repo.join(policy), root.join(policy)).unwrap();
        }
        fs::write(root.join("bin/agent-guard"), CLI_BIN).unwrap();
        assert_eq!(plugin_root(root.as_os_str()), Err("root-lib"));
        let lib = root.join("bin/lib");
        fs::create_dir(&lib).unwrap();
        for (name, bytes) in CLI_LIB {
            fs::write(lib.join(name), bytes).unwrap();
        }
        assert!(plugin_root(root.as_os_str()).is_ok());
        let (name, bytes) = CLI_LIB[0];
        // A changed, missing or linked lib file, or a linked bin/lib.
        let mut changed = b"# next release\n".to_vec();
        changed.extend_from_slice(bytes);
        fs::write(lib.join(name), changed).unwrap();
        assert_eq!(plugin_root(root.as_os_str()), Err("root-lib"));
        fs::remove_file(lib.join(name)).unwrap();
        assert_eq!(plugin_root(root.as_os_str()), Err("root-lib"));
        fs::write(root.join(name), bytes).unwrap();
        std::os::unix::fs::symlink(root.join(name), lib.join(name)).unwrap();
        assert_eq!(plugin_root(root.as_os_str()), Err("root-lib"));
        fs::remove_file(lib.join(name)).unwrap();
        fs::write(lib.join(name), bytes).unwrap();
        fs::rename(&lib, root.join("lib-real")).unwrap();
        std::os::unix::fs::symlink(root.join("lib-real"), &lib).unwrap();
        assert_eq!(plugin_root(root.as_os_str()), Err("root-lib"));
        fs::remove_file(&lib).unwrap();
        fs::rename(root.join("lib-real"), &lib).unwrap();
        assert!(plugin_root(root.as_os_str()).is_ok());
        // A FIFO in a lib file's place is refused without waiting for a writer.
        fs::remove_file(lib.join(name)).unwrap();
        let made = std::process::Command::new("mkfifo")
            .arg(lib.join(name))
            .status()
            .unwrap();
        assert!(made.success());
        assert_eq!(plugin_root(root.as_os_str()), Err("root-lib"));
        fs::remove_file(lib.join(name)).unwrap();
        fs::write(lib.join(name), bytes).unwrap();
        // bin/agent-guard linked to a file of another name: the CLI cannot tell
        // which file runs and refuses, so the core defers even with lib beside it.
        fs::rename(
            root.join("bin/agent-guard"),
            root.join("bin/agent-guard-real"),
        )
        .unwrap();
        std::os::unix::fs::symlink(
            root.join("bin/agent-guard-real"),
            root.join("bin/agent-guard"),
        )
        .unwrap();
        assert_eq!(plugin_root(root.as_os_str()), Err("root-bin"));
        fs::remove_file(root.join("bin/agent-guard")).unwrap();
        fs::rename(
            root.join("bin/agent-guard-real"),
            root.join("bin/agent-guard"),
        )
        .unwrap();
        assert!(plugin_root(root.as_os_str()).is_ok());
        // A later release whose pin was not updated: the core defers.
        let mut next = CLI_BIN.to_vec();
        next.extend_from_slice(b"# next release\n");
        fs::write(root.join("bin/agent-guard"), next).unwrap();
        assert_eq!(plugin_root(root.as_os_str()), Err("root-bin"));
        fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn the_embedded_lib_is_the_list_the_cli_sources() {
        let listed = CLI_BIN
            .split(|b| *b == b'\n')
            .find_map(|line| line.strip_prefix(b"AG_LIB_FILES='"))
            .and_then(|rest| rest.strip_suffix(b"'"))
            .map(|names| String::from_utf8_lossy(names).into_owned());
        let embedded: Vec<&str> = CLI_LIB.iter().map(|(name, _)| *name).collect();
        assert_eq!(listed, Some(embedded.join(" ")));
    }

    #[test]
    fn the_embedded_cli_is_the_release_named_in_audit_records() {
        let version = CLI_BIN
            .split(|b| *b == b'\n')
            .find_map(|line| line.strip_prefix(b"VERSION="));
        assert_eq!(version, Some(CLI_VERSION.as_bytes()));
    }

    #[test]
    fn the_release_is_read_from_the_first_unindented_version_line() {
        let bin = b"#!/bin/sh\n  VERSION=0\nMY_VERSION=1\nVERSION=1.2.3\nVERSION=9\n";
        assert_eq!(release_named_in(bin), "1.2.3");
        assert_eq!(release_named_in(b"VERSION=4.5.6"), "4.5.6");
    }

    #[test]
    #[should_panic(expected = "not digits and dots")]
    fn a_quoted_release_is_refused() {
        release_named_in(b"VERSION=\"1.2.3\"\n");
    }

    #[test]
    #[should_panic(expected = "is empty")]
    fn an_empty_release_is_refused() {
        release_named_in(b"VERSION=\nVERSION=1.2.3\n");
    }

    #[test]
    #[should_panic(expected = "no VERSION= line")]
    fn a_cli_without_a_release_is_refused() {
        release_named_in(b"#!/bin/sh\nAG_LIB_VERSION=1.2.3\n");
    }

    #[test]
    fn normalize_like_the_cli() {
        assert_eq!(normalize("file://./././a", "/h"), "a");
        assert_eq!(normalize("~", ""), "/");
        assert_eq!(normalize("~/x", "/h"), "/h/x");
        assert_eq!(normalize("~x", "/h"), "~x");
    }
}
