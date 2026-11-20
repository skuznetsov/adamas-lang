#!/usr/bin/env bash
# HIR field geometry must match the i32 Symbol carrier used by MIR.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
compiler="${ADAMAS_BIN:-${1:?usage: $0 ADAMAS_BIN}}"
crystal="${CRYSTAL_BIN:-$(command -v crystal)}"
safe="$root/scripts/run_safe.sh"
work="$(mktemp -d "${TMPDIR:-/tmp}/instance-sizeof-symbol.XXXXXX")"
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

class SymbolField
  def initialize(@prefix : UInt8, @label : Symbol, @suffix : UInt8)
  end
end

LibC.exit(41) unless instance_sizeof(SymbolField) == 16
LibC.exit(42) unless sizeof(Symbol) == 4
LibC.exit(43) unless sizeof(Tuple(UInt8, Symbol, UInt8)) == 12
LibC.exit(0)
CR

cat > "$work/roundtrip.cr" <<'CR'
class SymbolField
  def initialize(@prefix : UInt8, @label : Symbol, @suffix : UInt8)
  end

  def observe
    puts pointerof(@label).address - pointerof(@prefix).address
    puts pointerof(@suffix).address - pointerof(@label).address
    puts @prefix
    puts @label
    puts @suffix
  end
end

puts instance_sizeof(SymbolField)
SymbolField.new(3_u8, :label, 7_u8).observe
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
echo "PASS: Symbol field sizes, offsets and values match Crystal"
