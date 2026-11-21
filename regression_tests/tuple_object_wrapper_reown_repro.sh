#!/usr/bin/env bash
# Regression: concrete Tuple/NamedTuple instances have no ClassInfo, so the
# Object#to_s self-redispatch wrapper was never re-owned onto them and its body
# ran with self typed as Object (empty output). Interpolation took the same
# static Object#to_s target, and once `Tuple(...)#to_s$IO` was materialized
# first, a bare `to_s` in `Tuple#inspect` fell back to Object#to_s as well.
# Expected output is checked against original Crystal.
#
# Usage: ADAMAS_BIN=path/to/adamas [CRYSTAL_BIN=path/to/original/crystal] $0
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
SAFE_RUNNER="$ROOT_DIR/scripts/run_safe.sh"
ADAMAS_BIN="${ADAMAS_BIN:-${1:-$ROOT_DIR/bin/adamas}}"
CRYSTAL_BIN="${CRYSTAL_BIN:-}"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/tuple_object_wrapper_reown.XXXXXX")"

cleanup() {
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT

cat > "$WORK_DIR/m.cr" <<'CR'
struct S
  def to_s(io)
    io << "S!"
  end
end

t = {1, "a"}
t.to_s(STDERR)
STDERR.puts
STDERR.puts t.inspect
STDERR.puts t.to_s
nt = {a: 1, b: "x"}
nt.to_s(STDERR)
STDERR.puts
STDERR.puts nt.inspect
STDERR.puts nt.to_s
STDERR.puts({2, 3}.to_s)
STDERR.puts "t=#{t} nt=#{nt}"
STDERR.puts "#{t}"
STDERR.puts S.new.to_s
STDERR.puts "s=#{S.new}"
STDERR.puts (1..3).to_s
CR

expected='{1, "a"}
{1, "a"}
{1, "a"}
{a: 1, b: "x"}
{a: 1, b: "x"}
{a: 1, b: "x"}
{2, 3}
t={1, "a"} nt={a: 1, b: "x"}
{1, "a"}
S!
s=S!
1..3'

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

echo "PASS: Object wrappers are re-owned onto concrete Tuple/NamedTuple receivers"
