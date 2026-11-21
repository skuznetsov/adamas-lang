#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
compiler="${ADAMAS_BIN:-${1:?usage: $0 ADAMAS_BIN}}"
crystal="${CRYSTAL_BIN:-$(command -v crystal)}"
safe="$root/scripts/run_safe.sh"
source="$root/regression_tests/instance_sizeof_zero_byte_static_array.cr"
work="$(mktemp -d "${TMPDIR:-/tmp}/sizeof-zero-byte-array.XXXXXX")"
trap 'rm -rf "$work"' EXIT

crystal_flags=()
if [[ "$(uname -s)" == Darwin ]]; then
  crystal_flags+=(--link-flags=-fuse-ld=/usr/bin/ld)
fi

"$safe" "$crystal" 35 4096 build --prelude=empty "${crystal_flags[@]}" "$source" -o "$work/oracle"
"$safe" "$work/oracle" 5 512 > "$work/expected"
printf 'AB\n' | diff -u - "$work/expected"

"$safe" "$compiler" 35 4096 --no-prelude --no-ast-cache --no-llvm-cache "$source" -o "$work/program"
"$safe" "$work/program" 5 512 > "$work/actual"
diff -u "$work/expected" "$work/actual"
echo 'PASS: zero-byte positive-length arrays, embedded alignment, and typed pointer operations'
