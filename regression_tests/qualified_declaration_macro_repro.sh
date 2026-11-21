#!/usr/bin/env bash
# Compare qualified declaration macro scope and evaluation with Crystal.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
compiler="${ADAMAS_BIN:-${1:?usage: $0 ADAMAS_BIN}}"
crystal="${CRYSTAL_BIN:-$(command -v crystal)}"
safe="$root/scripts/run_safe.sh"
work="$(mktemp -d "${TMPDIR:-/tmp}/qualified-declaration-macro.XXXXXX")"
trap 'rm -rf "$work"' EXIT
export ADAMAS_QUALIFIED_MACRO_EFFECTS="$work/effects"

cat >"$work/aliases.cr" <<'CR'
lib Native
  fun exit(status : Int32) : NoReturn
end

module Providers
  module Tool
    macro install
      {{ `printf A >> "$ADAMAS_QUALIFIED_MACRO_EFFECTS"` }}
      alias Payload = UInt16
      def self.generated : Payload
        21_u16
      end
    end

    macro start
      {{ `printf O >> "$ADAMAS_QUALIFIED_MACRO_EFFECTS"` }}
      ::Providers::Tool.install
    end
  end
end

alias ToolAlias = Providers::Tool

module First
  module Providers
    module Tool
      macro install
        def self.generated : UInt16
          99_u16
        end
      end
    end
  end
  ToolAlias.start
end

class Second
  ToolAlias.start()
end

module Providers::Tool
  macro install
    {{ `printf B >> "$ADAMAS_QUALIFIED_MACRO_EFFECTS"` }}
    def self.generated : UInt16
      34_u16
    end
  end
end

class Third
  ToolAlias.start
end

Native.exit(1) unless First.generated == 21_u16
Native.exit(2) unless Second.generated == 21_u16
Native.exit(3) unless Third.generated == 34_u16
Native.exit(0)
CR

cat >"$work/lexical.cr" <<'CR'
lib Native
  fun exit(status : Int32) : NoReturn
end

module Tool
  macro install
    def self.generated : Int32
      14
    end
  end
end

module Consumer
  class Before
    Tool.install
  end
  module Tool
    macro install
      def self.generated : Int32
        30
      end
    end
  end
  class After
    Tool.install
  end
end

Native.exit(1) unless Consumer::Before.generated == 14
Native.exit(2) unless Consumer::After.generated == 30
Native.exit(0)
CR

cat >"$work/late.cr" <<'CR'
module Provider
end
class Consumer
  Provider.install()
end
module Provider
  macro install
    def self.generated : Int32
      12
    end
  end
end
CR

cat >"$work/private.cr" <<'CR'
module Provider
  private macro install
    def self.generated : Int32
      12
    end
  end
end
module Consumer
  Provider.install()
end
CR

crystal_flags=()
if [[ "$(uname -s)" == Darwin ]]; then
  crystal_flags+=(--link-flags=-fuse-ld=/usr/bin/ld)
fi

check() {
  local mode="$1" fixture status
  shift
  : >"$ADAMAS_QUALIFIED_MACRO_EFFECTS"
  for fixture in aliases lexical; do
    "$safe" "$1" 35 4096 "${@:2}" "$work/$fixture.cr" -o "$work/$mode-$fixture"
    "$safe" "$work/$mode-$fixture" 5 512
  done
  printf 'OAOAOB' | cmp - "$ADAMAS_QUALIFIED_MACRO_EFFECTS"

  for fixture in late private; do
    status=0
    "$safe" "$1" 35 4096 "${@:2}" "$work/$fixture.cr" -o "$work/$mode-$fixture" >"$work/$mode-$fixture.log" 2>&1 || status=$?
    if [[ "$status" -ne 1 || -e "$work/$mode-$fixture" ]]; then
      echo "$mode returned $status for the $fixture macro call" >&2
      cat "$work/$mode-$fixture.log" >&2
      return 1
    fi
  done
  grep -F "macro 'install' must be defined before this point but is defined later" "$work/$mode-late.log"
  grep -F "private macro 'install' called for Provider" "$work/$mode-private.log"
}

CRYSTAL_CACHE_DIR="$work/original.cache" check crystal "$crystal" build --prelude=empty --single-module --no-debug "${crystal_flags[@]}"
for mode in lazy eager; do
  if [[ "$mode" == eager ]]; then
    export ADAMAS_EAGER_HIR=1
  else
    unset ADAMAS_EAGER_HIR
  fi
  check "$mode" "$compiler" --no-prelude --no-ast-cache --no-llvm-cache --no-debug
done
echo "PASS: qualified declaration macros preserve lexical scope, declaration order and single evaluation"
