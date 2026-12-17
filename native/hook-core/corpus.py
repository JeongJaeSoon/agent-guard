"""Writes tests/fixtures/native-hook-differential.json, the corpus that
compares AGENT_GUARD_NATIVE_HOOKS=on with the shell CLI through the launcher:

    python3 -I native/hook-core/corpus.py tests/fixtures/cli-differential.json \
        tests/fixtures/native-hook-differential.json \
        plugins/agent-guard/config/deny-read-paths.txt \
        tests/fixtures/native-hook-helper-control.json \
        tests/fixtures/native-hook-policy-pack.json \
        tests/fixtures/native-hook-policy-pack-org.json \
        tests/fixtures/native-hook-org-pack.json

The fourth file is the control: a helper stand-in that records its calls in a
file the helper allowlist does not name, so the differential must report the
second call a deferred scan makes there. The fifth holds the policy pack
cases and the personal settings file, for a launcher without its own checks
of them: the core answers beside a pack only where no rule applied and the
CLI would refuse no pack, and leaves every call to the CLI while a settings
file exists. The sixth holds the cases run over the organization pack in
the seventh.

Every case starts with a clean Read, so the state a warm session has exists
and the step after it is one the native core can answer.
"""
import json, sys, copy, hashlib
src, out, deny, control, packs, org, org_pack = sys.argv[1:8]
corpus = json.load(open(src))
def ev(tool_input, tool='Read'):
    return {"hook_event_name": "PreToolUse", "session_id": "parity", "cwd": "{{REPO}}",
            "tool_name": tool, "tool_input": tool_input}
# A clean Read leaves the probe cache and the reap marker a warm session has,
# so the step after it is one the native core can answer.
warm = {"args": ["hook-pre-tool"], "input": ev({"file_path": "{{REPO}}/README.md"})}
def in_scope(case):
    st = case["steps"][0]
    inp = st.get("input")
    if st["args"][0] in ("hook-user-prompt", "hook-post-tool"):
        return True
    return st["args"][0] == "hook-pre-tool" and isinstance(inp, dict) and inp.get("tool_name") in ("Read", "Write", "Edit")
cases = []
for case in corpus:
    if in_scope(case):
        c = copy.deepcopy(case)
        c["name"] = "warm-" + c["name"]
        c["steps"] = [warm] + c["steps"]
        cases.append(c)
extra = [
    ("read-relative", {"file_path": "src/lib.js"}, {}),
    ("read-dot-slash", {"file_path": "./src/lib.js"}, {}),
    ("read-tilde", {"file_path": "~/notes.txt"}, {}),
    ("read-file-url", {"file_path": "file://{{REPO}}/src/lib.js"}, {}),
    ("read-missing", {"file_path": "{{REPO}}/missing/none.txt"}, {}),
    ("read-ssh-config", {"file_path": "{{REPO}}/.ssh/config"}, {".ssh/config": "Host x\n"}),
    ("read-protected-ancestor", {"file_path": "{{REPO}}/.aws/sub/file.txt"}, {}),
    ("read-key-file", {"file_path": "{{REPO}}/id_rsa"}, {}),
    ("read-env-example-file", {"file_path": "{{REPO}}/.env.example"}, {".env.example": "MODE=\n"}),
    ("read-extra-fields", {"file_path": "{{REPO}}/src/lib.js", "offset": 1, "limit": 5}, {}),
    ("read-array-leaf", {"file_path": "{{REPO}}/src/lib.js", "more": ["{{REPO}}/.env"]}, {}),
    ("read-nested-clean", {"file_path": "{{REPO}}/src/lib.js", "more": {"a": ["x", "y"]}}, {}),
    ("read-newline-path", {"file_path": "{{REPO}}/src/lib.js\n.env"}, {}),
    ("read-empty-input", {}, {}),
    ("read-empty-path", {"file_path": ""}, {}),
    ("read-parent-dots", {"file_path": "{{REPO}}/src/../.env"}, {}),
    ("read-trailing-slash", {"file_path": "{{REPO}}/src/"}, {}),
    # Only a directory above the file matches a rule.
    ("read-under-pem-dir", {"file_path": "{{REPO}}/certs.pem/readme.txt"}, {"certs.pem/readme.txt": "plain\n"}),
    ("read-under-missing-pem-dir", {"file_path": "{{REPO}}/gone.pem/readme.txt"}, {}),
]
for name, tool_input, files in extra:
    c = {"name": name, "steps": [warm, {"args": ["hook-pre-tool"], "input": ev(tool_input)}]}
    if files:
        c["files"] = files
    cases.append(c)
cases.append({"name": "read-string-input", "steps": [warm, {"args": ["hook-pre-tool"],
              "input": ev(json.dumps({"file_path": "{{REPO}}/src/lib.js"}))}]})
cases.append({"name": "read-no-tool-input", "steps": [warm, {"args": ["hook-pre-tool"],
              "input": {"hook_event_name": "PreToolUse", "session_id": "parity", "cwd": "{{REPO}}", "tool_name": "Read"}}]})
cases.append({"name": "grep-clean", "steps": [warm, {"args": ["hook-pre-tool"],
              "input": ev({"pattern": "TODO", "path": "{{REPO}}/src"}, "Grep")}]})
cases.append({"name": "read-twice-then-protected", "steps": [warm,
              {"args": ["hook-pre-tool"], "input": ev({"file_path": "{{REPO}}/src/lib.js"})},
              {"args": ["hook-pre-tool"], "input": ev({"file_path": "{{REPO}}/.env"})}]})
cases.append({"name": "codex-read-clean", "host": "codex", "steps": [warm,
              {"args": ["hook-pre-tool"], "input": ev({"file_path": "{{REPO}}/src/lib.js"})}]})
# One Read per deny-read-paths rule, of a path that rule matches: the shell
# blocks each, and the native core must defer each.
def glob(p, s):
    if not p:
        return not s
    if p[0] == "*":
        return any(glob(p[1:], s[i:]) for i in range(len(s) + 1))
    return bool(s) and (p[0] == "?" or p[0] == s[0]) and glob(p[1:], s[1:])
rules = [l for l in open(deny).read().split("\n") if l and not l.startswith("#")]
for i, rule in enumerate(rules):
    name = rule.replace("*", "x").replace("?", "a")
    path = name if rule.startswith("/") else "{{REPO}}/" + name
    target = path.replace("{{REPO}}", "/r")
    assert glob(rule, target) or glob("*/" + rule, target), rule
    cases.append({"name": "deny-rule-%02d" % (i + 1), "rule": i + 1,
                  "steps": [warm, {"args": ["hook-pre-tool"], "input": ev({"file_path": path}), "deny": True}]})
# The last step of these blocks on a deny match: the differential tool fails
# when the shell stops blocking one, or the native core does not defer it at
# its protected-path check.
cases.append({"name": "shell-init-marker-read-protected", "env": {"AGENT_GUARD_SHELL_INIT_VERSION": "3.0.0"},
              "steps": [warm, {"args": ["hook-pre-tool"], "input": ev({"file_path": "{{REPO}}/.env"})}]})
deny_cases = {"warm-pre-read-protected-path", "shell-init-marker-read-protected", "warm-unicode-pre-read-protected-path",
              "read-ssh-config", "read-key-file", "read-array-leaf", "read-newline-path",
              "read-parent-dots", "read-under-pem-dir", "read-under-missing-pem-dir",
              "read-twice-then-protected"}
named = {c["name"]: c for c in cases}
assert deny_cases <= named.keys(), deny_cases - named.keys()
for name in deny_cases:
    named[name]["steps"][-1]["deny"] = True
# Non-ASCII or control bytes in a path: the core defers before its
# protected-path check.
for name in ("warm-unicode-pre-read-protected-path", "read-newline-path"):
    named[name]["steps"][-1]["deny"] = "leaf-bytes"
# Write and Edit: the core answers a clean scan of the bytes the CLI scans,
# and defers anything else; each step names the line the core must trace.
def wr(content, path="{{REPO}}/notes.txt", tool="Write", key="content", extra=None):
    ti = {}
    if path is not None:
        ti["file_path"] = path
    if content is not None or key == "content-null":
        ti[key if key != "content-null" else "content"] = content
    ti.update(extra or {})
    return ev(ti, tool)
