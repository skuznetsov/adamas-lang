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
LibC.exit(0)
