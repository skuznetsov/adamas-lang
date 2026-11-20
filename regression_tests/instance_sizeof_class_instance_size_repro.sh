#!/usr/bin/env bash
# Regression: `instance_sizeof(T)` is the instance size of class T, not the
# size of its reference.
#
# The lexer gives `instance_sizeof` the same token kind as `sizeof` and the
# parser built the same SizeofNode, so HIR answered every
# `instance_sizeof(Klass)` with the pointer size. Reference#dup
# (`copy_from(self.as(Void*), instance_sizeof(self))`) copied only the type id
# and the first field, and WeakRef/Log::Metadata/ReferenceStorage sized their
# storage from the same wrong value. The node now records the keyword, and HIR
# reads the class layout (type id header included). Absolute sizes differ from
# Crystal's layout, so the checks compare sizes by relation and copy whole
# instances through raw memory.
# Expected output is checked against original Crystal.
#
# Usage: ADAMAS_BIN=path/to/adamas [CRYSTAL_BIN=path/to/original/crystal] $0
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
SAFE_RUNNER="$ROOT_DIR/scripts/run_safe.sh"
ADAMAS_BIN="${ADAMAS_BIN:-${1:-$ROOT_DIR/bin/adamas}}"
CRYSTAL_BIN="${CRYSTAL_BIN:-}"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/instance-sizeof-class.XXXXXX")"

cleanup() {
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT

cat > "$WORK_DIR/m.cr" <<'CR'
class Big
  def initialize(@a : Int64, @b : Int64, @c : Int64, @d : Int64)
  end

  getter a, d

  def raw_copy
    mem = Pointer(UInt8).malloc(instance_sizeof(self))
    mem.copy_from(self.as(UInt8*), instance_sizeof(self))
    mem.as(Big)
  end
end

class Gen(T)
  def initialize(@x : T, @y : T, @z : T)
  end

  getter z
end

struct Small
  def initialize(@v : Int32)
  end
end

STDERR.puts instance_sizeof(Big) >= 36
STDERR.puts instance_sizeof(Big) > sizeof(Big)
STDERR.puts instance_sizeof(Gen(Int64)) >= 28
STDERR.puts instance_sizeof(Gen(Int64)) > instance_sizeof(Gen(Int8))
STDERR.puts sizeof(Big) == sizeof(Pointer(Void))
STDERR.puts sizeof(Small)
b = Big.new(1, 2, 3, 4)
c = b.raw_copy
STDERR.puts c.a, c.d, c.same?(b)
mem = Pointer(UInt8).malloc(instance_sizeof(Gen(Int64)))
g = Gen.new(7_i64, 8_i64, 9_i64)
mem.copy_from(g.as(UInt8*), instance_sizeof(Gen(Int64)))
STDERR.puts mem.as(Gen(Int64)).z
CR

expected='true
true
true
true
true
4
1
4
false
9'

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

echo "PASS: instance_sizeof measures class instances"
