#!/usr/bin/env bash
# Compare field geometry together with the bytes that use it.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
compiler="${ADAMAS_BIN:-${1:?usage: $0 ADAMAS_BIN}}"
crystal="${CRYSTAL_BIN:-$(command -v crystal)}"
safe="$root/scripts/run_safe.sh"
work="$(mktemp -d "${TMPDIR:-/tmp}/instance-sizeof-static-array.XXXXXX")"
trap 'rm -rf "$work"' EXIT
export RUN_SAFE_PASSTHROUGH_STDIO=1

crystal_flags=()
if [[ "$(uname -s)" == Darwin ]]; then
  crystal_flags+=(--link-flags=-fuse-ld=/usr/bin/ld)
fi

cat > "$work/geometry.cr" <<'CR'
lib LibC
  fun exit(status : Int32) : NoReturn
end

alias ProbeBytes = UInt8[3]

class ByteHolder
  def initialize(@before : UInt8, @array : ProbeBytes, @after : UInt8)
  end
end

class HalfwordHolder
  def initialize(@before : UInt8, @array : UInt16[3], @after : UInt8)
  end
end

class WordHolder
  def initialize(@before : UInt8, @array : Int64[2], @after : UInt8)
  end
end

LibC.exit(41) unless instance_sizeof(ByteHolder) == 12
LibC.exit(42) unless instance_sizeof(HalfwordHolder) == 16
LibC.exit(43) unless instance_sizeof(WordHolder) == 32
LibC.exit(0)
CR

cat > "$work/roundtrip.cr" <<'CR'
alias LayoutProbeBytes = UInt8[3]

class ByteHolder
  def initialize(@before : UInt8, @array : LayoutProbeBytes, @after : UInt8)
  end

  def observe
    puts pointerof(@array).address - pointerof(@before).address
    puts pointerof(@after).address - pointerof(@array).address
    puts @before
    puts @array[0]
    puts @array[2]
    puts @after
  end
end

class WideHolder
  def initialize(@before : UInt8, @array : Int64[2], @after : UInt8)
  end

  def observe
    puts pointerof(@array).address - pointerof(@before).address
    puts pointerof(@after).address - pointerof(@array).address
    puts @before
    puts @array[0]
    puts @array[1]
    puts @after
  end
end

puts instance_sizeof(ByteHolder)
ByteHolder.new(5_u8, StaticArray[7_u8, 0_u8, 9_u8], 11_u8).observe
puts instance_sizeof(WideHolder)
WideHolder.new(13_u8, StaticArray[17_i64, 19_i64], 23_u8).observe
CR

"$safe" "$crystal" 35 4096 build "${crystal_flags[@]}" --prelude=empty \
  "$work/geometry.cr" -o "$work/geometry-crystal"
"$safe" "$compiler" 35 4096 --no-prelude --no-ast-cache --no-llvm-cache \
  "$work/geometry.cr" -o "$work/geometry-adamas"
for tool in crystal adamas; do
  "$safe" "$work/geometry-$tool" 5 512
done

"$safe" "$crystal" 35 4096 build "${crystal_flags[@]}" \
  "$work/roundtrip.cr" -o "$work/roundtrip-crystal"
"$safe" "$compiler" 150 4096 --no-ast-cache --no-llvm-cache \
  "$work/roundtrip.cr" -o "$work/roundtrip-adamas"
for tool in crystal adamas; do
  "$safe" "$work/roundtrip-$tool" 5 512 > "$work/$tool.out"
done
diff -u "$work/crystal.out" "$work/adamas.out"
echo "PASS: StaticArray field sizes, offsets and values match Crystal"
