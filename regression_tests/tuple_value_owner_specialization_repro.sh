#!/usr/bin/env bash
# Regression: the requested value-owner preservation used by lower_call and
# lower_method only recognized ClassInfo-backed value types. Concrete
# Tuple/NamedTuple receivers fell through to the shared Object body, so
# Object#inspect(io) and reopened Object methods ran with self typed as Object
# (empty nested inspect output, `Enum#to_s` Nil | String compile error).
# Preserving the exact owner also reaches the empty `Tuple()` receiver of an
# unused splat; its macro context must bind `T` to the empty tuple, or
# `{{T.size}}` in `Tuple()#size` expands to nil and `rest.size` reads garbage.
#
# Expected output is checked against original Crystal.
#
# Usage: ADAMAS_BIN=path/to/adamas [CRYSTAL_BIN=path/to/original/crystal] $0
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
SAFE_RUNNER="$ROOT_DIR/scripts/run_safe.sh"
ADAMAS_BIN="${ADAMAS_BIN:-${1:-$ROOT_DIR/bin/adamas}}"
CRYSTAL_BIN="${CRYSTAL_BIN:-}"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/tuple_value_owner_specialization.XXXXXX")"

cleanup() {
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT

cat > "$WORK_DIR/m.cr" <<'CR'
class Object
  def show(io : IO) : Nil
    io << "<" << to_s << ">"
  end
end

STDERR.puts [true, false].inspect
STDERR.puts [{a: 1}].inspect
STDERR.puts [{1, 2}].inspect
STDERR.puts({true, 'c'}.inspect)
t = {7, "q"}
t.inspect(STDERR)
STDERR.puts
nt = {k: 3}
nt.inspect(STDERR)
STDERR.puts
nest = {1, {2.5, :s}, [3, 4]}
STDERR.puts nest.inspect
u = [{1, "x"}, {2, "y"}]
STDERR.puts u.inspect
{1, 2}.show(STDERR)
STDERR.puts
{a: 1}.show(STDERR)
STDERR.puts
def rest_size(first, *rest)
  rest.size
end

STDERR.puts rest_size(1)
STDERR.puts rest_size(1, 2)
CR

expected='[true, false]
[{a: 1}]
[{1, 2}]
{true, '\''c'\''}
{7, "q"}
{k: 3}
{1, {2.5, :s}, [3, 4]}
[{1, "x"}, {2, "y"}]
<{1, 2}>
<{a: 1}>
0
1'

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

echo "PASS: Object methods specialize on concrete Tuple/NamedTuple receivers"
