#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd -P)"
safe="$root/scripts/run_safe.sh"
stock="${ORIGINAL_CRYSTAL_BIN:-$(command -v crystal)}"
candidate="${1:?usage: interpolation_ensure_focused_gate.sh <candidate-compiler>}"
work="$(mktemp -d "${TMPDIR:-/tmp}/interpolation-ensure-gate.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT

export RUN_SAFE_PASSTHROUGH_STDIO=1
if [[ "$(uname -s)" == Darwin ]]; then
  export ADAMAS_EXTRA_LINK_FLAGS="${ADAMAS_EXTRA_LINK_FLAGS:--fuse-ld=/usr/bin/ld}"
  link_flags=(--link-flags=-fuse-ld=/usr/bin/ld)
else
  link_flags=()
fi

"$safe" "$stock" 240 12288 build --error-trace "${link_flags[@]}" "$root/spec/parser/parser_interpolation_payload_spec.cr" -o "$work/parser-spec" >"$work/parser-spec-build.log" 2>&1 || {
  cat "$work/parser-spec-build.log" >&2
  exit 1
}
"$safe" "$work/parser-spec" 90 2048

# Parse src/compiler/cli.cr through the candidate frontend only. This is the
# nested-if parser-progress discriminator without HIR/codegen memory costs.
"$safe" "$stock" 180 12288 build --error-trace "${link_flags[@]}" "$root/tools/parse_one.cr" -o "$work/parse-one" >"$work/parse-one-build.log" 2>&1 || {
  cat "$work/parse-one-build.log" >&2
  exit 1
}
"$safe" "$work/parse-one" 180 4096 "$root/src/compiler/cli.cr" >"$work/cli-parse.log" 2>&1 || {
  cat "$work/cli-parse.log" >&2
  exit 1
}
cat "$work/cli-parse.log"

bash "$root/regression_tests/interpolation_payload_repro.sh" "$candidate"
echo "focused interpolation parser, CLI progress, and stock differential checks passed"