korean = "".join(chr(c) for c in (0xD55C, 0xAE00, 0x20, 0xBA54, 0xBAA8))
write_cases = [
    ("write-trailing-newlines", wr("line one\nline two\n\n\n"), "allow", {}),
    ("write-crlf", wr("one\r\ntwo\r\n"), "allow", {}),
    ("write-leading-newlines", wr("\n\nafter blank lines"), "allow", {}),
    ("write-tab-escape", wr("a\tb" + chr(27) + "[0m c"), "allow", {}),
    ("write-unicode", wr(korean + " " + chr(0x1F600) + "\n"), "allow", {}),
    ("write-no-path", wr("plain text", path=None), "allow", {}),
    ("write-path-key", ev({"path": "{{REPO}}/notes.txt", "content": "plain"}, "Write"), "allow", {}),
    ("write-path-null", ev({"file_path": None, "path": "{{REPO}}/go.sum", "content": "plain"}, "Write"), "defer lockfile", {}),
    ("write-empty", wr(""), "allow", {}),
    ("write-only-newlines", wr("\n\n\n"), "allow", {}),
    ("write-null-content", wr(None, key="content-null"), "allow", {}),
    ("write-no-content", wr(None), "allow", {}),
    ("write-65536", wr("{{TEXT_65536}}"), "allow", {}),
    ("write-65537", wr("{{TEXT_65537}}"), "allow", {}),
    ("write-250000", wr("{{TEXT_250000}}"), "allow", {}),
    ("write-over-input-limit", wr("{{TEXT_270000}}"), "defer input-size", {}),
    ("write-go-sum", wr("plain", path="{{REPO}}/go.sum"), "defer lockfile", {}),
    ("write-package-lock", wr("{}", path="{{REPO}}/package-lock.json"), "defer lockfile", {}),
    ("write-yarn-lock", wr("plain", path="{{REPO}}/sub/yarn.lock"), "defer lockfile", {}),
    ("write-cargo-lock", wr("plain", path="Cargo.lock"), "defer lockfile", {}),
    ("write-uv-lock", wr("plain", path="{{REPO}}/uv.lock\n"), "defer lockfile", {}),
    ("write-lock-like", wr("plain", path="{{REPO}}/go.sum.bak"), "allow", {}),
    ("write-nul", wr("a" + chr(0) + "b"), "defer text-bytes", {}),
    ("write-number", wr(3), "defer tool-input", {}),
    ("write-true", wr(True), "defer tool-input", {}),
    ("write-token", wr("token = {{TOKEN}}\n"), "defer scan-finding", {}),
    ("write-key-block", wr("{{KEY_BLOCK}}"), "defer scan-finding", {}),
    ("write-string-input", ev(json.dumps({"file_path": "{{REPO}}/a.txt", "content": "x"}), "Write"), "defer tool-input", {}),
    ("edit-clean", wr("new text\n", tool="Edit", key="new_string", extra={"old_string": "old"}), "allow", {}),
    ("edit-empty", wr("", tool="Edit", key="new_string", extra={"old_string": "old"}), "allow", {}),
    ("edit-lockfile", wr("plain", path="{{REPO}}/go.sum", tool="Edit", key="new_string", extra={"old_string": "o"}), "allow", {}),
    ("edit-token", wr("{{TOKEN}}", tool="Edit", key="new_string", extra={"old_string": "o"}), "defer scan-finding", {}),
    # The core answers no other tool before it runs, so the launcher does not
    # start it.
    ("multiedit", ev({"file_path": "{{REPO}}/a.txt", "edits": [{"old_string": "a", "new_string": "b"}]}, "MultiEdit"), "untraced", {}),
    ("notebookedit", ev({"notebook_path": "{{REPO}}/a.ipynb", "new_source": "x"}, "NotebookEdit"), "untraced", {}),
    ("pre-grep", ev({"pattern": "TODO", "path": "{{REPO}}"}, "Grep"), "untraced", {}),
    # The helper client, installed where setup --install-gitleaks-helper puts
    # it (the case's helper field): a stand-in that records each call in a
    # file the helper owns, the same turned off, one that cannot run, and the
    # recorded checksums with no client.
    ("helper-clean", wr("plain"), "allow", {}, "listed"),
    ("helper-finding", wr("{{TOKEN}}"), "defer scan-finding", {}, "listed"),
    # The stand-in whose file is compared on every step, on a clean call: the
    # other half of the control below (helper-unlisted-finding). A core that
    # starts it and then runs out of time (defer scan-timeout, defer late)
    # leaves a second line there before the CLI's, so on a step the core can
    # answer the runner's speed would decide the comparison. With an unknown
    # setting the core leaves the call before it reads a clock or the input,
    # so each side's CLI runs the stand-in once.
    ("helper-unlisted-clean", wr("plain"), "defer env-setting",
     {"AGENT_GUARD_UNKNOWN_SETTING": "1"}, "unlisted"),
    ("helper-off", wr("plain"), "allow", {"AGENT_GUARD_GITLEAKS_HELPER": "off"}, "listed"),
    ("helper-not-executable", wr("plain"), "allow", {}, "not-executable"),
    ("helper-missing", wr("plain"), "allow", {}, "sums-only"),
    # Only the personal settings file names a client, a trace file or another
    # gitleaks directory; the CLI ignores one in the environment, and the core
    # leaves such a call to it.
    ("helper-path", wr("plain"), "defer env-setting",
     {"AGENT_GUARD_GITLEAKS_HELPER": "/nonexistent/agent-guard-scan"}, "listed"),
    ("helper-trace", wr("plain"), "defer env-setting",
     {"AGENT_GUARD_GITLEAKS_HELPER_TRACE": "/nonexistent/helper-trace"}, "listed"),
    ("gitleaks-bin-dir", wr("plain"), "defer env-setting", {"AGENT_GUARD_GITLEAKS_BIN_DIR": "/nonexistent/bin"}),
    # The marker the shell integration exports reaches every hook of a session
    # started from such a shell, and only SessionStart reads it: the core
    # answers as without it. A setting it does not know is left to the CLI.
    ("shell-init-marker-write", wr("plain"), "allow", {"AGENT_GUARD_SHELL_INIT_VERSION": "3.0.0"}),
    ("shell-init-marker-read", ev({"file_path": "{{REPO}}/src/lib.js"}), "allow", {"AGENT_GUARD_SHELL_INIT_VERSION": "3.0.0"}),
    ("shell-init-marker-finding", wr("{{TOKEN}}"), "defer scan-finding", {"AGENT_GUARD_SHELL_INIT_VERSION": "3.0.0"}),
    ("unknown-setting", wr("plain"), "defer env-setting", {"AGENT_GUARD_UNKNOWN_SETTING": "1"}),
]
# Each case the core answers runs again through a helper stand-in whose file
# is compared: it holds the scanner's arguments and the bytes it was given,
# so the core must hand over the same bytes as the shell. The stand-in is the
# one the allowlist names, here and in every -bytes case below: a core that
# passed its checks too late to answer (defer late) started it before the CLI.
write_cases += [(name + "-bytes", step_input, native, {}, "listed")
                for name, step_input, native, env, *helper in write_cases if native == "allow" and not env and not helper]
for name, step_input, native, env, *helper in write_cases:
    c = {"name": name, "steps": [warm, {"args": ["hook-pre-tool"], "input": step_input, "native": native}]}
    if env:
        c["env"] = env
    if helper:
        c["helper"] = helper[0]
    cases.append(c)
# UserPromptSubmit on both hosts: the core answers a prompt that gitleaks and
# the assignment probe both find clean, and defers anything else.
def pr(prompt, drop=False):
    p = {"hook_event_name": "UserPromptSubmit", "session_id": "parity", "cwd": "{{REPO}}"}
    if not drop:
        p["prompt"] = prompt
    return p
