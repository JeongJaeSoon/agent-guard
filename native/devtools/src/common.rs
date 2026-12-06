use serde::Deserialize;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;
use std::io::{Read, Write};
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Output, Stdio};
use std::sync::atomic::{AtomicBool, AtomicI32, Ordering};
use std::time::{Duration, Instant};
static GROUPS: [AtomicI32; 128] = [const { AtomicI32::new(0) }; 128];
static INTERRUPTED: AtomicBool = AtomicBool::new(false);
static INTERRUPT_PIPE: AtomicI32 = AtomicI32::new(-1);
fn kill_groups() {
    for slot in &GROUPS {
        let pid = slot.load(Ordering::Relaxed);
        if pid > 0 {
            unsafe {
                libc::kill(-pid, libc::SIGKILL);
            }
        }
    }
}
extern "C" fn interrupted(signal: i32) {
    INTERRUPTED.store(true, Ordering::Relaxed);
    kill_groups();
    // With a directory to remove, only wake its thread: removing files is
    // not safe in a signal handler. That thread ends the process.
    let pipe = INTERRUPT_PIPE.load(Ordering::Relaxed);
    let byte = signal as u8;
    if pipe >= 0 && unsafe { libc::write(pipe, (&raw const byte).cast(), 1) } == 1 {
        return;
    }
    unsafe {
        libc::_exit(128 + signal);
    }
}
/// Remove a directory this run made, with whatever a child left unreadable
/// inside it: only its owner can give the permissions back.
pub fn remove_tree(path: &Path) -> std::io::Result<()> {
    fn open(path: &Path) {
        use std::os::unix::fs::PermissionsExt;
        let directory = std::fs::symlink_metadata(path).is_ok_and(|meta| meta.file_type().is_dir());
        if !directory {
            return;
        }
        let _ = std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o700));
        for entry in std::fs::read_dir(path).into_iter().flatten().flatten() {
            open(&entry.path());
        }
    }
    open(path);
    match std::fs::remove_dir_all(path) {
        Err(error) if error.kind() != std::io::ErrorKind::NotFound => Err(error),
        _ => Ok(()),
    }
}
/// Remove a temporary directory when SIGINT or SIGTERM ends the run, which a
/// destructor would not: the handler leaves through _exit.
pub fn remove_on_interrupt(path: PathBuf) -> Result<()> {
    let mut pipe = [0; 2];
    ensure(
        unsafe { libc::pipe(pipe.as_mut_ptr()) } == 0
            && pipe
                .iter()
                .all(|fd| unsafe { libc::fcntl(*fd, libc::F_SETFD, libc::FD_CLOEXEC) } == 0),
        "could not prepare interrupt cleanup",
    )?;
    std::thread::spawn(move || {
        let mut byte = 0u8;
        if unsafe { libc::read(pipe[0], (&raw mut byte).cast(), 1) } == 1 {
            // A child started as the signal arrived may still be writing.
            for _ in 0..40 {
                kill_groups();
                if remove_tree(&path).is_ok() {
                    break;
                }
                std::thread::sleep(Duration::from_millis(50));
            }
            unsafe { libc::_exit(128 + i32::from(byte)) };
        }
    });
    INTERRUPT_PIPE.store(pipe[1], Ordering::Relaxed);
    Ok(())
}
pub fn install_interrupt_cleanup() {
    unsafe {
        libc::signal(libc::SIGINT, interrupted as libc::sighandler_t);
        libc::signal(libc::SIGTERM, interrupted as libc::sighandler_t);
    }
}
struct GroupGuard {
    slot: usize,
    armed: bool,
}
impl Drop for GroupGuard {
    fn drop(&mut self) {
        let pid = GROUPS[self.slot].swap(0, Ordering::Relaxed);
        if self.armed && pid > 0 {
            unsafe {
                libc::kill(-pid, libc::SIGKILL);
            }
        }
    }
}
pub type Result<T> = std::result::Result<T, Box<dyn std::error::Error + Send + Sync>>;
pub type Env = BTreeMap<String, String>;
pub struct Subcommand {
    pub name: &'static str,
    /// Value options; `None` passes every argument through positionally.
    pub options: Option<&'static [&'static str]>,
    pub flags: &'static [&'static str],
    pub run: fn(&Args) -> Result<()>,
}
pub struct Args {
    pub values: Vec<String>,
}
impl Args {
    pub fn new(commands: &'static [Subcommand]) -> Result<(&'static Subcommand, Self)> {
        let mut values: Vec<_> = std::env::args().skip(1).collect();
        if values.is_empty() {
            return Err("a command is required".into());
        }
        let command = values.remove(0);
        let names = commands
            .iter()
            .map(|c| c.name)
            .collect::<Vec<_>>()
            .join(", ");
        if ["--help", "-h", "help"].contains(&command.as_str()) {
            println!("Usage: agent-guard-devtools <command> [options]\nCommands: {names}");
            std::process::exit(0);
        }
        let Some(spec) = commands.iter().find(|c| c.name == command) else {
            return Err(format!("unknown command; choose: {names}").into());
        };
        let Some(options) = spec.options else {
            if values.len() == 1 && ["--help", "-h"].contains(&values[0].as_str()) {
                println!("Usage: agent-guard-devtools {command} destination command [args...]");
                std::process::exit(0);
            }
            return Ok((spec, Self { values }));
        };
        let flags = spec.flags;
        if values
            .iter()
            .any(|v| ["--help", "-h"].contains(&v.as_str()))
        {
            println!(
                "Usage: agent-guard-devtools {command} [options]\nValue options: {}\nFlags: {}",
                options.join(", "),
                flags.join(", ")
            );
            std::process::exit(0);
        }
        values = values
            .into_iter()
            .flat_map(|v| {
                if v.starts_with("--") {
                    if let Some((key, value)) = v.split_once('=') {
                        return vec![key.to_owned(), value.to_owned()];
                    }
                }
                vec![v]
            })
            .collect();
        let mut index = 0;
        while index < values.len() {
            let name = values[index].as_str();
            if flags.contains(&name) {
                index += 1;
                continue;
            }
            ensure(options.contains(&name), format!("unknown option: {name}"))?;
            let start = index + 1;
            index = start;
            if name == "--shards" {
                while index < values.len() && !values[index].starts_with("--") {
                    index += 1;
                }
            } else if index < values.len() && !values[index].starts_with("--") {
                index += 1;
            }
            ensure(index > start, format!("option requires a value: {name}"))?;
        }
        Ok((spec, Self { values }))
    }
    pub fn all(&self, name: &str) -> Vec<String> {
        self.values
            .windows(2)
            .filter(|w| w[0] == name)
            .map(|w| w[1].clone())
            .collect()
    }
    pub fn get(&self, name: &str) -> Result<String> {
        self.all(name)
            .into_iter()
            .last()
            .ok_or_else(|| format!("required option: {name}").into())
    }
    pub fn opt(&self, name: &str, default: impl AsRef<str>) -> String {
        self.get(name)
            .unwrap_or_else(|_| default.as_ref().to_owned())
    }
    pub fn flag(&self, name: &str) -> bool {
        self.values.iter().any(|v| v == name)
    }
    pub fn positive(&self, name: &str, default: usize) -> Result<usize> {
        let n = self.opt(name, default.to_string()).parse()?;
        ensure(n > 0, "count must be positive")?;
        Ok(n)
    }
}
pub fn root() -> Result<PathBuf> {
    // Runtime location is independent of the machine that built the executable.
    let mut path = std::env::current_dir()?;
    loop {
        if path.join("plugins/agent-guard/bin/agent-guard").is_file() {
            return Ok(path);
        }
        if !path.pop() {
            return Err("run from inside the agent-guard repository".into());
        }
    }
}
pub fn cli() -> Result<String> {
    Ok(root()?
        .join("plugins/agent-guard/bin/agent-guard")
        .display()
        .to_string())
}
// The CLI and the code modules it sources: the files its AG_LIB_FILES names,
// in that order, from lib/ beside the file a link to the CLI names, as the CLI
// finds them. A CLI that declares no modules is one file.
pub fn cli_sources(cli: &Path) -> Result<Vec<PathBuf>> {
    // A FIFO or a device would block the read; the CLI refuses those too.
    let regular = |path: &Path| -> Result<()> {
        ensure(
            std::fs::metadata(path)?.is_file(),
            format!("not a regular file: {}", path.display()),
        )
    };
    let cli = std::fs::canonicalize(cli)?;
    regular(&cli)?;
    let text = std::fs::read(&cli)?;
    let lib = cli.parent().ok_or("CLI directory missing")?.join("lib");
    let mut declared = text.split(|byte| *byte == b'\n').filter_map(|line| {
        line.strip_prefix(b"AG_LIB_FILES='")
            .and_then(|rest| rest.strip_suffix(b"'"))
    });
    let names = declared
        .next()
        .map(|names| String::from_utf8_lossy(names).into_owned());
    ensure(declared.next().is_none(), "AG_LIB_FILES is declared twice")?;
    let mut sources = vec![cli];
    for name in names.iter().flat_map(|names| names.split_whitespace()) {
        let module = lib.join(name);
        regular(&module)?;
        sources.push(module);
    }
    Ok(sources)
}
// One digest for the CLI and its modules: the sha256 of each file, then its
// path from the CLI's directory, one line per file. The CLI refuses a linked
// bin/lib or module, so a link is part of the digest even to the same bytes.
pub fn cli_digest(cli: &Path) -> Result<String> {
    let sources = cli_sources(cli)?;
    let dir = sources[0]
        .parent()
        .ok_or("CLI directory missing")?
        .to_path_buf();
    let linked = |path: &Path| {
        std::fs::symlink_metadata(path).is_ok_and(|meta| meta.file_type().is_symlink())
    };
    let mut lines = String::new();
    if linked(&dir.join("lib")) {
        lines.push_str("link  lib\n");
    }
    for path in &sources {
        let name = path
            .strip_prefix(&dir)
            .unwrap_or(path)
            .display()
            .to_string();
        let link = if linked(path) { " (link)" } else { "" };
        lines.push_str(&format!("{}  {name}{link}\n", hash(path)?));
    }
    Ok(format!("{:x}", Sha256::digest(lines.as_bytes())))
}
pub fn absolute(path: impl AsRef<Path>) -> Result<String> {
    Ok(std::fs::canonicalize(path)?.display().to_string())
}
pub fn hash(path: impl AsRef<Path>) -> Result<String> {
    Ok(format!("{:x}", Sha256::digest(std::fs::read(path)?)))
}
pub fn parse(bytes: &[u8]) -> Result<Value> {
    let mut de = serde_json::Deserializer::from_slice(bytes);
    de.disable_recursion_limit();
    let value = serde_json::Value::deserialize(&mut de)?;
    de.end()?;
    Ok(value)
}
pub fn read_json(path: impl AsRef<Path>) -> Result<Value> {
    parse(&std::fs::read(path)?)
}
pub fn write_json(path: impl AsRef<Path>, v: &Value) -> Result<()> {
    std::fs::write(path, serde_json::to_vec_pretty(v)?)?;
    Ok(())
}
pub fn emit(v: &Value) -> Result<()> {
    println!("{}", serde_json::to_string_pretty(v)?);
    Ok(())
}
pub fn ensure(ok: bool, msg: impl AsRef<str>) -> Result<()> {
    if ok {
        Ok(())
    } else {
        Err(msg.as_ref().to_owned().into())
    }
}
pub fn number(v: &Value) -> f64 {
    v.as_f64().expect("numeric measurement")
}
pub fn median(mut v: Vec<f64>) -> f64 {
    assert!(!v.is_empty());
    assert!(v.iter().all(|x| x.is_finite()));
    v.sort_by(f64::total_cmp);
    let n = v.len();
    if n % 2 == 1 {
        v[n / 2]
    } else {
        (v[n / 2 - 1] + v[n / 2]) / 2.0
    }
}
pub fn metrics(rows: &[Value]) -> Value {
    let mut out = json!({});
    for key in rows[0].as_object().unwrap().keys() {
        out[key] = json!(median(rows.iter().map(|r| number(&r[key])).collect()));
    }
    out
}
pub fn base_env(scanner: &str) -> Result<Env> {
    Ok(Env::from([
        ("AGENT_GUARD_LOG_MODE".into(), "off".into()),
        ("AGENT_GUARD_RELEASE_CHECK".into(), "off".into()),
        ("AGENT_GUARD_GITLEAKS_BIN".into(), absolute(scanner)?),
        (
            "AGENT_GUARD_GITLEAKS_CONFIG".into(),
            root()?
                .join("plugins/agent-guard/config/gitleaks.toml")
                .display()
                .to_string(),
        ),
        ("AGENT_GUARD_PII_HOOK_MODE".into(), "off".into()),
        ("AGENT_GUARD_OUTPUT_REDACT".into(), "mask".into()),
    ]))
}
/// The settings an agent-facing command (a hook, check or exec) takes only
/// from the personal settings file when a value would loosen protection: the
/// CLI's AG_SETTINGS_FILE_ONLY and AG_SETTINGS_RANKED.
const PERSONAL_SETTINGS: [&str; 20] = [
    "DENY_READ_PATHS",
    "DENY_BASH_PATTERNS",
    "GITLEAKS_CONFIG",
    "GITLEAKS_BIN",
    "GITLEAKS_BIN_DIR",
    "GITLEAKS_HELPER_TRACE",
    "RUST_CORE_BIN",
    "PII_PROVIDER",
    "PII_REDACT_URL",
    "PII_SKIP",
    "BIN",
    "INFRA_FAILURE_MODE",
    "PROMPT_GUARD_MODE",
    "OUTPUT_REDACT",
    "DENY_READ_MODE",
    "KNOWN_VALUE_REDACT",
    "TRACKED_FILE_EXCEPTION",
    "PII_HOOK_MODE",
    "GITLEAKS_HELPER",
    "COMMAND_WRAPPING",
];

