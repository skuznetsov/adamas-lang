lib LibC
  fun putchar(value : Int32) : Int32
end

# The empty prelude omits the one-String overload used by "#{value}".
class String
  def self.interpolation(value : String) : String
    value
  end
end

abstract class Entry
  abstract def label : String
end

class LeftEntry < Entry
  def label : String
    LibC.putchar(65)
    "left"
  end
end

class RightEntry < Entry
  def label : String
    LibC.putchar(66)
    "right"
  end
end

class ResultBox(T)
end

def collect_entry(value : Entry, & : Entry -> V) : ResultBox(V) forall V
  result = ResultBox(V).new
  yield value
  result
end

def forward_entry(value : Entry, & : Entry -> U) : ResultBox(U) forall U
  collect_entry(value) { |item| yield item }
end

def result_tag(result : ResultBox(String)) : Int32
  67
end

LibC.putchar(result_tag(forward_entry(LeftEntry.new.as(Entry)) { |value| "#{value.label}" }))
LibC.putchar(result_tag(forward_entry(RightEntry.new.as(Entry)) { |value| "#{value.label}" }))
LibC.putchar(10)
