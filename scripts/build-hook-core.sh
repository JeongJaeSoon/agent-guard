#!/bin/sh
# Build the experimental native hook core (AGENT_GUARD_NATIVE_HOOKS=on) on the
# target architecture, with the .sha256 the launcher checks beside it.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
target=${1:?Rust target required}
out=${2:?output directory required}
case "$(uname -s):$(uname -m):$target" in
  Darwin:arm64:aarch64-apple-darwin)
    export MACOSX_DEPLOYMENT_TARGET=14.0 ;;
  *) echo 'build target must match the native runner; the core answers only on macOS arm64' >&2; exit 2 ;;
esac
# The core embeds bin/agent-guard and bin/lib and answers only beside those
# exact files. Its checks were reviewed against the CLI this pin names: after a
# CLI change, compare the change with native/hook-core/src/main.rs, then
# update the pin with the command below.
reviewed=$(cat "$ROOT/native/hook-core/reviewed-cli.sha256") || exit 2
current=$(cd "$ROOT" && shasum -a 256 plugins/agent-guard/bin/agent-guard plugins/agent-guard/bin/lib/*) || exit 2
if [ -z "$reviewed" ] || [ "$reviewed" != "$current" ]; then
  echo 'bin/agent-guard or bin/lib changed since the native core was reviewed against it; review native/hook-core/src/main.rs against the change, then update native/hook-core/reviewed-cli.sha256 (shasum -a 256 plugins/agent-guard/bin/agent-guard plugins/agent-guard/bin/lib/*)' >&2
  exit 3
fi
mkdir -p "$out"
out=$(CDPATH= cd -- "$out" && pwd -P)
cargo +1.85.1 build --release --locked --target "$target" --manifest-path "$ROOT/native/hook-core/Cargo.toml"
# The launcher looks for one unsuffixed name: only this target has a core.
name=agent-guard-hook
cp "$ROOT/native/hook-core/target/$target/release/agent-guard-hook" "$out/$name"
chmod 755 "$out/$name"
# The artifact itself defers a call it does not support, without reading it.
status=0
"$out/$name" "$ROOT/plugins/agent-guard" codex hook-stop </dev/null || status=$?
[ "$status" -eq 3 ]
(cd "$out" && shasum -a 256 "$name" > "$name.sha256")
