#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
compiler="${ADAMAS_BIN:-${1:?usage: $0 ADAMAS_BIN}}"
crystal="${ORIGINAL_CRYSTAL_BIN:-${CRYSTAL_BIN:-$(command -v crystal)}}"
safe="$root/scripts/run_safe.sh"
source="$root/regression_tests/exact_empty_tuple_geometry_repro.cr"
work="$(mktemp -d "${TMPDIR:-/tmp}/exact-empty-tuple-geometry.XXXXXX")"
trap 'rm -rf "$work"' EXIT

[[ -x "$safe" && -x "$compiler" && -x "$crystal" ]] || exit 2

crystal_flags=()
if [[ "$(uname -s)" == Darwin ]]; then
  crystal_flags+=(--link-flags=-fuse-ld=/usr/bin/ld)
fi

if ! "$safe" "$crystal" 60 4096 build "${crystal_flags[@]}" "$source" -o "$work/crystal" \
  >"$work/crystal.build.log" 2>&1; then
  cat "$work/crystal.build.log" >&2
  exit 3
fi
if ! "$safe" "$compiler" 240 8192 --no-prelude --no-ast-cache --no-llvm-cache "$source" -o "$work/adamas" \
  >"$work/adamas.build.log" 2>&1; then
  cat "$work/adamas.build.log" >&2
  exit 4
fi

if RUN_SAFE_PASSTHROUGH_STDIO=1 "$safe" "$work/crystal" 10 1024 >"$work/crystal.out" 2>"$work/crystal.run.log"; then
  crystal_status=0
else
  crystal_status=$?
fi
if RUN_SAFE_PASSTHROUGH_STDIO=1 "$safe" "$work/adamas" 10 1024 >"$work/adamas.out" 2>"$work/adamas.run.log"; then
  adamas_status=0
else
  adamas_status=$?
fi

printf 'host_crystal_status=%s\nadamas_status=%s\n' "$crystal_status" "$adamas_status"
echo "host_crystal_geometry:"
cat "$work/crystal.out"
echo "adamas_geometry:"
cat "$work/adamas.out"
if [[ "$crystal_status" -ne 0 ]]; then
  cat "$work/crystal.run.log" >&2
  echo "FAIL: host Crystal rejected the exact-empty geometry fixture" >&2
  exit 5
fi
if [[ "$adamas_status" -ne 0 ]]; then
  cat "$work/adamas.run.log" >&2
  echo "FAIL: Adamas exact-empty layout regression (status $adamas_status)" >&2
  exit 6
fi
if ! diff -u "$work/crystal.out" "$work/adamas.out"; then
  echo "FAIL: Adamas exact-empty geometry differs from host Crystal" >&2
  exit 7
fi
echo "PASS: exact-empty tuple fields and StaticArrays match host Crystal; nonempty controls pass"
