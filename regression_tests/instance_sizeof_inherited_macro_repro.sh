#!/usr/bin/env bash
# Compare inherited methods that expand a layout query for different receivers.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
compiler="${ADAMAS_BIN:-${1:?usage: $0 ADAMAS_BIN}}"
crystal="${CRYSTAL_BIN:-$(command -v crystal)}"
safe="$root/scripts/run_safe.sh"
fixture="$root/regression_tests/instance_sizeof_inherited_macro.cr"
work="$(mktemp -d "${TMPDIR:-/tmp}/instance-sizeof-inherited-macro.XXXXXX")"
trap 'rm -rf "$work"' EXIT

link_flags=()
if [[ "$(uname -s)" == Darwin ]]; then
  link_flags+=(--link-flags=-fuse-ld=/usr/bin/ld)
fi

printf 'QYYDS[H\n' > "$work/expected"
for mode in crystal lazy eager; do
  case "$mode" in
    crystal) build=("$safe" "$crystal" 60 4096 build --prelude=empty "${link_flags[@]}") ;;
    lazy) build=("$safe" "$compiler" 60 4096 --no-prelude --no-ast-cache --no-llvm-cache) ;;
    eager) build=(env ADAMAS_EAGER_MONO=1 "$safe" "$compiler" 60 4096 --no-prelude --no-ast-cache --no-llvm-cache) ;;
  esac
  "${build[@]}" "$fixture" -o "$work/$mode" > "$work/build.log" 2>&1 ||
    { cat "$work/build.log" >&2; exit 1; }
  "$safe" "$work/$mode" 5 512 > "$work/actual"
  cmp "$work/expected" "$work/actual"
done

echo "PASS: inherited macro layout matches Crystal in lazy and eager lowering"
