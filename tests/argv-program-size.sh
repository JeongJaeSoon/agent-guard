#!/bin/sh
# See tests/argv-program-size.py.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
exec python3 "$ROOT/tests/argv-program-size.py"
