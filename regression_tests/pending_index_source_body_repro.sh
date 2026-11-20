#!/usr/bin/env bash
# Keep the checked instance [] arguments when a recursive exit needs its pending body.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
safe="$root/scripts/run_safe.sh"
stock="${ORIGINAL_CRYSTAL_BIN:-$(command -v crystal)}"
candidate="${1:-${ADAMAS_BIN:-$root/bin/adamas}}"
work="$(mktemp -d /tmp/adamas-index-normal-exit.XXXXXX)"
trap 'rm -rf -- "$work"' EXIT
export CRYSTAL_CACHE_DIR="$work/cache" RUN_SAFE_PASSTHROUGH_STDIO=1
link=()
if [[ "$(uname -s)" == Darwin ]]; then
  link=(--link-flags=-fuse-ld=/usr/bin/ld)
  export ADAMAS_EXTRA_LINK_FLAGS="${ADAMAS_EXTRA_LINK_FLAGS:--fuse-ld=/usr/bin/ld}"
fi

fixture="$root/regression_tests/pending_index_source_body_repro.cr"
sed '/^      visit(child)$/a\
      @table.missing_index_exit_tail
' "$fixture" > "$work/invalid_tail.cr"
sed 's/^    position$/    nil/' "$fixture" > "$work/invalid_annotation.cr"
printf 'AAA53\nB2\n' > "$work/expected"

for mode in original lazy eager; do
  case "$mode" in
    original) build=("$safe" "$stock" 60 2048 build --prelude=empty "${link[@]}") ;;
    lazy) build=(env ADAMAS_EAGER_MONO=0 "$safe" "$candidate" 60 2048 --no-prelude --no-ast-cache --no-llvm-cache) ;;
    eager) build=(env ADAMAS_EAGER_MONO=1 "$safe" "$candidate" 60 2048 --no-prelude --no-ast-cache --no-llvm-cache) ;;
  esac

  "${build[@]}" "$fixture" -o "$work/program" > "$work/build.log" 2>&1 || { cat "$work/build.log" >&2; exit 1; }
  "$safe" "$work/program" 5 512 > "$work/actual" 2> "$work/run.log" || { cat "$work/run.log" >&2; exit 1; }
  cmp "$work/expected" "$work/actual"

  if "${build[@]}" "$work/invalid_tail.cr" -o "$work/invalid" > "$work/invalid.log" 2>&1; then
    echo "$mode accepted a missing method after the recursive call" >&2
    exit 1
  fi
  grep -Ei 'undefined method.*missing_index_exit_tail' "$work/invalid.log" >/dev/null || { cat "$work/invalid.log" >&2; exit 1; }

  if "${build[@]}" "$work/invalid_annotation.cr" -o "$work/invalid" > "$work/invalid.log" 2>&1; then
    echo "$mode accepted a body that violates its declared return type" >&2
    exit 1
  fi
  grep -Ei 'ExitLimit.*must return Int32.*returning Nil' "$work/invalid.log" >/dev/null || { cat "$work/invalid.log" >&2; exit 1; }
  echo "$mode matched the selected index overloads and rejected the invalid tail and annotation"
done
