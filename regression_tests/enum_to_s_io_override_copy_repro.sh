#!/usr/bin/env bash
# Regression: an enum that overrides `to_s(io : IO)` lost the per-enum copy
# of the nilary `Enum#to_s`. attach_enum_instance_methods skips `Enum#to_s$IO`
# because the enum declares `Lvl#to_s$IO`, but reject_inherited_alias_candidates
# only counted an ancestor overload as covered by a shared DefNode, so the
# `Enum` overload set looked incomplete and the `Lvl#to_s` copy was dropped.
# The shared `Enum#to_s` body then lowered with an abstract self
# (`method Enum#to_s must return String, but it is returning Nil | String`).
#
# Expected output is checked against original Crystal.
#
# Usage: ADAMAS_BIN=path/to/adamas [CRYSTAL_BIN=path/to/original/crystal] $0
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
SAFE_RUNNER="$ROOT_DIR/scripts/run_safe.sh"
ADAMAS_BIN="${ADAMAS_BIN:-${1:-$ROOT_DIR/bin/adamas}}"
CRYSTAL_BIN="${CRYSTAL_BIN:-}"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/enum_to_s_io_override_copy.XXXXXX")"

cleanup() {
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT

cat > "$WORK_DIR/m.cr" <<'CR'
enum Lvl
  Low
  High

  def to_s(io : IO) : Nil
    io << "lvl-" << value
  end
end

@[Flags]
enum Mode
  Read
  Write

  def to_s(io : IO) : Nil
    io << "mode"
  end
end

STDERR.puts Lvl::High.to_s
STDERR.puts Lvl::High.to_s.size
STDERR.puts Lvl::Low.to_s == "Low"
STDERR.puts Mode::Read.to_s
CR

expected='High
4
true
mode'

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

echo "PASS: enum to_s(io) override keeps the per-enum nilary to_s copy"
