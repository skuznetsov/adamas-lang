#!/usr/bin/env bash
# Interpolation fixes the normal source result even when the yield input is abstract.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
safe="$root/scripts/run_safe.sh"
stock="${ORIGINAL_CRYSTAL_BIN:-$(command -v crystal)}"
candidate="${1:-${ADAMAS_BIN:-$root/bin/adamas}}"
fixture="$root/regression_tests/forwarded_interpolation_result_repro.cr"
work="$(mktemp -d "${TMPDIR:-/tmp}/forwarded-interpolation.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT
export CRYSTAL_CACHE_DIR="$work/cache" RUN_SAFE_PASSTHROUGH_STDIO=1
link=()
if [[ "$(uname -s)" == Darwin ]]; then
  link=(--link-flags=-fuse-ld=/usr/bin/ld)
  export ADAMAS_EXTRA_LINK_FLAGS="${ADAMAS_EXTRA_LINK_FLAGS:--fuse-ld=/usr/bin/ld}"
fi
sed 's/value\.label/value.not_declared/g' "$fixture" > "$work/undefined_part.cr"
sed 's/result : ResultBox(String)/result : ResultBox(Char)/' "$fixture" > "$work/wrong_result.cr"
printf 'ACBC\n' > "$work/expected"

for mode in stock lazy eager; do
  if [[ "$mode" == stock ]]; then
    build=("$safe" "$stock" 45 2048 build --prelude=empty "${link[@]}")
  else
    build=(env -u ADAMAS_EAGER_HIR -u ADAMAS_EAGER_MONO "$safe" "$candidate" 45 2048 --no-prelude --no-ast-cache --no-llvm-cache)
    if [[ "$mode" == eager ]]; then
      build=(env ADAMAS_EAGER_HIR=1 ADAMAS_EAGER_MONO=1 "$safe" "$candidate" 45 2048 --no-prelude --no-ast-cache --no-llvm-cache)
    fi
  fi
  "${build[@]}" "$fixture" -o "$work/$mode" > "$work/build.log" 2>&1 || { cat "$work/build.log" >&2; exit 1; }
  "$safe" "$work/$mode" 5 512 > "$work/$mode.out" 2> "$work/run.log" || { cat "$work/run.log" >&2; exit 1; }
  diff -u "$work/expected" "$work/$mode.out"

  for invalid in undefined_part wrong_result; do
    status=0
    "${build[@]}" "$work/$invalid.cr" -o "$work/invalid" > "$work/invalid.log" 2>&1 || status=$?
    if [[ "$invalid" == undefined_part ]]; then
      diagnostic="undefined method.*not_declared"
    else
      diagnostic="result_tag.*ResultBox[(]String[)]|ResultBox[(]String[)].*result_tag"
    fi
    if [[ "$status" != 1 || -e "$work/invalid" ]] || ! grep -Eq "$diagnostic" "$work/invalid.log"; then
      cat "$work/invalid.log" >&2
      echo "$mode did not report the expected rejection for $invalid" >&2
      exit 1
    fi
  done
  echo "$mode matched forwarded interpolation result, effects, and rejection checks"
done
