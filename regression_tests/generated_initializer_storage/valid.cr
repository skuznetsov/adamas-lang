lib LibC
  fun exit(status : Int32) : NoReturn
end

macro install_factory
  def self.initialize(value : Bool)
    value
  end
end

macro install_constructor
  def initialize(@value : UInt64)
  end

  def value : UInt64
    @value
  end
end

macro install_nested
  install_constructor()
end

class StaticOnly
  install_factory
end

class Shorthand
  install_constructor
end

class Mixed
  install_factory
  install_nested
end

LibC.exit(1) unless StaticOnly.initialize(true)
StaticOnly.new
LibC.exit(2) unless Shorthand.new(37_u64).value == 37_u64
LibC.exit(3) unless Mixed.initialize(true)
LibC.exit(4) unless Mixed.new(41_u64).value == 41_u64
LibC.exit(0)
