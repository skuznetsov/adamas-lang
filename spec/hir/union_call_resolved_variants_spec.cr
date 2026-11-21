require "../spec_helper"
require "../../src/compiler/hir/ast_to_hir"
require "../../src/compiler/frontend/parser"
require "../../src/compiler/frontend/lexer"

class Adamas::HIR::AstToHir
  def __test_resolved_call_union(context : String?, bindings : Hash(String, String)) : {Bool, Bool}
    root_arm = type_ref_for_name("::CallArm")
    shadowed_arm = type_ref_for_name("::CallScope::CallArm")
    raise "test registration lost the nominal identity" if root_arm == shadowed_arm
    restriction = complete_union_type(["Bool", "CallArm", "String"], [TypeRef::BOOL, root_arm, TypeRef::STRING])
    root_union = complete_union_type(["CallArm", "String"], [root_arm, TypeRef::STRING])
    shadowed_union = complete_union_type(["CallScope::CallArm", "String"], [shadowed_arm, TypeRef::STRING])
    @current_class = context
    with_type_param_map(bindings) do
      {exact_union_call_type_subset?(root_union, restriction),
       exact_union_call_type_subset?(shadowed_union, restriction)}
    end
  ensure
    @current_class = nil
  end
end

private def resolved_call_union_converter : Adamas::HIR::AstToHir
  source = <<-CRYSTAL
    class CallArm
    end
    module CallScope
      class CallArm
      end
      class Caller
      end
    end
    CRYSTAL
  parser = Adamas::Compiler::Frontend::Parser.new(Adamas::Compiler::Frontend::Lexer.new(source))
  program = parser.parse_program
  converter = Adamas::HIR::AstToHir.new(program.arena)
  program.roots.each do |id|
    case node = program.arena[id]
    when Adamas::Compiler::Frontend::ClassNode
      converter.register_class(node)
    when Adamas::Compiler::Frontend::ModuleNode
      converter.register_module(node)
    end
  end
  converter
end

describe "exact union call subset" do
  it "keeps source arm identity in a caller with a same-named class" do
    resolved_call_union_converter.__test_resolved_call_union("CallScope::Caller", {} of String => String).should eq({true, false})
  end

  it "keeps source arm identity when the caller has an unrelated generic binding" do
    resolved_call_union_converter.__test_resolved_call_union(nil, {"CallArm" => "Int32"}).should eq({true, false})
  end
end
