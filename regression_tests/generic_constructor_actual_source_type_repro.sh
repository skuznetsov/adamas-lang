#!/usr/bin/env bash
# Generic constructor formals use the actual's source result type.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
SAFE_RUNNER="${SAFE_RUNNER:-$ROOT/scripts/run_safe.sh}"
COMPILER="${1:-${ADAMAS_BIN:-$ROOT/bin/adamas}}"
ORIGINAL="${ORIGINAL_CRYSTAL_BIN:-$(command -v crystal)}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/generic-constructor-actual.XXXXXX")"
trap 'rm -rf -- "$WORK"' EXIT

cat >"$WORK/definitions.cr" <<'CRYSTAL'
lib LibC
  fun exit(status : Int32) : NoReturn
end

struct DescriptorWord
  def initialize(@value : Int32)
  end

  def value : Int32
    @value
  end
end

struct UnrelatedWord
end

module DescriptorPlatform
  alias Handle = DescriptorWord
end

module UnrelatedPlatform
  alias Handle = UnrelatedWord
end

struct Atomic(T)
  def initialize(@value : T)
    {% raise "expected DescriptorWord handle, got #{T}" unless T == DescriptorWord %}
  end

  def get : T
    @value
  end
end

struct Pair(A, B)
  def initialize(@first : A, @second : B)
  end

  def first : A
    @first
  end

  def second : B
    @second
  end
end

class ImportedDescriptor
  include DescriptorPlatform

  @word : Atomic(Handle)
  @named : Atomic(Handle)
  @pair : Pair(Int32, Handle)

  def initialize(*, value : Int32)
    @word = Atomic.new(Handle.new(value))
    @named = Atomic.new(value: Handle.new(value &+ 1))
    @pair = Pair.new(value, Handle.new(value &+ 2))
  end

  def check
    LibC.exit(1) unless @word.get.value == 41
    LibC.exit(2) unless @named.get.value == 42
    LibC.exit(3) unless @pair.first == 41 && @pair.second.value == 43
  end
end
CRYSTAL

cp "$WORK/definitions.cr" "$WORK/positive.cr"
printf '%s\n' 'ImportedDescriptor.new(value: 41).check' 'LibC.exit(0)' >>"$WORK/positive.cr"
cp "$WORK/definitions.cr" "$WORK/negative.cr"
printf '%s\n' 'Atomic.new(value: UnrelatedPlatform::Handle.new)' >>"$WORK/negative.cr"

original_link=()
[[ "$(uname -s)" != Darwin ]] || original_link=(--link-flags=-fuse-ld=/usr/bin/ld)
for mode in original adamas; do
  if [[ "$mode" == original ]]; then
    command=("$ORIGINAL" 90 8192 build --prelude=empty --no-debug "${original_link[@]}")
  else
    command=("$COMPILER" 90 8192 --no-prelude --no-debug --no-ast-cache --no-llvm-cache)
  fi

  for case_name in positive negative; do
    log="$WORK/$mode.$case_name.log"
    status=0
    CRYSTAL_CACHE_DIR="$WORK/cache.$mode.$case_name" "$SAFE_RUNNER" "${command[@]}" \
      "$WORK/$case_name.cr" -o "$WORK/$mode.$case_name.bin" >"$log" 2>&1 || status=$?
    if [[ "$case_name" == positive ]]; then
      if [[ "$status" != 0 ]]; then
        cat "$log" >&2
        exit 1
      fi
      "$SAFE_RUNNER" "$WORK/$mode.$case_name.bin" 5 512
    elif [[ "$status" != 1 ]] || ! rg -q 'expected DescriptorWord handle, got UnrelatedWord' "$log"; then
      cat "$log" >&2
      echo "FAIL[$mode]: expected the unrelated actual to be rejected" >&2
      exit 1
    fi
  done
  echo "PASS[$mode]: lexical alias actuals and unrelated type rejection"
done
