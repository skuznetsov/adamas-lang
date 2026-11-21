lib Native
  fun exit(status : Int32) : NoReturn
  fun putchar(value : Int32) : Int32
end

struct Pointer(T)
  @[Primitive(:pointer_add)]
  def +(offset : Int64) : self
  end
end

struct OnlyNil
  @value : Nil

  def initialize
    @value = nil
  end

  def value : Nil
    @value
  end
end

struct MixedNil
  @before : UInt8
  @none : Nil
  @after : UInt16

  def initialize
    @before = 3_u8
    @none = nil
    @after = 233_u16
  end

  def check
    @none = nil
    Native.exit(11) unless pointerof(@none).address &- pointerof(@before).address == 1_u64
    Native.exit(12) unless pointerof(@after).address &- pointerof(@before).address == 2_u64
    Native.exit(13) unless @before == 3_u8 && @after == 233_u16
  end
end

struct GenericNil(T)
  @value : T

  def initialize(@value : T)
  end
end

class Holder(T)
  def initialize(@before : UInt8, @value : T, @after : UInt8)
  end

  def check
    Native.exit(14) unless pointerof(@value).address == pointerof(@after).address
    Native.exit(15) unless pointerof(@after).address &- pointerof(@before).address == 1_u64
    Native.exit(16) unless @before == 3_u8 && @after == 11_u8
  end
end

Native.exit(1) unless sizeof(OnlyNil) == 0
Native.exit(2) unless sizeof(MixedNil) == 4
Native.exit(3) unless sizeof(GenericNil(Nil)) == 0
Native.exit(4) unless instance_sizeof(Holder(OnlyNil)) == 8
Native.exit(5) unless instance_sizeof(Holder(GenericNil(Nil))) == 8
item = OnlyNil.new
Native.exit(6) unless item.value.nil?
Native.exit(7) unless (pointerof(item) + 3_i64).address == pointerof(item).address
MixedNil.new.check
Holder.new(3_u8, item, 11_u8).check
Holder.new(3_u8, GenericNil(Nil).new(nil), 11_u8).check
Native.putchar(78)
Native.putchar(10)
Native.exit(0)
