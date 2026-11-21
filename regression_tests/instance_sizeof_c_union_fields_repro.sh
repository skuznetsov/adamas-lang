#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
compiler="${ADAMAS_BIN:-${1:?usage: $0 ADAMAS_BIN}}"
crystal="${ORIGINAL_CRYSTAL_BIN:-${CRYSTAL_BIN:-$(command -v crystal)}}"
safe="$root/scripts/run_safe.sh"
source="$root/regression_tests/instance_sizeof_c_union_fields.cr"
work="$(mktemp -d "${TMPDIR:-/tmp}/instance-sizeof-c-union-fields.XXXXXX")"
trap 'rm -rf "$work"' EXIT

crystal_flags=()
if [[ "$(uname -s)" == Darwin ]]; then
  crystal_flags+=(--link-flags=-fuse-ld=/usr/bin/ld)
fi

"$safe" "$crystal" 35 4096 build --prelude=empty "${crystal_flags[@]}" "$source" -o "$work/crystal"
"$safe" "$work/crystal" 5 512

for eager in 0 1; do
  ADAMAS_EAGER_HIR="$eager" "$safe" "$compiler" 35 4096 \
    --no-prelude --no-ast-cache --no-llvm-cache "$source" -o "$work/adamas-$eager"
  "$safe" "$work/adamas-$eager" 5 512
done
echo "PASS: C union field overlap, size, alignment, and value copies match Crystal"
