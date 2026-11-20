lib C
  fun putchar(value : Int32) : Int32
end

class Object
  def code
    code(65_u64)
  end
end

struct Value
end

struct Number
  def code(value)
    value
  end
end

struct Int
end

struct Int32
end

struct Codes(K)
  def key_code(key : K)
    key.code
  end

  def forward(key : K)
    key_code(key)
  end
end

def report(code : UInt64)
  C.putchar(code == 65_u64 ? 65 : 67)
end

def report(code : Int32)
  C.putchar(66)
end

def run
  yield
end

run do
  report(Codes(Int32).new.forward(23))
end
C.putchar(10)
