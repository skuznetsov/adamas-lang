lib Native
  fun exit(status : Int32) : NoReturn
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

  def store_and_return(value : T) : T
    self.value = value
  end

  def []=(offset : Int64, value : T) : T
    (self + offset).value = value
  end
end

def assign(pointer : Pointer(Int32), value : Int32) : Int32
  pointer.value = value
end

def assign_nullable(pointer : Pointer(Int32?), value : Int32) : Int32
  pointer.value = value
end

def assign_byte(pointer : Pointer(UInt8)) : UInt8
  pointer.value = 13
end

def call_byte_setter(pointer : Pointer(UInt8)) : UInt8
  pointer.value=(17_u8)
end

def assign_byte_index(pointer : Pointer(UInt8)) : UInt8
  pointer[0_i64] = 19
end

def assign_wide_index(pointer : Pointer(UInt32), value : UInt16) : UInt32
  pointer[0_i64] = value
end

def assign_wide_float(pointer : Pointer(Float64), value : Float32) : Float64
  pointer.value = value
end

slot = 7_i32
pointer = pointerof(slot)
Native.exit(1) unless assign(pointer, 13) == 13
Native.exit(2) unless slot == 13
Native.exit(3) unless pointer.store_and_return(31) == 31
Native.exit(4) unless slot == 31
Native.exit(5) unless (pointer.value=(37)) == 37
Native.exit(6) unless slot == 37
Native.exit(7) unless (pointer[0_i64] = 41) == 41
Native.exit(8) unless slot == 41

maybe = nil.as(Int32?)
nullable = pointerof(maybe)
Native.exit(9) unless assign_nullable(nullable, 53) == 53
if stored = nullable.value
  Native.exit(10) unless stored == 53
else
  Native.exit(11)
end

byte = 0_u8
byte_pointer = pointerof(byte)
Native.exit(12) unless assign_byte(byte_pointer) == 13_u8 && byte == 13_u8
Native.exit(13) unless call_byte_setter(byte_pointer) == 17_u8 && byte == 17_u8
Native.exit(14) unless assign_byte_index(byte_pointer) == 19_u8 && byte == 19_u8
wide = 0_u32
Native.exit(15) unless assign_wide_index(pointerof(wide), 31_u16) == 31_u32 && wide == 31_u32
wide_float = 0_f64
Native.exit(16) unless assign_wide_float(pointerof(wide_float), 1.5_f32) == 1.5_f64 && wide_float == 1.5_f64
Native.exit(0)
