@[Link("c")]
lib TestProcess
  fun exit(status : Int32) : NoReturn
end

module DispatchGate
  def self.passes?(code : UInt32) : Bool
    false
  end

  def passes?(code : UInt32) : Bool
    @ready
  end
end

class ReadyGate
  include DispatchGate

  def initialize(@ready : Bool)
  end
end

class SlowGate
  include DispatchGate

  def passes?(code : UInt32) : Bool
    {% if flag?(:invalid_module_body) %}
      7
    {% else %}
      false
    {% end %}
  end
end

def dispatch_gate(use_ready : Bool) : DispatchGate
  use_ready ? ReadyGate.new(true) : SlowGate.new
end

def around_gate(&)
  yield
end

def route_ready?(ready : Bool) : Bool
  gate = dispatch_gate(ready)
  around_gate { gate.passes?(1_u32) }
end

{% if flag?(:invalid_module_argument) %}
  dispatch_gate(true).passes?(false)
{% else %}
  TestProcess.exit(1) unless route_ready?(true)
  TestProcess.exit(2) if route_ready?(false)
  TestProcess.exit(3) unless ReadyGate.new(true).passes?(1_u32)
  TestProcess.exit(4) if DispatchGate.passes?(1_u32)
  TestProcess.exit(0)
{% end %}
