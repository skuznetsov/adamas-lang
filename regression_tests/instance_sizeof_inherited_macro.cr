lib Native
  fun putchar(character : Int32) : Int32
end

macro layout_bytes
  instance_sizeof(typeof(self))
end

macro size_plus(*, delta)
  instance_sizeof(typeof(self)) &+ {{delta}}
end

abstract class MacroLayoutRoot
  @base : Int64 = 0_i64

  def helper_bytes : Int32
    indirect_layout
  end

  private def indirect_layout : Int32
    layout_bytes
  end

  def named_bytes : Int32
    size_plus(delta: 2)
  end

  def plain : Int32
    layout_bytes = 7
    layout_bytes
  end
end

class MacroLayoutSmall < MacroLayoutRoot
end

class MacroLayoutBig < MacroLayoutRoot
  @tail : Int64 = 1_i64
end

class MacroLayoutOverride < MacroLayoutBig
  macro layout_bytes
    3
  end
end

small = MacroLayoutSmall.new
big = MacroLayoutBig.new
overridden = MacroLayoutOverride.new
Native.putchar(65 &+ small.helper_bytes)
Native.putchar(65 &+ big.helper_bytes)
Native.putchar(65 &+ big.helper_bytes)
Native.putchar(65 &+ overridden.helper_bytes)
Native.putchar(65 &+ small.named_bytes)
Native.putchar(65 &+ big.named_bytes)
Native.putchar(65 &+ big.plain)
Native.putchar(10)
