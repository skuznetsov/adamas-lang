#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
compiler="${ADAMAS_BIN:-${1:?usage: $0 ADAMAS_BIN}}"
crystal="${CRYSTAL_BIN:-$(command -v crystal)}"
safe="$root/scripts/run_safe.sh"
work="$(mktemp -d "${TMPDIR:-/tmp}/instance-sizeof-float.XXXXXX")"
trap 'rm -rf "$work"' EXIT

crystal_flags=()
if [[ "$(uname -s)" == Darwin ]]; then
  crystal_flags+=(--link-flags=-fuse-ld=/usr/bin/ld)
fi

header='lib LibC
  fun exit(status : Int32) : NoReturn
end
'

write_case() {
  local name="$1"
  local body="$2"
  printf '%s\n%s\n' "$header" "$body" > "$work/$name.cr"
}

compile_case() {
  local engine="$1" name="$2" expectation="$3"
  local source="$work/$name.cr"
  local output="$work/$engine-$name"
  local log="$work/$engine-$name.log"
  local status=0

  if [[ "$engine" == crystal ]]; then
    if "$safe" "$crystal" 45 4096 build --prelude=empty "${crystal_flags[@]}" \
      "$source" -o "$output" > "$log" 2>&1; then
      status=0
    else
      status=$?
    fi
  else
    local mode_env=(env -u ADAMAS_EAGER_MONO)
    if [[ "$engine" == eager ]]; then
      mode_env+=(ADAMAS_EAGER_MONO=1)
    fi
    if "${mode_env[@]}" "$safe" "$compiler" 45 4096 --no-prelude --no-ast-cache --no-llvm-cache \
      "$source" -o "$output" > "$log" 2>&1; then
      status=0
    else
      status=$?
    fi
  fi

  if [[ "$expectation" == accept ]]; then
    if [[ "$status" -ne 0 || ! -f "$output" ]]; then
      echo "FAIL[$engine/$name]: expected compilation success" >&2
      cat "$log" >&2
      return 1
    fi
    "$safe" "$output" 5 512
  else
    local diagnostic
    case "$expectation" in
      static-array) diagnostic='N must be an integer|constant value must be an integer' ;;
      numeric-field) diagnostic='NumberLiteral|must be a type|can.t use number|numeric argument' ;;
      unknown-value) diagnostic='undefined constant|uninitialized constant' ;;
      overload) diagnostic='no overload matches|expected argument.*to be' ;;
      constant-overload) diagnostic='no overload matches|constant value must be an integer' ;;
      *) echo "unknown expectation: $expectation" >&2; return 2 ;;
    esac
    if [[ "$status" -ne 1 || -e "$output" ]] || ! grep -Eq "$diagnostic" "$log"; then
      echo "FAIL[$engine/$name]: expected $expectation rejection without an executable (status=$status)" >&2
      cat "$log" >&2
      return 1
    fi
  fi
}

write_case accept_float_values 'class Marker(N)
end

alias ArrayAlias = Array
alias ArrayAliasChain = ArrayAlias

FLOAT = 3.5
NEGATIVE = -3.5_f32
COUNT = 3

def marker_kind(value : Marker(3.5_f32)) : Int32
  32
end

def marker_kind(value : Marker(3.5_f64)) : Int32
  64
end

def marker_value(value : Marker(3.5_f64)) : Int32
  35
end

def marker_value(value : Marker(4.5_f64)) : Int32
  45
end

def adjacent_marker(value : Marker(16_777_216_f32)) : Int32
  16
end

def adjacent_marker(value : Marker(16_777_217_f32)) : Int32
  17
end

