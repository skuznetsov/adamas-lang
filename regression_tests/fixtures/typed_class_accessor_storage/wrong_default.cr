require "./support"

class State
  class_getter retries : Int32 = true
end

LibC.exit(State.retries)
