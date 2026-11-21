#!/usr/bin/env bash
# Compare type admission and exact class sizes with the installed Crystal.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
compiler="${ADAMAS_BIN:-${1:?usage: $0 ADAMAS_BIN}}"
crystal="${CRYSTAL_BIN:-$(command -v crystal)}"
safe="$root/scripts/run_safe.sh"
work="$(mktemp -d "${TMPDIR:-/tmp}/instance-sizeof.XXXXXX")"
trap 'rm -rf "$work"' EXIT

cat > "$work/types.cr" <<'CR'
lib LibC
  fun exit(status : Int32) : NoReturn
  fun malloc(size : UInt64) : Void*
  fun memcpy(destination : Void*, source : Void*, size : UInt64) : Void*
  fun free(pointer : Void*) : Void
end

macro receiver_bytes
  instance_sizeof(typeof(self))
end

class Empty
end

class Tiny
  def initialize(@tag : UInt8)
  end
end

abstract class Wide
  def initialize(@value : Int64, @tag : UInt8)
  end

  def instance_bytes
    instance_sizeof(self)
  end

  def instance_bytes_via_typeof
    instance_sizeof(typeof(self))
  end

  def instance_bytes_via_helper
    layout_bytes &+ layout_adjustment
  end

  def instance_bytes_via_macro_helper
    macro_layout_bytes
  end

  def layout_adjustment : Int32
    0
  end

  private def layout_bytes : Int32
    instance_sizeof(typeof(self))
  end

  private def macro_layout_bytes : Int32
    receiver_bytes
  end
end

class Child < Wide
  @tail : Int64 = 42_i64

  def tail
    @tail
  end

  def layout_adjustment : Int32
    1
  end
end

class Other < Wide
end

class Middle < Wide
  @middle : Int64

  def initialize(value : Int64, tag : UInt8, @middle : Int64)
    super(value, tag)
  end

  def instance_bytes
    instance_sizeof(self)
  end

  def instance_bytes_via_typeof
    instance_sizeof(typeof(self))
  end

  def instance_bytes_via_helper
    middle_layout_bytes
  end

  private def middle_layout_bytes : Int32
    receiver_bytes
  end
end

class Leaf < Middle
  @tail : Int64

  def initialize(value : Int64, tag : UInt8, middle : Int64, @tail : Int64)
    super(value, tag, middle)
  end
end

abstract class SizeGrand
  def initialize(@grand : Int64)
  end

  def inherited_size
    instance_sizeof(self)
  end

  def inherited_size_via_typeof
    instance_sizeof(typeof(self))
  end

  def inherited_size_via_alias
    receiver = self
    instance_sizeof(typeof(receiver))
  end

  def inherited_size_via_helper
    inherited_layout_bytes
  end

  private def inherited_layout_bytes : Int32
    instance_sizeof(typeof(self))
  end
end

class SizeMiddle < SizeGrand
  @middle : Int64

  def initialize(grand : Int64, @middle : Int64)
    super(grand)
  end
end

class SizeLeaf < SizeMiddle
  @leaf : Int64

  def initialize(grand : Int64, middle : Int64, @leaf : Int64)
    super(grand, middle)
  end
end

class Payload
end

abstract class LayoutBase
  def initialize(@base : Int64)
  end

  def self_size(value : String)
    instance_sizeof(self)
  end

  def self_size(value : Payload)
    instance_sizeof(self)
  end

  def alias_size
    receiver = self
    instance_sizeof(typeof(receiver))
  end
end

class LayoutMiddle < LayoutBase
  @middle : Int64

  def initialize(base : Int64, @middle : Int64)
    super(base)
  end

  # Same arity and pointer ABI as LayoutBase#self_size(String), but overrides
  # the distinct Payload overload below the static dispatch root.
  def self_size(value : Payload)
    instance_sizeof(self)
  end
end

class LayoutLeaf < LayoutMiddle
  @leaf : Int64

  def initialize(base : Int64, middle : Int64, @leaf : Int64)
    super(base, middle)
  end
end

class OrdinaryClassMethod < Wide
  def class
    self
  end
end

class Box(T)
  def initialize(@value : T)
  end
end

alias LayoutText = ::String

module LayoutPredefinedScope
  class String(T)
    def initialize(@value : T)
    end
  end

  def self.local_size
    instance_sizeof(String(UInt8))
  end

  def self.root_size
    instance_sizeof(Box(::String))
  end
