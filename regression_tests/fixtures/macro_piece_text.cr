lib LibC
  fun exit(status : Int32) : NoReturn
end

def pick(value : Int32)
  {% if true %}
    {% for member in [0, 1] %}
      return {{member}} &+ 10 if {{member}} == value
    {% end %}
  {% end %}
  -1
end

LibC.exit(11) unless pick(1) == 11
LibC.exit(12) unless pick(0) == 10
LibC.exit(13) unless pick(2) == -1
LibC.exit(0)
