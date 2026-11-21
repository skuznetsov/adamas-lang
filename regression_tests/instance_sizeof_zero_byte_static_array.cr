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

struct EmptyItem
end

struct AlignedItem
  @none : UInt32[0]

  def initialize(marker : UInt8)
    @none = uninitialized UInt32[0]
    Native.putchar(marker.to_i32)
  end

  def tag : UInt8
    71_u8
  end
end

struct ColdItem(T)
end

struct AlignedColdItem(T)
  @empty : StaticArray(T, 0)

  def initialize
    @empty = uninitialized StaticArray(T, 0)
  end
end

alias Item = AlignedItem
alias Items = Item[3]
alias NestedItems = Items[4]
alias ZeroLengthElements = StaticArray(UInt16[0], 2)

class Storage(T)
  def initialize(@before : UInt8, @items : T, @after : UInt8)
  end

  def check_geometry(offset : UInt64)
    ptr = pointerof(@items)
    Native.exit(11) unless ptr.address &- pointerof(@before).address == offset
    Native.exit(12) unless pointerof(@after).address == ptr.address
    Native.exit(13) unless (ptr + 3_i64).address == ptr.address
  end

  def check_items(replacement : T)
    ptr = pointerof(@items)
    @items = replacement
    ptr.value = @items
    bytes = ptr.as(Pointer(Item))
    Native.exit(14) unless (bytes + 2_i64).value.tag == 71_u8
    Native.exit(15) unless (bytes + 2_i64).address == bytes.address
    (bytes + 2_i64).value = Item.new(66_u8)
    Native.exit(16) unless @before == 3_u8 && @after == 29_u8
  end
end

Native.exit(1) unless sizeof(EmptyItem[3]) == 0
Native.exit(2) unless sizeof(Items) == 0 && sizeof(NestedItems) == 0
Native.exit(3) unless sizeof(Nil[3]) == 0 && sizeof(ZeroLengthElements) == 0
Native.exit(4) unless sizeof(UInt16[3]) == 6
Native.exit(5) unless instance_sizeof(Storage(EmptyItem[3])) == 8
Native.exit(6) unless instance_sizeof(Storage(Items)) == 12
Native.exit(7) unless instance_sizeof(Storage(NestedItems)) == 12
Native.exit(8) unless instance_sizeof(Storage(ZeroLengthElements)) == 8
Native.exit(9) unless sizeof(ColdItem(Int64)[3]) == 0 && instance_sizeof(Storage(ColdItem(Int64)[3])) == 8
Native.exit(10) unless sizeof(AlignedColdItem(Int32)[3]) == 0 && instance_sizeof(Storage(AlignedColdItem(Int32)[3])) == 12

items = uninitialized Items
ptr = pointerof(items).as(Pointer(Item))
ptr.value = Item.new(65_u8)
storage = Storage.new(3_u8, items, 29_u8)
storage.check_geometry(4_u64)
storage.check_items(items)

nested = uninitialized NestedItems
Storage.new(3_u8, nested, 29_u8).check_geometry(4_u64)
sized = uninitialized ZeroLengthElements
Storage.new(3_u8, sized, 29_u8).check_geometry(2_u64)
Native.putchar(10)
Native.exit(0)
