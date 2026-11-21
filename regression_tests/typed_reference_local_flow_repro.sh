#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
compiler="${ADAMAS_BIN:-${1:?usage: $0 ADAMAS_BIN}}"
stock="${CRYSTAL_BIN:-$(command -v crystal)}"
safe="$root/scripts/run_safe.sh"
fixture="$root/regression_tests/fixtures/typed_reference_local_flow.cr"
work="$(mktemp -d "${TMPDIR:-/tmp}/typed-reference-local.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT

export RUN_SAFE_PASSTHROUGH_STDIO=1
stock_options=()
if [[ "$(uname -s)" == Darwin ]]; then
  export ADAMAS_EXTRA_LINK_FLAGS="${ADAMAS_EXTRA_LINK_FLAGS:--fuse-ld=/usr/bin/ld}"
  stock_options=(--link-flags=-fuse-ld=/usr/bin/ld)
fi

cp "$fixture" "$work/flow.cr"
cat >"$work/metaclass.cr" <<'CR'
require "./flow"

kind : FlowRoot.class = FlowLeft
instance_sizeof(typeof(kind))
CR
cat >"$work/invalid_return.cr" <<'CR'
abstract class ResultBase
end

class ResultChild < ResultBase
end

def invalid_return : ResultBase
  1_i32
end

instance_sizeof(typeof(invalid_return()))
CR

for mode in stock candidate; do
  if [[ "$mode" == stock ]]; then
    build=("$safe" "$stock" 60 4096 build --prelude=empty "${stock_options[@]}")
  else
    build=("$safe" "$compiler" 60 4096 --no-prelude --no-ast-cache --no-llvm-cache)
  fi

  "${build[@]}" "$work/flow.cr" -o "$work/$mode" >"$work/$mode-build.log" 2>&1 || {
    cat "$work/$mode-build.log" >&2
    exit 1
  }
  status=0
  "$safe" "$work/$mode" 5 512 || status=$?
  if [[ "$status" != 0 ]]; then
    echo "$mode disagreed on typed reference flow (exit $status)" >&2
    exit 1
  fi

  status=0
  "${build[@]}" "$work/metaclass.cr" -o "$work/$mode-invalid" >"$work/$mode-invalid.log" 2>&1 || status=$?
  if [[ "$status" != 1 || -e "$work/$mode-invalid" ]] ||
     ! grep -Eq 'instance_sizeof.*can only be used with a class|instance_sizeof.*metaclass' "$work/$mode-invalid.log"; then
    cat "$work/$mode-invalid.log" >&2
    echo "$mode failed to reject metaclass size" >&2
    exit 1
  fi

  status=0
  "${build[@]}" "$work/invalid_return.cr" -o "$work/$mode-invalid-return" >"$work/$mode-invalid-return.log" 2>&1 || status=$?
  if [[ "$status" != 1 || -e "$work/$mode-invalid-return" ]] ||
     ! grep -Eq 'invalid_return.*must return.*ResultBase.*returning Int32' "$work/$mode-invalid-return.log"; then
    cat "$work/$mode-invalid-return.log" >&2
    echo "$mode failed to reject the incompatible annotated result" >&2
    exit 1
  fi

  echo "$mode passed typed reference flow and strict return and metaclass rejection"
done
