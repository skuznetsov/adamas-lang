#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
compiler="${ADAMAS_BIN:-${1:?usage: $0 ADAMAS_BIN}}"
crystal="${CRYSTAL_BIN:-$(command -v crystal)}"
safe="$root/scripts/run_safe.sh"
work="$(mktemp -d "${TMPDIR:-/tmp}/numeric-generic-field-source.XXXXXX")"
trap 'rm -rf "$work"' EXIT

crystal_flags=()
if [[ "$(uname -s)" == Darwin ]]; then
  crystal_flags+=(--link-flags=-fuse-ld=/usr/bin/ld)
fi

header='lib Native
  fun exit(status : Int32) : NoReturn
end
'

write_case() {
  local name="$1"
  local body="$2"
  printf '%s\n%s\n' "$header" "$body" > "$work/$name.cr"
}

write_field_case() {
  local name="$1" type="$2" size="$3" argument="${4:-3}"
  write_case "$name" "class Box(T)
  @value : $type
  def initialize(@value : $type); end
end
Native.exit(21) unless instance_sizeof(Box($argument)) == $size"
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
    local diagnostic='expected type, not numeric argument'
    if [[ "$engine" == crystal ]]; then
      diagnostic='NumberLiteral|must be a type, not 3|can.t use number as type'
    fi
    if [[ "$status" -ne 1 || -e "$output" ]] || ! grep -Eq "$diagnostic" "$log"; then
      echo "FAIL[$engine/$name]: expected numeric type rejection without an executable (status=$status)" >&2
      cat "$log" >&2
      return 1
    fi
  fi
}

write_field_case reject_bare_t 'T' 4
write_field_case reject_nullable_t 'T?' 4
write_field_case reject_union_t 'T | Nil' 4
write_field_case reject_union_generic 'Union(T, Nil)' 4
write_field_case reject_proc_t 'Proc(T, Nil)' 4
write_field_case reject_proc_numeric '::Proc(3, Nil)' 4
write_field_case reject_tuple_t 'Tuple(T)' 4
write_field_case reject_named_tuple_t 'NamedTuple(value: T)' 4
write_field_case reject_nested_tuple_t 'Pointer(Tuple(T))' 4
write_field_case reject_static_array_element 'StaticArray(T, 2)' 4
write_case reject_macro_bare_t 'class Box(T)
  macro make_field
    @value : T
  end
  make_field
  def initialize(@value : T); end
end
Native.exit(21) unless instance_sizeof(Box(3)) == 4'

write_field_case accept_type_parameter 'T' 8 Int32
write_field_case accept_pointer_sugar 'T*' 16
write_field_case accept_pointer 'Pointer(T)' 16
write_field_case accept_array 'Array(T)' 16
write_field_case accept_hash 'Hash(Int32, T)' 16
write_field_case accept_static_array_parameter 'StaticArray(UInt8, T)' 8
write_field_case accept_static_array_literal 'StaticArray(UInt8, 3)' 8
write_case accept_phantom_tag 'class Tag(T)
end
class Box(T)
  @value : Tag(T)
  def initialize(@value : Tag(T)); end
end
Native.exit(21) unless instance_sizeof(Box(3)) == 16'

for engine in crystal lazy eager; do
  for name in reject_bare_t reject_nullable_t reject_union_t reject_union_generic reject_proc_t \
    reject_proc_numeric reject_tuple_t reject_named_tuple_t reject_nested_tuple_t \
    reject_static_array_element reject_macro_bare_t; do
    compile_case "$engine" "$name" reject
  done
  for name in accept_type_parameter accept_pointer_sugar accept_pointer accept_array accept_hash \
    accept_phantom_tag accept_static_array_parameter accept_static_array_literal; do
    compile_case "$engine" "$name" accept
  done
done

echo "PASS: numeric generic actuals are rejected only in source type positions"
