lib LibC
  fun exit(status : Int32) : NoReturn
end

abstract class FlowRoot
  def initialize(@head : Int64)
  end
end

class FlowLeft < FlowRoot
  def initialize(head : Int64, @left : Int64)
    super(head)
  end
end

class FlowRight < FlowRoot
  def initialize(head : Int64, @right : Int64, @tail : Int64)
    super(head)
  end
end

alias FlowConstraint = FlowRoot

def bytes(value : FlowRoot) : Int32
  instance_sizeof(typeof(value))
end

def type_id(type : FlowLeft.class) : Int32
  11
end

def type_id(type : FlowRight.class) : Int32
  12
end

def type_id(type : FlowRoot.class) : Int32
  13
end

def local_type_id(value : FlowRoot) : Int32
  type_id(typeof(value))
end

def annotated_left : FlowConstraint
  FlowLeft.new(1_i64, 2_i64)
end

def annotated_right(head : Int64) : FlowRoot
  LibC.exit(49) if head == 0_i64
  FlowRight.new(head, 4_i64, 5_i64)
end

def annotated_upcast : FlowRoot
  FlowLeft.new(1_i64, 2_i64).as(FlowRoot)
end

class FlowBuilder
  def self.left : FlowRoot
    FlowLeft.new(1_i64, 2_i64)
  end

  def right : FlowRoot
    FlowRight.new(3_i64, 4_i64, 5_i64)
  end
end

original_left = FlowLeft.new(1_i64, 2_i64)
left : FlowConstraint = original_left
right : FlowRoot = FlowRight.new(3_i64, 4_i64, 5_i64)

LibC.exit(40) unless bytes(FlowLeft.new(1_i64, 2_i64)) == 24
LibC.exit(41) unless instance_sizeof(typeof(left)) == 24
LibC.exit(42) unless bytes(left) == 24
LibC.exit(43) unless bytes(right) == 32
LibC.exit(44) unless local_type_id(left) == 11
LibC.exit(45) unless local_type_id(right) == 12
LibC.exit(46) unless type_id(typeof(left)) == 11
LibC.exit(47) unless bytes(original_left) == 24
LibC.exit(48) unless bytes(left.as(FlowRoot)) == 16

from_bare : FlowRoot = annotated_left
from_call : FlowRoot = annotated_left()
LibC.exit(50) unless instance_sizeof(typeof(from_bare)) == 24
LibC.exit(51) unless instance_sizeof(typeof(from_call)) == 24
LibC.exit(52) unless instance_sizeof(typeof(annotated_right(0_i64))) == 32
LibC.exit(53) unless instance_sizeof(typeof(annotated_upcast())) == 16
LibC.exit(54) unless instance_sizeof(typeof(FlowBuilder.left)) == 24
LibC.exit(55) unless instance_sizeof(typeof(FlowBuilder.left())) == 24
builder = FlowBuilder.new
LibC.exit(56) unless instance_sizeof(typeof(builder.right)) == 32
LibC.exit(0)
