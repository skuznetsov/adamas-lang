#!/usr/bin/env bash
# Regression: explicit `super` actuals bind to the selected def's parameter
# slots like an ordinary call: `*t` expands positionally, `name: v` and `**nt`
# bind by label, and omitted slots take their defaults. Before the fix every
# actual was lowered as a plain positional expression, so `super message,
# target: file` (File::Error shape) filled `cause` instead of `target`.
# Expected output is checked against original Crystal.
#
# Usage: ADAMAS_BIN=path/to/adamas [CRYSTAL_BIN=path/to/original/crystal] $0
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
SAFE_RUNNER="$ROOT_DIR/scripts/run_safe.sh"
ADAMAS_BIN="${ADAMAS_BIN:-${1:-$ROOT_DIR/bin/adamas}}"
CRYSTAL_BIN="${CRYSTAL_BIN:-}"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/super_splat_named.XXXXXX")"

cleanup() {
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT

cat > "$WORK_DIR/m.cr" <<'CR'
class B
  getter v : String

  def initialize(a, b = 0)
    @v = "#{a}/#{b}"
  end
end

class SSplat < B
  def initialize(a, b)
    t = {b, a}
    super(*t)
  end
end

class SSplatBare < B
  def initialize(a, b)
    t = {b, a}
    super *t
  end
end

class SDSplat < B
  def initialize(a, b)
    nt = {a: b, b: a}
    super(**nt)
  end
end

class SDSplatBare < B
  def initialize(a, b)
    nt = {b: a, a: b}
    super **nt
  end
end

class SNamed < B
  def initialize(a, b)
    super(b: a, a: b)
  end
end

class SNamedBare < B
  def initialize(a, b)
    super b: a, a: b
  end
end

class SMixed < B
  def initialize(a, b)
    super a + 10, b: b + 20
  end
end

class B1
  getter v : String

  def initialize(a, *, file f = "none", mode = 1)
    @v = "#{a}/#{f}/#{mode}"
  end
end

class C1 < B1
  def initialize(a, path)
    super a, file: path
  end
end

class C1b < B1
  def initialize(a)
    super a, mode: 5
  end
end

module M3
  def go(a, *, tag = "t")
    "#{a}-#{tag}"
  end
end

class C3
  include M3

  def go(a, *, tag = "t")
    "<" + super(a, tag: tag + "!") + ">"
  end
end

# File::Error shape: `super message, target: file` must fill `target`,
# not the positional `cause` slot.
class B5
  getter v : String

  def initialize(message : String? = nil, cause : Exception? = nil, *, target = nil)
    @v = "#{message}|#{cause.nil?}|#{target.inspect}"
  end
end

class C5 < B5
  def initialize(message, *, file : String)
    super message, target: file
  end
end

class C5b < B5
  def initialize(message)
    super message
  end
end

STDERR.puts SSplat.new(1, 2).v
STDERR.puts SSplatBare.new(1, 2).v
STDERR.puts SDSplat.new(1, 2).v
STDERR.puts SDSplatBare.new(1, 2).v
STDERR.puts SNamed.new(1, 2).v
STDERR.puts SNamedBare.new(1, 2).v
STDERR.puts SMixed.new(1, 2).v
STDERR.puts C1.new(1, "p").v
STDERR.puts C1b.new(2).v
STDERR.puts C3.new.go(5)
STDERR.puts C5.new("e", file: "/x").v
STDERR.puts C5b.new("g").v
STDERR.puts B5.new("h").v
CR

expected='2/1
2/1
2/1
2/1
2/1
2/1
11/22
1/p/1
2/none/5
<5-t!>
e|true|"/x"
g|true|nil
h|true|nil'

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

echo "PASS: super splat and named arguments bind by the selected def"
