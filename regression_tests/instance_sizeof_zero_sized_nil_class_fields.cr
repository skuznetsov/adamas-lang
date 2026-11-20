lib LibC
  fun exit(status : Int32) : NoReturn
end

struct Pointer(T)
  @[Primitive(:pointer_get)]
  def value : T
  end

  @[Primitive(:pointer_set)]
  def value=(value : T)
  end
end

class Empty
  @nothing : Nil

  def initialize(@nothing : Nil)
  end

  def value : Nil
    @nothing
  end

  def clear : Nil
    @nothing = nil
    pointerof(@nothing).value = nil
  end

  def pointer_value : Nil
    pointerof(@nothing).value
  end

  def field_offset : UInt64
    pointerof(@nothing).address &- self.as(Void*).address
  end
end

class Neighbors
  @nothing : Nil

  def initialize(@left : UInt8, @nothing : Nil, @right : UInt8)
  end

  def mutate : Nil
    @left = 23_u8
    @nothing = nil
    @right = 79_u8
    pointerof(@nothing).value = nil
  end

  def left : UInt8
    @left
  end

  def right : UInt8
    @right
  end

  def value : Nil
    @nothing
  end

  def pointer_value : Nil
    pointerof(@nothing).value
  end

  def neighbor_distance : UInt64
    pointerof(@right).address &- pointerof(@left).address
  end
end

LibC.exit(61) unless instance_sizeof(Empty) == 4
LibC.exit(62) unless instance_sizeof(Neighbors) == 8

empty = Empty.new(nil)
LibC.exit(63) unless empty.value.nil?
LibC.exit(64) unless empty.clear.nil? && empty.pointer_value.nil?

neighbors = Neighbors.new(17_u8, nil, 91_u8)
LibC.exit(65) unless neighbors.mutate.nil?
LibC.exit(66) unless neighbors.value.nil? && neighbors.pointer_value.nil?
LibC.exit(67) unless neighbors.left == 23_u8 && neighbors.right == 79_u8
LibC.exit(68) unless empty.field_offset == 4
LibC.exit(69) unless neighbors.neighbor_distance == 1
LibC.exit(0)
