lib Native
  fun memcpy(dest : Void*, source : Void*, count : UInt64) : Void*
  fun memmove(dest : Void*, source : Void*, count : UInt64) : Void*
  fun exit(status : Int32) : NoReturn

  struct Payload
    data : UInt16
  end

  @[Packed]
  struct PackedPayload
    data : UInt16
  end

  union Data
    byte : UInt8
    word : UInt32
  end

  struct CArray
    before : UInt8
    empty : UInt16[0]
    after : UInt8
  end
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

  def [](offset : Int64) : T
    (self + offset).value
  end

  def []=(offset : Int64, value : T) : T
    (self + offset).value = value
  end

  # Use typed byte counts with native operations for the empty prelude.
  def copy_from(source : Pointer(T), count : Int32) : self
    Native.memcpy(self.as(Void*), source.as(Void*), sizeof(T).to_u64! &* count.to_u64!)
    self
  end

  def copy_to(target : Pointer(T), count : Int32) : self
    target.copy_from(self, count)
  end

  def move_from(source : Pointer(T), count : Int32) : self
    Native.memmove(self.as(Void*), source.as(Void*), sizeof(T).to_u64! &* count.to_u64!)
    self
  end

  def move_to(target : Pointer(T), count : Int32) : self
    target.move_from(self, count)
  end
end

class ByteFields
  @before : UInt8
  @empty : UInt8[0]
  @after : UInt8

  def initialize(@before, @after)
    @empty = uninitialized UInt8[0]
  end

  def check_layout
    before = pointerof(@before).address
    empty = pointerof(@empty)
    Native.exit(11) unless empty.address &- before == 1
    Native.exit(12) unless pointerof(@after).address == empty.address
    Native.exit(13) unless (empty + 7_i64).address == empty.address
    check_neighbors
  end

  def copy_back
    empty = pointerof(@empty)
    empty.value = @empty
    check_neighbors
    empty[3_i64] = empty.value
    check_neighbors
    @empty = empty[5_i64]
    check_neighbors
  end

  def slot : Pointer(UInt8[0])
    pointerof(@empty)
  end

  def intact?(before : UInt8, after : UInt8) : Bool
    @before == before && @after == after
  end

  private def check_neighbors
    Native.exit(14) unless intact?(11_u8, 29_u8)
  end
end

class AlignedFields
  @before : UInt8
  @empty : StaticArray(Tuple(Int64), 0)
  @after : UInt8

  def initialize(@before, @after)
    @empty = uninitialized StaticArray(Tuple(Int64), 0)
  end

  def check
    Native.exit(21) unless pointerof(@empty).address &- pointerof(@before).address == 4
    Native.exit(22) unless pointerof(@after).address == pointerof(@empty).address
    Native.exit(23) unless @before == 31_u8 && @after == 41_u8
  end
end

enum SmallCode : UInt16
  First
end

struct SmallCell
  @value : UInt16

  def initialize(@value)
  end
end

struct OuterCell
  @inner : SmallCell

  def initialize(@inner)
  end
end

struct EmptyCell
end

class RefCell
end

struct GenericCell(T)
  @value : T

  def initialize(@value)
  end
end

class RecursiveRef
  @children : RecursiveRef[0]

  def initialize
    @children = uninitialized RecursiveRef[0]
  end
end

module DeclaredLayout
  alias Element = SmallCell
end

module LayoutScope
  module DeclaredLayout
    alias Element = UInt64
  end

  class ScopedFields
    @before : UInt8
    @empty : StaticArray(::DeclaredLayout::Element, 0)
    @after : UInt8

    def initialize
      @before = 11_u8
      @empty = uninitialized StaticArray(::DeclaredLayout::Element, 0)
      @after = 29_u8
    end

    def shift : UInt64
      pointerof(@empty).address &- pointerof(@before).address
    end
  end
end

class CField
  @before : UInt8
  @holder : Native::CArray
  @after : UInt8

  def initialize
    @before = 11_u8
    @holder = uninitialized Native::CArray
    @after = 29_u8
  end

  def after_shift : UInt64
    pointerof(@after).address &- pointerof(@before).address
  end
end

class Alignment(T)
  @before : UInt8
  @items : StaticArray(T, 0)
  @after : UInt8

  def initialize
    @before = 11_u8
    @items = uninitialized StaticArray(T, 0)
    @after = 29_u8
  end

  def shift : UInt64
    pointerof(@items).address &- pointerof(@before).address
  end
end

Native.exit(1) unless sizeof(UInt8[0]) == 0
Native.exit(2) unless sizeof(StaticArray(Tuple(Int64), 0)) == 0
Native.exit(3) unless instance_sizeof(ByteFields) == 8
Native.exit(4) unless instance_sizeof(AlignedFields) == 16

bytes = ByteFields.new(11_u8, 29_u8)
bytes.check_layout
bytes.copy_back
AlignedFields.new(31_u8, 41_u8).check

Native.exit(31) unless Alignment(Nil).new.shift == 1
Native.exit(32) unless Alignment(SmallCode).new.shift == 2
Native.exit(33) unless Alignment(SmallCell).new.shift == 2
Native.exit(34) unless Alignment(UInt16[0]).new.shift == 2
Native.exit(35) unless Alignment(NamedTuple(a: UInt16)).new.shift == 2
Native.exit(36) unless Alignment(OuterCell).new.shift == 2
Native.exit(37) unless Alignment(EmptyCell).new.shift == 1
Native.exit(38) unless Alignment(RefCell).new.shift == 4
Native.exit(39) unless Alignment(UInt128?).new.shift == 12
Native.exit(51) unless Alignment(GenericCell(UInt16)).new.shift == 2
Native.exit(52) unless instance_sizeof(RecursiveRef) == 8
Native.exit(53) unless LayoutScope::ScopedFields.new.shift == 2
Native.exit(54) unless Alignment(Native::Payload).new.shift == 2
Native.exit(55) unless Alignment(Native::PackedPayload).new.shift == 1
Native.exit(56) unless Alignment(Native::Data).new.shift == 4
Native.exit(57) unless sizeof(Native::CArray) == 4
Native.exit(58) unless instance_sizeof(CField) == 12
Native.exit(59) unless CField.new.after_shift == 6

source = ByteFields.new(3_u8, 7_u8)
target = ByteFields.new(11_u8, 13_u8)
Native.exit(41) unless source.intact?(3_u8, 7_u8) && target.intact?(11_u8, 13_u8)
target.slot.copy_from(source.slot, 1)
Native.exit(42) unless target.intact?(11_u8, 13_u8)
source.slot.copy_to(target.slot, 1)
Native.exit(43) unless target.intact?(11_u8, 13_u8)
target.slot.move_from(source.slot, 1)
Native.exit(44) unless target.intact?(11_u8, 13_u8)
source.slot.move_to(target.slot, 1)
Native.exit(45) unless source.intact?(3_u8, 7_u8) && target.intact?(11_u8, 13_u8)

word = 47_u16
copy = 53_u16
pointerof(copy).copy_from(pointerof(word), 1)
Native.exit(46) unless copy == 47_u16
Native.exit(0)
