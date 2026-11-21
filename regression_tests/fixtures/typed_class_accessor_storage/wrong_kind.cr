require "./support"

class Entry
end

class State
  class_getter entry : Entry = Entry

  def self.direct : Entry
    @@entry
  end
end

State.direct
LibC.exit(0)
