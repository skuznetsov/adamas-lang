#!/usr/bin/env bash
# Generated new must carry the selected initializer's access restriction.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
compiler="${ADAMAS_BIN:-${1:?usage: $0 ADAMAS_BIN}}"
crystal="${CRYSTAL_BIN:-$(command -v crystal)}"
safe="$root/scripts/run_safe.sh"
work="$(mktemp -d "${TMPDIR:-/tmp}/constructor-visibility.XXXXXX")"
trap 'rm -rf "$work"' EXIT
export RUN_SAFE_PASSTHROUGH_STDIO=1

crystal_flags=()
if [[ "$(uname -s)" == Darwin ]]; then
  crystal_flags+=(--link-flags=-fuse-ld=/usr/bin/ld)
fi

cat >"$work/declarations.cr" <<'CR'
lib LibC
  fun exit(status : Int32) : NoReturn
end

class Hidden
  private def initialize(@tag : Int64)
  end

  def initialize(public_tag : Bool)
    @tag = 7_i64
  end

  def self.make
    new(42_i64)
  end

  def self.make_explicit
    self.new(28_i64)
  end

  def tag : Int64
    @tag
  end
end

class KeywordHidden
  private def initialize(*, token : Int32)
  end
end

class BareHidden
  private def initialize
  end
end

class BareChild < BareHidden
  def self.make
    self.new
  end
end

class PlainParent
  protected def initialize
  end
end

class PlainChild < PlainParent
end

class PlainPeer < PlainParent
  def self.make
    PlainChild.new
  end
end

class GenericParent(T)
  protected def initialize(@value : T)
  end

  def self.make_child
    ConcreteChild.new(1)
  end
end

class ConcreteChild < GenericParent(Int32)
end

class ConcretePeer < GenericParent(Int32)
  def self.make
    ConcreteChild.new(1)
  end
end

class GenericHidden(T)
  private def initialize(@value : T)
  end
end

class GenericChild(T) < GenericHidden(T)
end

class ExplicitFactory
  private def self.new
    allocate
  end
end
CR

compile() {
  local engine="$1" source="$2" output="$3"
  if [[ "$engine" == crystal ]]; then
    "$safe" "$crystal" 40 4096 build --prelude=empty "${crystal_flags[@]}" "$source" -o "$output"
  else
    "$safe" "$compiler" 40 4096 "$source" --no-prelude --no-debug --no-ast-cache --no-llvm-cache -o "$output"
  fi
}

cp "$work/declarations.cr" "$work/allowed.cr"
cat >>"$work/allowed.cr" <<'CR'
LibC.exit(1) unless Hidden.new(false).tag == 7_i64
LibC.exit(2) unless Hidden.make.tag == 42_i64
LibC.exit(3) unless Hidden.make_explicit.tag == 28_i64
LibC.exit(4) unless instance_sizeof(typeof(Hidden.new(false))) == instance_sizeof(Hidden)
BareChild.make
PlainPeer.make
GenericParent(Int32).make_child
LibC.exit(0)
CR

for engine in crystal adamas; do
  if ! compile "$engine" "$work/allowed.cr" "$work/$engine-allowed" >"$work/$engine.log" 2>&1; then
    cat "$work/$engine.log" >&2
    exit 1
  fi
  "$safe" "$work/$engine-allowed" 5 512
done

reject() {
  local name="$1" expression="$2" diagnostic="$3"
  cp "$work/declarations.cr" "$work/$name.cr"
  printf '%s\n' "$expression" >>"$work/$name.cr"
  local engine
  for engine in crystal adamas; do
    if compile "$engine" "$work/$name.cr" "$work/$engine-$name" >"$work/$engine.log" 2>&1 ||
      ! rg -Fq -- "$diagnostic" "$work/$engine.log"; then
      echo "FAIL $engine $name (expected $diagnostic)" >&2
      cat "$work/$engine.log" >&2
      exit 1
    fi
  done
}

reject positional 'Hidden.new(1_i64)' "private method 'new' called for Hidden.class"
reject query 'instance_sizeof(typeof(Hidden.new(1_i64)))' "private method 'new' called for Hidden.class"
reject keyword 'KeywordHidden.new(token: 1)' "private method 'new' called for KeywordHidden.class"
reject bare 'BareChild.new' "private method 'new' called for BareHidden.class"
reject explicit 'ExplicitFactory.new' "private method 'new' called for ExplicitFactory.class"
reject ordinary_protected 'PlainChild.new' "protected method 'new' called for PlainParent.class"
reject generic_protected 'ConcreteChild.new(1)' "protected method 'new' called for ConcreteChild.class"
reject generic_peer 'ConcretePeer.make' "protected method 'new' called for ConcreteChild.class"
reject generic_private 'GenericChild(Int32).new(1)' "private method 'new' called for GenericChild(T).class"

echo 'PASS: generated and explicit constructor visibility matches Crystal'