LibC.exit(10) unless instance_sizeof(Marker(3.5)) == 4
LibC.exit(11) unless instance_sizeof(Marker(-3.5_f32)) == 4
LibC.exit(12) unless instance_sizeof(Marker(3e2)) == 4
LibC.exit(13) unless instance_sizeof(Marker(1_f32)) == 4
LibC.exit(14) unless instance_sizeof(Marker(FLOAT)) == 4
LibC.exit(15) unless instance_sizeof(Marker(NEGATIVE)) == 4
LibC.exit(16) unless marker_kind(Marker(3.5_f32).new) == 32
LibC.exit(17) unless marker_kind(Marker(3.5_f64).new) == 64
LibC.exit(18) unless marker_value(Marker(3.5_f64).new) == 35
LibC.exit(19) unless marker_value(Marker(4.5_f64).new) == 45
LibC.exit(20) unless instance_sizeof(Marker(3_i32)) == 4
LibC.exit(21) unless instance_sizeof(Marker(Array(3.5))) == 4
LibC.exit(22) unless instance_sizeof(Marker(Hash(3.5, 4))) == 4
LibC.exit(23) unless instance_sizeof(Marker(Pointer(3.5))) == 4
LibC.exit(24) unless instance_sizeof(Marker(ArrayAliasChain(3.5))) == 4
LibC.exit(25) unless instance_sizeof(Marker(StaticArray(UInt8, COUNT))) == 4
LibC.exit(26) unless adjacent_marker(Marker(16_777_216_f32).new) == 16
LibC.exit(27) unless adjacent_marker(Marker(16_777_217_f32).new) == 17
LibC.exit(28) unless marker_value(Marker(35e-1).new) == 35
LibC.exit(29) unless instance_sizeof(Marker(1e400)) == 4
LibC.exit(30) unless instance_sizeof(Marker(1e-450)) == 4
LibC.exit(31) unless instance_sizeof(Marker(18446744073709551616_f64)) == 4
LibC.exit(32) unless instance_sizeof(Marker(-1e400)) == 4
LibC.exit(0)'

write_case reject_static_array_float 'LibC.exit(1) unless instance_sizeof(StaticArray(UInt8, 3.5)) == 8'
write_case reject_static_array_float_constant 'FLOAT = 3.5
LibC.exit(1) unless instance_sizeof(StaticArray(UInt8, FLOAT)) == 8'
write_case reject_tuple_float 'class Marker(N)
end
LibC.exit(1) unless instance_sizeof(Marker(Tuple(3.5))) == 4'
write_case reject_tuple_float_constant 'FLOAT = 3.5
class Marker(N)
end
LibC.exit(1) unless instance_sizeof(Marker(Tuple(FLOAT))) == 4'
write_case reject_tuple_integer 'class Marker(N)
end
LibC.exit(1) unless instance_sizeof(Marker(Tuple(3))) == 4'
write_case reject_tuple_integer_constant 'COUNT = 3
class Marker(N)
end
LibC.exit(1) unless instance_sizeof(Marker(Tuple(COUNT))) == 4'
write_case reject_static_array_float_element 'class Marker(N)
end
LibC.exit(1) unless instance_sizeof(Marker(StaticArray(3.5, 3))) == 4'
write_case reject_static_array_integer_element 'class Marker(N)
end
LibC.exit(1) unless instance_sizeof(Marker(StaticArray(3, 3))) == 4'
write_case reject_proc_float_argument 'class Marker(N)
end
LibC.exit(1) unless instance_sizeof(Marker(Proc(Int32, 3.5))) == 4'
write_case reject_union_float_argument 'class Marker(N)
end
LibC.exit(1) unless instance_sizeof(Marker(Union(Int32, 3.5))) == 4'
write_case reject_tuple_float_alias 'alias TypeTuple = ::Tuple
alias TypeTupleChain = TypeTuple
class Marker(N)
end
LibC.exit(1) unless instance_sizeof(Marker(TypeTupleChain(3.5))) == 4'
write_case accept_shadowed_tuple_numeric 'class Scope
  class Tuple(N)
  end
  class Holder(N)
  end
end
LibC.exit(1) unless instance_sizeof(Scope::Holder(Scope::Tuple(3.5))) == 4'

write_case accept_float_constant_restrictions 'class Marker(N)
end

FLOAT = 16_777_216_f32
N = 3.5
class U
end

class Scope
  FLOAT = 16_777_217_f32

  def self.lexical(value : Marker(FLOAT)) : Int32
    17
  end

  def self.rooted(value : Marker(::FLOAT)) : Int32
    16
  end
end

def root_constant(value : Marker(FLOAT)) : Int32
  16
end

def qualified_constant(value : Marker(Scope::FLOAT)) : Int32
  17
end

