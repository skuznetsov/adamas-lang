#!/usr/bin/env bash
# Regression: every instantiable class and struct metaclass has a primitive
# `allocate`, as Crystal adds one in initialize_metaclass (types.cr).
#
# The primitive zeroes the storage, runs the inline instance-variable
# initializers, stamps the type id on references, and does not call
# `initialize`. Adamas never registered it: `Plain.allocate` and
# `G(Int32).allocate` failed with `undefined method 'allocate'`, while
# Reference#dup (`self.class.allocate`) and bare `allocate` in a class method
# (the JSON/YAML/URI::Params serializable constructors) produced a Pointer.
# A zero-argument `def self.allocate` on the same owner replaces the primitive
# (WeakRef); one on an ancestor does not, so `OvSub.allocate` still runs the
# builtin and its ivar initializers.
# Expected output is checked against original Crystal.
#
# Usage: ADAMAS_BIN=path/to/adamas [CRYSTAL_BIN=path/to/original/crystal] $0
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
SAFE_RUNNER="$ROOT_DIR/scripts/run_safe.sh"
ADAMAS_BIN="${ADAMAS_BIN:-${1:-$ROOT_DIR/bin/adamas}}"
CRYSTAL_BIN="${CRYSTAL_BIN:-}"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/builtin-class-allocate.XXXXXX")"

cleanup() {
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT

cat > "$WORK_DIR/m.cr" <<'CR'
class Plain
  @a = 5
  @b : String = "x"
  @n : Int32? = nil

  def initialize(@c : Int32)
  end

  def c; @c; end
  def a; @a; end
  def b; @b; end
  def n; @n; end

  def self.build_bare
    allocate
  end

  def self.build_self
    self.allocate
  end

  def self.build_parens
    allocate()
  end
end

class Sub < Plain
  @d = 'q'
  def d; @d; end
end

class G(T)
  @v = 11

  def initialize(@t : T)
  end

  def v; @v; end
  def t; @t; end
end

struct S
  @w = 9

  def initialize(@z : Int32)
  end

  def w; @w; end
  def z; @z; end
end

class K
  @x = 3

  def initialize(*, __pull v : Int32)
    @x = v
  end

  def x; @x; end

  def self.build(v)
    instance = allocate
    instance.initialize(__pull: v)
    instance
  end
end

class Ov
  @k = 1
  def k; @k; end

  def self.allocate
    STDERR.puts "user allocate"
    ptr = GC.malloc(instance_sizeof(self)).as(self)
    set_crystal_type_id(ptr)
    ptr
  end
end

class OvSub < Ov
end

p1 = Plain.new(3)
p2 = p1.dup
STDERR.puts p2.c, p2.a, p2.b, p2.n.inspect, p2.same?(p1)
x = Plain.allocate
STDERR.puts x.a, x.c, x.b, x.n.inspect
STDERR.puts x.class
x2 = Plain.allocate()
STDERR.puts x2.a
STDERR.puts Plain.build_bare.a, Plain.build_self.b, Plain.build_parens.c
y = Sub.allocate
STDERR.puts y.a, y.d
STDERR.puts y.class
q = Sub.new(4)
r = q.dup
STDERR.puts r.c, r.d
STDERR.puts r.class
pl : Plain = q
pd = pl.dup
STDERR.puts pd.class
STDERR.puts pd.c
g = G(Int32).allocate
STDERR.puts g.v, g.t
STDERR.puts g.class
s = S.allocate
STDERR.puts s.w, s.z
STDERR.puts K.build(8).x
STDERR.puts Ov.allocate.k
STDERR.puts OvSub.allocate.k
STDERR.puts typeof(x)
STDERR.puts typeof(g)
STDERR.puts typeof(s)
CR

expected='3
5
x
nil
false
5
0
x
nil
Plain
5
5
x
0
5
q
Sub
4
q
Sub
Sub
4
11
0
G(Int32)
9
0
8
user allocate
0
1
Plain
G(Int32)
S'

strip() { grep -v '^\[RUN_SAFE\|^\[EXIT\|^===\|^\[KILL\|^\[CRASH\|run_safe\.sh: ' || true; }

run_program() {
  local bin="$1"
  set +e
  out="$("$SAFE_RUNNER" "$bin" 5 256 2>&1)"
  status=$?
  set -e
  printed="$(printf '%s\n' "$out" | strip)"
}

if [[ -n "$CRYSTAL_BIN" ]]; then
  "$CRYSTAL_BIN" build "$WORK_DIR/m.cr" -o "$WORK_DIR/m_oracle" > "$WORK_DIR/oracle.log" 2>&1
  run_program "$WORK_DIR/m_oracle"
  if [[ $status -ne 0 || "$printed" != "$expected" ]]; then
    echo "ORACLE_MISMATCH: exit=$status" >&2
    diff <(printf '%s\n' "$expected") <(printf '%s\n' "$printed") >&2 || true
    exit 1
  fi
fi

if ! "$SAFE_RUNNER" "$ADAMAS_BIN" 300 6144 "$WORK_DIR/m.cr" -o "$WORK_DIR/m" > "$WORK_DIR/build.log" 2>&1 || [[ ! -x "$WORK_DIR/m" ]]; then
  echo "FAIL: program did not compile" >&2
  strip < "$WORK_DIR/build.log" | grep -i error | head -5 >&2
  exit 1
fi

run_program "$WORK_DIR/m"
if [[ $status -ne 0 || "$printed" != "$expected" ]]; then
  echo "FAIL: exit=$status" >&2
  diff <(printf '%s\n' "$expected") <(printf '%s\n' "$printed") >&2 || true
  exit 1
fi

echo "PASS: builtin class allocate matches Crystal"
