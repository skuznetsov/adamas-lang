#!/usr/bin/env bash
# Ordinary reference-class Tuple/NamedTuple fields use inline Crystal layout
# while preserving tuple value-copy behavior at field reads and writes.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
compiler="${ADAMAS_BIN:-${1:?usage: $0 ADAMAS_BIN}}"
crystal="${ORIGINAL_CRYSTAL_BIN:-${CRYSTAL_BIN:-$(command -v crystal)}}"
safe="$root/scripts/run_safe.sh"
work="$(mktemp -d "${TMPDIR:-/tmp}/sizeof-small-tuple-fields.XXXXXX")"
cleanup() {
  local status=$?
  if [[ "$status" -ne 0 || "${KEEP_ARTIFACTS:-0}" == 1 ]]; then
    printf 'kept_artifacts=%s\n' "$work" >&2
  else
    rm -rf "$work"
  fi
}
trap cleanup EXIT

[[ -x "$safe" && -x "$compiler" && -x "$crystal" ]] || exit 2

cat >"$work/tuple_fields.cr" <<'CRYSTAL'
lib LibC
  fun exit(status : Int32) : NoReturn
end

fun __crystal_raise_overflow : NoReturn
  LibC.exit(99)
end

# The standard Pointer indexing definitions in the empty-prelude fixture.
struct Pointer(T)
  def [](offset : Int64) : T
    (self + offset).value
  end

  def []=(offset : Int64, value : T)
    (self + offset).value = value
  end
end

class TupleFields
  @prefix : UInt8
  @pair : Tuple(UInt8, UInt16) = {2_u8, 0x0304_u16}
  @named : NamedTuple(a: UInt8, b: UInt16) = {a: 5_u8, b: 0x0607_u16}
  @suffix : UInt8

  def initialize
    @prefix = 1_u8
    @pair = {2_u8, 0x0304_u16}
    @named = {a: 5_u8, b: 0x0607_u16}
    @suffix = 8_u8
  end

  def pair
    @pair
  end

  def pair=(value : Tuple(UInt8, UInt16))
    @pair = value
  end

  def named
    @named
  end

  def named=(value : NamedTuple(a: UInt8, b: UInt16))
    @named = value
  end

  def pair_address
    pointerof(@pair)
  end

  def offsets
    {pointerof(@prefix).address, pointerof(@pair).address,
     pointerof(@named).address, pointerof(@suffix).address}
  end
end

class DefaultTupleFields
  @pair : Tuple(UInt8, UInt16) = {3_u8, 0x0506_u16}
  @named : NamedTuple(a: UInt8, b: UInt16) = {a: 7_u8, b: 0x090a_u16}

  def pair
    @pair
  end

  def named
    @named
  end
end

class GenericTupleFields(T)
  @pair : Tuple(T, UInt16)

  def initialize(@pair : Tuple(T, UInt16))
  end

  def pair
    @pair
  end

  def pair=(value : Tuple(T, UInt16))
    @pair = value
  end
end

class NamedTupleChild < GenericTupleFields(UInt8)
  @named : NamedTuple(a: UInt8, b: UInt16)

  def initialize
    super({2_u8, 0x0304_u16})
    @named = {a: 5_u8, b: 0x0607_u16}
  end

  def named
    @named
  end

  def named=(value : NamedTuple(a: UInt8, b: UInt16))
    @named = value
  end

  def offsets
    {pointerof(@pair).address, pointerof(@named).address}
  end
end

# Reference-bearing tuples stay outside the scalar-inline admission gate. Their
# one-word payload remains a pointer-sized field with the same stock geometry.
class Payload
  def initialize(@number : UInt8)
  end
end

class ReferenceTupleControl
  @prefix : UInt8
  @reference : Tuple(Payload)
  @suffix : UInt8

  def initialize
    @prefix = 1_u8
    @reference = {Payload.new(3_u8)}
    @suffix = 2_u8
  end

  def offsets
    {pointerof(@prefix).address, pointerof(@reference).address,
     pointerof(@suffix).address}
  end
end

LibC.exit(31) unless sizeof(Tuple(UInt8, UInt16)) == 4
LibC.exit(32) unless sizeof(NamedTuple(a: UInt8, b: UInt16)) == 4
LibC.exit(48) unless sizeof(Tuple(Payload)) == sizeof(Pointer(Void))
LibC.exit(33) unless instance_sizeof(TupleFields) == 16
LibC.exit(41) unless instance_sizeof(GenericTupleFields(UInt8)) == 8
LibC.exit(42) unless instance_sizeof(NamedTupleChild) == 12
LibC.exit(49) unless instance_sizeof(ReferenceTupleControl) == 24

