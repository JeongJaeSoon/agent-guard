#!/usr/bin/env sh
# A jq filter (jq, gojq, jaq, gh --jq) that uses the whole env or $ENV object
# prints every variable, quoted or not, on one line or several. Reading one
# named member (#845), a field, a variable, a string or an object key named
# env passes, and so does text that only names such a filter.
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
exec sh "$ROOT/tests/helpers/pre-tool-rows.sh" \
  "${AGENT_GUARD_TEST_FIXTURE:-$ROOT/tests/fixtures/jq-env-dump.json}"
