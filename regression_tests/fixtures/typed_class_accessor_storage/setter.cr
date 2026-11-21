require "./support"

class Counter
  @@inits : Int32 = 0
  class_property count : Int32 = init_count
  class_property direct : Int32 = init_count

  def self.init_count : Int32
    @@inits += 1
    5
  end

  def self.overwrite_direct : Int32
    @@direct = 12
  end

  def self.direct_read : Int32
    @@count + @@direct
  end

  def self.inits : Int32
    @@inits
  end
end

Counter.count = 8
LibC.exit(1) unless Counter.overwrite_direct == 12
LibC.exit(2) unless Counter.direct_read == 20
LibC.exit(3) unless Counter.count == 8
LibC.exit(4) unless Counter.direct == 12
LibC.exit(5) unless Counter.inits == 2
LibC.exit(0)
