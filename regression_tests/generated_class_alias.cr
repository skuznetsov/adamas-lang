lib LibC
  fun exit(status : Int32) : NoReturn
end

macro install(payload)
  alias FieldType = {{payload}}

  def initialize(value : FieldType)
    @marker = 17
  end

  def marker : Int32
    @marker
  end
end

module Left
  alias Wire = Int32 | Bool

  class Box
    install Wire

    def initialize(value : UInt64)
      @marker = 29
    end
  end
end

module Right
  alias Wire = Char | Bool

  class Box
    install Wire

    def initialize(value : UInt64)
      @marker = 31
    end
  end
end

LibC.exit(1) unless Left::Box.new(7).marker == 17
LibC.exit(2) unless Left::Box.new(true).marker == 17
LibC.exit(3) unless Right::Box.new('x').marker == 17
LibC.exit(4) unless Right::Box.new(true).marker == 17
LibC.exit(5) unless Left::Box.new(0xFFFF_FFFF_FFFF_FFFF_u64).marker == 29
LibC.exit(6) unless Right::Box.new(0xFFFF_FFFF_FFFF_FFFF_u64).marker == 31
LibC.exit(0)
