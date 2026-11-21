#!/usr/bin/env bash
# Compare generated instance storage and constructor restrictions with Crystal.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
compiler="${ADAMAS_BIN:-${1:?usage: $0 ADAMAS_BIN}}"
crystal="${CRYSTAL_BIN:-$(command -v crystal)}"
safe="$root/scripts/run_safe.sh"
fixtures="$root/regression_tests/generated_initializer_storage"
work="$(mktemp -d "${TMPDIR:-/tmp}/generated-initializer-storage.XXXXXX")"
trap 'rm -rf "$work"' EXIT

crystal_flags=()
if [[ "$(uname -s)" == Darwin ]]; then
  crystal_flags+=(--link-flags=-fuse-ld=/usr/bin/ld)
fi

"$safe" "$crystal" 35 4096 build --prelude=empty "${crystal_flags[@]}" \
  "$fixtures/valid.cr" -o "$work/crystal"
"$safe" "$work/crystal" 5 512

if "$safe" "$crystal" 35 4096 build --prelude=empty --no-codegen \
  "$fixtures/rejected.cr" >"$work/crystal-rejection" 2>&1; then
  echo "Crystal accepted an incompatible constructor argument" >&2
  exit 1
fi
grep -F "to be Int32, not UInt64" "$work/crystal-rejection"

for mode in lazy eager; do
  if [[ "$mode" == eager ]]; then
    export ADAMAS_EAGER_HIR=1
  else
    unset ADAMAS_EAGER_HIR
  fi
  "$safe" "$compiler" 35 4096 --no-prelude --no-ast-cache --no-llvm-cache \
    "$fixtures/valid.cr" -o "$work/adamas"
  "$safe" "$work/adamas" 5 512

  if "$safe" "$compiler" 35 4096 --no-prelude --no-ast-cache --no-llvm-cache \
    "$fixtures/rejected.cr" -o "$work/rejected" >"$work/adamas-rejection" 2>&1; then
    echo "Adamas ($mode) accepted an incompatible constructor argument" >&2
    exit 1
  fi
  grep -F "expects Int32, not UInt64" "$work/adamas-rejection"
done
echo "PASS: Generated initializer instance storage and typed rejection match Crystal"
