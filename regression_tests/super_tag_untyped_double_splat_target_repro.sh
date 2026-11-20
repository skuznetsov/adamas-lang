#!/usr/bin/env bash
# Regression: lower_super emits `Call("X_super")`; the `_super` tag only asks MIR
# for a static call and MIR strips it when no function is named `X_super`.
# The missing-target scan and the stale-return repair lowered the tagged name
# itself. For an untyped `def m(a, **opts)` that second body lost its
# NamedTuple layout (`_double_splat` no longer ends the name), MIR preferred
# it over X, and the program read garbage or aborted.
# Expected output is checked against original Crystal.
#
# Usage: ADAMAS_BIN=path/to/adamas [CRYSTAL_BIN=path/to/original/crystal] $0
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
SAFE_RUNNER="$ROOT_DIR/scripts/run_safe.sh"
ADAMAS_BIN="${ADAMAS_BIN:-${1:-$ROOT_DIR/bin/adamas}}"
CRYSTAL_BIN="${CRYSTAL_BIN:-}"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/super_tag_dsplat.XXXXXX")"

cleanup() {
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT

cat > "$WORK_DIR/m.cr" <<'CR'
class B2
  getter v : String

  def initialize(a, **opts)
    @v = "#{a}:#{opts.size}:#{opts[:x]?}:#{opts[:y]?}:#{opts[:k]?}"
  end
end

class C2 < B2
  def initialize(a)
    super a, x: 1, y: "s"
  end
end

class C2b < B2
  def initialize(a)
    nt = {k: 3}
    super a, **nt
  end
end

class G
  def g(a, **opts)
    opts.size * 10 + (opts[:y]? || 0) + a
  end
end

class G1 < G
  def g(a)
    super a, x: 1, y: 7
  end
end

class B4
  getter v : String

  def initialize(@v)
  end

  def self.make(msg, code, **opts)
    new("#{msg}|#{code}|#{opts.size}|#{opts[:file]?}")
  end
end

class C4 < B4
  def self.make(msg, code, **opts)
    super msg, code + 1, **opts
  end
end

STDERR.puts C2.new(3).v
STDERR.puts C2b.new(4).v
STDERR.puts G1.new.g(3)
STDERR.puts C4.make("m", 6, file: "f").v
CR

expected='3:2:1:s:
4:1:::3
30
m|7|1|f'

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

echo "PASS: super tag demands its target, not a body under the tagged name"