japanese = "".join(chr(c) for c in (0x65E5, 0x672C, 0x8A9E))
prompt_cases = [
    ("prompt-trailing-newlines", pr("fix the failing tests\n\n\n"), "allow", {}),
    ("prompt-leading-newlines", pr("\n\nafter blank lines"), "allow", {}),
    ("prompt-crlf", pr("one\r\ntwo\r\n"), "allow", {}),
    ("prompt-tab", pr("a\tb"), "allow", {}),
    ("prompt-unicode", pr(korean + " " + japanese + " " + chr(0x1F600)), "allow", {}),
    ("prompt-code-block", pr("```sh\nls -la\n```\nwhat does this print?"), "allow", {}),
    ("prompt-prose-password", pr("the password policy needs a minimum length of twelve"), "allow", {}),
    ("prompt-prose-token", pr("rotate the token after the release and update the docs"), "allow", {}),
    ("prompt-placeholder", pr("set API_KEY=<your api key> in the file"), "allow", {}),
    ("prompt-task-notification", pr("<task-notification>\n<task-id>abc123</task-id>\ndone\n</task-notification>"),
     "allow", {}),
    ("prompt-65537", pr("{{TEXT_65537}}"), "allow", {}),
    ("prompt-over-input-limit", pr("{{TEXT_270000}}"), "defer input-size", {}),
    ("prompt-token", pr("use {{TOKEN}} now"), "defer scan-finding", {}),
    ("prompt-key-block", pr("{{KEY_BLOCK}}"), "defer scan-finding", {}),
    # The values are low-entropy words gitleaks has no rule for: only the
    # assignment probe finds them.
    ("prompt-env-assignment", pr("DB_PASSWORD=swordfish-swordfish"), "defer probe-finding", {}),
    ("prompt-export-assignment", pr("export API_TOKEN=swordfish-swordfish"), "defer probe-finding", {}),
    ("prompt-colon-assignment", pr("client_secret: swordfish-swordfish"), "defer probe-finding", {}),
    ("prompt-json-assignment", pr('{"api_key":"swordfish-swordfish"}'), "defer probe-finding", {}),
    ("prompt-cr-before-key", pr("progress 100%\rAPI_KEY=swordfish-swordfish"), "defer probe-finding", {}),
    ("prompt-assignment-after-lines", pr("deploy notes\n\nDB_PASSWORD=swordfish-swordfish\n"), "defer probe-finding", {}),
    ("prompt-injected-assignment", pr("<task-notification>\n<task-id>abc123</task-id>\nDB_PASSWORD=swordfish-swordfish\n"
                                      "</task-notification>"), "defer probe-finding", {}),
    ("prompt-empty", pr(""), "defer prompt-empty", {}),
    ("prompt-only-newlines", pr("\n\n"), "defer prompt-empty", {}),
    ("prompt-null", pr(None), "defer prompt-empty", {}),
    ("prompt-missing", pr(None, drop=True), "defer prompt-empty", {}),
    ("prompt-false", pr(False), "defer prompt-empty", {}),
    ("prompt-number", pr(3), "defer prompt-type", {}),
    ("prompt-object", pr({"text": "hi"}), "defer prompt-type", {}),
    ("prompt-nul", pr("a" + chr(0) + "b"), "defer prompt-bytes", {}),
    ("prompt-escape", pr("a" + chr(27) + "[0m b"), "defer prompt-bytes", {}),
    ("prompt-record-separator", pr("a" + chr(30) + "b" + chr(31) + "c"), "defer prompt-bytes", {}),
    ("prompt-delete", pr("a" + chr(127) + "b"), "defer prompt-bytes", {}),
    ("prompt-pii-mode", pr("plain"), "defer env-setting", {"AGENT_GUARD_PII_HOOK_MODE": "block"}),
    ("prompt-guard-warn", pr("plain"), "defer env-setting", {"AGENT_GUARD_PROMPT_GUARD_MODE": "warn"}),
    ("prompt-guard-off", pr("plain"), "defer env-setting", {"AGENT_GUARD_PROMPT_GUARD_MODE": "off"}),
    ("prompt-key-name-redact", pr("plain"), "defer env-setting", {"AGENT_GUARD_KEY_NAME_REDACT": "on"}),
    ("prompt-warning-dir", pr("plain"), "defer env-setting", {"AGENT_GUARD_WARNING_DIR": "/nonexistent/warnings"}),
    ("prompt-shell-init-marker", pr("plain"), "allow", {"AGENT_GUARD_SHELL_INIT_VERSION": "3.0.0"}),
    ("prompt-helper-clean", pr("plain"), "allow", {}, "listed"),
    ("prompt-helper-finding", pr("use {{TOKEN}} now"), "defer scan-finding", {}, "listed"),
]
# Each clean prompt runs again through the helper stand-in that records the
# bytes it was given, so the core must scan the same bytes as the shell.
prompt_cases += [(name + "-bytes", step_input, native, {}, "listed")
                 for name, step_input, native, env, *helper in prompt_cases if native == "allow" and not env and not helper]
for host in ("claude", "codex"):
    for name, step_input, native, env, *helper in prompt_cases:
        c = {"name": ("codex-" if host == "codex" else "") + name,
             "steps": [warm, {"args": ["hook-user-prompt"], "input": step_input, "native": native}]}
        if host == "codex":
            c["host"] = "codex"
        if env:
            c["env"] = env
        if helper:
            c["helper"] = helper[0]
        cases.append(c)
# A blocked injected message queues a notice that the CLI prints with the next
# prompt that passes, so the core leaves that prompt to it; the one after it
# finds the queue empty again.
injected = "<task-notification>\n<task-id>abc123</task-id>\n{{KEY_BLOCK}}\n</task-notification>"
for host in ("claude", "codex"):
    c = {"name": ("codex-" if host == "codex" else "") + "prompt-after-blocked-injection", "steps": [warm,
         {"args": ["hook-user-prompt"], "input": pr(injected), "native": "defer scan-finding"},
         {"args": ["hook-user-prompt"], "input": pr("continue"), "native": "defer notice-queue"},
         {"args": ["hook-user-prompt"], "input": pr("continue"), "native": "allow"}]}
    if host == "codex":
        c["host"] = "codex"
    cases.append(c)
# PostToolUse (Claude) of a tool without the changed-file backstop: the core
# answers an output that gitleaks and the assignment pass both find clean,
# and defers anything the CLI could rewrite, before any scan where it can.
def po(response, tool="Read", tool_input=None, drop=False, name_key="tool_name"):
    p = {"hook_event_name": "PostToolUse", "session_id": "parity", "cwd": "{{REPO}}", name_key: tool,
         "tool_input": {"file_path": "{{REPO}}/src/lib.js"} if tool_input is None else tool_input}
    if not drop:
        p["tool_response"] = response
    return p
def read_out(content):
    return {"type": "text", "file": {"filePath": "{{REPO}}/src/lib.js", "content": content,
            "numLines": content.count("\n"), "startLine": 1, "totalLines": content.count("\n")}}
