#!/usr/bin/env bash
# Macro text includes the whitespace before interpolation even when its
# source span ends at the previous token.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
compiler="${ADAMAS_BIN:-${1:?usage: $0 ADAMAS_BIN}}"
stock="${CRYSTAL_BIN:-$(command -v crystal)}"
safe="$root/scripts/run_safe.sh"
fixture="$root/regression_tests/fixtures/macro_piece_text.cr"
work="$(mktemp -d "${TMPDIR:-/tmp}/macro-piece-text.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT

export RUN_SAFE_PASSTHROUGH_STDIO=1
stock_options=()
if [[ "$(uname -s)" == Darwin ]]; then
  export ADAMAS_EXTRA_LINK_FLAGS="${ADAMAS_EXTRA_LINK_FLAGS:--fuse-ld=/usr/bin/ld}"
  stock_options=(--link-flags=-fuse-ld=/usr/bin/ld)
fi

for mode in stock candidate; do
  if [[ "$mode" == stock ]]; then
    build=("$safe" "$stock" 60 4096 build --prelude=empty "${stock_options[@]}")
  else
    build=("$safe" "$compiler" 60 4096 --no-prelude --no-ast-cache --no-llvm-cache)
  fi

  "${build[@]}" "$fixture" -o "$work/$mode" >"$work/$mode-build.log" 2>&1 || {
    cat "$work/$mode-build.log" >&2
    exit 1
  }

  status=0
  "$safe" "$work/$mode" 5 512 || status=$?
  if [[ "$status" != 0 ]]; then
    echo "$mode failed to preserve macro literal text (exit $status)" >&2
    exit 1
  fi

  echo "$mode preserved the nested macro's token gaps and runtime returns"
done