end

class Tag(T)
end

struct Pair
  def initialize(@a : Int64, @b : Int64)
  end
end

class WithValueField
  def initialize(@value : Pair)
  end
end

module Mark
end

lib Foreign
  struct Pair
    tag : UInt8
  end

  union Choice
    tag : UInt8
  end
end

alias ColdBox = Box(Int64)
alias BoxTemplate = Box
alias BoxTemplateChain = BoxTemplate
alias LayoutArrayTemplate = Array
alias LayoutArrayTemplateChain = LayoutArrayTemplate
alias AppliedLayoutArray = Array(Int32)
alias LayoutSplatTuple = Tuple(Int32, UInt8)
alias LayoutSplatTupleTemplate = Tuple
alias WideAlias = Wide
alias WideClass = Wide.class
alias Word = Int32
alias ForeignChoice = Foreign::Choice
alias AbstractReference = Reference

module LayoutNameScope
  class Reference
  end

  class ConcreteReference < Reference
  end

  def self.bytes
    instance_sizeof(Reference | ConcreteReference)
  end

  def self.rejected_bytes
    instance_sizeof(::AbstractReference | ConcreteReference)
  end
end

module LayoutGenericScope
  class Array(First, Second)
    @wide : Int64 = 0_i64
  end

  # This shadows the top-level alias with the same name. The unrooted use
  # selects this two-argument template; the rooted use selects ::Array.
  alias LayoutArrayTemplate = Array

  def self.root_array_bytes
    instance_sizeof(::Array(Int32))
  end

  def self.local_array_bytes
    instance_sizeof(Array(Int32, UInt8))
  end

  def self.local_array_template_bytes
    instance_sizeof(LayoutArrayTemplate(Int32, UInt8))
  end

  def self.root_array_template_bytes
    instance_sizeof(::LayoutArrayTemplate(Int32))
  end

  def self.invalid_root_array_bytes
    instance_sizeof(::Array(Int32, UInt8))
  end
end

module LayoutSplatScope
  class LayoutSplatTuple
  end

  def self.rooted_bytes
    instance_sizeof(::Hash(*::LayoutSplatTuple))
  end

  def self.shadowed_bytes
    instance_sizeof(::Hash(*LayoutSplatTuple))
  end
end

class LayoutSplatPair(A, B)
  @value : A

  def initialize(@value : A)
  end
end

module LayoutSplatDeclaration
  alias Element = Int64

  module Nested
    alias TupleArgs = Tuple(Element, UInt8)
  end

  alias Args = Nested::TupleArgs
end

module LayoutSplatUse
  alias Element = UInt8

  def self.bytes
    instance_sizeof(::LayoutSplatPair(*::LayoutSplatDeclaration::Args))
  end
end

module LayoutAliasSplatDeclaration
  class Pair(A, B)
    def initialize(@first : A, @second : B)
    end
  end

  class Holder(T)
    def initialize(@value : T)
    end
  end

  alias Expanded = Pair(*Tuple(Int64), UInt8)
  alias ExpandedChain = Expanded
  alias ForwardChain = Later
  alias Later = Pair(*Tuple(Int64), UInt8)
  alias Nested = Pair(Tuple(*Tuple(Int64, UInt8)), Bool)
  alias Wrapped = Holder(Expanded)
end

module LayoutAliasSplatUse
  # This same short name must not capture the class selected by the alias RHS.
  class Pair(Only)
    def initialize(@value : Only)
    end
  end

  def self.expanded_bytes
    instance_sizeof(::LayoutAliasSplatDeclaration::Expanded)
  end
end

class LayoutFormalOwner(T)
  class Hash(Only)
    @wide : Int64 = 0_i64
  end

  def self.bytes
    instance_sizeof((T))
  end

  def self.splatted_bytes
    instance_sizeof(::Hash(*T))
  end
end

macro bytes(type)
  instance_sizeof({{ type }})
end
CR