# The prompt cases' assignment values, and token shapes built in pieces so no
# file here holds one whole.
prompt_text = {name: step["prompt"] for name, step, *_ in prompt_cases if isinstance(step.get("prompt"), str)}
bearer = "Authorization: " + "Bear" + "er " + "q" * 16
jwt = "e" + "yJ" + "a" * 12 + ".e" + "yJ" + "b" * 12 + "." + "c" * 12
post_cases = [
    ("post-read-text", po(read_out("line one\nline two\n")), "allow", {}),
    ("post-read-unicode", po(read_out(korean + " " + japanese + " " + chr(0x1F600) + "\n")), "allow", {}),
    ("post-read-code", po(read_out("```js\nexport const x = 1; // \"quoted\" \\ tab\there\n```\n")), "allow", {}),
    ("post-read-crlf", po(read_out("one\r\ntwo\r\n")), "allow", {}),
    ("post-read-65537", po(read_out("{{TEXT_65537}}")), "allow", {}),
    ("post-read-250000", po(read_out("{{TEXT_250000}}")), "allow", {}),
    ("post-grep", po({"mode": "files_with_matches", "filenames": ["{{REPO}}/src/lib.js"], "numFiles": 1},
                     "Grep", {"pattern": "f1", "path": "{{REPO}}"}), "allow", {}),
    ("post-glob", po({"filenames": ["{{REPO}}/src/app.js", "{{REPO}}/src/lib.js"], "durationMs": 2,
                      "numFiles": 2, "truncated": False}, "Glob", {"pattern": "src/*.js"}), "allow", {}),
    ("post-webfetch", po({"bytes": 1200, "code": 200, "codeText": "OK", "result": "The page describes the release.",
                          "durationMs": 300, "url": "https://example.com/"}, "WebFetch",
                         {"url": "https://example.com/", "prompt": "summarize"}), "allow", {}),
    ("post-agent", po({"content": [{"type": "text", "text": "done: 3 files reviewed"}], "totalDurationMs": 1000,
                       "totalTokens": 500}, "Agent", {"description": "review", "prompt": "review the files"}),
     "allow", {}),
    ("post-string-response", po("plain text output\n"), "allow", {}),
    ("post-empty-string", po(""), "allow", {}),
    ("post-number", po(3.50), "allow", {}),
    ("post-true", po(True), "allow", {}),
    ("post-empty-object", po({}), "allow", {}),
    ("post-nested", po([[["deep"]], {"a": [{"b": [{"c": "leaf"}]}], "n": [1, 2.0, -0.5]}]), "allow", {}),
    ("post-null", po(None), "allow", {}),
    ("post-false", po(False), "allow", {}),
    ("post-missing", po(None, drop=True), "allow", {}),
    ("post-tool-key", po("plain", name_key="tool"), "allow", {}),
    ("post-unknown-tool", po("plain", "SomeNewTool", {}), "allow", {}),
    ("post-shell-init-marker", po(read_out("plain\n")), "allow", {"AGENT_GUARD_SHELL_INIT_VERSION": "3.0.0"}),
    ("post-helper-clean", po(read_out("plain\n")), "allow", {}, "listed"),
    ("post-helper-finding", po(read_out("token = {{TOKEN}}\n")), "defer scan-finding", {}, "listed"),
    ("post-read-token", po(read_out("token = {{TOKEN}}\n")), "defer scan-finding", {}),
    ("post-read-key-block", po(read_out("{{KEY_BLOCK}}")), "defer scan-finding", {}),
    ("post-token-in-key", po({"{{TOKEN}}": "x"}), "allow", {}),
    ("post-env-assignment", po(read_out(prompt_text["prompt-env-assignment"] + "\n")), "defer probe-finding", {}),
    ("post-json-assignment", po(read_out(prompt_text["prompt-json-assignment"])), "defer probe-finding", {}),
    ("post-bearer", po(bearer), "defer bearer", {}),
    # The CLI's bearer and JWT greps and its binary payload pass, which the
    # core runs as the CLI runs them: an output they leave as it is goes on.
    ("post-bearer-short", po("Bearer ab"), "allow", {}),
    ("post-bearer-word", po(read_out("the bearer of this note\n")), "allow", {}),
    ("post-bearer-seven", po("Bear" + "er " + "a" * 7), "allow", {}),
    ("post-bearer-eight", po("Bear" + "er " + "a" * 8), "defer bearer", {}),
    ("post-bearer-upper", po({"h": "BEAR" + "ER " + "b" * 10}), "defer bearer", {}),
    ("post-bearer-tab-seven", po("Bear" + "er\t" + "a" * 7), "allow", {}),
    ("post-bearer-tab-upper", po({"h": "BEAR" + "ER\t" + "b" * 10}), "defer bearer", {}),
    ("post-bearer-tab-read", po(read_out("x\n" + "bear" + "er \t" + "d" * 9 + "\n")), "defer bearer", {}),
    ("post-bearer-at-end", po(["x bearer"]), "allow", {}),
    ("post-bearer-finding", po(read_out("Bear" + "er ab\ntoken = {{TOKEN}}\n")), "defer scan-finding", {}),
    ("post-jwt", po(read_out(jwt + "\n")), "defer jwt", {}),
    ("post-jwt-two-parts", po(read_out(jwt.rsplit(".", 1)[0] + "\n")), "allow", {}),
    ("post-jwt-word", po("the eyJ prefix"), "allow", {}),
    ("post-image", po([{"type": "image", "source": {"type": "base64", "media_type": "image/png", "data": "iVBORw0KGgo="}}]),
     "defer binary-payload", {}),
    ("post-image-empty-data", po([{"type": "image", "source": {"type": "base64", "media_type": "image/png", "data": ""}}]),
     "allow", {}),
    ("post-mcp-image", po({"content": [{"type": "image", "data": "iVBORw0KGgo=", "mimeType": "image/png"}]},
                          "mcp__notes__read", {}), "defer binary-payload", {}),
    ("post-pdf", po({"type": "pdf", "file": {"base64": "JVBERi0xLjQ=", "originalSize": 8}}), "defer binary-payload", {}),
    ("post-mimetype-key", po({"mimeType": "text/plain", "text": "plain"}), "allow", {}),
    ("post-base64-word", po("the base64 encoder"), "allow", {}),
    ("post-base64-key", po({"base64": "plain"}), "allow", {}),
    ("post-media-type-text", po({"base64": "QUJD", "mediaType": "text/plain"}), "allow", {}),
    ("post-base64-numbers", po({"n": [1.5, 100000000000000000000, -0.0, 1e-07], "t": "base64"}), "allow", {}),
    ("post-base64-bearer-short", po({"a": "base64 note", "b": "Bear" + "er ab"}), "allow", {}),
    ("post-bash-base64", po({"stdout": "base64 -d done\n", "stderr": "", "interrupted": False}, "Bash",
                            {"command": "make"}), "allow", {}),
    ("post-base64-finding", po(read_out("base64 note\ntoken = {{TOKEN}}\n")), "defer scan-finding", {}),
    ("post-base64-helper-finding", po(read_out("base64 note\ntoken = {{TOKEN}}\n")), "defer scan-finding", {},
     "listed"),
    ("post-nul", po("a" + chr(0) + "b"), "defer response-bytes", {}),
    ("post-escape", po("a" + chr(27) + "[0m b"), "defer response-bytes", {}),
    ("post-record-separator", po("a" + chr(30) + "b"), "defer response-bytes", {}),
    ("post-delete", po("a" + chr(127) + "b"), "defer response-bytes", {}),
    ("post-control-key", po({"k" + chr(1): "v"}), "defer response-bytes", {}),
    ("post-over-input-limit", po(read_out("{{TEXT_270000}}")), "defer input-size", {}),
    ("post-many-numbers", po([0] * 10083), "defer output-size", {}),
    # A mutation tool in the clean repository: the backstop finds no change,
    # and a file tool's target is missing.
    ("post-bash", po({"stdout": "a\n", "stderr": "", "interrupted": False}, "Bash", {"command": "ls"}), "allow", {}),
    ("post-write", po({"type": "create", "filePath": "{{REPO}}/notes.txt"}, "Write",
                      {"file_path": "{{REPO}}/notes.txt", "content": "x"}), "allow", {}),
    ("post-edit", po({"filePath": "{{REPO}}/src/app.js"}, "Edit",
                     {"file_path": "{{REPO}}/src/app.js", "old_string": "a", "new_string": "b"}), "allow", {}),
    ("post-mcp", po({"content": [{"type": "text", "text": "plain"}]}, "mcp__notes__read", {}), "allow", {}),
    ("post-figma", po({"file_key": "x"}, "mcp__figma__get_design_context", {"fileKey": "x"}), "defer figma", {}),
    ("post-apply-patch", po("plain", "apply_patch", {"input": "*** Begin Patch\n*** End Patch\n"}), "defer apply-patch", {}),
    ("post-tool-key-bash", po("plain", "Bash", {"command": "ls"}, name_key="tool"), "allow", {}),
    ("post-tool-number", po("plain", 3), "defer tool", {}),
    ("post-string-tool-input", po("plain", "Read", json.dumps({"file_path": "{{REPO}}/src/lib.js"})), "defer tool-input", {}),
    ("post-output-redact-off", po(read_out("plain\n")), "defer env-setting", {"AGENT_GUARD_OUTPUT_REDACT": "off"}),
    ("post-pii-mask", po(read_out("plain\n")), "defer env-setting", {"AGENT_GUARD_PII_HOOK_MODE": "mask"}),
    ("post-deny-read-mask", po(read_out("plain\n")), "defer env-setting", {"AGENT_GUARD_DENY_READ_MODE": "mask"}),
]
# An assignment in a tool's output is what the CLI's probe finds, which the
# core runs before any scan; a bare token is left to the scan.
assigned = {"post-helper-finding", "post-read-token", "post-bearer-finding", "post-base64-finding",
            "post-base64-helper-finding"}
post_cases = [(name, step_input, "defer probe-finding" if name in assigned else native, env, *helper)
              for name, step_input, native, env, *helper in post_cases]
post_cases += [
    ("post-helper-finding-bare", po(read_out("{{TOKEN}}\n")), "defer scan-finding", {}, "listed"),
    ("post-read-token-bare", po(read_out("{{TOKEN}}\n")), "defer scan-finding", {}),
    ("post-bearer-finding-bare", po(read_out("Bear" + "er ab\n{{TOKEN}}\n")), "defer scan-finding", {}),
    ("post-base64-helper-finding-bare", po(read_out("base64 note\n{{TOKEN}}\n")), "defer scan-finding", {},
     "listed"),
]
# Not the outputs over 64 KiB: the stand-in's record of one passes the file
# size limit the scan runs under (ulimit -f 128 in dash), so the record is cut
# and the CLI masks the output; the core's unit tests hold that limit.
post_cases += [(name + "-bytes", step_input, native, {}, "listed")
               for name, step_input, native, env, *helper in post_cases
               if native == "allow" and not env and not helper and name not in ("post-read-65537", "post-read-250000")]
