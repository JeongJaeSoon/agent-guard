# shellcheck shell=sh
# A data file of bin/agent-guard, which sources it: comments and quoted
# assignments only (tests/lib-files.sh). The last line names its release.

# One row per supported lockfile: basename, kind byte for a whole file, kind
# byte for a diff fragment. A fragment kind is uppercase when the format needs
# whole-file context that a hunk lacks (see filter_lockfile_records). The
# path allowlist in config/gitleaks.toml must name the same files.
LOCKFILE_TABLE='go.sum g g
package-lock.json p P
yarn.lock y y
Cargo.lock c C
uv.lock u U'
AG_LIB_VERSION=3.19.2
