lib LibC
  fun exit(status : Int32) : NoReturn
end

struct TripleWord
  @a : Int32
  @b : Int32
  @c : Int32

  def initialize(@a, @b, @c)
  end

  def a
    @a
  end

  def b
    @b
  end

  def c
    @c
  end

  def increase
    @b = @b &+ 100
  end
end

class WordRecord
  @triple : TripleWord
  @tail : UInt8

  def initialize(@triple, @tail)
  end

  def check
    LibC.exit(43) unless pointerof(@tail).address &- pointerof(@triple).address == 12
    LibC.exit(44) unless @triple.a == 17 && @triple.c == 101 && @tail == 211_u8
    @triple.increase
    LibC.exit(45) unless @triple.b == 131 && @tail == 211_u8
  end
end

struct TwelveBytes
  @words : StaticArray(UInt8, 12)

  def initialize(@words)
  end
end

class BytesRecord
  @lead : UInt8
  @bytes : TwelveBytes
  @tail : UInt8

  def initialize(@lead, @bytes, @tail)
  end

  def check
    LibC.exit(46) unless pointerof(@bytes).address &- pointerof(@lead).address == 1
    LibC.exit(47) unless pointerof(@tail).address &- pointerof(@bytes).address == 12
    LibC.exit(48) unless @lead == 41_u8 && @tail == 51_u8
  end
end

LibC.exit(41) unless sizeof(TripleWord) == 12 && instance_sizeof(WordRecord) == 20
WordRecord.new(TripleWord.new(17, 31, 101), 211_u8).check
LibC.exit(42) unless sizeof(TwelveBytes) == 12 && instance_sizeof(BytesRecord) == 20
words = uninitialized StaticArray(UInt8, 12)
BytesRecord.new(41_u8, TwelveBytes.new(words), 51_u8).check
LibC.exit(0)