cp "$work/types.cr" "$work/positive.cr"
cat >> "$work/positive.cr" <<'CR'
LibC.exit(11) unless instance_sizeof(Empty) == 4
LibC.exit(12) unless instance_sizeof(Tiny) == 8
LibC.exit(13) unless instance_sizeof(Wide) == 24
LibC.exit(14) unless instance_sizeof(Child) == 32
LibC.exit(15) unless instance_sizeof(ColdBox) == 16
LibC.exit(16) unless instance_sizeof(Box(UInt8)) == 8
LibC.exit(17) unless instance_sizeof(WithValueField) == 24
LibC.exit(18) unless instance_sizeof(String) == 16
LibC.exit(19) unless sizeof(Wide) == 8
LibC.exit(20) unless instance_sizeof((WideAlias)) == 24
LibC.exit(21) unless instance_sizeof(Child | Other) == 24
LibC.exit(22) unless instance_sizeof(Child | Wide) == 24
LibC.exit(23) unless instance_sizeof(typeof(Child.new(1_i64, 2_u8))) == 32
LibC.exit(24) unless bytes(Tiny) == 8
LibC.exit(25) unless instance_sizeof(
  Wide
) == 24

child = Child.new(17_i64, 3_u8)
other = Other.new(9_i64, 0_u8)
LibC.exit(26) unless instance_sizeof(typeof(child, other)) == 24
LibC.exit(33) unless instance_sizeof((typeof(child))) == 32
LibC.exit(35) unless instance_sizeof(typeof(child) | Other) == 24
LibC.exit(36) unless instance_sizeof(Box(typeof (child))) == 16
LibC.exit(39) unless instance_sizeof(Tag({typeof: Tiny})) == 4
LibC.exit(40) unless instance_sizeof(Child | NoReturn) == 32
LibC.exit(64) unless instance_sizeof(Reference) == 4
LibC.exit(65) unless instance_sizeof(Object) == 4
LibC.exit(66) unless instance_sizeof(Union(Child, Other)) == 24
LibC.exit(67) unless LayoutNameScope.bytes == 4
LibC.exit(68) unless instance_sizeof(Array(Int32)) == 4
LibC.exit(69) unless LayoutGenericScope.root_array_bytes == 4
LibC.exit(70) unless LayoutGenericScope.local_array_bytes == 16
LibC.exit(71) unless instance_sizeof(Hash(Int32, UInt8)) == 4
LibC.exit(72) unless LayoutFormalOwner(::Hash(Int32, UInt8)).bytes == 4
LibC.exit(73) unless instance_sizeof(BoxTemplateChain(UInt8)) == 8
LibC.exit(74) unless instance_sizeof(LayoutArrayTemplateChain(UInt8)) == instance_sizeof(Array(UInt8))
LibC.exit(75) unless instance_sizeof(Box(LayoutArrayTemplateChain(UInt8))) == instance_sizeof(Box(Array(UInt8)))
LibC.exit(76) unless LayoutGenericScope.local_array_template_bytes == LayoutGenericScope.local_array_bytes
LibC.exit(77) unless LayoutGenericScope.root_array_template_bytes == LayoutGenericScope.root_array_bytes
LibC.exit(78) unless instance_sizeof(::Hash(*Tuple(Int32, UInt8))) == instance_sizeof(::Hash(Int32, UInt8))
LibC.exit(79) unless instance_sizeof(::Hash(*(Tuple(Int32, UInt8)))) == instance_sizeof(::Hash(Int32, UInt8))
LibC.exit(80) unless instance_sizeof(::Hash(*LayoutSplatTuple)) == instance_sizeof(::Hash(Int32, UInt8))
LibC.exit(81) unless instance_sizeof(::Hash(*LayoutSplatTupleTemplate(Int32, UInt8))) == instance_sizeof(::Hash(Int32, UInt8))
LibC.exit(82) unless LayoutFormalOwner(Tuple(Int32, UInt8)).splatted_bytes == instance_sizeof(::Hash(Int32, UInt8))
LibC.exit(83) unless LayoutSplatScope.rooted_bytes == instance_sizeof(::Hash(Int32, UInt8))
LibC.exit(84) unless instance_sizeof(::Hash(*Tuple(Void, UInt8))) == instance_sizeof(::Hash(Void, UInt8))
LibC.exit(85) unless instance_sizeof(::Hash(*Tuple(), Int32, UInt8)) == instance_sizeof(::Hash(Int32, UInt8))
LibC.exit(86) unless instance_sizeof(::Hash(*Tuple(*Tuple(Int32), UInt8))) == instance_sizeof(::Hash(Int32, UInt8))
LibC.exit(87) unless instance_sizeof(LayoutSplatPair(*{Int64, UInt8})) == 16
LibC.exit(88) unless instance_sizeof(LayoutSplatPair(*{UInt8, Int64})) == 8
LibC.exit(89) unless LayoutSplatUse.bytes == 16
LibC.exit(90) unless instance_sizeof(Box((-> LayoutSplatPair(*{Int64, UInt8})))) == instance_sizeof(Box(Proc(LayoutSplatPair(Int64, UInt8))))
LibC.exit(91) unless instance_sizeof(::LayoutAliasSplatDeclaration::Expanded) == instance_sizeof(::LayoutAliasSplatDeclaration::Pair(::Int64, ::UInt8))
LibC.exit(92) unless instance_sizeof(::LayoutAliasSplatDeclaration::ExpandedChain) == instance_sizeof(::LayoutAliasSplatDeclaration::Pair(::Int64, ::UInt8))
LibC.exit(93) unless instance_sizeof(::LayoutAliasSplatDeclaration::Nested) == instance_sizeof(::LayoutAliasSplatDeclaration::Pair(Tuple(::Int64, ::UInt8), ::Bool))
LibC.exit(94) unless instance_sizeof(::LayoutAliasSplatDeclaration::Wrapped) == instance_sizeof(::LayoutAliasSplatDeclaration::Holder(::LayoutAliasSplatDeclaration::Pair(::Int64, ::UInt8)))
LibC.exit(95) unless LayoutAliasSplatUse.expanded_bytes == instance_sizeof(::LayoutAliasSplatDeclaration::Pair(::Int64, ::UInt8))
LibC.exit(96) unless instance_sizeof(::LayoutAliasSplatDeclaration::ForwardChain) == instance_sizeof(::LayoutAliasSplatDeclaration::Pair(::Int64, ::UInt8))
LibC.exit(97) unless instance_sizeof(Child | # LCA is Wide.
  Wide) == 24
