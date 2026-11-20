#!/usr/bin/env bash
# Exercise nullable reference field layout before ClassInfo is available.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
compiler="${ADAMAS_BIN:-${1:?usage: $0 ADAMAS_BIN}}"
crystal="${CRYSTAL_BIN:-$(command -v crystal)}"
safe="$root/scripts/run_safe.sh"
work="$(mktemp -d "${TMPDIR:-/tmp}/instance-sizeof-nullable.XXXXXX")"
trap 'rm -rf "$work"' EXIT

cat > "$work/builtin-string.cr" <<'CR'
lib LibC
  fun exit(status : Int32) : NoReturn
end

class Text
  def initialize(@text : String?, @tail : Int64)
  end

  def text : String?
    @text
  end

  def tail : Int64
    @tail
  end
end

LibC.exit(41) unless instance_sizeof(Text) == 24

empty = Text.new(nil, 7_i64)
LibC.exit(42) unless empty.text.nil?
LibC.exit(43) unless empty.tail == 7_i64

full = Text.new("value", 13_i64)
LibC.exit(44) if full.text.nil?
LibC.exit(45) unless full.tail == 13_i64
LibC.exit(0)
CR

cat > "$work/prelude.cr" <<'CR'
class ArrayHolder
  def initialize(@items : Array(String)?, @tail : Int64)
  end
end

class TaggedHolder
  def initialize(@value : Int64?, @tail : Int64)
  end
end

puts instance_sizeof(Exception)
puts instance_sizeof(ArrayHolder)
puts instance_sizeof(TaggedHolder)
CR

"$safe" "$crystal" 35 4096 build --prelude=empty --link-flags=-fuse-ld=/usr/bin/ld \
  "$work/builtin-string.cr" -o "$work/builtin-crystal"
"$safe" "$compiler" 35 4096 --no-prelude --no-ast-cache --no-llvm-cache \
  "$work/builtin-string.cr" -o "$work/builtin-adamas"
for tool in crystal adamas; do
  "$safe" "$work/builtin-$tool" 5 512
done

"$safe" "$crystal" 35 4096 build --link-flags=-fuse-ld=/usr/bin/ld \
  "$work/prelude.cr" -o "$work/prelude-crystal"
"$safe" "$compiler" 150 4096 --no-ast-cache --no-llvm-cache \
  "$work/prelude.cr" -o "$work/prelude-adamas"
for tool in crystal adamas; do
  "$safe" "$work/prelude-$tool" 5 512 > "$work/$tool.out"
done
diff -u "$work/crystal.out" "$work/adamas.out"
echo "PASS: builtin String, cold Array and tagged Int64 fields match Crystal"
