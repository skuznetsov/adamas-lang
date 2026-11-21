lib C
  fun exit(status : Int32) : NoReturn
end

lib PlatformCarrier
  alias Compact = UInt8
  alias Wide = UInt64
end

class PlatformOwner
  {% if flag?(:wide_enum_carrier) %}
    alias Carrier = PlatformCarrier::Wide
  {% else %}
    alias Carrier = PlatformCarrier::Compact
  {% end %}

  enum State : Carrier
    Mark = 153
  end
end

module Namespace
  module Inner
    class Owner
      {% if flag?(:wide_enum_carrier) %}
        alias Carrier = UInt16
      {% else %}
        alias Carrier = UInt8
      {% end %}

      enum State : Carrier
        Mark = 153
      end
    end
  end
end

class Template(T)
  {% if flag?(:wide_enum_carrier) %}
    alias Carrier = UInt64
  {% else %}
    alias Carrier = UInt8
  {% end %}

  enum State : Carrier
    Mark = 153
  end
end

def checked_state(value : PlatformOwner::State) : PlatformOwner::State
  value
end

{% if flag?(:invalid_enum_carrier_argument) %}
  checked_state(153_u8)
{% elsif flag?(:wide_enum_carrier) %}
  C.exit(11) unless sizeof(PlatformOwner::State) == 8
  C.exit(12) unless checked_state(PlatformOwner::State::Mark).value == 153_u64
  C.exit(13) unless sizeof(Namespace::Inner::Owner::State) == 2
  C.exit(14) unless Namespace::Inner::Owner::State::Mark.value == 153_u16
  C.exit(15) unless sizeof(Template::State) == 8
  C.exit(16) unless Template::State::Mark.value == 153_u64
{% else %}
  C.exit(21) unless sizeof(PlatformOwner::State) == 1
  C.exit(22) unless checked_state(PlatformOwner::State::Mark).value == 153_u8
  C.exit(23) unless sizeof(Namespace::Inner::Owner::State) == 1
  C.exit(24) unless Namespace::Inner::Owner::State::Mark.value == 153_u8
  C.exit(25) unless sizeof(Template::State) == 1
  C.exit(26) unless Template::State::Mark.value == 153_u8
{% end %}
C.exit(0)
