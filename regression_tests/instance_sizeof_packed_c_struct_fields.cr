lib LibC
  fun exit(status : Int32) : NoReturn
  fun memcpy(dest : UInt8*, src : UInt8*, count : UInt64) : UInt8*
end

lib PackedLayout
  struct Inner
    lead : UInt8
    wide : UInt32
  end

  # Crystal currently ignores Packed annotation arguments. Keep this nested
  # aggregate as a differential check for that existing behavior.
  @[Packed(1)]
  struct Outer
    tag : UInt8
    inner : Inner
    tail : UInt8
  end

  struct NaturalControl
    lead : UInt8
    wide : UInt32
    tail : UInt8
  end
end

alias BuiltinPacking = ::Packed

module AnnotationScope
  lib Earlier
    @[Packed]
    struct Shape
      lead : UInt8
      wide : UInt32
    end
  end

  annotation Packed
  end

  lib Later
    @[Packed]
    struct Unpacked
      lead : UInt8
      wide : UInt32
    end

    @[::Packed]
    struct Absolute
      lead : UInt8
      wide : UInt32
    end

    @[AnnotationScope::Packed]
    struct QualifiedCustom
      lead : UInt8
      wide : UInt32
    end

    @[BuiltinPacking]
    struct Aliased
      lead : UInt8
      wide : UInt32
    end
  end
end

module IncludedAnnotation
  annotation Packed
  end
end

class ParentAnnotation
  annotation Packed
  end
end

class InheritedAnnotation < ParentAnnotation
  lib Shape
    @[Packed]
    struct Inherited
      lead : UInt8
      wide : UInt32
    end
  end
end

class GenericInheritedAnnotation(T) < ParentAnnotation
  lib Shape
    @[Packed]
    struct Inherited
      lead : UInt8
      wide : UInt32
    end
  end
end

class GenericAnnotationParent(T)
  annotation Packed
  end
end

alias GenericParentInt = GenericAnnotationParent(Int32)

class AliasedGenericParentChild < GenericParentInt
  lib Shape
    @[Packed]
    struct Inherited
      lead : UInt8
      wide : UInt32
    end
  end
end

lib QualifiedAnnotations
  @[InheritedAnnotation::Packed]
  struct Relative
    lead : UInt8
    wide : UInt32
  end

  @[::InheritedAnnotation::Packed]
  struct Absolute
    lead : UInt8
    wide : UInt32
  end
end

class AnnotationIncluder
  include IncludedAnnotation

  lib Shape
    @[Packed]
    struct Included
      lead : UInt8
      wide : UInt32
    end
  end
end

module PrivateShadowAnnotationScope
  private class Packed
  end

  class Parent
    annotation Packed
    end
  end

  class Child < Parent
    lib Shape
      @[Packed]
      struct Inherited
        lead : UInt8
        wide : UInt32
      end
    end
  end
end

class PackedOwner
  def initialize(@before : UInt8, @value : PackedLayout::Outer, @after : UInt8)
  end

  def set_wide(value : UInt32)
    @value.inner.wide = value
  end

  def get_wide : UInt32
    @value.inner.wide
  end

  def get_rebound_wide : UInt32
    rebound = @value.inner
    rebound.wide
  end

  def get_argument_wide : UInt32
    read_packed_inner_wide(@value.inner)
  end

  def check
    LibC.exit(41) unless pointerof(@value).address &- pointerof(@before).address == 1
    LibC.exit(42) unless pointerof(@after).address &- pointerof(@value).address == 10
    # Crystal does not permit pointerof on a C struct field expression. Inspect
    # the packed bytes from the addressable outer value instead.
    packed_bytes = pointerof(@value).as(UInt8*)
    LibC.exit(43) unless (packed_bytes + 1).value == 0x62_u8
    copied_wide = 0_u32
    LibC.memcpy(pointerof(copied_wide).as(UInt8*), packed_bytes + 5, 4_u64)
    LibC.exit(44) unless copied_wide == 0x12345678_u32
    LibC.exit(45) unless (packed_bytes + 9).value == 0x6a_u8
    LibC.exit(46) unless @before == 0x51_u8 && @value.tag == 0x61_u8 &&
                         @value.inner.lead == 0x62_u8 &&
                         @value.inner.wide == 0x12345678_u32 &&
                         @value.tail == 0x6a_u8 && @after == 0x71_u8
    LibC.exit(47) unless get_wide == 0x12345678_u32
    LibC.exit(48) unless get_rebound_wide == 0x12345678_u32
    LibC.exit(49) unless get_argument_wide == 0x12345678_u32
  end
end

def read_packed_inner_wide(value : PackedLayout::Inner) : UInt32
  value.wide
end

LibC.exit(31) unless sizeof(PackedLayout::Inner) == 8
LibC.exit(33) unless sizeof(PackedLayout::Outer) == 10
LibC.exit(35) unless sizeof(PackedLayout::NaturalControl) == 12
LibC.exit(37) unless instance_sizeof(PackedOwner) == 16
LibC.exit(51) unless sizeof(AnnotationScope::Earlier::Shape) == 5
LibC.exit(52) unless sizeof(AnnotationScope::Later::Unpacked) == 8
LibC.exit(53) unless sizeof(AnnotationScope::Later::Absolute) == 5
LibC.exit(54) unless sizeof(AnnotationScope::Later::QualifiedCustom) == 8
LibC.exit(55) unless sizeof(AnnotationScope::Later::Aliased) == 5
LibC.exit(56) unless sizeof(InheritedAnnotation::Shape::Inherited) == 8
LibC.exit(57) unless sizeof(AnnotationIncluder::Shape::Included) == 8
LibC.exit(58) unless sizeof(GenericInheritedAnnotation::Shape::Inherited) == 8
LibC.exit(59) unless sizeof(QualifiedAnnotations::Relative) == 8
LibC.exit(60) unless sizeof(QualifiedAnnotations::Absolute) == 8
LibC.exit(61) unless sizeof(PrivateShadowAnnotationScope::Child::Shape::Inherited) == 8
LibC.exit(62) unless sizeof(AliasedGenericParentChild::Shape::Inherited) == 8

inner = PackedLayout::Inner.new
inner.lead = 0x62_u8
inner.wide = 0x01020304_u32
outer = PackedLayout::Outer.new
outer.tag = 0x61_u8
outer.inner = inner
outer.tail = 0x6a_u8
owner = PackedOwner.new(0x51_u8, outer, 0x71_u8)
owner.set_wide(0x12345678_u32)
owner.check

LibC.exit(0)
