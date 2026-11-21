#!/usr/bin/env bash
# Compare macro-generated aliases and constructor overloads with Crystal.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
compiler="${ADAMAS_BIN:-${1:?usage: $0 ADAMAS_BIN}}"
crystal="${CRYSTAL_BIN:-$(command -v crystal)}"
safe="$root/scripts/run_safe.sh"
fixture="$root/regression_tests/generated_class_alias.cr"
work="$(mktemp -d "${TMPDIR:-/tmp}/generated-class-alias.XXXXXX")"
trap 'rm -rf "$work"' EXIT

sed "s/Left::Box.new(7)/Left::Box.new('x')/" "$fixture" >"$work/rejected.cr"

crystal_flags=()
if [[ "$(uname -s)" == Darwin ]]; then
  crystal_flags+=(--link-flags=-fuse-ld=/usr/bin/ld)
fi

"$safe" "$crystal" 35 4096 build --prelude=empty "${crystal_flags[@]}" "$fixture" -o "$work/crystal"
"$safe" "$work/crystal" 5 512
if "$safe" "$crystal" 35 4096 build --prelude=empty --no-codegen "$work/rejected.cr" >"$work/crystal-rejection" 2>&1; then
  echo "Crystal accepted an argument from the sibling class's alias" >&2
  exit 1
fi
grep -F "to 'Left::Box.new' to be (Bool | Int32) or UInt64, not Char" "$work/crystal-rejection"

for mode in lazy eager; do
  if [[ "$mode" == eager ]]; then
    export ADAMAS_EAGER_HIR=1
  else
    unset ADAMAS_EAGER_HIR
  fi
  "$safe" "$compiler" 35 4096 --no-prelude --no-ast-cache --no-llvm-cache "$fixture" -o "$work/adamas"
  "$safe" "$work/adamas" 5 512
  if "$safe" "$compiler" 35 4096 --no-prelude --no-ast-cache --no-llvm-cache "$work/rejected.cr" -o "$work/rejected" >"$work/adamas-rejection" 2>&1; then
    echo "Adamas ($mode) accepted an argument from the sibling class's alias" >&2
    exit 1
  fi
  grep -F "no overload matches Left::Box.new for argument types (Char)" "$work/adamas-rejection"
done
echo "PASS: Macro-generated aliases preserve their lexical owner and constructor restrictions"
