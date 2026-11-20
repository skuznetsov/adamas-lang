#!/usr/bin/env bash
# Differential enum backing-width check against stock Crystal.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd -P)"
safe="$root/scripts/run_safe.sh"
stock="${ORIGINAL_CRYSTAL_BIN:-$(command -v crystal)}"
candidate="${1:-${ADAMAS_BIN:-$root/bin/adamas}}"
work="$(mktemp -d "${TMPDIR:-/tmp}/enum-base-width.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT
export CRYSTAL_CACHE_DIR="$work/cache" RUN_SAFE_PASSTHROUGH_STDIO=1
link=()
if [[ "$(uname -s)" == Darwin ]]; then
  link=(--link-flags=-fuse-ld=/usr/bin/ld)
  export ADAMAS_EXTRA_LINK_FLAGS="${ADAMAS_EXTRA_LINK_FLAGS:--fuse-ld=/usr/bin/ld}"
fi

cat > "$work/enum_base_width.cr" <<'CR'
lib C
  fun exit(status : Int32) : NoReturn
end

enum ByteCode : UInt8
  Zero
  Mark = 153
end

enum SignedCode : Int8
  Negative = -1
  Zero = 0
end

enum WideCode : UInt64
  Zero
  Large = 4294967297
end

alias ByteAlias = ByteCode

BYTE_MARK = ByteCode::Mark
WIDE_MARK = WideCode::Large

class ByteHolder
  def initialize(@left : UInt8, @code : ByteAlias, @right : UInt8)
  end

  def check
    C.exit(11) unless @left == 43_u8 && @right == 97_u8
    C.exit(12) unless @code.value == 153_u8
    @code = ByteCode::Zero
    C.exit(13) unless @code.value == 0_u8
    C.exit(14) unless @left == 43_u8 && @right == 97_u8
  end
end

class SignedHolder
  def initialize(@left : UInt8, @code : SignedCode, @right : UInt8)
  end

  def check
    C.exit(21) unless @left == 43_u8 && @right == 97_u8
    C.exit(22) unless @code.value == -1_i8
    C.exit(23) unless @code.value.to_i64 == -1_i64
    @code = SignedCode::Zero
    C.exit(24) unless @code.value == 0_i8
    C.exit(25) unless @left == 43_u8 && @right == 97_u8
  end
end

class WideHolder
  def initialize(@left : UInt8, @code : WideCode, @right : UInt8)
  end

  def check
    C.exit(31) unless @left == 43_u8 && @right == 97_u8
    C.exit(32) unless @code.value == 4294967297_u64
  end
end

def wide_round_trip(value : WideCode) : WideCode
  value
end

def wide_union_round_trip(value : WideCode | UInt8) : WideCode | UInt8
  value
end

C.exit(1) unless instance_sizeof(ByteHolder) == 8
C.exit(2) unless instance_sizeof(SignedHolder) == 8
C.exit(3) unless instance_sizeof(WideHolder) == 24
C.exit(15) unless BYTE_MARK.value.to_u64 == 153_u64
C.exit(26) unless SignedCode::Negative.value.to_i64 == -1_i64
C.exit(33) unless WIDE_MARK.value.to_u64 == 4294967297_u64

byte_slot = ByteCode::Zero
byte_pointer = pointerof(byte_slot)
byte_pointer.value = BYTE_MARK
C.exit(16) unless byte_pointer.value.value == 153_u8

wide_slot = WideCode::Zero
wide_pointer = pointerof(wide_slot)
wide_pointer.value = WIDE_MARK
C.exit(36) unless wide_pointer.value.value == 4294967297_u64

wide_union = wide_union_round_trip(WIDE_MARK)
if wide_union.is_a?(WideCode)
  C.exit(34) unless wide_union.value == 4294967297_u64
else
  C.exit(35)
end

ByteHolder.new(43_u8, BYTE_MARK, 97_u8).check
SignedHolder.new(43_u8, SignedCode::Negative, 97_u8).check
WideHolder.new(43_u8, wide_round_trip(WideCode.new(4294967297_u64)), 97_u8).check
C.exit(0)
CR

for tool in stock candidate; do
  if [[ "$tool" == stock ]]; then
    build=("$safe" "$stock" 120 4096 build --prelude=empty "${link[@]}")
  else
    build=("$safe" "$candidate" 120 4096 --no-prelude --no-ast-cache --no-llvm-cache)
  fi
  "${build[@]}" "$work/enum_base_width.cr" -o "$work/$tool"
  "$safe" "$work/$tool" 8 512
  echo "$tool passed enum base-width layout and scalar ABI checks"
done
