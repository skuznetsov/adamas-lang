#!/usr/bin/env bash
# Regression: `super` into an untyped ancestor def must specialize the target
# per call-site argument types, as an ordinary call does. The def is registered
# once under its arity key (`B#initialize$arity2`); before the fix every
# subclass's `super` shared the body lowered for the first caller, so C2 passed
# an Int32 into a body that read a String.
# Expected output is checked against original Crystal.
#
# Usage: ADAMAS_BIN=path/to/adamas [CRYSTAL_BIN=path/to/original/crystal] $0
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
SAFE_RUNNER="$ROOT_DIR/scripts/run_safe.sh"
ADAMAS_BIN="${ADAMAS_BIN:-${1:-$ROOT_DIR/bin/adamas}}"
CRYSTAL_BIN="${CRYSTAL_BIN:-}"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/super_untyped_spec.XXXXXX")"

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

class C1 < B
  def initialize(a, b)
    super("<#{a}>", b)
  end
end

class C2 < B
  def initialize(a, b)
    super(a + 6, b)
  end
end

class M
  getter v : String = ""

  def set(a, b = 0)
    @v = "#{a}/#{b}"
  end
end

class M1 < M
  def set(a, b)
    super("<#{a}>", b)
  end
end

class M2 < M
  def set(a, b)
    super(a + 6, b)
  end
end

STDERR.puts C1.new(1, 2).v
STDERR.puts C2.new(1, 2).v
m1 = M1.new
m1.set(1, 2)
STDERR.puts m1.v
m2 = M2.new
m2.set(1, 2)
STDERR.puts m2.v
CR

expected='<1>/2
7/2
<1>/2
7/2'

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

echo "PASS: super into untyped ancestor def specializes per call-site types"
