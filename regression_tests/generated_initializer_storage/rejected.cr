macro install_constructor
  def initialize(@value : Int32)
  end
end

class Packet
  install_constructor
end

def invalid_value : UInt64
  0xFFFF_FFFF_FFFF_FFFF_u64
end

Packet.new(invalid_value)
