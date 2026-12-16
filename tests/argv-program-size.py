#!/usr/bin/env python3
"""No shell word of the CLI may approach Linux's limit on one argument.

Linux refuses an exec whose argument or environment string is longer than
MAX_ARG_STRLEN (32 pages, 131,072 bytes with the NUL) with E2BIG, while macOS
has no such limit. An awk or jq program passed as one word grows with each
detector change until it fails on Linux only. This reads every word of
bin/agent-guard, bin/lib/*.sh and hooks/launch.sh as sh would (adjacent quoted
runs joined, here-document bodies skipped) and adds the size of each variable
the word expands that the same files assign a literal value. Values that come
from input at run time are not programs and count as empty.
"""

import re
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BUDGET = 96 * 1024
BREAK = b" \t\n;|&()<>"
NAME = re.compile(rb"\$(?:\{([A-Za-z_][A-Za-z0-9_]*)|([A-Za-z_][A-Za-z0-9_]*))")
ASSIGN = re.compile(rb"^([A-Za-z_][A-Za-z0-9_]*)=")


def words(data):
    """Yields (line, size, names, text, starts its line) per word; raises on
    an unclosed quote or here-document."""
    i, n, line = 0, len(data), 1
    heredocs = []
    word = None

    def done():
        nonlocal word
        if word is not None:
            yield word[0], word[1], word[2], bytes(word[3]), word[4]
        word = None

    while i < n:
        c = data[i]
        if c == 0x0A:
            yield from done()
            line += 1
            i += 1
            for tag, strip in heredocs:
                while True:
                    if i >= n:
                        raise ValueError(f"line {line}: here-document {tag!r} never ends")
                    end = data.find(b"\n", i)
                    end = n if end < 0 else end
                    body = data[i:end]
                    i = end + 1
                    line += 1
                    if (body.lstrip(b"\t") if strip else body) == tag:
                        break
            heredocs = []
            continue
        if c in BREAK:
            yield from done()
            if data.startswith(b"<<", i) and not data.startswith(b"<<<", i):
                j = i + 2
                strip = j < n and data[j] == ord("-")
                j += strip
                while j < n and data[j] in b" \t":
                    j += 1
                k = j
                while k < n and data[k] not in BREAK:
                    k += 1
                tag = data[j:k].replace(b"'", b"").replace(b'"', b"").replace(b"\\", b"")
                if tag:
                    heredocs.append((tag, strip))
                i = k
                continue
            i += 1
            continue
        if c == ord("#") and word is None:
            end = data.find(b"\n", i)
            i = n if end < 0 else end
            continue
        if word is None:
            word = [line, 0, [], bytearray(), i == 0 or data[i - 1] == 0x0A]
        if c == ord("\\"):
            if i + 1 < n and data[i + 1] == 0x0A:
                line += 1
            else:
                word[1] += 1
                word[3] += data[i + 1:i + 2]
            i += 2
            continue
        if c in (ord("'"), ord('"')):
            j = i + 1
            while j < n and data[j] != c:
                if c == ord('"') and data[j] == ord("\\"):
                    j += 1
                j += 1
            if j >= n:
                raise ValueError(f"line {line}: quote never closes")
            text = data[i + 1:j]
            word[1] += len(text)
            word[3] += text
            if c == ord('"'):
                word[2] += [a or b for a, b in NAME.findall(text)]
            line += text.count(b"\n")
            i = j + 1
            continue
        if c == ord("$"):
            match = NAME.match(data, i)
            if match:
                word[2].append(match.group(1) or match.group(2))
        word[1] += 1
        word[3] += data[i:i + 1]
        i += 1
    yield from done()
    if heredocs:
        raise ValueError("a here-document starts on the last line")


def measured(paths):
    found = [(path, *w) for path in paths for w in words(path.read_bytes())]
    # The size of each top-level assignment (a word at the start of its line:
    # the programs the files keep in constants), with the constants it
    # expands, to a fixed point; a name assigned more than once keeps its
    # largest value. Indented assignments hold run-time state.
    sizes = {}
    for _ in range(8):
        before = dict(sizes)
        for _, _, size, names, text, top in found:
            match = ASSIGN.match(text)
            if match and top:
                total = size + sum(sizes.get(name, 0) for name in names)
                sizes[match.group(1)] = max(sizes.get(match.group(1), 0), total)
        if sizes == before:
            break
    else:
        raise ValueError("variable sizes do not settle")
    for path, line, size, names, _, _ in found:
        total = size + sum(sizes.get(name, 0) for name in names)
        yield f"{path}:{line}", total


def oversized(paths):
    return [(where, total) for where, total in measured(paths) if total > BUDGET]


def check(name, paths, want_failures):
    try:
        failures = list(oversized(paths))
    except ValueError as error:
        print(f"not ok - {name}: cannot read the shell words: {error}")
        return False
    ok = len(failures) == want_failures
    print(f"{'ok' if ok else 'not ok'} - {name}")
    for where, total in failures:
        print(f"#   {where}: one word of {total} bytes (budget {BUDGET}); "
              "pass a program this long to awk as a here-document on a descriptor")
    return ok


def main():
    results = []
    with tempfile.TemporaryDirectory() as case:
        case = Path(case)
        program = "    { n++ }\n" * (BUDGET // 12 + 1)
        controls = {
            "one quoted program": (f"f() {{\n  awk '\n{program}' x\n}}\n", 1),
            "quoted runs joined by an escaped quote": (
                f"f() {{\n  awk '\n{program[: len(program) // 2]}'\\''{program[len(program) // 2 :]}'\n}}\n", 1),
            "a variable and a literal in one word": (
                f"P='\n{program[: len(program) // 2]}'\nf() {{\n  awk \"$P\"'\n{program[len(program) // 2 :]}'\n}}\n", 1),
            "a here-document body": (
                f"f() {{\n  awk -f /dev/fd/3 3<<'EOF'\n{program}EOF\n}}\n", 0),
            "two programs below the budget": (
                f"f() {{\n  awk '{program[: len(program) // 2]}'\n  awk '{program[len(program) // 2 :]}'\n}}\n", 0),
        }
        for name, (text, want) in controls.items():
            path = case / "control.sh"
            path.write_text(text)
            results.append(check(f"control: {name}", [path], want))
        unclosed = case / "unclosed.sh"
        unclosed.write_text("f() {\n  awk '{ n++ }\n}\n")
        try:
            list(oversized([unclosed]))
            print("not ok - control: an unclosed quote is reported")
            results.append(False)
        except ValueError:
            print("ok - control: an unclosed quote is reported")
    plugin = ROOT / "plugins/agent-guard"
    paths = [plugin / "bin/agent-guard", *sorted((plugin / "bin/lib").glob("*.sh")), plugin / "hooks/launch.sh"]
    results.append(check(f"no shell word of the CLI is over {BUDGET} bytes", paths, 0))
    if results[-1]:
        where, total = max(measured(paths), key=lambda item: item[1])
        print(f"# largest: {Path(where).relative_to(ROOT)} {total} bytes")
    return 0 if all(results) else 1


if __name__ == "__main__":
    sys.exit(main())