for name, step_input, native, env, *helper in post_cases:
    c = {"name": name, "steps": [warm, {"args": ["hook-post-tool"], "input": step_input, "native": native}]}
    if env:
        c["env"] = env
    if helper:
        c["helper"] = helper[0]
    cases.append(c)
# A repeated key, which only raw text can hold: jq and the core both keep its
# first place and last value.
dup = ('{"hook_event_name":"PostToolUse","session_id":"parity","cwd":"{{REPO}}","tool_name":"Read",'
       '"tool_input":{},"tool_response":{"a":"first","b":"middle","a":"last","c":{"x":"1","x":"2"}}}')
for name, helper in (("post-duplicate-keys", None), ("post-duplicate-keys-bytes", "listed")):
    c = {"name": name, "steps": [warm, {"args": ["hook-post-tool"], "stdin": dup, "native": "allow"}]}
    if helper:
        c["helper"] = helper
    cases.append(c)
# The changed-file backstop of a mutation tool after the repository changed:
# files the case writes (untracked, or staged with stage), and a command both
# sides run first (setup). The core answers when the added lines, the
# untracked files and a file tool's target all leave nothing to filter or
# scan directly, and every scan is clean.
def setup(script):
    return {"args": ["exec", "--", "sh", "-c", script], "stdin": ""}
def bash(cwd="{{REPO}}", tool_input=None):
    p = po({"stdout": "done\n", "stderr": "", "interrupted": False}, "Bash",
           {"command": "make"} if tool_input is None else tool_input)
    p["cwd"] = cwd
    return p
def wrote(path, tool="Write", key="file_path", cwd=None):
    ti = {key: path, "content": "x"} if tool == "Write" else {key: path, "old_string": "a", "new_string": "b"}
    p = po({"filePath": path}, tool, ti)
    if cwd:
        p["cwd"] = cwd
    return p
nul = "a" + chr(0) + "b\n"
backstop_cases = [
    # name, step input, native, files, stage, setup script
    ("backstop-untracked", bash(), "allow", {"notes/todo.txt": "plain\n", "a b/c é.txt": "x"}, False, None),
    ("backstop-staged", bash(), "allow", {"notes/todo.txt": "plain\nmore\n"}, True, None),
    ("backstop-modified", bash(), "allow", {}, False, "printf 'more\\n\\n\\n' >>README.md"),
    ("backstop-staged-then-edited", bash(), "allow", {"s.txt": "one\n"}, True, "printf 'two\\n' >>s.txt"),
    ("backstop-deleted", bash(), "allow", {}, False, "rm README.md"),
    ("backstop-no-head", bash(), "allow", {"n.txt": "new\n"}, True, "git update-ref -d HEAD"),
    ("backstop-subdir", bash("{{REPO}}/src"), "allow", {"notes.txt": "plain\n"}, True, "printf 'x\\n' >>src/lib.js"),
    ("backstop-tool-input-workdir", bash(tool_input={"command": "make", "workdir": "{{REPO}}/src"}), "allow",
     {"n.txt": "plain\n"}, False, None),
    ("backstop-ignored", bash(), "allow", {".gitignore": "build/\n", "build/out.txt": "{{TOKEN}}\n"}, False, None),
    ("backstop-mcp", po("plain", "mcp__notes__write", {"id": 7}), "allow", {"n.txt": "plain\n"}, True, None),
    ("backstop-outside-repo", bash("/"), "allow", {}, False, None),
    ("backstop-untracked-token", bash(), "defer scan-finding", {"leak.txt": "token = {{TOKEN}}\n"}, False, None),
    ("backstop-staged-token", bash(), "defer scan-finding", {"leak.txt": "token = {{TOKEN}}\n"}, True, None),
    ("backstop-modified-key-block", bash(), "defer scan-finding", {"src/lib.js": "{{KEY_BLOCK}}\n"}, False, None),
    ("backstop-lockfile-untracked", bash(), "defer untracked-lockfile", {"sub/go.sum": "m v1 h1:x\n"}, False, None),
    ("backstop-lockfile-staged", bash(), "defer diff-lockfile", {"Cargo.lock": "x = 1\n"}, True, None),
    ("backstop-nul-staged", bash(), "defer diff-bytes", {"bin.dat": nul}, True, None),
    ("backstop-long-name", bash(), "allow", {"n" * 150 + "/" + "n" * 150: "x\n"}, False, None),
    ("backstop-workdir-missing", bash("{{REPO}}/missing"), "defer workdir", {}, False, None),
    ("backstop-workdir-relative", bash("src"), "defer workdir", {}, False, None),
    ("backstop-workdir-dots", bash("{{REPO}}/src/.."), "defer workdir", {}, False, None),
    ("backstop-in-git-dir", bash("{{REPO}}/.git"), "defer git-repo", {}, False, None),
    # A working directory through a link: the CLI's cd keeps that spelling
    # in PWD and OLDPWD, while git names the repository by its real path.
    ("backstop-linked-workdir", bash("{{REPO}}-link/src"), "allow", {"n.txt": "plain\n"}, False,
     "ln -s \"$(pwd -P)\" \"$(pwd -P)-link\" && printf 'x\\n' >>src/lib.js"),
    ("backstop-write-linked", wrote("{{REPO}}-link/README.md"), "allow", {}, False,
     "ln -s \"$(pwd -P)\" \"$(pwd -P)-link\" && printf 'more\\n' >>README.md"),
    # A file tool's target: covered by the backstop when git tracks it or
    # lists it as untracked; any other existing file is scanned directly,
    # which the core answers too when the scan is clean.
    ("backstop-write-tracked", wrote("{{REPO}}/README.md"), "allow", {}, False, "printf 'more\\n' >>README.md"),
    ("backstop-write-untracked", wrote("{{REPO}}/notes.txt"), "allow", {"notes.txt": "plain\n"}, False, None),
    ("backstop-write-relative", wrote("src/lib.js"), "allow", {}, False, None),
    ("backstop-write-file-url", wrote("file://{{REPO}}/README.md"), "allow", {}, False, None),
    ("backstop-edit-tracked", wrote("{{REPO}}/src/lib.js", "Edit"), "allow", {}, False, "printf 'x\\n' >>src/lib.js"),
    ("backstop-multiedit", wrote("{{REPO}}/README.md", "MultiEdit"), "allow", {}, False, None),
    ("backstop-notebookedit", po({}, "NotebookEdit", {"notebook_path": "{{REPO}}/a.ipynb", "new_source": "x"}),
     "allow", {"a.ipynb": "{}\n"}, False, None),
    ("backstop-write-ignored", wrote("{{REPO}}/build/out.txt"), "allow",
     {".gitignore": "build/\n", "build/out.txt": "plain\n"}, False, None),
    ("backstop-write-ignored-token", wrote("{{REPO}}/build/out.txt"), "defer scan-finding",
     {".gitignore": "build/\n", "build/out.txt": "token = {{TOKEN}}\n"}, False, None),
    ("backstop-write-skip-worktree", wrote("{{REPO}}/README.md"), "allow", {}, False,
     "git update-index --skip-worktree README.md"),
    ("backstop-write-outside-repo", wrote("~/notes.txt"), "allow", {}, False,
     "printf 'plain\\n' >\"$HOME/notes.txt\""),
    ("backstop-edit-outside-repo", wrote("~/notes.txt", "Edit"), "allow", {}, False,
     "printf 'plain\\nb\\n' >\"$HOME/notes.txt\""),
    ("backstop-write-outside-token", wrote("~/leak.txt"), "defer scan-finding", {"leak.txt": "token = {{TOKEN}}\n"},
     False, "mv leak.txt \"$HOME/leak.txt\""),
    # From a working directory outside any repository, which the CLI enters
    # before it scans.
    ("backstop-write-no-repo", wrote("~/notes.txt", cwd="/"), "allow", {}, False,
     "printf 'plain\\n' >\"$HOME/notes.txt\""),
    ("backstop-write-no-repo-token", wrote("~/leak.txt", cwd="/"), "defer scan-finding",
     {"leak.txt": "token = {{TOKEN}}\n"}, False, "mv leak.txt \"$HOME/leak.txt\""),
    ("backstop-write-other-repo", wrote("~/other/a.txt"), "allow", {}, False,
     "git init -q \"$HOME/other\" && printf 'plain\\n' >\"$HOME/other/a.txt\""),
    ("backstop-write-outside-link", wrote("~/link.txt"), "allow", {}, False,
     "printf 'plain\\n' >\"$HOME/notes.txt\" && ln -s notes.txt \"$HOME/link.txt\""),
    ("backstop-write-outside-empty", wrote("~/empty.txt"), "allow", {}, False, ": >\"$HOME/empty.txt\""),
    ("backstop-write-outside-nul", wrote("~/bin.dat"), "allow", {"bin.dat": nul}, False,
     "mv bin.dat \"$HOME/bin.dat\""),
    ("backstop-write-outside-lockfile", wrote("~/go.sum"), "defer target-lockfile", {}, False,
     "printf 'm v1 h1:x\\n' >\"$HOME/go.sum\""),
    # An unreadable target (defer target-read) is in the core's unit tests:
    # the comparison reads every file a step leaves.
    # POST_TOOL_PATH_SCAN_MAX_BYTES and one byte more.
    ("backstop-write-outside-too-large", wrote("~/big.txt"), "defer target-size", {}, False,
     "head -c 10485761 /dev/zero | tr '\\000' '\\n' >\"$HOME/big.txt\""),
    ("backstop-write-pattern", wrote("{{REPO}}/star*"), "defer target-path", {"star*": "plain\n"}, False, None),
    ("backstop-write-control", wrote("{{REPO}}/a\nb"), "defer target-bytes", {}, False, None),
    ("backstop-write-number", wrote(3), "defer target", {}, False, None),
]
# Each case the core answers runs again through the helper stand-in that
# records the bytes each scan was given, and so does each finding: after a
# finding, the core's calls up to it come before the CLI's.
backstop_cases += [(name + "-bytes", step_input, native, files, stage, script, "listed")
                   for name, step_input, native, files, stage, script in list(backstop_cases)
                   if native == "allow"]
