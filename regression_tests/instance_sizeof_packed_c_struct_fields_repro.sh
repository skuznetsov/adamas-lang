#!/usr/bin/env bash
# Match packed C aggregate size, alignment, nested field accesses, and canaries against Crystal.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
compiler="${ADAMAS_BIN:-${1:?usage: $0 ADAMAS_BIN}}"
crystal="${CRYSTAL_BIN:-$(command -v crystal)}"
safe="$root/scripts/run_safe.sh"
source="$root/regression_tests/instance_sizeof_packed_c_struct_fields.cr"
work="$(mktemp -d "${TMPDIR:-/tmp}/instance-sizeof-packed-c-fields.XXXXXX")"
trap 'rm -rf "$work"' EXIT

crystal_flags=()
if [[ "$(uname -s)" == Darwin ]]; then
  crystal_flags+=(--link-flags=-fuse-ld=/usr/bin/ld)
fi

"$safe" "$crystal" 35 4096 build --prelude=empty "${crystal_flags[@]}" \
  "$source" -o "$work/crystal"
if ! "$safe" "$compiler" 35 4096 "$source" --no-prelude --no-ast-cache --no-llvm-cache \
  --emit llvm-ir --no-link -o "$work/adamas-ir" > "$work/adamas-ir.log" 2>&1; then
  tail -80 "$work/adamas-ir.log" >&2
  exit 1
fi
if ! awk '
  /^define / {
    in_getter = ($0 ~ /PackedOwner/ && $0 ~ /get_wide/)
    in_setter = ($0 ~ /PackedOwner/ && $0 ~ /set_wide/)
    in_rebound_getter = ($0 ~ /PackedOwner/ && $0 ~ /get_rebound_wide/)
    in_argument_getter = ($0 ~ /read_packed_inner_wide/)
  }
  in_getter && /load i32, ptr .*align 1([,[:space:]]|$)/ { byte_load = 1 }
  in_setter && /store i32 .*ptr .*align 1([,[:space:]]|$)/ { byte_store = 1 }
  in_rebound_getter && /load i32, ptr .*align 1([,[:space:]]|$)/ { rebound_load = 1 }
  in_argument_getter && /load i32, ptr .*align 1([,[:space:]]|$)/ { argument_load = 1 }
  /^}/ {
    in_getter = 0
    in_setter = 0
    in_rebound_getter = 0
    in_argument_getter = 0
  }
  END { exit !(byte_load && byte_store && rebound_load && argument_load) }
' "$work/adamas-ir.ll"; then
  echo "FAIL: packed direct/rebound/argument accesses lack align-1 i32 load/store in LLVM IR" >&2
  exit 1
fi
"$safe" "$compiler" 35 4096 --no-prelude --no-ast-cache --no-llvm-cache \
  "$source" -o "$work/adamas"
for tool in crystal adamas; do
  echo "Checking $tool"
  "$safe" "$work/$tool" 5 512
done

cat > "$work/shadowed.cr" <<'CRYSTAL'
module AnnotationScope
  class Packed
  end

  lib Layout
    @[Packed]
    struct Invalid
      byte : UInt8
    end
  end
end

sizeof(AnnotationScope::Layout::Invalid)
CRYSTAL

cat > "$work/own-lib.cr" <<'CRYSTAL'
module AnnotationScope
  lib Packed
    @[Packed]
    struct Invalid
      byte : UInt8
    end
  end
end

sizeof(AnnotationScope::Packed::Invalid)
CRYSTAL

reference=("$safe" "$crystal" 35 4096 build --prelude=empty "${crystal_flags[@]}")
candidate=("$safe" "$compiler" 35 4096 --no-prelude --no-ast-cache --no-llvm-cache)
for tool in reference candidate; do
  if [[ "$tool" == reference ]]; then
    build=("${reference[@]}")
  else
    build=("${candidate[@]}")
  fi
  for invalid in shadowed own-lib; do
    if "${build[@]}" "$work/$invalid.cr" -o "$work/invalid" > "$work/$tool.log" 2>&1; then
      echo "FAIL: $tool accepted the invalid Packed annotation in $invalid" >&2
      exit 1
    fi
    grep -F 'Packed is not an annotation' "$work/$tool.log"
  done
done
echo "PASS: packed C struct geometry, nested accesses, and annotation binding match Crystal"
