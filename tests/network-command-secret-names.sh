#!/usr/bin/env sh
# The curl/wget secret-name deny rule is read per command: a secret name in
# another command of the line passes, while one that curl or wget names after
# the program, or that an earlier stage of its pipeline expands, stays
# blocked, and so does a line where curl or wget is not a plain command name.
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
exec sh "$ROOT/tests/helpers/pre-tool-rows.sh" \
  "${AGENT_GUARD_TEST_FIXTURE:-$ROOT/tests/fixtures/network-command-secret-names.json}"