def short_constant(value : Marker(N)) : Int32
  35
end

def free_value(value : Marker(U)) : Int32 forall U
  1
end

LibC.exit(1) unless root_constant(Marker(16_777_216_f32).new) == 16
LibC.exit(2) unless Scope.lexical(Marker(16_777_217_f32).new) == 17
LibC.exit(3) unless Scope.rooted(Marker(16_777_216_f32).new) == 16
LibC.exit(4) unless qualified_constant(Marker(16_777_217_f32).new) == 17
LibC.exit(5) unless short_constant(Marker(3.5).new) == 35
LibC.exit(6) unless free_value(Marker(3.5).new) == 1
LibC.exit(0)'

write_case reject_float_field 'class Box(N)
  @value : N
  def initialize(@value : N); end
end
LibC.exit(1) unless instance_sizeof(Box(3.5)) == 4'
write_case reject_unknown_value 'class Marker(N)
end
LibC.exit(1) unless instance_sizeof(Marker(UNKNOWN_VALUE)) == 4'

write_case reject_float_literal_rounding 'class Marker(N)
end
def only_lower(value : Marker(16_777_216_f32)) : Int32
  0
end
LibC.exit(only_lower(Marker(16_777_217_f32).new))'
write_case reject_float_literal_as_type 'class Marker(N)
end
def only_type(value : Marker(Float64)) : Int32
  0
end
LibC.exit(only_type(Marker(3.5).new))'

write_case reject_float_as_object 'class Marker(N)
end
def only_object(value : Marker(Object)) : Int32
  0
end
LibC.exit(only_object(Marker(3.5).new))'

write_case reject_float_as_short_nominal 'class Marker(N)
end
class T
end
def only_nominal(value : Marker(T)) : Int32
  0
end
LibC.exit(only_nominal(Marker(3.5).new))'

write_case reject_float_shadowed_by_nominal 'class Marker(N)
end
FLOAT = 3.5
class Scope
  class FLOAT
  end
  def self.marker(value : Marker(FLOAT)) : Int32
    0
  end
end
LibC.exit(Scope.marker(Marker(3.5).new))'

write_case reject_float_as_lexical_short_nominal 'class Marker(N)
end
class Scope
  class N
  end
  def self.marker(value : Marker(N)) : Int32
    0
  end
end
LibC.exit(Scope.marker(Marker(3.5).new))'

write_case reject_float_constant_rounding 'class Marker(N)
end
FLOAT = 16_777_216_f32
def only_lower(value : Marker(FLOAT)) : Int32
  0
end
LibC.exit(only_lower(Marker(16_777_217_f32).new))'

for engine in crystal lazy eager; do
  compile_case "$engine" accept_float_values accept
  compile_case "$engine" reject_static_array_float static-array
  compile_case "$engine" reject_static_array_float_constant static-array
  compile_case "$engine" reject_tuple_float numeric-field
  compile_case "$engine" reject_tuple_float_constant numeric-field
  compile_case "$engine" reject_tuple_integer numeric-field
  compile_case "$engine" reject_tuple_integer_constant numeric-field
  compile_case "$engine" reject_static_array_float_element numeric-field
  compile_case "$engine" reject_static_array_integer_element numeric-field
  compile_case "$engine" reject_proc_float_argument numeric-field
  compile_case "$engine" reject_union_float_argument numeric-field
  compile_case "$engine" reject_tuple_float_alias numeric-field
  compile_case "$engine" accept_shadowed_tuple_numeric accept
  compile_case "$engine" accept_float_constant_restrictions accept
  compile_case "$engine" reject_float_field numeric-field
  compile_case "$engine" reject_unknown_value unknown-value
  compile_case "$engine" reject_float_literal_rounding overload
  compile_case "$engine" reject_float_literal_as_type overload
  compile_case "$engine" reject_float_as_object overload
  compile_case "$engine" reject_float_as_short_nominal overload
  compile_case "$engine" reject_float_shadowed_by_nominal overload
  compile_case "$engine" reject_float_as_lexical_short_nominal overload
  compile_case "$engine" reject_float_constant_rounding constant-overload
done

echo "PASS: instance layout accepts float NumberLiteral generic values without widening storage positions"