holder = TupleFields.new
prefix, pair, named, suffix = holder.offsets
LibC.exit(34) unless pair - prefix == 2
LibC.exit(35) unless named - pair == 4
LibC.exit(36) unless suffix - named == 4

saved_pair = holder.pair
saved_named = holder.named
holder.pair = {9_u8, 0x0a0b_u16}
holder.named = {a: 12_u8, b: 0x0d0e_u16}

# Reads return detached tuple values even after the class-owned inline slots
# are overwritten.
LibC.exit(37) unless saved_pair[0] == 2_u8 && saved_pair[1] == 0x0304_u16
LibC.exit(38) unless saved_named[:a] == 5_u8 && saved_named[:b] == 0x0607_u16
LibC.exit(39) unless holder.pair[0] == 9_u8 && holder.pair[1] == 0x0a0b_u16
LibC.exit(40) unless holder.named[:a] == 12_u8 && holder.named[:b] == 0x0d0e_u16

slot = holder.pair_address
direct_snapshot = slot.value
indexed_snapshot = slot[0_i64]
slot[0_i64] = {21_u8, 0x0102_u16}
LibC.exit(54) unless holder.pair[0] == 21_u8 && holder.pair[1] == 0x0102_u16
LibC.exit(55) unless direct_snapshot[0] == 9_u8 && direct_snapshot[1] == 0x0a0b_u16
LibC.exit(56) unless indexed_snapshot[0] == 9_u8 && indexed_snapshot[1] == 0x0a0b_u16

defaults = DefaultTupleFields.new
LibC.exit(57) unless defaults.pair[0] == 3_u8 && defaults.pair[1] == 0x0506_u16
LibC.exit(58) unless defaults.named[:a] == 7_u8 && defaults.named[:b] == 0x090a_u16

child = NamedTupleChild.new
pair_offset, named_offset = child.offsets
LibC.exit(43) unless named_offset - pair_offset == 4
saved_inherited_pair = child.pair
saved_child_named = child.named
child.pair = {9_u8, 0x0a0b_u16}
child.named = {a: 12_u8, b: 0x0d0e_u16}
LibC.exit(44) unless saved_inherited_pair[0] == 2_u8 && saved_inherited_pair[1] == 0x0304_u16
LibC.exit(45) unless saved_child_named[:a] == 5_u8 && saved_child_named[:b] == 0x0607_u16
LibC.exit(46) unless child.pair[0] == 9_u8 && child.pair[1] == 0x0a0b_u16
LibC.exit(47) unless child.named[:a] == 12_u8 && child.named[:b] == 0x0d0e_u16

reference_control = ReferenceTupleControl.new
reference_prefix, reference_offset, reference_suffix = reference_control.offsets
LibC.exit(50) unless reference_offset - reference_prefix == 4
LibC.exit(51) unless reference_suffix - reference_offset == 8
LibC.exit(0)
CRYSTAL

crystal_flags=()
if [[ "$(uname -s)" == Darwin ]]; then
  crystal_flags+=(--link-flags="${CRYSTAL_LINK_FLAGS:--fuse-ld=/usr/bin/ld}")
fi

if ! CRYSTAL_CACHE_DIR="$work/crystal-cache" "$safe" "$crystal" 45 4096 build \
  --prelude=empty "${crystal_flags[@]}" "$work/tuple_fields.cr" \
  -o "$work/crystal.bin" >"$work/crystal.build.log" 2>&1; then
  cat "$work/crystal.build.log" >&2
  exit 1
fi

adamas_env=(ADAMAS_LLVM_CACHE=0)
if [[ "$(uname -s)" == Darwin ]]; then
  adamas_env+=(ADAMAS_EXTRA_LINK_FLAGS="${ADAMAS_EXTRA_LINK_FLAGS:--fuse-ld=/usr/bin/ld}")
fi
if ! env "${adamas_env[@]}" "$safe" "$compiler" 180 8192 --no-prelude \
  --no-ast-cache --no-llvm-cache "$work/tuple_fields.cr" \
  -o "$work/adamas.bin" >"$work/adamas.build.log" 2>&1; then
  cat "$work/adamas.build.log" >&2
  exit 1
fi

"$safe" "$work/crystal.bin" 5 512
"$safe" "$work/adamas.bin" 10 1024
echo "PASS: small scalar tuple class field geometry, defaults, and value copies match Crystal"
