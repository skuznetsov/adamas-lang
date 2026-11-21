#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
compiler="${ADAMAS_BIN:-${1:?usage: $0 ADAMAS_BIN}}"
crystal="${CRYSTAL_BIN:-$(command -v crystal)}"
safe="$root/scripts/run_safe.sh"
source="$root/regression_tests/instance_sizeof_nil_struct_ivars.cr"
work="$(mktemp -d "${TMPDIR:-/tmp}/sizeof-nil-struct-ivars.XXXXXX")"
trap 'rm -rf "$work"' EXIT

crystal_flags=()
if [[ "$(uname -s)" == Darwin ]]; then
  crystal_flags+=(--link-flags=-fuse-ld=/usr/bin/ld)
fi

"$safe" "$crystal" 35 4096 build --prelude=empty "${crystal_flags[@]}" "$source" -o "$work/oracle"
"$safe" "$work/oracle" 5 512 > "$work/expected"
printf 'N\n' | diff -u - "$work/expected"

"$safe" "$compiler" 35 4096 --no-prelude --no-ast-cache --no-llvm-cache "$source" -o "$work/program"
"$safe" "$work/program" 5 512 > "$work/actual"
diff -u "$work/expected" "$work/actual"
echo 'PASS: zero-byte Nil struct ivars, generic layouts, and adjacent field storage'
