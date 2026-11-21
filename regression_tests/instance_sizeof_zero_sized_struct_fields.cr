lib Native
  fun exit(status : Int32) : NoReturn
  fun putchar(value : Int32) : Int32
end

struct Pointer(T)
  @[Primitive(:pointer_add)]
  def +(offset : Int64) : self
  end

  @[Primitive(:pointer_get)]
  def value : T
  end

  @[Primitive(:pointer_set)]
  def value=(value : T)
  end
end

struct Marker
  def initialize(message : UInt8)
    Native.putchar(message.to_i32)
  end

  def tag : UInt8
    71_u8
  end
end

alias MarkerAlias = Marker

struct EmptyTemplate(T)
end

struct AlignedMarker
  @padding : UInt16[0]

  def initialize
    @padding = uninitialized UInt16[0]
  end

  def tag : UInt8
    72_u8
  end
end

struct NestedMarker
  @marker : AlignedMarker

  def initialize(@marker)
  end

  def tag : UInt8
    @marker.tag
  end
end

class Holder(T)
  def initialize(@before : UInt8, @marker : T, @after : UInt8)
  end

  def offset : UInt64
    pointerof(@marker).address &- pointerof(@before).address
  end

  def check(expected_alignment_padding : UInt64, expected_tag : UInt8, replacement : T)
    ptr = pointerof(@marker)
    Native.exit(11) unless offset == expected_alignment_padding
    Native.exit(12) unless pointerof(@after).address == ptr.address
    Native.exit(13) unless (ptr + 7_i64).address == ptr.address
    Native.exit(14) unless @marker.tag == expected_tag && ptr.value.tag == expected_tag
    ptr.value = replacement
    @marker = ptr.value
    Native.exit(15) unless @before == 3_u8 && @after == 29_u8
  end
end

class Base
  def initialize(@before : UInt8, @marker : Marker, @after : UInt8)
  end

  def check(replacement : Marker)
    ptr = pointerof(@marker)
    Native.exit(31) unless ptr.address &- pointerof(@before).address == 1_u64
    Native.exit(32) unless pointerof(@after).address == ptr.address
    Native.exit(33) unless (ptr + 7_i64).address == ptr.address
    Native.exit(34) unless @marker.tag == 71_u8 && ptr.value.tag == 71_u8
    ptr.value = replacement
    @marker = ptr.value
    Native.exit(35) unless @before == 3_u8 && @after == 29_u8
  end
end

class Child < Base
  @tail : UInt8 = 47_u8

  def tail : UInt8
    @tail
  end
end

struct Grown
end

class ReopenedField
  @value : Grown

  def initialize(@value)
  end
end

struct Grown
  def initialize(@bits : UInt64)
  end
end

Native.exit(1) unless sizeof(MarkerAlias) == 0
Native.exit(2) unless sizeof(EmptyTemplate(UInt8)) == 0
Native.exit(3) unless sizeof(AlignedMarker) == 0 && sizeof(NestedMarker) == 0
Native.exit(4) unless instance_sizeof(Holder(Marker)) == 8 && instance_sizeof(Child) == 8
Native.exit(5) unless instance_sizeof(Holder(NestedMarker)) == 8
Native.exit(6) unless sizeof(Grown) == 8 && instance_sizeof(ReopenedField) == 16
Native.exit(7) unless instance_sizeof(Holder(EmptyTemplate(UInt8))) == 8

child = Child.new(3_u8, Marker.new(65_u8), 29_u8)
child.check(Marker.new(66_u8))
Native.exit(21) unless child.tail == 47_u8
nested = Holder.new(3_u8, NestedMarker.new(AlignedMarker.new), 29_u8)
nested.check(2_u64, 72_u8, NestedMarker.new(AlignedMarker.new))
Native.putchar(10)
Native.exit(0)
