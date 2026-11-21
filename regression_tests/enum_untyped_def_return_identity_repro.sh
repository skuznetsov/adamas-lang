#!/usr/bin/env bash
# Regression: an unannotated def returning enum members through a ternary,
# an early return or an if/else (`def pick(i); i == 0 ? Col::Red : Col::Green; end`)
# printed the integer carrier (`0/1`) instead of the member name.
# Root: enum return identity was only derived from a return annotation; the
# lowered body's returns, all of one enum, were never published for callers.
# Expected output is checked against original Crystal.
#
# Usage: ADAMAS_BIN=path/to/adamas [CRYSTAL_BIN=path/to/original/crystal] $0
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
SAFE_RUNNER="$ROOT_DIR/scripts/run_safe.sh"
ADAMAS_BIN="${ADAMAS_BIN:-${1:-$ROOT_DIR/bin/adamas}}"
CRYSTAL_BIN="${CRYSTAL_BIN:-}"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/adamas-enum-untyped-return.XXXXXX")"

cleanup() {
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT

cat > "$WORK_DIR/m.cr" <<'CR'
enum Col
  Red
  Green
end

def pick(i)
  i == 0 ? Col::Red : Col::Green
end

def pick2(i)
  return Col::Red if i == 0
  Col::Green
end

def pick3
  Col::Green
end

def pick4(i)
  if i == 0
    Col::Red
  else
    Col::Green
  end
end

STDERR.puts "#{pick(ARGV.size)}/#{pick(1)}"
STDERR.puts pick(1)
STDERR.puts pick2(1).inspect
STDERR.puts pick2(0)
STDERR.puts pick3
STDERR.puts pick4(1)
x = pick(0)
STDERR.puts x
CR

expected='Red/Green
Green
Col::Green
Red
Green
Green
Red'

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

echo "PASS: unannotated def keeps the enum identity of its returns"
