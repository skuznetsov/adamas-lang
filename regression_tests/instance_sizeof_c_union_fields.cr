lib LibC
  fun exit(status : Int32) : NoReturn
end

lib ForeignLayout
  union Choice
    word : UInt32
    small : UInt16
  end

  union PaddedChoice
    bytes : UInt8[9]
    word : UInt32
  end

  struct Envelope
    tag : UInt8
    choice : PaddedChoice
    tail : UInt8
  end
end

class UnionRecord
  @left : UInt8 = 13_u8
  @choice : ForeignLayout::Choice
  @right : UInt8 = 21_u8

  def initialize(@choice)
  end

  def check
    LibC.exit(43) unless pointerof(@choice).address &- pointerof(@left).address == 4
    LibC.exit(44) unless pointerof(@right).address &- pointerof(@choice).address == 4
    LibC.exit(45) unless @choice.small == 0x1234_u16
    @choice.small = 0xabcd_u16
    word = @choice.word
    LibC.exit(46) unless word == 0x1234abcd_u32 || word == 0xabcd1234_u32
    LibC.exit(47) unless @left == 13_u8 && @right == 21_u8
  end
end

class EnvelopeRecord
  @left : UInt8 = 28_u8
  @envelope : ForeignLayout::Envelope
  @right : UInt8 = 31_u8

  def initialize(@envelope)
  end

  def check
    LibC.exit(52) unless pointerof(@envelope).address &- pointerof(@left).address == 4
    LibC.exit(53) unless pointerof(@right).address &- pointerof(@envelope).address == 20
    LibC.exit(54) unless @envelope.choice.word == 0x12345678_u32
    @envelope.choice.word = 0x9abcdef0_u32
    LibC.exit(55) unless @envelope.choice.word == 0x9abcdef0_u32
    LibC.exit(56) unless @envelope.tag == 14_u8 && @envelope.tail == 18_u8
    LibC.exit(57) unless @left == 28_u8 && @right == 31_u8
  end
end

LibC.exit(41) unless sizeof(ForeignLayout::Choice) == 4
LibC.exit(42) unless instance_sizeof(UnionRecord) == 16
choice = ForeignLayout::Choice.new
choice.word = 0x12341234_u32
UnionRecord.new(choice).check
LibC.exit(59) unless choice.word == 0x12341234_u32

# The largest member and the most-aligned member are different fields.
LibC.exit(48) unless sizeof(ForeignLayout::PaddedChoice) == 12
LibC.exit(49) unless sizeof(ForeignLayout::Envelope) == 20
LibC.exit(50) unless instance_sizeof(EnvelopeRecord) == 32
padded = ForeignLayout::PaddedChoice.new
padded.word = 0x12345678_u32
envelope = ForeignLayout::Envelope.new
envelope.tag = 14_u8
envelope.choice = padded
envelope.tail = 18_u8
LibC.exit(51) unless envelope.choice.word == 0x12345678_u32
EnvelopeRecord.new(envelope).check
LibC.exit(58) unless envelope.choice.word == 0x12345678_u32
LibC.exit(0)