backstop_cases += [(name + "-helper", step_input, native, files, stage, script, "listed")
                   for name, step_input, native, files, stage, script, *helper in list(backstop_cases)
                   if not helper and native == "defer scan-finding"]
for name, step_input, native, files, stage, script, *helper in backstop_cases:
    steps = [warm] + ([setup(script)] if script else [])
    c = {"name": name, "steps": steps + [{"args": ["hook-post-tool"], "input": step_input, "native": native}]}
    if files:
        c["files"] = files
    if stage:
        c["stage"] = True
    if helper:
        c["helper"] = helper[0]
    cases.append(c)
# The PostToolUse cases taken from the CLI corpus.
for name, native in (("warm-post-read-clean", "allow"), ("warm-post-read-key-block", "defer scan-finding"),
                     ("warm-post-bash-clean", "allow"), ("warm-post-write-clean", "allow"),
                     ("warm-post-mcp-nested-token", "defer scan-finding"),
                     ("warm-post-mcp-text-assignment", "defer probe-finding"),
                     ("warm-post-bash-assignment", "defer probe-finding"),
                     ("warm-post-bash-token", "defer scan-finding"),
                     ("warm-post-bash-key-block", "defer scan-finding"),
                     ("warm-post-bash-changed-tree", "allow"),
                     ("warm-post-bash-changed-tree-key", "defer scan-finding")):
    step = named[name]["steps"][-1]
    assert step["args"] == ["hook-post-tool"], name
    step["native"] = native
# The prompts taken from the CLI corpus.
for name, index, native in (("warm-prompt-clean", -1, "allow"), ("warm-prompt-long", -1, "allow"),
                            ("warm-unicode-prompt-clean", -1, "allow"),
                            ("warm-prompt-token", -1, "defer scan-finding"),
                            ("warm-prompt-key-block", -1, "defer scan-finding"),
                            ("warm-codex-prompt-key-block", -1, "defer scan-finding"),
                            ("warm-unicode-prompt-key-block", -1, "defer scan-finding"),
                            ("warm-sequence-block-then-prompt-then-stop", 2, "allow")):
    step = named[name]["steps"][index]
    assert step["args"] == ["hook-user-prompt"], name
    step["native"] = native
# The clean Write and Edit cases taken from the CLI corpus are answered too.
for name in ("warm-pre-write-clean", "warm-pre-edit-clean", "warm-pre-write-protected-path",
             "warm-unicode-pre-write-clean"):
    named[name]["steps"][-1]["native"] = "allow"
# PreToolUse Bash, through a launcher that offers it to the core (see
# tests/native-hook-differential.sh). The core answers a command it proves the
# CLI passes silently, and only once the CLI would fill no cache: a glob
# command builds the deny-path regex file of the second mode, and the first
# run of a command stores its clean scan.
def bash_pre(command, native):
    return {"args": ["hook-pre-tool"], "input": ev({"command": command}, "Bash"), "native": native}
glob_step = bash_pre("ls *.md", "defer bash-glob feat-g")
for name, command, feat in [
    ("bash-ls", "ls -la", "feat-"),
    ("bash-wc", "wc -l README.md src/lib.js", "feat-"),
    ("bash-git-status", "git status --short", "feat-j"),
    ("bash-git-log", "git log --oneline -3", "feat-j"),
    ("bash-git-diff", "git diff --stat HEAD", "feat-j"),
    ("bash-grep", "grep -n plain README.md", "feat-"),
    ("bash-pipe", "cat README.md | head -1", "feat-"),
    ("bash-quoted", "ls 'src'", "feat-"),
    ("bash-cd", "cd src && ls", "feat-"),
    ("bash-hangul", "echo 한글 테스트", "feat-v"),
    ("bash-two-lines", "ls\npwd", "feat-n"),
]:
    cases.append({"name": name, "steps": [warm, glob_step, bash_pre(command, "defer bash-scan-cache " + feat),
                                          bash_pre(command, "allow")]})
# Without a glob command only the literal regex file exists; another text
# has no clean scan stored.
cases.append({"name": "bash-one-regex-file", "steps": [warm, bash_pre("ls -la", "defer bash-path-cache feat-"),
              bash_pre("ls -la", "defer bash-path-cache feat-")]})
cases.append({"name": "pre-bash", "steps": [warm, {"args": ["hook-pre-tool"], "native": "defer bash-path-cache feat-",
              "input": ev({"command": "ls -la", "description": "List files"}, "Bash")}]})
cases.append({"name": "bash-other-text", "steps": [warm, glob_step, bash_pre("ls -la", "defer bash-scan-cache feat-"),
              bash_pre("ls -l", "defer bash-scan-cache feat-")]})
# What the CLI blocks, or passes through a rule the core does not prove, is
# left to it every time.
for name, command, native in [
    ("bash-deny-path", "cat .env", "defer bash-c feat-pq"),
    ("bash-key-path", "cat id_rsa", "defer bash-c feat-pq"),
    ("bash-deny-pattern", "printenv", "defer bash-pattern feat-"),
    ("bash-deny-pattern-joined", "print'e'nv", "defer bash-pattern feat-l"),
    ("bash-git-commit", "git commit -m x", "defer bash-git feat-k"),
    ("bash-variable", "echo $HOME", "defer bash-dollar feat-d"),
]:
    cases.append({"name": name, "steps": [warm, glob_step, bash_pre(command, native), bash_pre(command, native)]})
print("rules", len(rules))
json.dump(cases, open(out, "w"), indent=1, ensure_ascii=True)
open(out, "a").write("\n")
control_cases = [{"name": "helper-unlisted-finding", "helper": "unlisted",
                  "steps": [warm, {"args": ["hook-pre-tool"], "input": wr("{{TOKEN}}"), "native": "defer scan-finding"}]}]
json.dump(control_cases, open(control, "w"), indent=1, ensure_ascii=True)
open(control, "a").write("\n")
print(len(cases))
# Policy packs in the personal layer, made by a command both sides run after
# the warm Read. Directories that cannot be listed would stop the comparison
# from reading the sandbox; the core's unit tests cover those.
def packs_setup(script):
    return {"args": ["exec", "--", "sh", "-c", 'p="$HOME/.config/agent-guard/policies"; ' + script], "stdin": ""}
pack_steps = [wr("plain"), ev({"file_path": "{{REPO}}/src/lib.js"}),
              wr("new text", tool="Edit", key="new_string", extra={"old_string": "old"})]
