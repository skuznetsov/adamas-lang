lib Native
  fun putchar(value : Int32) : Int32
end

class Table
  def value : Int32
    5
  end
end

class VisitChildren
  def each(value : Int32)
    if value > 0
      yield value &- 1
    end
    self
  end
end

struct ExitLimit
  @threshold : Int32

  def initialize(@threshold : Int32)
  end

  def threshold : Int32
    @threshold
  end
end

class Collector
  @table = Table.new
  @children = VisitChildren.new
  @visits = 0

  def visits : Int32
    @visits
  end

  def cli(value : Int32) : Int32
    run_check(value)
  end

  private def run_check(value : Int32) : Int32
    root(value)
    @table.value
  end

  private def root(value : Int32) : Bool
    visit(value)
    true
  end

  private def visit(value : Int32)
    @visits &+= 1
    return if below_limit?(value)
    if value > 2
      visit(value &- 1)
    elsif value == 2
      handle_class(value)
    else
      @table
    end
  end

  private def handle_class(value : Int32)
    collect_class_body(value)
    @table
  end

  private def collect_class_body(value : Int32)
    @children.each(value) do |child|
      expand_accessor(child)
    end
  end

  private def expand_accessor(value : Int32)
    @children.each(value) do |child|
      visit(child)
    end
  end

  private def below_limit?(value : Int32) : Bool
    value < ExitLimit.new(1).threshold
  end
end

collector = Collector.new
Native.putchar(48 &+ collector.cli(3))
Native.putchar(48 &+ collector.visits)
Native.putchar(10)
