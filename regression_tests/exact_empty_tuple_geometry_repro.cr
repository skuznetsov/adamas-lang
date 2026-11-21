lib LibC
  fun exit(status : Int32) : NoReturn
  fun printf(format : UInt8*, ...) : Int32
end

fun __crystal_raise_overflow : NoReturn
  LibC.exit(99)
end

class ExactEmptyTupleGeometry
  @before : UInt8
  @tuple : Tuple()
  @named : NamedTuple()
  @tuple_array : StaticArray(Tuple(), 3)
  @named_array : StaticArray(NamedTuple(), 2)
  @after : UInt8

  def initialize
    @before = 0x31_u8
    @tuple = uninitialized Tuple()
    @named = uninitialized NamedTuple()
    @tuple_array = uninitialized StaticArray(Tuple(), 3)
    @named_array = uninitialized StaticArray(NamedTuple(), 2)
    @after = 0x47_u8
  end

  def print_layout
    LibC.printf("class_instance_size=%llu\n", instance_sizeof(ExactEmptyTupleGeometry).to_u64)
    LibC.printf("before_value=%llu\n", @before.to_u64)
    LibC.printf("after_value=%llu\n", @after.to_u64)
    LibC.printf("tuple_field_delta=%llu\n", (pointerof(@tuple).address - pointerof(@before).address))
    LibC.printf("named_field_delta=%llu\n", (pointerof(@named).address - pointerof(@before).address))
    LibC.printf("static_tuple_field_delta=%llu\n", (pointerof(@tuple_array).address - pointerof(@before).address))
    LibC.printf("static_named_field_delta=%llu\n", (pointerof(@named_array).address - pointerof(@before).address))
    LibC.printf("after_field_delta=%llu\n", (pointerof(@after).address - pointerof(@before).address))
  end

end

failures = 0
LibC.printf("tuple_size=%llu\n", sizeof(Tuple()).to_u64)
LibC.printf("named_size=%llu\n", sizeof(NamedTuple()).to_u64)
LibC.printf("static_tuple_size=%llu\n", sizeof(StaticArray(Tuple(), 3)).to_u64)
LibC.printf("static_named_size=%llu\n", sizeof(StaticArray(NamedTuple(), 2)).to_u64)
LibC.printf("nonempty_tuple_size=%llu\n", sizeof(Tuple(UInt8, UInt16)).to_u64)
LibC.printf("nonempty_static_tuple_size=%llu\n", sizeof(StaticArray(Tuple(UInt8, UInt16), 2)).to_u64)
failures |= 1 unless sizeof(Tuple()) == 0
failures |= 2 unless sizeof(NamedTuple()) == 0
failures |= 4 unless sizeof(StaticArray(Tuple(), 3)) == 0
failures |= 8 unless sizeof(StaticArray(NamedTuple(), 2)) == 0

# A nonempty layout control prevents the zero-size assertions from passing
# through a blanket change that erases tuple storage.
failures |= 32 unless sizeof(Tuple(UInt8, UInt16)) == 4
failures |= 64 unless sizeof(StaticArray(Tuple(UInt8, UInt16), 2)) == 8

geometry = ExactEmptyTupleGeometry.new
geometry.print_layout

LibC.exit(failures)
