#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd -P)"
safe="$root/scripts/run_safe.sh"
stock="${ORIGINAL_CRYSTAL_BIN:-$(command -v crystal)}"
candidate="${1:-${ADAMAS_BIN:-$root/bin/adamas}}"
assignment_fixture="$root/regression_tests/interpolation_assignment_only_repro.cr"
ensure_fixture="$root/regression_tests/interpolation_ensure_noprelude_repro.cr"
framing_fixture="$root/regression_tests/interpolation_framing_repro.cr"
work="$(mktemp -d "${TMPDIR:-/tmp}/interpolation-payload.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT

export RUN_SAFE_PASSTHROUGH_STDIO=1
if [[ "$(uname -s)" == Darwin ]]; then
  export ADAMAS_EXTRA_LINK_FLAGS="${ADAMAS_EXTRA_LINK_FLAGS:--fuse-ld=/usr/bin/ld}"
  stock_link=(--link-flags=-fuse-ld=/usr/bin/ld)
else
  stock_link=()
fi

cat >"$work/assignment-expected" <<'OUT'
7
OUT
cat >"$work/ensure-expected" <<'OUT'
7
7
23
17
23
29
23
37
29
31
41
47
OUT
cat >"$work/framing-expected" <<'OUT'
}
}
29
3
23
OUT

cat >"$work/malformed-empty.cr" <<'CR'
if true
  message = "#{}"
end
CR
cat >"$work/malformed-leading-semicolon.cr" <<'CR'
if true
  message = "#{; 1}"
end
CR
cat >"$work/malformed-trailing-semicolon.cr" <<'CR'
if true
  message = "#{1;}"
end
CR
cat >"$work/malformed-statement-suffix.cr" <<'CR'
if true
  message = "#{1; 2}"
end
CR
cat >"$work/malformed-unterminated.cr" <<'CR'
if true
  message = "#{1
end
CR

for mode in stock candidate; do
  if [[ "$mode" == stock ]]; then
    build=("$safe" "$stock" 90 4096 build "${stock_link[@]}")
  else
    # Keep the focused parser/HIR oracle independent of the known full-prelude
    # Reference#inspect materialization conflict, which has its own matched gate.
    build=("$safe" "$candidate" 180 8192 --no-prelude --no-ast-cache --no-llvm-cache)
  fi

  for fixture_kind in assignment ensure framing; do
    case "$fixture_kind" in
      assignment)
        fixture="$assignment_fixture"
        ;;
      ensure)
        fixture="$ensure_fixture"
        ;;
      framing)
        fixture="$framing_fixture"
        ;;
    esac
    "${build[@]}" "$fixture" -o "$work/$mode-$fixture_kind" >"$work/$mode-$fixture_kind-build.log" 2>&1 || {
      cat "$work/$mode-$fixture_kind-build.log" >&2
      exit 1
    }
    "$safe" "$work/$mode-$fixture_kind" 5 512 >"$work/$mode-$fixture_kind.out" 2>"$work/$mode-$fixture_kind-run.log" || {
      cat "$work/$mode-$fixture_kind-run.log" >&2
      exit 1
    }
    diff -u "$work/$fixture_kind-expected" "$work/$mode-$fixture_kind.out"
  done

  for malformed in empty leading-semicolon trailing-semicolon statement-suffix unterminated; do
    status=0
    "${build[@]}" "$work/malformed-$malformed.cr" -o "$work/malformed" >"$work/$mode-malformed.log" 2>&1 || status=$?
    if [[ "$status" != 1 || -e "$work/malformed" ]]; then
      cat "$work/$mode-malformed.log" >&2
      echo "$mode did not reject malformed interpolation payload: $malformed" >&2
      exit 1
    fi
  done

  echo "$mode passed assignment, postfix rescue/ensure, percent/quoted/comment framing, and malformed-payload rejection"
done
