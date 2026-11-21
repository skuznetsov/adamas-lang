require "./support"

module Route
  class Metadata
    @@calls : Int32 = 0
    class_getter empty : Metadata = make_empty

    def initialize(@value : Int32)
    end

    def value : Int32
      @value
    end

    def self.make_empty : Metadata
      @@calls += 1
      Metadata.new(4)
    end

    def self.calls : Int32
      @@calls
    end

    def self.build(empty : Bool) : self
      return @@empty if empty
      Metadata.new(123)
    end
  end
end

LibC.exit(1) unless Route::Metadata.build(true).value == 4
LibC.exit(2) unless Route::Metadata.build(false).value == 123
LibC.exit(3) unless Route::Metadata.empty.value == 4
LibC.exit(4) unless Route::Metadata.calls == 1
LibC.exit(0)
