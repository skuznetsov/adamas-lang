#!/usr/bin/env bash
# Compare zero-sized Nil reference-class fields with stock Crystal and check
# that typed Nil access emits no memory operation.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
compiler="${ADAMAS_BIN:-${1:?usage: $0 ADAMAS_BIN}}"
crystal="${CRYSTAL_BIN:-$(command -v crystal)}"
safe="$root/scripts/run_safe.sh"
source="$root/regression_tests/instance_sizeof_zero_sized_nil_class_fields.cr"
work="$(mktemp -d "${TMPDIR:-/tmp}/sizeof-nil-class.XXXXXX")"
trap 'rm -rf "$work"' EXIT

stock_link=()
if [[ "$(uname -s)" == Darwin ]]; then
  stock_link=(--link-flags=-fuse-ld=/usr/bin/ld)
fi

"$safe" "$crystal" 35 4096 build --prelude=empty \
  "${stock_link[@]}" "$source" -o "$work/crystal"
"$safe" "$compiler" 35 4096 --no-prelude --no-ast-cache --no-llvm-cache \
  "$source" -o "$work/adamas"

for tool in crystal adamas; do
  "$safe" "$work/$tool" 5 512
done

# Explicit IR emission keeps this oracle independent of whether normal builds
# retain their intermediate `.ll` file.
"$safe" "$compiler" 35 4096 --no-prelude --no-ast-cache --no-llvm-cache \
  "$source" --emit llvm-ir --no-link -o "$work/adamas-layout"

# The field begins just after the object header. A load or store through its
# address would access bytes the four-byte allocation does not own.
awk '
  /^define .*@Empty\$H(clear|pointer_value)\(/ { checking = 1; count++; next }
  /^}/ { checking = 0 }
  checking && /(^|[[:space:]])(store|load|memcpy|memset)([.[:space:]]|$)/ {
    print "unexpected access to a zero-byte field: " $0 > "/dev/stderr"
    bad = 1
  }
  END { if (count != 2 || bad) exit 1 }
' "$work/adamas-layout.ll"

printf '%s\n' 'PASS: zero-sized Nil class fields, adjacent fields, and no physical Nil access'
