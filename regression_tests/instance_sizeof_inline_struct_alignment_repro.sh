#!/usr/bin/env bash
# Compare natural inline user struct alignment with Crystal.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
compiler="${ADAMAS_BIN:-${1:?usage: $0 ADAMAS_BIN}}"
crystal="${CRYSTAL_BIN:-$(command -v crystal)}"
safe="$root/scripts/run_safe.sh"
source="$root/regression_tests/instance_sizeof_inline_struct_alignment.cr"
work="$(mktemp -d "${TMPDIR:-/tmp}/instance-sizeof-struct-alignment.XXXXXX")"
trap 'rm -rf "$work"' EXIT

crystal_flags=()
if [[ "$(uname -s)" == Darwin ]]; then
  crystal_flags+=(--link-flags=-fuse-ld=/usr/bin/ld)
fi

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
echo "PASS: Inline struct layout and field access match Crystal"
