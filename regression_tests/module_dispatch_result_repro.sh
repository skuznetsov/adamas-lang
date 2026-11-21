#!/usr/bin/env bash
# Scope the native oracle to dispatch and strict checking of the concrete bodies.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
runner="$root/scripts/run_safe.sh"
candidate="${ADAMAS_BIN:-${1:-$root/bin/adamas}}"
original="${ORIGINAL_CRYSTAL_BIN:-${ORIGINAL_CRYSTAL:-$(command -v crystal)}}"
fixture="$root/regression_tests/fixtures/module_dispatch_result.cr"
work="$(mktemp -d "${TMPDIR:-/tmp}/module-dispatch-result.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT
[[ -x "$candidate" && -x "$original" ]]

export CRYSTAL_CACHE_DIR="$work/cache"
original_args=(build --prelude=empty --no-debug)
candidate_args=(--no-prelude --no-debug --no-ast-cache --no-llvm-cache)
if [[ "$(uname -s)" == Darwin ]]; then
  original_args+=(--link-flags=-fuse-ld=/usr/bin/ld)
  export ADAMAS_EXTRA_LINK_FLAGS="${ADAMAS_EXTRA_LINK_FLAGS:--fuse-ld=/usr/bin/ld}"
fi

check_compiler() {
  local compiler="$1" flavor="$2"
  shift 2
  local output="$work/$flavor"
  if ! "$runner" "$compiler" 45 2048 "$@" "$fixture" -o "$output" >"$output.build" 2>&1 ||
     ! "$runner" "$output" 5 512 >"$output.run" 2>&1; then
    cat "$output.build" >&2
    [[ ! -f "$output.run" ]] || cat "$output.run" >&2
    return 1
  fi

  local probe diagnostic code
  for probe in invalid_module_body invalid_module_argument; do
    case "$probe" in
      invalid_module_body) diagnostic='SlowGate#passes.*must return Bool.*returning Int32' ;;
      invalid_module_argument) diagnostic='(no overload matches|expected argument).*passes.*UInt32.*Bool' ;;
    esac
    code=0
    "$runner" "$compiler" 45 2048 "$@" "-D$probe" "$fixture" -o "$output-$probe" \
      >"$output-$probe.build" 2>&1 || code=$?
    if [[ "$code" != 1 || -e "$output-$probe" ]] ||
       ! grep -Eiq "error:.*$diagnostic" "$output-$probe.build"; then
      cat "$output-$probe.build" >&2
      return 1
    fi
  done
}

check_compiler "$original" crystal "${original_args[@]}"
check_compiler "$candidate" adamas "${candidate_args[@]}"
echo "PASS: module dispatch selects concrete layouts and keeps strict result and argument checks"
