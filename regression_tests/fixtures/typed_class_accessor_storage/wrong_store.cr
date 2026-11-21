require "./support"

class State
  class_getter retries : Int32 = 0

  def self.overwrite
    @@retries = true
  end
end

State.overwrite
LibC.exit(State.retries)
