#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
compiler="${ADAMAS_BIN:-${1:?usage: $0 ADAMAS_BIN}}"
crystal="${CRYSTAL_BIN:-$(command -v crystal)}"
safe="$root/scripts/run_safe.sh"
source="$root/regression_tests/pointer_store_source_result.cr"
work="$(mktemp -d "${TMPDIR:-/tmp}/pointer-store-result.XXXXXX")"
trap 'rm -rf "$work"' EXIT

link=()
if [[ "$(uname -s)" == Darwin ]]; then
  link+=(--link-flags=-fuse-ld=/usr/bin/ld)
fi

sed 's/def assign(pointer : Pointer(Int32), value : Int32) : Int32/def assign(pointer : Pointer(Int32), value : Int32) : Bool/' \
  "$source" > "$work/bad_return.cr"
sed 's/def assign_byte(pointer : Pointer(UInt8)) : UInt8/def assign_byte(pointer : Pointer(UInt8)) : Int32/' \
  "$source" > "$work/bad_literal_return.cr"
sed 's/pointer\[0_i64\] = 19/pointer[0_i64] = 256/' "$source" > "$work/bad_literal_range.cr"
sed 's/pointer.value=(17_u8)/pointer.value=(17)/' "$source" > "$work/bad_literal_call.cr"
sed -e 's/value : UInt16/value : Int16/' -e 's/, 31_u16)/, 31_i16)/' \
  "$source" > "$work/bad_expression_range.cr"

for mode in crystal lazy eager; do
  case "$mode" in
    crystal) build=("$safe" "$crystal" 35 4096 build --prelude=empty "${link[@]}") ;;
    lazy) build=(env ADAMAS_EAGER_MONO=0 "$safe" "$compiler" 35 4096 --no-prelude --no-ast-cache --no-llvm-cache) ;;
    eager) build=(env ADAMAS_EAGER_MONO=1 "$safe" "$compiler" 35 4096 --no-prelude --no-ast-cache --no-llvm-cache) ;;
  esac
  "${build[@]}" "$source" -o "$work/program"
  "$safe" "$work/program" 5 512
  for failure in bad_return bad_literal_return bad_literal_range bad_literal_call bad_expression_range; do
    if "${build[@]}" "$work/$failure.cr" -o "$work/invalid" > "$work/invalid.log" 2>&1; then
      echo "$mode accepted $failure" >&2
      exit 1
    fi
    case "$failure" in
      bad_return) expected='must return Bool.*returning Int32' ;;
      bad_literal_return) expected='must return Int32.*returning UInt8' ;;
      bad_literal_range) expected='(no overload matches|expected.*Pointer\(UInt8\)).*\[\]=' ;;
      bad_literal_call) expected='expected.*Pointer\(UInt8\).*value=' ;;
      bad_expression_range) expected='(no overload matches|expected.*Pointer\(UInt32\)).*\[\]=' ;;
    esac
    grep -Eq "$expected" "$work/invalid.log" || { cat "$work/invalid.log" >&2; exit 1; }
  done
done
echo "PASS: pointer assignment results, contextual numeric conversion, and strict rejection"
