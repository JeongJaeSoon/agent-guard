#!/usr/bin/env sh
# Brace expansion makes the words a command runs before any other expansion,
# so a protected file name split by a brace list or sequence (in a read or
# search operand, a redirect, a substitution, or a program a shell runs) is
# held like the name written out. Lists that make ordinary words, quoted or
# escaped braces, and braces that are no expansion (jq, awk, find, git) pass.
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
exec sh "$ROOT/tests/helpers/pre-tool-rows.sh" \
  "${AGENT_GUARD_TEST_FIXTURE:-$ROOT/tests/fixtures/brace-expansion-paths.json}"
