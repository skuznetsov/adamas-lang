#!/usr/bin/env bash
# Match C aggregate size, alignment, and stored values against Crystal.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
compiler="${ADAMAS_BIN:-${1:?usage: $0 ADAMAS_BIN}}"
crystal="${CRYSTAL_BIN:-$(command -v crystal)}"
safe="$root/scripts/run_safe.sh"
source="$root/regression_tests/instance_sizeof_c_struct_fields.cr"
work="$(mktemp -d "${TMPDIR:-/tmp}/instance-sizeof-c-fields.XXXXXX")"
trap 'rm -rf "$work"' EXIT

crystal_flags=()
if [[ "$(uname -s)" == Darwin ]]; then
  crystal_flags+=(--link-flags=-fuse-ld=/usr/bin/ld)
fi

"$safe" "$crystal" 35 4096 build --prelude=empty "${crystal_flags[@]}" \
  "$source" -o "$work/crystal"
"$safe" "$compiler" 35 4096 --no-prelude --no-ast-cache --no-llvm-cache \
  "$source" -o "$work/adamas"
for tool in crystal adamas; do
  echo "Checking $tool"
  "$safe" "$work/$tool" 5 512
done
echo "PASS: C struct sizes, field offsets, and reads match Crystal"
