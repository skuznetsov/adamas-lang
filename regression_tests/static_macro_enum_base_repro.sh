#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
runner="$root/scripts/run_safe.sh"
candidate="${ADAMAS_BIN:-${1:-$root/bin/adamas}}"
original="${ORIGINAL_CRYSTAL_BIN:-$(command -v crystal)}"
fixture="$root/regression_tests/fixtures/static_macro_enum_base.cr"
work="$(mktemp -d "${TMPDIR:-/tmp}/static-macro-enum-base.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT
export CRYSTAL_CACHE_DIR="$work/cache" RUN_SAFE_PASSTHROUGH_STDIO=1

original_args=(build --prelude=empty --no-debug)
candidate_args=(--no-prelude --no-debug --no-ast-cache --no-llvm-cache)
if [[ "$(uname -s)" == Darwin ]]; then
  original_args+=(--link-flags=-fuse-ld=/usr/bin/ld)
  export ADAMAS_EXTRA_LINK_FLAGS="${ADAMAS_EXTRA_LINK_FLAGS:--fuse-ld=/usr/bin/ld}"
fi

check_compiler() {
  local compiler="$1" output="$work/$2"
  shift 2
  "$runner" "$compiler" 45 2048 "$@" "$fixture" -o "$output-compact"
  "$runner" "$output-compact" 5 512
  "$runner" "$compiler" 45 2048 "$@" -Dwide_enum_carrier "$fixture" -o "$output-wide"
  "$runner" "$output-wide" 5 512
  local code=0
  "$runner" "$compiler" 45 2048 "$@" -Dinvalid_enum_carrier_argument "$fixture" \
    -o "$output-invalid" >"$output-invalid.log" 2>&1 || code=$?
  if [[ "$code" != 1 || -e "$output-invalid" ]] ||
     ! grep -Eiq 'error:.*checked_state.*(UInt8|PlatformOwner::State)' "$output-invalid.log"; then
    cat "$output-invalid.log" >&2
    return 1
  fi
}

check_compiler "$original" crystal "${original_args[@]}"
check_compiler "$candidate" adamas "${candidate_args[@]}"
ADAMAS_EAGER_HIR=1 check_compiler "$candidate" adamas-eager "${candidate_args[@]}"
echo "PASS: static class macro aliases bind enum carriers in declaration order"