pack_cases = []
for name, script, native, post_native in [
    # An empty file is no JSON object: the CLI refuses every PreToolUse call.
    ("pack-json", 'mkdir -p "$p" && : >"$p/x.json"', "defer policy-pack-refused", "defer policy-pack"),
    ("pack-dangling-link", 'mkdir -p "$p" && ln -s missing.json "$p/x.json"', "defer policy-pack", None),
    # The CLI's glob skips a dot name; after a tool the core still leaves it
    # to the CLI.
    ("pack-dot-name", 'mkdir -p "$p" && : >"$p/.x.json"', "allow", "defer policy-pack"),
    ("pack-directory-is-a-file", 'mkdir -p "$(dirname "$p")" && : >"$p"', "defer policy-pack", None),
    ("pack-directory-dangling-link", 'mkdir -p "$(dirname "$p")" && ln -s missing "$p"', "defer policy-pack", None),
    ("pack-readme-only", 'mkdir -p "$p" && : >"$p/README.md"', "allow", None),
    # The personal settings file beside the policy directory, which the core
    # does not read either.
    ("settings-file", 'mkdir -p "$(dirname "$p")" && : >"$(dirname "$p")/settings"', "defer personal-settings", None),
    ("settings-dangling-link", 'mkdir -p "$(dirname "$p")" && ln -s missing "$(dirname "$p")/settings"',
     "defer personal-settings", None),
    ("pack-empty-directory", 'mkdir -p "$p"', "allow", None),
]:
    # The CLI applies a pack to PreToolUse and after a tool (its mask rules,
    # and the personal exceptions of a file it scans directly), so a prompt
    # alone is answered beside one the CLI refuses; the settings file still
    # leaves them all to the CLI.
    prompt_native = native if native == "defer personal-settings" else "allow"
    post_native = native if native != "allow" else (post_native or native)
    pack_cases.append({"name": name, "steps": [warm, packs_setup(script)] +
                       [{"args": ["hook-pre-tool"], "input": step, "native": native} for step in pack_steps] +
                       [{"args": ["hook-user-prompt"], "input": pr("plain"), "native": prompt_native},
                        {"args": ["hook-post-tool"], "input": po(read_out("plain\n")), "native": native},
                        {"args": ["hook-post-tool"], "input": bash(), "native": native},
                        {"args": ["hook-post-tool"], "input": wrote("{{REPO}}/README.md"), "native": native},
                        setup("printf 'plain\\n' >\"$HOME/notes.txt\""),
                        {"args": ["hook-post-tool"], "input": wrote("~/notes.txt"), "native": post_native}]})
# Packs the core reads as the CLI does: it goes on only where no rule applied
# and no pack is refused, and leaves every other call to the CLI. Each case
# names its packs, its repository files and its PreToolUse steps with the
# line the core must trace; native-hook-differential.sh also checks what
# the CLI answered. Secret values come from the harness placeholders, and a
# reference id from a digest, so no value is written here.
def pack_text(pack):
    text = json.dumps(pack, separators=(",", ":"))
    assert "'" not in text
    return text
def packs_written(packs):
    return packs_setup('mkdir -p "$p"' + "".join(
        " && printf '%%s\\n' '%s' >\"$p/%s\"" % (pack_text(pack), name) for name, pack in packs.items()))
def pack(rules, **extra):
    return dict({"id": "p", "version": 1, "rules": rules}, **extra)
def rule(effect, when, **extra):
    return dict({"id": "r-" + effect, "events": ["PreToolUse"], "when": when, "effect": effect}, **extra)
def allow_secret(finding_rule, value, path="notes.txt"):
    return {"id": "a-secret", "events": ["PreToolUse"], "effect": "allow", "check": "secret",
            "scope": {"repository": {"root": "{{REPO}}"}, "path": path,
                      "finding": {"rule": finding_rule, "value": value}}}
def allow_read(deny_rule, path):
    return {"id": "a-read", "events": ["PreToolUse"], "effect": "allow", "check": "read",
            "scope": {"repository": {"root": "{{REPO}}"}, "path": path, "deny_rule": deny_rule}}
q = '"'
reference = hashlib.sha256(b"agent-guard native pack reference").hexdigest()[:32]
reference = "-".join((reference[:8], reference[8:12], reference[12:16], reference[16:20], reference[20:]))
generic_text = "api_key = " + q + "{{HEX}}" + q + "\n"
reference_text = "const tokenId = " + q + reference + q + "+suffix;\n"
R = ev({"file_path": "{{REPO}}/src/lib.js"})
W = wr("plain")
E = wr("new text", tool="Edit", key="new_string", extra={"old_string": "old"})
bash_warm = [glob_step, bash_pre("ls -la", "defer bash-scan-cache feat-")]
# "expect" is what the CLI answers (the report's decision for both sides):
# allow, block, or a warning (context+message).
def pre(step, native, expect=None):
    return {"args": ["hook-pre-tool"], "input": step, "native": native,
            "expect": expect or ("allow" if native == "allow" else None)}
def post(step, native, expect=None):
    return dict(pre(step, native, expect), args=["hook-post-tool"])
def mask(tool, match="CUST-[0-9]{6}", **extra):
    return dict({"id": "r-mask", "events": ["PostToolUse"], "when": {"tool_name": tool}, "effect": "mask",
                 "match": match}, **extra)
def bash_said(text):
    return po({"stdout": text, "stderr": "", "interrupted": False}, "Bash", {"command": "make"})