LibC.exit(98) unless instance_sizeof(Box( # The text | ) , .class é is trivia.
  typeof(child))) == 16
LibC.exit(99) unless instance_sizeof(Box(UInt8 # Keep the type before this comment.
)) == 8
LibC.exit(100) unless instance_sizeof(Box( # Ignore these delimiters: }, .class é.
  typeof('#') # Keep the character literal.
)) == instance_sizeof(Box(Char))
LibC.exit(101) unless instance_sizeof(Box(typeof("#"))) == 16
LibC.exit(102) unless instance_sizeof(Box(LayoutText)) == 16
LibC.exit(103) unless instance_sizeof(Box(Regex)) == 16
LibC.exit(104) unless LayoutPredefinedScope.local_size == 8
LibC.exit(105) unless LayoutPredefinedScope.root_size == 16

ordinary = OrdinaryClassMethod.new(5_i64, 1_u8)
LibC.exit(37) unless instance_sizeof(typeof(ordinary.class)) == 24
LibC.exit(38) unless instance_sizeof(typeof(ordinary.class())) == 24

# A typeof payload is checked without being evaluated.
def stop_with_child(stop : Bool) : Child
  LibC.exit(27) if stop
  Child.new(1_i64, 2_u8)
end
LibC.exit(28) unless instance_sizeof(typeof(stop_with_child(true))) == 32

LibC.exit(29) unless sizeof(StaticArray(UInt8, instance_sizeof(Wide))) == 24
LibC.exit(30) unless sizeof(UInt8[instance_sizeof(Wide)]) == 24

# The inherited operation must copy the concrete receiver's whole allocation.
size = child.instance_bytes
LibC.exit(31) unless size == 32
LibC.exit(34) unless child.instance_bytes_via_typeof == 32

# A virtual call through Wide uses the selected body's static self type even
# when a more derived runtime class has already forced a Child specialization.
wide = child.as(Wide)
LibC.exit(41) unless wide.instance_bytes == 24
LibC.exit(42) unless wide.instance_bytes_via_typeof == 24
LibC.exit(57) unless wide.instance_bytes_via_helper == 25
LibC.exit(58) unless child.instance_bytes_via_helper == 33
LibC.exit(63) unless wide.instance_bytes_via_macro_helper == 24

