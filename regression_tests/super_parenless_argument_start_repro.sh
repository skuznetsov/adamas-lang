#!/usr/bin/env bash
# Compare the super command argument boundary with the installed Crystal.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
compiler="${ADAMAS_BIN:-${1:?$0 ADAMAS_BIN}}"
crystal="${CRYSTAL_BIN:-$(command -v crystal)}"
safe="$root/scripts/run_safe.sh"
work="$(mktemp -d "${TMPDIR:-/tmp}/super-command.XXXXXX")"
trap 'rm -rf "$work"' EXIT

cat > "$work/super.cr" <<'CR'
lib LibC
  fun exit(status : Int32) : NoReturn
end

struct Int32
  def -
    0 &- self
  end

  def -(other : Int32)
    self &- other
  end

  def bump
    self &+ 1
  end
end

GlobalValue = 8

class Base
  def value(a = 0, b = 0)
    a &* 10 &+ b
  end

  def kind(a = 0)
    a.is_a?(Nil) ? 71 : 72
  end

  def no_args_kind : Int32
    72
  end

  def no_args_kind(a) : Int32
    76
  end

  def string_kind(a)
    a.is_a?(String) ? 73 : 74
  end

  def tuple(a)
    {a, a &+ 1}
  end

  def block(a)
    yield a
  end
end

class Group < Base
  def value(a, b)
    super (a &+ 1), b
  end
end

class Postfix < Base
  def value(a, b)
    super (a &+ 1).bump, b
  end
end

class SpacedEmpty < Base
  def kind(a)
    super ()
  end
end

class AdjacentEmpty < Base
  def no_args_kind(a)
    super()
  end
end

class Layout < Base
  def value(a, b)
    super sizeof(Int32), b
  end
end

class Constant < Base
  def value(a, b)
    super ::GlobalValue, b
  end
end

class PointerArg < Base
  def value(a, b)
    x = a &+ 4
    super pointerof(x).value, b
  end
end

class ProcArg < Base
  def value(a, b)
    super ->{ a &+ 4 }.call, b
  end
end

class Operators < Base
  def value(a, b)
    super &+ a
  end

  def string_kind(a)
    super %(hello)
  end

  def tuple(a)
    super[1]
  end

  def block(a)
    super { |x| x &+ 100 }
  end
end

class Unary < Base
  def value(a, b)
    super -a
  end
end

class Binary < Base
  def value(a, b)
    super - a
  end
end

LibC.exit(11) unless Group.new.value(2, 3) == 33
LibC.exit(12) unless Postfix.new.value(2, 3) == 43
LibC.exit(13) unless SpacedEmpty.new.kind(0) == 71
LibC.exit(14) unless AdjacentEmpty.new.no_args_kind(0) == 72
LibC.exit(15) unless Layout.new.value(2, 3) == 43
LibC.exit(16) unless Constant.new.value(2, 3) == 83
LibC.exit(17) unless Operators.new.value(2, 3) == 25
LibC.exit(18) unless Operators.new.string_kind(2) == 73
LibC.exit(19) unless Operators.new.tuple(2) == 3
LibC.exit(20) unless Operators.new.block(2) == 102
LibC.exit(21) unless Unary.new.value(2, 3) == -20
LibC.exit(22) unless Binary.new.value(2, 3) == 21
LibC.exit(23) unless PointerArg.new.value(2, 3) == 63
LibC.exit(24) unless ProcArg.new.value(2, 3) == 63
LibC.exit(0)
CR

"$safe" "$crystal" 60 1024 build --prelude=empty --link-flags=-fuse-ld=/usr/bin/ld \
  "$work/super.cr" -o "$work/oracle"
"$safe" "$work/oracle" 5 512

for eager in 0 1; do
  ADAMAS_EAGER_HIR="$eager" "$safe" "$compiler" 60 1024 --no-prelude \
    --no-ast-cache --no-llvm-cache "$work/super.cr" -o "$work/adamas"
  "$safe" "$work/adamas" 5 512
done

echo "PASS[crystal/adamas lazy/eager] super command argument boundaries"
