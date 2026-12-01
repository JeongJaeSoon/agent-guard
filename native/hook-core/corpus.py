"""Writes tests/fixtures/native-hook-differential.json, the corpus that
compares AGENT_GUARD_NATIVE_HOOKS=on with the shell CLI through the launcher:

    python3 -I native/hook-core/corpus.py tests/fixtures/cli-differential.json \
        tests/fixtures/native-hook-differential.json \
        plugins/agent-guard/config/deny-read-paths.txt

Every case starts with a clean Read, so the state a warm session has exists
and the step after it is one the native core can answer.
"""
import json, sys, copy
src, out, deny = sys.argv[1], sys.argv[2], sys.argv[3]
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
    if st["args"][0] == "hook-user-prompt":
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
deny_cases = {"warm-pre-read-protected-path", "warm-unicode-pre-read-protected-path",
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
print("rules", len(rules))
json.dump(cases, open(out, "w"), indent=1, ensure_ascii=True)
open(out, "a").write("\n")
print(len(cases))