# A method overridden below the static receiver keeps the override owner's
# self type while a more-derived runtime class inherits that override.
overridden = Leaf.new(5_i64, 1_u8, 9_i64, 17_i64).as(Wide)
LibC.exit(43) unless overridden.instance_bytes == 32
LibC.exit(44) unless overridden.instance_bytes_via_typeof == 32
LibC.exit(45) unless child.instance_bytes == 32
LibC.exit(59) unless overridden.instance_bytes_via_helper == 32

# The receiver alias carries self through a local and typeof. Virtual dispatch
# through LayoutBase must keep the selected body's static self type for an
# inherited overload and use the override owner's self type for the same-arity,
# same-ABI overload override.
layout = LayoutLeaf.new(1_i64, 2_i64, 3_i64).as(LayoutBase)
LibC.exit(46) unless layout.alias_size == 16
LibC.exit(47) unless layout.self_size("base overload") == 16
LibC.exit(48) unless layout.self_size(Payload.new) == 24

# The selected method is declared above the static virtual root. Crystal types
# its self as SizeMiddle+, while direct concrete calls keep SizeLeaf.
size_leaf = SizeLeaf.new(1_i64, 2_i64, 3_i64)
LibC.exit(49) unless size_leaf.inherited_size == instance_sizeof(SizeLeaf)
LibC.exit(50) unless size_leaf.inherited_size_via_typeof == instance_sizeof(SizeLeaf)
middle_root = size_leaf.as(SizeMiddle)
LibC.exit(51) unless middle_root.inherited_size == instance_sizeof(SizeMiddle)
LibC.exit(52) unless middle_root.inherited_size_via_typeof == instance_sizeof(SizeMiddle)
LibC.exit(53) unless middle_root.inherited_size_via_alias == instance_sizeof(SizeMiddle)
LibC.exit(54) unless size_leaf.inherited_size == instance_sizeof(SizeLeaf)
LibC.exit(60) unless middle_root.inherited_size_via_helper == instance_sizeof(SizeMiddle)
LibC.exit(61) unless size_leaf.inherited_size_via_helper == instance_sizeof(SizeLeaf)

def check_sibling_join(first : Bool)
  joined = if first
             Child.new(17_i64, 3_u8)
           else
             Other.new(9_i64, 0_u8)
           end
  LibC.exit(55) unless joined.instance_bytes == instance_sizeof(Wide)
  LibC.exit(56) unless joined.instance_bytes_via_typeof == instance_sizeof(Wide)
  LibC.exit(62) unless joined.instance_bytes_via_helper == (first ? 25 : 24)
end

check_sibling_join(true)
check_sibling_join(false)

memory = LibC.malloc(size.to_u64!)
LibC.memcpy(memory, child.as(Void*), size.to_u64!)
copied = memory.as(Child)
LibC.exit(32) unless copied.tail == 42_i64
LibC.free(memory)
LibC.exit(0)
CR

compile() {
  local tool="$1"
  local source="$2"
  local out="$3"
  if [[ "$tool" == crystal ]]; then
    "$safe" "$crystal" 35 4096 build --prelude=empty --link-flags=-fuse-ld=/usr/bin/ld "$source" -o "$out"
  else
    "$safe" "$compiler" 35 4096 --no-prelude --no-ast-cache --no-llvm-cache "$source" -o "$out"
  fi
}

for tool in crystal adamas; do
  if ! compile "$tool" "$work/positive.cr" "$work/positive" > "$work/$tool.log" 2>&1; then
    cat "$work/$tool.log" >&2
    exit 1
  fi
  if "$safe" "$work/positive" 5 512 >> "$work/$tool.log" 2>&1; then
    echo "PASS[$tool] exact sizes, typeof, type arguments and inherited copy"
  else
    status=$?
    cat "$work/$tool.log" >&2
    echo "FAIL[$tool] positive fixture exited $status" >&2
    exit 1
  fi
done

reject() {
  local label="$1"
  local expression="$2"
  local pattern="$3"
  cp "$work/types.cr" "$work/reject.cr"
  printf '%s\n' 'local = Child.new(1_i64, 2_u8)' "$expression" >> "$work/reject.cr"
  for tool in crystal adamas; do
    local status=0
    compile "$tool" "$work/reject.cr" "$work/reject" > "$work/$tool.log" 2>&1 || status=$?
    if [[ "$status" != 1 ]] || ! grep -Eqi "$pattern" "$work/$tool.log"; then
      cat "$work/$tool.log" >&2
      echo "FAIL[$tool/$label] expected diagnostic and exit 1, got $status" >&2
      exit 1
    fi
  done
}

