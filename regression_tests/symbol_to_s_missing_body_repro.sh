#!/usr/bin/env bash
# Regression: Symbol#to_s must read the symbol table, not abort.
#
# Symbol#to_s is a bodyless `@[Primitive(:symbol_to_s)]` declaration. HIR has
# no intrinsic for it and keeps the call, and HIR stopped materializing
# bodyless primitive declarations, so the callee reached LLVM emission only as
# a missing function. The backend's symbol-table body was attached to the
# ordinary-function path alone, so every Symbol#to_s/inspect (direct, through
# a union arm, or from Symbol#inspect) linked to a `STUB CALLED:
# Symbol$Hto_s` abort stub. The missing-body path now emits the same lookup.
#
# Usage: ADAMAS_BIN=path/to/adamas [CRYSTAL_BIN=path/to/original/crystal] $0
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
SAFE_RUNNER="$ROOT_DIR/scripts/run_safe.sh"
ADAMAS_BIN="${ADAMAS_BIN:-${1:-$ROOT_DIR/bin/adamas}}"
CRYSTAL_BIN="${CRYSTAL_BIN:-}"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/symbol-to-s.XXXXXX")"

cleanup() {
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT

cat > "$WORK_DIR/m.cr" <<'CR'
def pick(k)
  v = 0
  if k == 0
    v = "arg"
  elsif k == 1
    v = :key
  end
  v
end

STDERR.puts :key.to_s
STDERR.puts :key.inspect
STDERR.puts :"two words".inspect
STDERR.puts :"two words".to_s.size
STDERR.puts (:abc <=> :abd)
STDERR.puts (:b > :a)
b = [0, :key]
STDERR.puts b[1].to_s
STDERR.puts b[1].inspect
v = ARGV.empty? ? :left : "right"
STDERR.puts v.inspect
STDERR.puts pick(0).inspect
STDERR.puts pick(1).inspect
STDERR.puts pick(2).inspect
CR

expected='key
:key
:"two words"
9
-1
true
key
:key
:left
"arg"
:key
0'

expected_string_arm='key
:key
:"two words"
9
-1
true
key
:key
"right"
"arg"
:key
0'

strip() { grep -v '^\[RUN_SAFE\|^\[EXIT\|^===\|^\[KILL' || true; }

check_output() {
  local label="$1" executable="$2" expected_output="$3"
  shift 3
  local out printed status=0
  out="$("$SAFE_RUNNER" "$executable" 5 256 "$@" 2>&1)" || status=$?
  printed="$(printf '%s\n' "$out" | strip)"
  if [[ $status -ne 0 || "$printed" != "$expected_output" ]]; then
    echo "FAIL: $label exit=$status" >&2
    diff <(printf '%s\n' "$expected_output") <(printf '%s\n' "$printed") >&2 || true
    exit 1
  fi
}

if [[ -n "$CRYSTAL_BIN" ]]; then
  if ! "$SAFE_RUNNER" "$CRYSTAL_BIN" 120 4096 build "$WORK_DIR/m.cr" -o "$WORK_DIR/m_oracle" > "$WORK_DIR/oracle.log" 2>&1; then
    cat "$WORK_DIR/oracle.log" >&2
    exit 1
  fi
  check_output "Crystal Symbol union arm" "$WORK_DIR/m_oracle" "$expected"
  check_output "Crystal String union arm" "$WORK_DIR/m_oracle" "$expected_string_arm" use-string-arm
fi

if ! "$SAFE_RUNNER" "$ADAMAS_BIN" 300 6144 --no-ast-cache --no-llvm-cache \
  "$WORK_DIR/m.cr" -o "$WORK_DIR/m" > "$WORK_DIR/build.log" 2>&1 || [[ ! -x "$WORK_DIR/m" ]]; then
  echo "FAIL: symbol program did not compile" >&2
  strip < "$WORK_DIR/build.log" | grep -i error | head -5 >&2
  exit 1
fi

check_output "Adamas Symbol union arm" "$WORK_DIR/m" "$expected"
check_output "Adamas String union arm" "$WORK_DIR/m" "$expected_string_arm" use-string-arm

echo "PASS: Symbol#to_s reads the symbol table"
