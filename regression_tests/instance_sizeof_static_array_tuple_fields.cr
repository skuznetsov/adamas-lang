struct StaticArray(T, N)
  def to_unsafe
    pointerof(@buffer)
  end
end

lib LibC
  fun exit(status : Int32) : NoReturn
end

class TupleArrayOwner
  @before : UInt8
  @items : StaticArray(Tuple(Int32), 2)
  @after : UInt8

  def initialize(@before, @items, @after)
  end

  def check
    LibC.exit(41) unless @before == 111_u8 && @after == 129_u8
    LibC.exit(42) unless pointerof(@items).address &- pointerof(@before).address == 4
    LibC.exit(43) unless pointerof(@after).address &- pointerof(@items).address == 8
    items = pointerof(@items).as(Pointer(Tuple(Int32)))
    LibC.exit(44) unless items.value[0] == 123
    next_item = Pointer(Tuple(Int32)).new(items.address &+ 4_u64)
    LibC.exit(45) unless next_item.value[0] == 456
  end
end

class ShortTupleArrayOwner
  @before : UInt8
  @items : StaticArray(Tuple(UInt16), 2)
  @after : UInt8

  def initialize(@before, @items, @after)
  end

  def check
    LibC.exit(46) unless @before == 112_u8 && @after == 130_u8
    LibC.exit(47) unless pointerof(@items).address &- pointerof(@before).address == 2
    LibC.exit(48) unless pointerof(@after).address &- pointerof(@items).address == 4
    items = pointerof(@items).as(Pointer(Tuple(UInt16)))
    LibC.exit(49) unless items.value[0] == 201_u16
    next_item = Pointer(Tuple(UInt16)).new(items.address &+ 2_u64)
    LibC.exit(50) unless next_item.value[0] == 409_u16
  end
end

class SymbolTupleArrayOwner
  @before : UInt8
  @items : StaticArray(Tuple(Symbol), 2)
  @after : UInt8

  def initialize(@before, @items, @after)
  end

  def check
    LibC.exit(57) unless @before == 113_u8 && @after == 131_u8
    LibC.exit(58) unless pointerof(@items).address &- pointerof(@before).address == 4
    LibC.exit(59) unless pointerof(@after).address &- pointerof(@items).address == 8

    items = pointerof(@items).as(Pointer(Int32))
    north = :north
    south = :south
    LibC.exit(60) unless items.value == pointerof(north).as(Pointer(Int32)).value
    second = Pointer(Int32).new(items.address &+ 4_u64)
    LibC.exit(61) unless second.value == pointerof(south).as(Pointer(Int32)).value
  end
end

LibC.exit(51) unless sizeof(StaticArray(Tuple(Int32), 2)) == 8
LibC.exit(52) unless sizeof(StaticArray(Tuple(UInt16), 2)) == 4
LibC.exit(53) unless instance_sizeof(TupleArrayOwner) == 20
LibC.exit(54) unless instance_sizeof(ShortTupleArrayOwner) == 12
LibC.exit(55) unless sizeof(StaticArray(Tuple(Symbol), 2)) == 8
LibC.exit(56) unless instance_sizeof(SymbolTupleArrayOwner) == 20

words = uninitialized StaticArray(Tuple(Int32), 2)
word_pointer = words.to_unsafe
word_pointer.value = {123}
Pointer(Tuple(Int32)).new(word_pointer.address &+ 4_u64).value = {456}
TupleArrayOwner.new(111_u8, words, 129_u8).check

shorts = uninitialized StaticArray(Tuple(UInt16), 2)
short_pointer = shorts.to_unsafe
short_pointer.value = {201_u16}
Pointer(Tuple(UInt16)).new(short_pointer.address &+ 2_u64).value = {409_u16}
ShortTupleArrayOwner.new(112_u8, shorts, 130_u8).check

# The exact outer StaticArray type may have only an HIR descriptor here.
# pointerof must address its inline element slots even without a method call
# that materializes the generic ClassInfo.
symbols = uninitialized StaticArray(Tuple(Symbol), 2)
symbol_pointer = pointerof(symbols).as(Pointer(Tuple(Symbol)))
symbol_pointer.value = {:north}
Pointer(Tuple(Symbol)).new(symbol_pointer.address &+ 4_u64).value = {:south}
SymbolTupleArrayOwner.new(113_u8, symbols, 131_u8).check

LibC.exit(0)
