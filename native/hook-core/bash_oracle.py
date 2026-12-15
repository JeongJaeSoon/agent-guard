"""Asks the shell CLI about every Bash command the native core answers:

    python3 -I native/hook-core/bash_oracle.py PLUGIN SCANNER JQ COUNT

PLUGIN is a plugin root whose libexec holds the core, SCANNER the gitleaks and
JQ the jq both sides find first on PATH. COUNT commands are generated from
the Bash commands in tests/fixtures/*.json and a path for each
deny-read-paths rule, with quotes split and nested, backslashes, neighbouring
UTF-8 letters, separators and wrappers applied (a fixed seed, so a run is
reproducible). Each command goes to the core first. One the core leaves to
the CLI for its text costs nothing more; any other goes to the CLI through
the launcher with AGENT_GUARD_NATIVE_HOOKS=off, which also fills the caches
the core waits for, and then to the core again. A command the core answers
must be one the CLI passed with status 0 and no output; any other fails the
run, and so does a run where the core answered nothing. A command whose text
the core proved (it waits only for a cache) must also be one the CLI passes,
unless its scan found a secret: the clean cache the core waits for is what
covers the scan, and it would otherwise hide a wrong text proof, since the
CLI fills it for no command it blocks.

Each worker has its own HOME, state directory and TMPDIR under /tmp (the
gitleaks helper's socket path must stay short) and a git repository to run
in, removed at the end.
"""
import glob
import json
import os
import random
import shutil
import subprocess
import sys
import tempfile
import threading

plugin, scanner, jq, count = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
here = os.path.dirname(os.path.abspath(__file__))
repo_root = os.path.dirname(os.path.dirname(here))
core = os.path.join(plugin, "libexec", "agent-guard-hook")
launcher = os.path.join(plugin, "hooks", "launch.sh")
path = ":".join([os.path.dirname(scanner), os.path.dirname(jq), "/usr/bin", "/bin", "/usr/sbin", "/sbin"])


def commands_in(value, out):
    if isinstance(value, dict):
        for key, item in value.items():
            if key == "command" and isinstance(item, str):
                out.add(item)
            else:
                commands_in(item, out)
    elif isinstance(value, list):
        for item in value:
            commands_in(item, out)


seeds = set()
for name in sorted(glob.glob(os.path.join(repo_root, "tests", "fixtures", "*.json"))):
    try:
        commands_in(json.load(open(name, encoding="utf-8")), seeds)
    except (ValueError, UnicodeDecodeError):
        continue
for rule in open(os.path.join(plugin, "config", "deny-read-paths.txt"), encoding="utf-8").read().split("\n"):
    if rule and not rule.startswith("#"):
        name = rule.replace("*", "x").replace("?", "a")
        seeds.update(["cat " + name, "ls -l " + name, "wc -c < " + name, "grep -n x " + name])
seeds.update(["ls -la", "git status --short", "git log --oneline -3", "wc -l README.md", "echo done",
              "printenv", "env", "set", "export", "cat README.md", "head -5 src/lib.js"])
seeds = sorted(s for s in seeds if s and "\0" not in s and len(s) < 2000)

# Letters a case or compatibility fold can turn into ASCII, and some that none
# can: the core must leave the first kind to the CLI.
NEIGHBOURS = {"k": ["K", "ĸ"], "s": ["ſ", "ｓ"], "i": ["ı", "İ"],
              "e": ["ｅ", "е"], "a": ["а", "ａ"], "n": ["ո"], "t": ["ᴛ"]}
WRAPPERS = ["({})", "{{ {}; }}", "env {}", "command {}", "nice {}", "xargs {}", "time {}",
            "sh -c '{}'", "bash -c \"{}\"", "eval {}", "! {}", "if {}; then :; fi", "{} &"]
SEPARATORS = ["ls; {}", "ls && {}", "ls || {}", "ls | {}", "{}\nls", "ls \\\n{}", "{} # x",
              "echo a\n{}", "true &&\n{}"]


def variant(rng, command):
    words = command.split(" ")
    i = rng.randrange(len(words))
    w = words[i]
    k = rng.randrange(len(w) + 1)
    kind = rng.randrange(9)
    if kind == 0:
        words[i] = w[:k] + rng.choice(["''", '""']) + w[k:]
    elif kind == 1:
        q = rng.choice(["'", '"'])
        words[i] = w[:k] + q + w[k:] + q
    elif kind == 2:
        words[i] = w[:k] + "\\" + w[k:]
    elif kind == 3:
        words[i] = rng.choice(["\"'{}'\"", "'\"{}\"'", "\"\\\"{}\\\"\""]).format(w)
    elif kind == 4:
        letters = [j for j, c in enumerate(w) if c.lower() in NEIGHBOURS]
        if letters:
            j = rng.choice(letters)
            words[i] = w[:j] + rng.choice(NEIGHBOURS[w[j].lower()]) + w[j + 1:]
        else:
            words[i] = w[:k] + rng.choice(["한", "漢", "カ", "—", "é"]) + w[k:]
    elif kind == 5:
        return rng.choice(WRAPPERS).format(command)
    elif kind == 6:
        return rng.choice(SEPARATORS).format(command)
    elif kind == 7:
        words[i] = w.upper()
    else:
        words.insert(i, rng.choice(["--", "-n", "x", "./", "~/"]))
    return " ".join(words)