applied = "defer policy-pack-applied"
refused = "defer policy-pack-refused"
excepted = "defer policy-pack-exception"
B, M = "block", "context+message"
RW = "rewrite-output"
cust = "customer CUST-123456 paid\n"
pack_decisions = [
    # A pack whose rules apply to none of these calls: the core answers each
    # one, and a secret is still left to the CLI.
    ("pack-no-rule-applies", {"p.json": pack([rule("deny", {"tool_name": "^WebFetch$"})])}, {},
     [pre(R, "allow"), pre(W, "allow"), pre(E, "allow")] + bash_warm + [bash_pre("ls -la", "allow"),
      pre(wr("{{TOKEN}}"), "defer scan-finding", B), pre(wr("{{KEY_BLOCK}}"), "defer scan-finding", B),
      pre(wr("{{TOKEN}}", tool="Edit", key="new_string", extra={"old_string": "o"}), "defer scan-finding", B)]),
    ("pack-deny", {"p.json": pack([rule("deny", {"tool_name": "^Write$"}, message="no writes here")])}, {},
     [pre(W, applied, B), pre(R, "allow"), pre(E, "allow"), post(bash_said(cust), "allow")]),
    # A mask rule that applies after a tool is the CLI's, whether or not it
    # matches and in count mode too; one for another tool is not.
    ("pack-mask", {"p.json": pack([mask("^Bash$")])}, {},
     [pre(R, "allow"), post(bash_said(cust), applied, RW), post(bash_said("nothing\n"), applied, "allow"),
      post(po(read_out(cust)), "allow")]),
    ("pack-mask-count-mode", {"p.json": pack([mask("^Bash$", mode="count")])}, {},
     [post(bash_said(cust), applied, "allow"), post(po(read_out(cust)), "allow")]),
    ("pack-mask-beside-secret", {"p.json": pack([mask("^Bash$")])}, {},
     [post(bash_said("token {{TOKEN}} " + cust), applied, RW)]),
    ("pack-mask-unknown-fact", {"p.json": pack([mask(".", when={"fact": "agent.type", "eq": "planner"})])}, {},
     [post(po(read_out(cust)), applied, RW)]),
    ("pack-mask-unknown-fact-skip", {"p.json": pack([mask(".", when={"fact": "agent.type", "eq": "planner"},
                                                          on_unknown="skip")])}, {},
     [post(po(read_out(cust)), "allow")]),
    # The CLI refuses a mask rule it cannot use before and after a tool.
    ("pack-mask-invalid", {"p.json": pack([mask("^Bash$", match="(")])}, {},
     [pre(R, refused, B), post(bash_said(cust), refused, B)]),
    ("pack-warn", {"p.json": pack([rule("warn", {"tool_name": "^Read$"}, message="reads are watched")])}, {},
     [pre(R, applied, M), pre(W, "allow")]),
    ("pack-audit", {"p.json": pack([rule("audit", {"tool_name": "^Edit$"})])}, {},
     [pre(E, applied, "allow"), pre(R, "allow")]),
    # An ask is the CLI's too. Without AI_AGENT (the comparison sets none) no
    # one can be asked, so the CLI blocks; a secret still blocks first.
    ("pack-ask", {"p.json": pack([rule("ask", {"tool_name": "^Write$"}, message="writes need a look")])}, {},
     [pre(W, applied, B), pre(wr("{{TOKEN}}"), applied, B), pre(R, "allow"), pre(E, "allow")]),
    ("pack-ask-count-mode", {"p.json": pack([rule("ask", {"tool_name": "^Write$"}, mode="count")])}, {},
     [pre(W, applied, "allow"), pre(R, "allow")]),
    ("pack-ask-and-warn", {"p.json": pack([rule("ask", {"tool_name": "^Write$"}),
                                           dict(rule("warn", {"tool_name": "^(Write|Read)$"}), id="r-warn")])}, {},
     [pre(W, applied, B), pre(R, applied, M)]),
    ("pack-deny-over-ask", {"p.json": pack([rule("ask", {"tool_name": "^Write$"}),
                                            dict(rule("deny", {"tool_name": "^Write$"}), id="r-deny")])}, {},
     [pre(W, applied, B), pre(R, "allow")]),
    ("pack-unknown-fact-asks", {"p.json": pack([rule("warn", {"fact": "agent.type", "eq": "planner"},
                                                     on_unknown="ask")])},
     {}, [pre(R, applied, B)]),
    ("pack-count-mode", {"p.json": pack([rule("deny", {"tool_name": "^Write$"})], mode="count")}, {},
     [pre(W, applied, "allow"), pre(R, "allow")]),
    ("pack-rule-count-mode", {"p.json": pack([rule("warn", {"tool_name": "^Read$"}, mode="count")])}, {},
     [pre(R, applied, "allow"), pre(W, "allow")]),
    ("pack-tool-input-matches", {"p.json": pack([rule("deny", {"tool_input_matches": "secret-plan"})])}, {},
     [pre(wr("plain", path="{{REPO}}/secret-plan.txt"), applied, B), pre(W, "allow")]),
    ("pack-unknown-fact", {"p.json": pack([rule("warn", {"fact": "agent.type", "eq": "planner"}, on_unknown="skip")])},
     {}, [pre(R, "allow")]),
    ("pack-unknown-fact-warns", {"p.json": pack([rule("warn", {"fact": "agent.type", "eq": "planner"})])},
     {}, [pre(R, applied, M)]),
    # Personal exceptions: the CLI lets a finding through only by the exact
    # value, which the core leaves to it, as it does a deny-read match.
    ("pack-allow-read-entry", {"p.json": pack([allow_read("*.envrc", "app.envrc")])}, {"app.envrc": "MODE=dev\n"},
     [pre(ev({"file_path": "{{REPO}}/app.envrc"}), "defer read-deny", "allow"), pre(R, "allow"), pre(W, "allow")]),
    ("pack-allow-read-other-entry", {"p.json": pack([allow_read("*.envrc", "app.envrc")])}, {".env": "MODE=dev\n"},
     [pre(ev({"file_path": "{{REPO}}/.env"}), "defer read-deny", B)]),
    ("pack-allow-generic-api-key", {"p.json": pack([allow_secret("generic-api-key", "{{HEX}}")])}, {},
     [pre(wr(generic_text), excepted, "allow"), pre(R, "allow")]),
    ("pack-allow-reference-id", {"p.json": pack([allow_secret("agent-guard-reference-id-concatenation", reference)])},
     {}, [pre(wr(reference_text), excepted, "allow"), pre(E, excepted, "allow")]),
    ("pack-allow-not-exact", {"p.json": pack([allow_secret("generic-api-key", "{{HEX}}0")])}, {},
     [pre(wr(generic_text), excepted, B), pre(R, "allow")]),
    ("pack-allow-other-path", {"p.json": pack([allow_secret("generic-api-key", "{{HEX}}", path="docs/*.md")])}, {},
     [pre(wr(generic_text), excepted, B)]),
    ("pack-allow-secret-real-token", {"p.json": pack([allow_secret("generic-api-key", "{{HEX}}")])}, {},
     [pre(wr("{{TOKEN}}"), excepted, B), pre(wr("{{KEY_BLOCK}}"), excepted, B)]),
    ("pack-no-exception-generic-api-key", {"p.json": pack([rule("deny", {"tool_name": "^WebFetch$"})])}, {},
     [pre(wr(generic_text), "defer scan-finding", B), pre(wr(reference_text), "defer scan-finding", B)]),
    # Packs the CLI refuses: every PreToolUse call stops.
    ("pack-allow-provider-rule", {"p.json": pack([allow_secret("github-pat", "{{HEX}}")])}, {},
     [pre(R, refused, B), pre(W, refused, B)]),
    ("pack-malformed-json", {"q.json": "{"}, {}, [pre(R, "defer policy-pack-jq", B), pre(W, "defer policy-pack-jq", B)]),
    ("pack-invalid-rule", {"p.json": {"id": "p", "version": 1, "rules": [{"id": "r", "effect": "deny"}]}}, {},
     [pre(R, refused, B)]),
    ("pack-shared-id", {"a.json": pack([rule("deny", {"tool_name": "^WebFetch$"})]),
                        "b.json": pack([rule("deny", {"tool_name": "^WebFetch$"})])}, {},
     [pre(R, refused, B)]),
    ("pack-two-personal", {"a.json": pack([rule("deny", {"tool_name": "^WebFetch$"})]),
                           "b.json": dict(pack([rule("warn", {"tool_name": "^Edit$"})]), id="q")}, {},
     [pre(R, "allow"), pre(E, applied, M)]),
]
for name, packs_installed, files, steps in pack_decisions:
    setup_step = packs_written({n: p for n, p in packs_installed.items() if not isinstance(p, str)})
    raw = {n: p for n, p in packs_installed.items() if isinstance(p, str)}
    if raw:
        setup_step["args"][-1] += "".join(" && printf '%%s\\n' '%s' >\"$p/%s\"" % (t, n) for n, t in raw.items())
    case = {"name": name, "steps": [warm, setup_step] + steps}
    if files:
        case["files"] = files
    pack_cases.append(case)
# A personal pack the CLI refuses: inside a repository.
pack_cases.append({"name": "pack-inside-repository", "steps": [warm, packs_setup(
    'mkdir -p "$(dirname "$p")" "$PWD/policies" && printf \'%s\\n\' \'' + pack_text(pack([rule("deny", {"tool_name": "^WebFetch$"})]))
    + '\' >"$PWD/policies/p.json" && ln -s "$PWD/policies" "$p"'), pre(R, "defer policy-pack", B)]})
json.dump(pack_cases, open(packs, "w"), indent=1, ensure_ascii=True)
open(packs, "a").write("\n")
# Organization packs: native-hook-differential.sh installs ORG_PACK, owned by
# root, for this corpus alone, where the sudo it needs works without a
# password; each case adds personal packs over it.
org_rule = rule("deny", {"tool_input_matches": "org-restricted"}, message="restricted by the organization")
org_cases = [
    ("org-alone", {}, {}, [pre(R, "allow"), pre(W, "allow"), pre(E, "allow")] + bash_warm + [bash_pre("ls -la", "allow"),
                           pre(wr("plain", path="{{REPO}}/org-restricted.txt"), applied, B),
                           pre(wr("{{TOKEN}}"), "defer scan-finding", B)]),
    ("org-and-personal-warn", {"p.json": pack([rule("warn", {"tool_name": "^Read$"})])}, {},
     [pre(R, applied, M), pre(W, "allow"), pre(wr("plain", path="{{REPO}}/org-restricted.txt"), applied, B)]),
    # A personal ask cannot turn the organization's deny into a prompt.
    ("org-and-personal-ask", {"p.json": pack([rule("ask", {"tool_name": "^Write$"})])}, {},
     [pre(R, "allow"), pre(W, applied, B), pre(wr("plain", path="{{REPO}}/org-restricted.txt"), applied, B)]),
    ("org-forbids-personal-exceptions", {"p.json": pack([allow_read("*.envrc", "app.envrc")])},
     {"app.envrc": "MODE=dev\n"}, [pre(ev({"file_path": "{{REPO}}/app.envrc"}), "defer read-deny", B),
                                   pre(R, "allow")]),
    ("org-personal-shared-id", {"p.json": dict(pack([rule("deny", {"tool_name": "^WebFetch$"})]), id="org-base")}, {},
     [pre(R, "allow")]),
]
org_out = []
for name, packs_installed, files, steps in org_cases:
    case = {"name": name, "steps": [warm, packs_written(packs_installed)] + steps}
    if files:
        case["files"] = files
    org_out.append(case)
json.dump(org_out, open(org, "w"), indent=1, ensure_ascii=True)
open(org, "a").write("\n")
open(org_pack, "w").write(pack_text({"id": "org-base", "version": 1, "personal_exceptions": "forbid",
                                     "rules": [org_rule]}) + "\n")