class_only='instance_sizeof can only be used with a class'
syntax='expecting|unexpected|expected'
reject primitive 'LibC.exit(instance_sizeof(Int32))' "$class_only"
reject primitive_alias 'LibC.exit(instance_sizeof(Word))' "$class_only"
reject struct 'LibC.exit(instance_sizeof(Pair))' "$class_only"
reject foreign_struct 'LibC.exit(instance_sizeof(Foreign::Pair))' "$class_only"
reject foreign_union 'LibC.exit(instance_sizeof(Foreign::Choice))' "$class_only"
reject foreign_union_alias 'LibC.exit(instance_sizeof(ForeignChoice))' "$class_only"
reject module 'LibC.exit(instance_sizeof(Mark))' "$class_only"
reject pointer 'LibC.exit(instance_sizeof(Wide*))' "$class_only"
reject tuple 'LibC.exit(instance_sizeof({Wide, Wide}))' "$class_only"
reject named_tuple 'LibC.exit(instance_sizeof({field: UInt8}))' "$class_only"
reject proc 'LibC.exit(instance_sizeof(Proc(Int32, Int32)))' "$class_only"
reject proc_arrow 'LibC.exit(instance_sizeof(Int32 -> Int32))' "$class_only"
reject static_array 'LibC.exit(instance_sizeof(Wide[2]))' "$class_only"
reject nil 'LibC.exit(instance_sizeof(Nil))' "$class_only"
reject void 'LibC.exit(instance_sizeof(Void))' "$class_only"
reject void_union 'LibC.exit(instance_sizeof(Child | Void))' "$class_only"
reject no_return 'LibC.exit(instance_sizeof(NoReturn))' "$class_only"
reject nilable 'LibC.exit(instance_sizeof(Child?))' "$class_only"
reject union 'LibC.exit(instance_sizeof(Tiny | Child))' "$class_only"
reject metaclass 'LibC.exit(instance_sizeof(Wide.class))' "$class_only"
reject metaclass_alias 'LibC.exit(instance_sizeof(WideClass))' "$class_only"
reject typeof_metaclass 'LibC.exit(instance_sizeof(typeof(local.class)))' "$class_only"
reject typeof_metaclass_call 'LibC.exit(instance_sizeof(typeof(local.class())))' "$class_only"
reject typeof_metaclass_union 'LibC.exit(instance_sizeof(typeof(local.class) | String))' "$class_only"
reject grouped_typeof_metaclass 'LibC.exit(instance_sizeof((typeof((local.class)))))' "$class_only"
reject typeof_class_literal 'LibC.exit(instance_sizeof(typeof(Child)))' "$class_only"
reject typeof_symbol 'LibC.exit(instance_sizeof(typeof(:tag)))' "$class_only"
reject unapplied_generic 'LibC.exit(instance_sizeof(Box))' 'uninstantiated generic'
unstorable_union="can't use .* in unions yet"
unstorable_argument="can't use .* as generic type argument yet"
reject reference_union 'LibC.exit(instance_sizeof(Reference | Child))' "$unstorable_union"
reject object_union 'LibC.exit(instance_sizeof(Child | ::Object))' "$unstorable_union"
reject alias_bottom_union 'LibC.exit(instance_sizeof((AbstractReference | NoReturn)))' "$unstorable_union"
reject duplicate_union 'LibC.exit(instance_sizeof(Reference | Reference))' "$unstorable_union"
reject duplicate_union_alias $'alias DuplicateReference = Reference | Reference\nLibC.exit(instance_sizeof(DuplicateReference))' "$unstorable_union"
reject rooted_alias_union 'LibC.exit(LayoutNameScope.rejected_bytes)' "$unstorable_union"
reject nilable_reference 'LibC.exit(instance_sizeof(Reference?))' "$unstorable_union"
reject unapplied_generic_union 'LibC.exit(instance_sizeof(Box | Box(Int32)))' "$unstorable_union"
reject explicit_union 'LibC.exit(instance_sizeof(Union(Child, ::Reference)))' "$unstorable_argument"
reject nested_reference_argument 'LibC.exit(instance_sizeof(Box(Reference)))' "$unstorable_argument"
reject nested_reference_union 'LibC.exit(instance_sizeof(Box(Reference | Child)))' "$unstorable_union"
wrong_arity='wrong number of type vars'
reject extra_array_argument 'LibC.exit(instance_sizeof(Array(Int32, UInt8)))' "$wrong_arity"
reject missing_hash_argument 'LibC.exit(instance_sizeof(Hash(Int32)))' "$wrong_arity"
reject splat_underflow 'LibC.exit(instance_sizeof(::Hash(*Tuple(Int32))))' "$wrong_arity"
reject splat_overflow 'LibC.exit(instance_sizeof(::Hash(*Tuple(Int32, UInt8), Bool)))' "$wrong_arity"
reject splat_array_overflow 'LibC.exit(instance_sizeof(Array(*Tuple(Int32, UInt8))))' "$wrong_arity"
reject braced_splat_underflow 'LibC.exit(instance_sizeof(LayoutSplatPair(*{Int64})))' "$wrong_arity"
reject rooted_array_arity 'LibC.exit(LayoutGenericScope.invalid_root_array_bytes)' "$wrong_arity"
reject alias_template_arity 'LibC.exit(instance_sizeof(BoxTemplateChain(Int32, UInt8)))' "$wrong_arity"
reject nongeneric_application 'LibC.exit(instance_sizeof(String(Int32)))' "$wrong_arity|not a generic type"
reject applied_alias_arguments 'LibC.exit(instance_sizeof(ColdBox(UInt8)))' 'already applied type alias|not a generic type'
reject applied_array_alias_arguments 'LibC.exit(instance_sizeof(AppliedLayoutArray(UInt8)))' 'already applied type alias|not a generic type'
reject alias_splat_raw_arity $'alias InvalidLayoutAliasSplatArity = LayoutAliasSplatDeclaration::Pair(*Tuple(Int64, UInt8))\nLibC.exit(instance_sizeof(InvalidLayoutAliasSplatArity))' "$wrong_arity"
reject alias_splat_formal_global_collision $'class T\nend\nclass AliasFormalPair(A, B)\nend\nclass AliasFormalOwner(T)\n  alias Expanded = AliasFormalPair(*Tuple(T), UInt8)\nend\nLibC.exit(instance_sizeof(AliasFormalOwner::Expanded))' 'undefined constant T'
reject missing_type 'LibC.exit(instance_sizeof(Missing))' 'undefined constant'
reject commented_missing_type $'LibC.exit(instance_sizeof(Box( # invalid type argument\n  MissingLayoutType)))' 'undefined constant.*MissingLayoutType'
reject commented_struct_arm $'LibC.exit(instance_sizeof(Child | # invalid union arm\n  Pair))' "$class_only"
reject alias_splat_formal_nested_collision $'class AliasNestedPair(A, B)\nend\nclass AliasNestedFormal(T)\n  class T\n  end\n  alias Expanded = AliasNestedPair(*Tuple(T), UInt8)\nend\nLibC.exit(instance_sizeof(AliasNestedFormal::Expanded))' 'undefined constant T'

reject splat_non_tuple 'LibC.exit(instance_sizeof(::Hash(*Int32, UInt8)))' 'splat must be a Tuple'
reject splat_unknown_child 'LibC.exit(instance_sizeof(::Hash(*Tuple(MissingLayoutSplatType, UInt8))))' 'undefined constant'
reject splat_non_tuple_bound 'LibC.exit(LayoutFormalOwner(Int32).splatted_bytes)' 'splat must be a Tuple'
reject splat_shadowed_alias 'LibC.exit(LayoutSplatScope.shadowed_bytes)' 'splat must be a Tuple'
reject value_operand 'LibC.exit(instance_sizeof(local))' "$syntax"
reject empty_operand 'LibC.exit(instance_sizeof())' "$syntax"
reject extra_operand 'LibC.exit(instance_sizeof(Tiny, Child))' "$syntax"
reject macro_output 'LibC.exit({{ instance_sizeof(Tiny) }})' "can't execute InstanceSizeOf in a macro"
reject macro_binding '{% value = instance_sizeof(Tiny) %}' "can't execute InstanceSizeOf in a macro"
echo "PASS[crystal/adamas] invalid operand diagnostics"
