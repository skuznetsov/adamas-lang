#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
compiler="${ADAMAS_BIN:-${1:?usage: $0 ADAMAS_BIN}}"
crystal="${CRYSTAL_BIN:-$(command -v crystal)}"
safe="$root/scripts/run_safe.sh"
source="$root/regression_tests/instance_sizeof_zero_length_static_array.cr"
work="$(mktemp -d "${TMPDIR:-/tmp}/sizeof-empty-static-array.XXXXXX")"
trap 'rm -rf "$work"' EXIT

crystal_flags=()
if [[ "$(uname -s)" == Darwin ]]; then
  crystal_flags+=(--link-flags=-fuse-ld=/usr/bin/ld)
fi

cat > "$work/recursive.cr" <<'CR'
lib Native
  fun exit(status : Int32) : NoReturn
end

struct RecursiveZero
  @child : RecursiveZero[0]

  def initialize
    @child = uninitialized RecursiveZero[0]
  end
end

class Holder
  @values : RecursiveZero[0]

  def initialize
    @values = uninitialized RecursiveZero[0]
  end
end

Native.exit(instance_sizeof(Holder) == 4 ? 0 : 1)
CR

for mode in crystal 0 1; do
  if [[ "$mode" == crystal ]]; then
    build=("$safe" "$crystal" 35 4096 build --prelude=empty "${crystal_flags[@]}")
  else
    build=(env ADAMAS_EAGER_MONO="$mode" "$safe" "$compiler" 35 4096 \
      --no-prelude --no-ast-cache --no-llvm-cache)
  fi
  "${build[@]}" "$source" -o "$work/program"
  "$safe" "$work/program" 5 512
  if "${build[@]}" "$work/recursive.cr" -o "$work/recursive" > "$work/recursive.log" 2>&1; then
    echo "$mode accepted a recursive value layout through a zero-length StaticArray" >&2
    exit 1
  fi
  grep -Eq 'recursive (struct|embedded value layout).*RecursiveZero' "$work/recursive.log" || {
    cat "$work/recursive.log" >&2
    exit 1
  }
done
echo "PASS: zero-length StaticArray layout, alignment, typed pointer operations, and recursive layout rejection"