/// Whether the personal settings file takes this value (personal_settings_read):
/// the CLI refuses the whole file over one line it does not take.
fn file_takes(name: &str, value: &str) -> bool {
    let path = value.len() > 1 && value.starts_with('/');
    !value.chars().any(char::is_control)
        && match name {
            "INFRA_FAILURE_MODE" => ["open", "closed"].contains(&value),
            "PROMPT_GUARD_MODE" => ["block", "mask", "warn", "off"].contains(&value),
            "OUTPUT_REDACT"
            | "KNOWN_VALUE_REDACT"
            | "TRACKED_FILE_EXCEPTION"
            | "COMMAND_WRAPPING" => ["on", "off"].contains(&value),
            "DENY_READ_MODE" => ["block", "mask"].contains(&value),
            "PII_HOOK_MODE" => ["off", "block", "mask"].contains(&value),
            "PII_PROVIDER" => ["regex", "http", "pleno"].contains(&value),
            "PII_REDACT_URL" => !value.is_empty(),
            "PII_SKIP" => true,
            "GITLEAKS_HELPER" => value == "off" || path,
            _ => path,
        }
}

/// Points HOME at home, a directory this run made, and writes there the
/// personal settings file with each of those settings env gives a value the
/// file takes, so an agent-facing command runs with them; env keeps them for
/// a CLI from before the file. A policy file is given as a private copy: the
/// CLI refuses one inside a Git work tree.
pub fn personal_settings(env: &mut Env, home: &Path) -> Result<()> {
    use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt, PermissionsExt};
    let dir = home.join(".config/agent-guard");
    std::fs::DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(dir.join("files"))?;
    let mut lines = String::new();
    for name in PERSONAL_SETTINGS {
        let key = format!("AGENT_GUARD_{name}");
        let Some(mut value) = env.get(&key).filter(|v| file_takes(name, v)).cloned() else {
            continue;
        };
        if ["DENY_READ_PATHS", "DENY_BASH_PATTERNS", "GITLEAKS_CONFIG"].contains(&name)
            && Path::new(&value).is_file()
        {
            let copy = dir.join("files").join(name);
            std::fs::copy(&value, &copy)?;
            std::fs::set_permissions(&copy, std::fs::Permissions::from_mode(0o600))?;
            value = copy.display().to_string();
        }
        lines.push_str(&format!("{key}={value}\n"));
    }
    let file = dir.join("settings");
    if lines.is_empty() {
        match std::fs::remove_file(&file) {
            Err(error) if error.kind() != std::io::ErrorKind::NotFound => return Err(error.into()),
            _ => {}
        }
    } else {
        let staged = dir.join(".settings.new");
        std::fs::OpenOptions::new()
            .write(true)
            .create(true)
            .truncate(true)
            .mode(0o600)
            .open(&staged)?
            .write_all(lines.as_bytes())?;
        std::fs::rename(&staged, &file)?;
    }
    env.insert("HOME".into(), home.display().to_string());
    Ok(())
}
pub fn invoke(
    command: &[String],
    input: &[u8],
    env: &Env,
    cwd: Option<&Path>,
    timeout: f64,
) -> Result<(f64, Output)> {
    run(command, input, env, cwd, timeout, true)
}
/// Like invoke, but the child sees env alone: nothing of the caller's session.
pub fn invoke_isolated(
    command: &[String],
    input: &[u8],
    env: &Env,
    cwd: Option<&Path>,
    timeout: f64,
) -> Result<(f64, Output)> {
    run(command, input, env, cwd, timeout, false)
}
fn run(
    command: &[String],
    input: &[u8],
    env: &Env,
    cwd: Option<&Path>,
    timeout: f64,
    inherit: bool,
) -> Result<(f64, Output)> {
    ensure(
        !command.is_empty() && timeout.is_finite() && timeout > 0.0,
        "invalid command/timeout",
    )?;
    while INTERRUPTED.load(Ordering::Relaxed) {
        // The cleanup thread is about to end the process; start nothing new.
        std::thread::park();
    }
    let start = Instant::now();
    let mut builder = Command::new(&command[0]);
    if !inherit {
        builder.env_clear();
    }
    builder
        .args(&command[1..])
        .envs(env)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    if let Some(cwd) = cwd {
        builder.current_dir(cwd);
    }
    // Each invocation owns a process group. A timeout reaps that tree.
    unsafe {
        builder.pre_exec(|| {
            if libc::setsid() == -1 {
                return Err(std::io::Error::last_os_error());
            }
            Ok(())
        });
    }
    let mut child = builder.spawn()?;
    let pid = child.id();
    let slot = GROUPS
        .iter()
        .position(|slot| {
            slot.compare_exchange(0, pid as i32, Ordering::Relaxed, Ordering::Relaxed)
                .is_ok()
        })
        .ok_or("too many concurrent invocations")?;
    let mut guard = GroupGuard { slot, armed: true };
    let (stop, timer) = std::sync::mpsc::channel();
    let watchdog = std::thread::spawn(move || {
        if timer
            .recv_timeout(Duration::from_secs_f64(timeout))
            .is_err()
        {
            unsafe {
                libc::kill(-(pid as i32), libc::SIGKILL);
            }
            true
        } else {
            false
        }
    });
    let mut stdin = child.stdin.take().unwrap();
    let mut stdout = child.stdout.take().unwrap();
    let mut stderr = child.stderr.take().unwrap();
    let bytes = input.to_vec();
    let writer = std::thread::spawn(move || stdin.write_all(&bytes));
    let out_reader = std::thread::spawn(move || {
        let mut b = Vec::new();
        stdout.read_to_end(&mut b).map(|_| b)
    });
    let err_reader = std::thread::spawn(move || {
        let mut b = Vec::new();
        stderr.read_to_end(&mut b).map(|_| b)
    });
    let status = child.wait()?;
    let _ = writer.join();
    let stdout = out_reader.join().map_err(|_| "stdout reader panicked")??;
    let stderr = err_reader.join().map_err(|_| "stderr reader panicked")??;
    let _ = stop.send(());
    let timed_out = watchdog.join().map_err(|_| "watchdog panicked")?;
    ensure(!timed_out, "measurement timed out")?;
    guard.armed = false;
    Ok((
        start.elapsed().as_secs_f64(),
        Output {
            status,
            stdout,
            stderr,
        },
    ))
}
pub fn checked(
    command: &[String],
    input: &[u8],
    env: &Env,
    cwd: Option<&Path>,
    timeout: f64,
) -> Result<(f64, Vec<u8>)> {
    let (elapsed, out) = invoke(command, input, env, cwd, timeout)?;
    ensure(
        out.status.success(),
        format!("command failed: {} ({})", command[0], out.status),
    )?;
    Ok((elapsed, out.stdout))
}
pub fn version(command: &[&str]) -> Result<String> {
    let (_, bytes) = checked(
        &command.iter().map(|s| s.to_string()).collect::<Vec<_>>(),
        b"",
        &Env::new(),
        None,
        15.0,
    )?;
    Ok(String::from_utf8(bytes)?.trim().to_owned())
}
pub fn executable(path: &Path, text: &str) -> Result<()> {
    use std::os::unix::fs::PermissionsExt;
    std::fs::write(path, text)?;
    std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o755))?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn deadline_covers_inherited_output_pipes() {
        let start = Instant::now();
        let result = invoke(
            &["sh".into(), "-c".into(), "sleep 10 & exit 0".into()],
            b"",
            &Env::new(),
            None,
            0.05,
        );
        assert!(result.is_err());
        assert!(start.elapsed().as_secs_f64() < 2.0);
    }
}