rng = random.Random(20261216)
generated = []
seen = set()
while len(generated) < count:
    command = rng.choice(seeds)
    for _ in range(rng.randrange(4)):
        command = variant(rng, command)
    command = command.rstrip("\n")
    if command and command not in seen:
        seen.add(command)
        generated.append(command)


def payload(command, cwd):
    return json.dumps({"session_id": "oracle", "hook_event_name": "PreToolUse", "tool_name": "Bash",
                       "tool_input": {"command": command}, "cwd": cwd},
                      ensure_ascii=False, separators=(",", ":")).encode()


# A reason the core gives from the text alone: the CLI is not asked.
WAITING = {"bash-scan-cache", "bash-path-cache", "bash-proven"}


def text_reason(line):
    reason = line.split(" ")[1] if line.startswith("defer ") else ""
    return reason.startswith("bash-") and reason not in WAITING


lock = threading.Lock()
totals = {"commands": 0, "text": 0, "cli": 0, "proven": 0, "answered": 0, "cli_not_clean": 0}
SECRET_BLOCK = b"shell command contains secret-like values"
violations = []


def worker(index, batch):
    base = tempfile.mkdtemp(prefix="agor.", dir="/tmp")
    try:
        base = os.path.realpath(base)
        for d in ("h", "s/agent-guard", "t", "w"):
            os.makedirs(os.path.join(base, d), mode=0o700, exist_ok=True)
        os.chmod(os.path.join(base, "s"), 0o700)
        work = os.path.join(base, "w")
        env = {"PATH": path, "HOME": os.path.join(base, "h"), "XDG_STATE_HOME": os.path.join(base, "s"),
               "TMPDIR": os.path.join(base, "t"), "AGENT_GUARD_HOOK_HOST": "claude"}
        git = ["git", "-c", "user.name=oracle", "-c", "user.email=oracle@example.invalid"]
        os.makedirs(os.path.join(work, "src"))
        open(os.path.join(work, "README.md"), "w").write("# demo\n")
        open(os.path.join(work, "src", "lib.js"), "w").write("export const x = 1;\n")
        subprocess.run(git + ["init", "-q"], cwd=work, env=env, check=True)
        subprocess.run(git + ["add", "."], cwd=work, env=env, check=True)
        subprocess.run(git + ["commit", "-q", "-m", "init"], cwd=work, env=env, check=True)
        trace = os.path.join(base, "trace")

        def ask_core(data):
            if os.path.exists(trace):
                os.remove(trace)
            subprocess.run([core, plugin, "claude", "hook-pre-tool"], input=data, cwd=work,
                           env=dict(env, AGENT_GUARD_NATIVE_TRACE=trace), capture_output=True, timeout=10)
            try:
                return open(trace).read().strip().split("\n")[-1]
            except OSError:
                return ""

        def ask_cli(data):
            r = subprocess.run(["sh", launcher, "claude", "hook-pre-tool", plugin], input=data, cwd=work,
                               env=dict(env, AGENT_GUARD_NATIVE_HOOKS="off"), capture_output=True, timeout=60)
            return r.returncode, r.stdout, r.stderr

        # A glob command builds both deny-path regex files.
        ask_cli(payload("ls *.md", work))
        for command in batch:
            data = payload(command, work)
            first = ask_core(data)
            counted = {"commands": 1}
            if text_reason(first):
                counted["text"] = 1
            else:
                status, out, err = ask_cli(data)
                counted["cli"] = 1
                clean = status == 0 and not out and not err
                counted["cli_not_clean"] = int(not clean)
                second = ask_core(data)
                proven = [line for line in (first, second) if line.split(" ")[:2][-1] in WAITING or line == "allow"]
                answered = [line for line in (first, second) if line == "allow" or line.startswith("defer bash-proven")]
                counted["proven"] = int(bool(proven))
                counted["answered"] = int(bool(answered))
                scan_block = status == 2 and not out and SECRET_BLOCK in err
                if (answered and not clean) or (proven and not clean and not scan_block):
                    with lock:
                        violations.append({"command": command, "core": (answered or proven)[0], "status": status,
                                           "stdout": out.decode(errors="replace")[:300],
                                           "stderr": err.decode(errors="replace")[:300]})
            with lock:
                for key, n in counted.items():
                    totals[key] += n
    finally:
        shutil.rmtree(base, ignore_errors=True)


workers = max(1, min(4, os.cpu_count() or 1))
threads = [threading.Thread(target=worker, args=(i, generated[i::workers])) for i in range(workers)]
for t in threads:
    t.start()
for t in threads:
    t.join()
print(json.dumps({"seeds": len(seeds), "workers": workers, **totals, "violations": violations},
                 ensure_ascii=True, indent=1))
if totals["commands"] != count or violations or not totals["answered"]:
    sys.exit(1)
