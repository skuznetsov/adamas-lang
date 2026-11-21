#!/usr/bin/env bash
# A recursive normal exit can pass through an authorized LLVM atomic instruction.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
safe="$root/scripts/run_safe.sh"
stock="${ORIGINAL_CRYSTAL_BIN:-$(command -v crystal)}"
candidate="${1:-${ADAMAS_BIN:-$root/bin/adamas}}"
work="$(mktemp -d /tmp/adamas-atomic-normal-exit.XXXXXX)"
trap 'rm -rf -- "$work"' EXIT
export CRYSTAL_CACHE_DIR="$work/cache" RUN_SAFE_PASSTHROUGH_STDIO=1
link=()
if [[ "$(uname -s)" == Darwin ]]; then
  link=(--link-flags=-fuse-ld=/usr/bin/ld)
  export ADAMAS_EXTRA_LINK_FLAGS="${ADAMAS_EXTRA_LINK_FLAGS:--fuse-ld=/usr/bin/ld}"
fi

fixture="$root/regression_tests/atomic_primitive_normal_exit_repro.cr"
sed '/^      visit(child)$/a\
      @table.missing_atomic_tail
' "$fixture" > "$work/invalid.cr"
printf 'H53\n' > "$work/expected"

for mode in original lazy eager; do
  case "$mode" in
    original) build=("$safe" "$stock" 60 2048 build --prelude=empty "${link[@]}") ;;
    lazy) build=(env ADAMAS_EAGER_MONO=0 "$safe" "$candidate" 60 2048 --no-prelude --no-ast-cache --no-llvm-cache) ;;
    eager) build=(env ADAMAS_EAGER_MONO=1 "$safe" "$candidate" 60 2048 --no-prelude --no-ast-cache --no-llvm-cache) ;;
  esac

  "${build[@]}" "$fixture" -o "$work/program" > "$work/build.log" 2>&1 || { cat "$work/build.log" >&2; exit 1; }
  "$safe" "$work/program" 5 512 > "$work/actual" 2> "$work/run.log" || { cat "$work/run.log" >&2; exit 1; }
  cmp "$work/expected" "$work/actual"

  if "${build[@]}" "$work/invalid.cr" -o "$work/invalid" > "$work/invalid.log" 2>&1; then
    echo "$mode accepted a missing method after the recursive call" >&2
    exit 1
  fi
  grep -Ei 'undefined method.*missing_atomic_tail' "$work/invalid.log" >/dev/null || { cat "$work/invalid.log" >&2; exit 1; }
  echo "$mode matched the recursive effects and checked the reachable tail"
done
