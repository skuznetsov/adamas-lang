macro class_getter(*names)
  {% for name in names %}
    @@{{name}}
    def self.{{name.var.id}} : {{name.type}}
      @@{{name.var.id}}
    end
  {% end %}
end

lib LibC
  fun exit(status : Int32) : NoReturn
end

fun __crystal_raise_overflow : NoReturn
  LibC.exit(99)
end

macro class_property(*names)
  {% for name in names %}
    @@{{name}}
    def self.{{name.var.id}} : {{name.type}}
      @@{{name.var.id}}
    end

    def self.{{name.var.id}}=(@@{{name.var.id}} : {{name.type}})
    end
  {% end %}
end
