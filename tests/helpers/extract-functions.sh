#!/bin/sh
# Usage: sh extract-functions.sh SOURCE EXISTING_OUTPUT_DIR FUNCTION...
# Callers own cleanup and source only the named bodies, never CLI startup.
# The code modules in lib/ beside SOURCE are read with it, as the CLI sources
# them, so a function is found once across the CLI and its modules.
set -eu
SOURCE=$1 OUTPUT=$2
shift 2
[ "$#" -gt 0 ] || exit 2
FILES=$SOURCE
for lib in "$(dirname -- "$SOURCE")"/lib/*.sh; do
  [ -f "$lib" ] || continue
  FILES="$FILES
$lib"
done
for function do
  # One path per line: a path with a space stays one operand.
  # shellcheck disable=SC2086
  (IFS='
' && set -f && awk -v name="$function" '
    $0 == name "() {" || $0 == name "() (" || index($0, name "() (  # ") == 1 {
      starts++; copying=1; closer = substr($0, length(name) + 4, 1) == "{" ? "}" : ")"
    }
    copying { print }
    copying && $0 == closer { ends++; copying=0 }
    END { if (starts != 1 || ends != 1 || copying) exit 1 }
  ' $FILES) >"$OUTPUT/$function.sh" || {
    printf 'not ok - cannot isolate %s exactly once\n' "$function" >&2
    exit 1
  }
  sh -n "$OUTPUT/$function.sh"
done
