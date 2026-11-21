#!/usr/bin/env bash
# Compare inline StaticArray tuple element geometry and field storage with Crystal.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
compiler="${ADAMAS_BIN:-${1:?usage: $0 ADAMAS_BIN}}"
crystal="${CRYSTAL_BIN:-$(command -v crystal)}"
safe="$root/scripts/run_safe.sh"
work="$(mktemp -d "${TMPDIR:-/tmp}/instance-sizeof-static-tuple-array.XXXXXX")"
trap 'rm -rf "$work"' EXIT

crystal_flags=()
if [[ "$(uname -s)" == Darwin ]]; then
  crystal_flags+=(--link-flags=-fuse-ld=/usr/bin/ld)
fi

for fixture in instance_sizeof_static_array_tuple_fields instance_sizeof_wide_static_array_tuple_fields; do
  source="$root/regression_tests/$fixture.cr"
  "$safe" "$crystal" 35 4096 build --prelude=empty "${crystal_flags[@]}" \
    "$source" -o "$work/crystal"
  "$safe" "$work/crystal" 5 512

  for eager in 0 1; do
    if [[ "$eager" == 1 ]]; then
      export ADAMAS_EAGER_HIR=1
    else
      unset ADAMAS_EAGER_HIR
    fi
    "$safe" "$compiler" 35 4096 --no-prelude --no-ast-cache --no-llvm-cache \
      "$source" -o "$work/adamas"
    "$safe" "$work/adamas" 5 512
  done
done
echo "PASS: StaticArray tuple size, stride, field offsets, and values match Crystal"
