lib LibC
  fun exit(status : Int32) : NoReturn
end

lib WireLayout
  struct Pair
    first : UInt8
    second : UInt8
  end

  struct Packet
    header : UInt8
    payload : Pair
    checksum : UInt16
  end

  struct WidePair
    first : UInt32
    second : UInt32
  end
end

alias Pair = WireLayout::Pair

class Holder
  def initialize(@before : UInt8, @value : Pair, @after : UInt8)
  end

  def check
    LibC.exit(44) unless pointerof(@value).address &- pointerof(@before).address == 1
    LibC.exit(45) unless pointerof(@after).address &- pointerof(@value).address == 2
    LibC.exit(46) unless @before == 7_u8 && @value.first == 11_u8 &&
                         @value.second == 13_u8 && @after == 17_u8
  end
end

class WideHolder
  def initialize(@before : UInt8, @value : WireLayout::WidePair, @after : UInt8)
  end

  def check
    LibC.exit(47) unless pointerof(@value).address &- pointerof(@before).address == 4
    LibC.exit(48) unless pointerof(@after).address &- pointerof(@value).address == 8
    LibC.exit(49) unless @before == 3_u8 && @value.first == 0x01020304_u32 &&
                         @value.second == 0x12345678_u32 && @after == 23_u8
  end
end

class PacketHolder
  def initialize(@before : UInt8, @value : WireLayout::Packet, @after : UInt8)
  end
end

LibC.exit(37) unless sizeof(WireLayout::Packet) == 6
LibC.exit(38) unless instance_sizeof(Holder) == 8
LibC.exit(39) unless instance_sizeof(WideHolder) == 20
LibC.exit(40) unless instance_sizeof(PacketHolder) == 16
pair = Pair.new
pair.first = 11_u8
pair.second = 13_u8
Holder.new(7_u8, pair, 17_u8).check
wide = WireLayout::WidePair.new
wide.first = 0x01020304_u32
wide.second = 0x12345678_u32
WideHolder.new(3_u8, wide, 23_u8).check
LibC.exit(0)
