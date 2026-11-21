struct StaticArray(T, N)
end

lib LibC
  fun exit(status : Int32) : NoReturn
end

alias SignedWords = StaticArray(Tuple(Int128), 2)
alias UnsignedWords = StaticArray(Tuple(UInt128), 2)

class WideTupleOwner
  @before : UInt8
  @words : SignedWords
  @unsigned : UnsignedWords
  @after : UInt8

  def initialize(@before, @words, @unsigned, @after)
  end

  def check
    words = pointerof(@words)
    unsigned = pointerof(@unsigned)
    LibC.exit(21) unless @before == 111_u8 && @after == 129_u8
    LibC.exit(22) unless words.address &- pointerof(@before).address == 12
    LibC.exit(23) unless unsigned.address &- words.address == 32
    LibC.exit(24) unless pointerof(@after).address &- unsigned.address == 32

    # Read the transferred payload as UInt64 chunks so this checks byte fidelity
    # independently of the reference object's 16-byte base-alignment behavior.
    signed_words = words.as(Pointer(UInt64))
    LibC.exit(25) unless signed_words.value == 1_u64
    LibC.exit(26) unless Pointer(UInt64).new(signed_words.address &+ 8_u64).value == 1_u64
    LibC.exit(27) unless Pointer(UInt64).new(signed_words.address &+ 16_u64).value == 0xfffffffffffffffdu64
    LibC.exit(28) unless Pointer(UInt64).new(signed_words.address &+ 24_u64).value == 0xfffffffffffffffeu64

    unsigned_words = unsigned.as(Pointer(UInt64))
    LibC.exit(29) unless unsigned_words.value == 0xffffffffffffffffu64
    LibC.exit(30) unless Pointer(UInt64).new(unsigned_words.address &+ 8_u64).value == 0xffffffffffffffffu64
    LibC.exit(31) unless Pointer(UInt64).new(unsigned_words.address &+ 16_u64).value == 9_u64
    LibC.exit(32) unless Pointer(UInt64).new(unsigned_words.address &+ 24_u64).value == 1_u64
  end
end

LibC.exit(11) unless sizeof(SignedWords) == 32
LibC.exit(12) unless sizeof(UnsignedWords) == 32
LibC.exit(13) unless instance_sizeof(WideTupleOwner) == 96

words = uninitialized SignedWords
signed_words = pointerof(words).as(Pointer(UInt64))
signed_words.value = 1_u64
Pointer(UInt64).new(signed_words.address &+ 8_u64).value = 1_u64
Pointer(UInt64).new(signed_words.address &+ 16_u64).value = 0xfffffffffffffffdu64
Pointer(UInt64).new(signed_words.address &+ 24_u64).value = 0xfffffffffffffffeu64

unsigned = uninitialized UnsignedWords
unsigned_words = pointerof(unsigned).as(Pointer(UInt64))
unsigned_words.value = 0xffffffffffffffffu64
Pointer(UInt64).new(unsigned_words.address &+ 8_u64).value = 0xffffffffffffffffu64
Pointer(UInt64).new(unsigned_words.address &+ 16_u64).value = 9_u64
Pointer(UInt64).new(unsigned_words.address &+ 24_u64).value = 1_u64

WideTupleOwner.new(111_u8, words, unsigned, 129_u8).check
LibC.exit(0)
