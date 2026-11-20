#!/usr/bin/env bash
# Regression: a target reached only through `super` (no direct call lowered it
# first) has no recorded result until its body is lowered. lower_super read the
# result before lowering, so the super call and everything built on it
# (`super + 1`, an implicit return) were typed Void in HIR. Once super targets
# are specialized per call-site types the Void leaks into user code:
# `[super + 1]` became an Array of pointers ("undefined method 'succ' for
# Pointer").
# Part 1 checks the no-prelude HIR; part 2 runs a prelude program whose
# expected output is checked against original Crystal.
#
# Usage: ADAMAS_BIN=path/to/adamas [CRYSTAL_BIN=path/to/original/crystal] $0
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
SAFE_RUNNER="$ROOT_DIR/scripts/run_safe.sh"
ADAMAS_BIN="${ADAMAS_BIN:-${1:-$ROOT_DIR/bin/adamas}}"
CRYSTAL_BIN="${CRYSTAL_BIN:-}"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/super_result_after_lowering.XXXXXX")"

cleanup() {
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT

cat > "$WORK_DIR/np.cr" <<'CR'
lib LibC
  fun exit(status : Int32) : NoReturn
end

fun __crystal_raise_overflow : NoReturn
  LibC.exit(99)
end

struct Int32
  @[Primitive(:binary)]
  def +(other : Int32) : Int32
  end
end
class P
  def val(a, b = 0)
    a + b
  end
end

class Q < P
  def val(a, b = 0)
    super + 1
  end
end

LibC.exit(Q.new.val(1, 2))
CR

ADAMAS_STOP_AFTER_HIR=1 "$SAFE_RUNNER" "$ADAMAS_BIN" 120 2048 \
  "$WORK_DIR/np.cr" --no-prelude --emit hir --no-link -o "$WORK_DIR/np" > "$WORK_DIR/np.log" 2>&1 || true
if [[ ! -f "$WORK_DIR/np.hir" ]]; then
  echo "FAIL: missing HIR output" >&2
  tail -40 "$WORK_DIR/np.log" >&2 || true
  exit 1
fi
awk '
  /^func @Q#val[$]/ { inside = 1 }
  inside { print }
  inside && /^}/ { exit }
' "$WORK_DIR/np.hir" > "$WORK_DIR/qval.hir"
if [[ ! -s "$WORK_DIR/qval.hir" ]]; then
  echo "FAIL: could not extract Q#val from HIR" >&2
  grep -n '^func' "$WORK_DIR/np.hir" >&2 || true
  exit 1
fi
if grep -Eq '^func .* -> 0 \{$|binop Add .* : 0( |$)' "$WORK_DIR/qval.hir"; then
  echo "FAIL: super result is typed Void in Q#val" >&2
  cat "$WORK_DIR/qval.hir" >&2
  exit 1
fi

cat > "$WORK_DIR/m.cr" <<'CR'
class P
  def t1(a, b = 0)
    a * 10 + b
  end

  def t2(a, b = 0)
    a * 10 + b
  end

  def t3(a, b = 0)
    a * 10 + b
  end

  def t4(a, b = 0)
    a * 10 + b
  end

  def t5(a, b = 0)
    a * 10 + b
  end
end

class Q < P
  def t1(a, b = 0)
    typeof(super + 1).to_s
  end

  def t2(a, b = 0)
    [super + 1].map(&.succ).sum
  end

  def t3(a, b = 0)
    x = {super + 1, "z"}
    "#{x[0]}#{x[1]}"
  end

  def t4(a, b = 0)
    (super + 1).to_s(16)
  end

  def t5(a, b = 0)
    r = super
    r.is_a?(Int32) ? r * 3 : -5
  end
end

STDERR.puts Q.new.t1(1, 2)
STDERR.puts Q.new.t2(1, 2)
STDERR.puts Q.new.t3(1, 2)
STDERR.puts Q.new.t4(1, 2)
STDERR.puts Q.new.t5(1, 2)
CR

expected='Int32
14
13z
d
36'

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

echo "PASS: super result type is read after lowering its target"
