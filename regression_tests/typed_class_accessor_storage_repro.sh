#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
compiler="${1:-$root/bin/adamas}"
crystal="${CRYSTAL_BIN:-crystal}"
safe="$root/scripts/run_safe.sh"
sources="$root/regression_tests/fixtures/typed_class_accessor_storage"
temp="$(mktemp -d "${TMPDIR:-/tmp}/typed-class-accessor.XXXXXX")"
trap 'rm -rf "$temp"' EXIT

for case in direct setter; do
  "$safe" "$crystal" 25 2048 build --prelude=empty "$sources/$case.cr" -o "$temp/$case.oracle" >"$temp/oracle.log" 2>&1 ||
    { cat "$temp/oracle.log"; exit 2; }
  "$safe" "$temp/$case.oracle" 5 256
  "$safe" "$compiler" 50 4096 --no-prelude "$sources/$case.cr" -o "$temp/$case.adamas" >"$temp/adamas.log" 2>&1 ||
    { cat "$temp/adamas.log"; exit 1; }
  "$safe" "$temp/$case.adamas" 5 256
done

for case in wrong_default wrong_store wrong_kind; do
  if [[ "$case" == wrong_kind ]]; then
    diagnostic='class variable .*entry.*Entry.*Entry\.class'
  else
    diagnostic='class variable .*retries.*Int32.*Bool'
  fi
  if "$safe" "$crystal" 25 2048 build --prelude=empty "$sources/$case.cr" -o "$temp/rejected.oracle" >"$temp/oracle.log" 2>&1 ||
     ! grep -Eq "$diagnostic" "$temp/oracle.log"; then
    cat "$temp/oracle.log"
    exit 2
  fi
  if "$safe" "$compiler" 50 4096 --no-prelude "$sources/$case.cr" -o "$temp/rejected.adamas" >"$temp/adamas.log" 2>&1 ||
     ! grep -Eq "$diagnostic" "$temp/adamas.log"; then
    cat "$temp/adamas.log"
    exit 1
  fi
done
echo "typed class accessor storage matches Crystal"
