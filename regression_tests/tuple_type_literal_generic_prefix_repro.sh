#!/usr/bin/env bash
# A generic name prefix must not change a namespace lookup inside a tuple type.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
compiler="${ADAMAS_BIN:-${1:?usage: $0 ADAMAS_BIN}}"
crystal="${CRYSTAL_BIN:-$(command -v crystal)}"
safe="$root/scripts/run_safe.sh"
work="$(mktemp -d "${TMPDIR:-/tmp}/tuple-type-literal-prefix.XXXXXX")"
trap 'rm -rf "$work"' EXIT

crystal_flags=()
if [[ "$(uname -s)" == Darwin ]]; then
  crystal_flags+=(--link-flags=-fuse-ld=/usr/bin/ld)
fi

cat > "$work/positive.cr" <<'CR'
lib LibC
  fun exit(status : Int32) : NoReturn
end

class H(T)
  def initialize(@value : T)
  end

  def value : T
    @value
  end
end

module Carrier
  alias Handle = Int32
end

def pair : {Carrier::Handle, Bool}
  {77, true}
end

def explicit_pair : Tuple(Carrier::Handle, Bool)
  {99, true}
end

LibC.exit(31) unless H.new(23).value == 23
value = pair
LibC.exit(32) unless value[0] == 77 && value[1]
explicit = explicit_pair
LibC.exit(33) unless explicit[0] == 99 && explicit[1]
LibC.exit(0)
CR

cat > "$work/negative.cr" <<'CR'
class H(T)
end

module Carrier
  alias Handle = Int32
end

def bad_pair : {Carrier::Handle, Bool}
  {false, true}
end

bad_pair
CR

"$safe" "$crystal" 35 4096 build --prelude=empty "${crystal_flags[@]}" \
  "$work/positive.cr" -o "$work/crystal"
"$safe" "$work/crystal" 5 512
if "$safe" "$crystal" 35 4096 build --prelude=empty "${crystal_flags[@]}" \
    "$work/negative.cr" -o "$work/crystal-negative" > "$work/crystal-negative.log" 2>&1; then
  echo 'Crystal unexpectedly accepted the mismatched return annotation' >&2
  exit 1
fi
grep -Ei 'must return|return type mismatch|return type.*expected' "$work/crystal-negative.log"

for eager in 0 1; do
  if [[ "$eager" == 1 ]]; then
    export ADAMAS_EAGER_HIR=1
  else
    unset ADAMAS_EAGER_HIR
  fi
  "$safe" "$compiler" 35 4096 --no-prelude --no-ast-cache --no-llvm-cache \
    "$work/positive.cr" -o "$work/adamas"
  "$safe" "$work/adamas" 5 512
  if "$safe" "$compiler" 35 4096 --no-prelude --no-ast-cache --no-llvm-cache \
      "$work/negative.cr" -o "$work/adamas-negative" > "$work/adamas-negative.log" 2>&1; then
    echo 'Adamas unexpectedly accepted the mismatched return annotation' >&2
    exit 1
  fi
  grep -Ei 'must return|return type mismatch|return type.*expected' "$work/adamas-negative.log"
done
echo 'PASS: tuple type literals preserve namespaced elements and return checks'
