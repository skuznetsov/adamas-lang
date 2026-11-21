module ModuleOverloadReplay
  module System
    def self.fixed(value : Char, flag : Bool) : Int32
      101
    end

    def self.fixed(value : Int32 | Nil, flag : Bool) : Int32
      202
    end

    def self.packed(*values : Char) : Int32
      301
    end

    def self.packed(*values : Int32 | Nil) : Int32
      302
    end

    def self.standard_fixed : Int32
      ModuleOverloadReplay::System.fixed(1, true)
    end

    def self.standard_packed : Int32
      ModuleOverloadReplay::System.packed(1, 2)
    end
  end
end
