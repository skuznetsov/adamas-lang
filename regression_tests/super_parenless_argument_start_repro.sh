#!/usr/bin/env bash
# Regression: paren-less `super` must start its argument list at any
# expression token (string/heredoc/percent literal, `::Path`, `->{}`, sizeof,
# pointerof, unary minus), and `super { }` / `super[i]` must keep their
# block/index meaning. Before the fix the parser took several of these as a
# bare zero-argument `super` followed by garbage.
# Expected output is checked against original Crystal.
#
# Usage: ADAMAS_BIN=path/to/adamas [CRYSTAL_BIN=path/to/original/crystal] $0
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
SAFE_RUNNER="$ROOT_DIR/scripts/run_safe.sh"
ADAMAS_BIN="${ADAMAS_BIN:-${1:-$ROOT_DIR/bin/adamas}}"
CRYSTAL_BIN="${CRYSTAL_BIN:-}"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/super_parenless.XXXXXX")"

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

class SInterp < B
  def initialize(a, b)
    super "<#{a}>", b
  end
end

class SPath < B
  K = 7

  def initialize(a, b)
    super ::SPath::K, b
  end
end

class SProc < B
  def initialize(a, b)
    super ->{ a + 40 }.call, b
  end
end

class SSizeof < B
  def initialize(a, b)
    super sizeof(Int64), b
  end
end

class SPtr < B
  def initialize(a, b)
    x = a + 4
    super pointerof(x).value, b
  end
end

class SHeredoc < B
  def initialize(a, b)
    super <<-EOS, b
      h#{a}
      EOS
  end
end

class SPercent < B
  def initialize(a, b)
    super %(p#{a}), b
  end
end

class P
  def val(a, b = 0)
    a * 10 + b
  end

  def blk(a)
    yield a
  end

  def arr(a)
    [a, a + 1]
  end
end

class R < P
  def val(a, b = 0)
    super -a
  end

  def blk(a)
    super { |x| x + 100 }
  end

  def arr(a)
    super[1]
  end
end

STDERR.puts SInterp.new(1, 2).v
STDERR.puts SPath.new(1, 2).v
STDERR.puts SProc.new(1, 2).v
STDERR.puts SSizeof.new(1, 2).v
STDERR.puts SPtr.new(1, 2).v
STDERR.puts SHeredoc.new(1, 2).v
STDERR.puts SPercent.new(1, 2).v
STDERR.puts R.new.val(1, 2)
STDERR.puts R.new.blk(1)
STDERR.puts R.new.arr(1)
CR

expected='<1>/2
7/2
41/2
8/2
5/2
h1/2
p1/2
-10
101
2'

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

echo "PASS: paren-less super arguments start at any expression token"
