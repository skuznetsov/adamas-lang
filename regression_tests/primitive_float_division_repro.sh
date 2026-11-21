#!/usr/bin/env bash
# Regression: primitive `/` was typed and folded as integer division.
# Crystal's Int#/ is float division (`Number.expand_div`): Int/Int and
# Int/Float64 give Float64, Int/Float32 and Float32/Int give Float32. HIR
# typed `a / b` with the integer binary result type (printing 2 and Int32
# for 5 / 2), and the MIR constant folder folded integer constants feeding a
# float-typed BinaryOp with integer semantics, storing an Int64 payload in a
# float Constant whose float value stayed 0.0.
#
# Expected output is checked against original Crystal.
#
# Usage: ADAMAS_BIN=path/to/adamas [CRYSTAL_BIN=path/to/original/crystal] $0
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
SAFE_RUNNER="$ROOT_DIR/scripts/run_safe.sh"
ADAMAS_BIN="${ADAMAS_BIN:-${1:-$ROOT_DIR/bin/adamas}}"
CRYSTAL_BIN="${CRYSTAL_BIN:-}"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/primitive_float_division.XXXXXX")"

cleanup() {
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT

cat > "$WORK_DIR/m.cr" <<'CR'
HALF = 5 / 2
def ratio(a, b)
  a / b
end
a = ARGV.size + 5
b = ARGV.size + 2
STDERR.puts a / b
STDERR.puts (a / b).class
c = 5_u64 + ARGV.size
STDERR.puts c / 2.0
STDERR.puts c / 2
STDERR.puts (c / 2).class
f = 5.0 + ARGV.size
STDERR.puts f / 2
g = 5.0_f32 + ARGV.size
STDERR.puts (g / 2).class
STDERR.puts (a / 2.0_f32).class
STDERR.puts (g / 2.0).class
STDERR.puts a // b
STDERR.puts ratio(a, b)
STDERR.puts ratio(7_i64, 2).class
STDERR.puts HALF
x = a
x /= 2
STDERR.puts x
STDERR.puts 7 / 2
STDERR.puts 5 / 2_f32
STDERR.puts (5 / 2_f32).class
STDERR.puts 3_u8 / 4
CR

expected='2.5
Float64
2.5
2.5
Float64
2.5
Float32
Float32
Float64
2
2.5
Float64
2.5
2.5
3.5
2.5
Float32
0.75'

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

echo "PASS: primitive division follows Crystal float division typing and folding"
