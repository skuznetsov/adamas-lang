require "../spec_helper"
require "../../src/compiler/hir/ast_to_hir"
require "../../src/compiler/frontend/lexer"
require "../../src/compiler/frontend/parser"

class Adamas::HIR::AstToHir
  def spec_module_dispatch_result_depth_refusal?(target : String) : Bool
    call_types = [TypeRef::UINT32]
    name = mangle_function_name(target, call_types, false)
    remember_callsite_arg_types(name, call_types)
    prior_depth = @force_lower_return_type_depth
    refused_mark = @force_lower_depth_refused.size
    @force_lower_return_type_depth = 4
    begin
      force_lower_function_for_return_type(name)
      @force_lower_depth_refused[refused_mark..].includes?(name)
    ensure
      @force_lower_return_type_depth = prior_depth
    end
  end
end

describe "class-owned module dispatch results" do
  it "refuses a concrete result at the depth bound without queuing the module slot" do
    source = <<-CRYSTAL
      module DispatchResult
        def ready?(value : UInt32) : Bool
          @ready
        end
      end

      class ConcreteDispatchResult
        include DispatchResult

        def initialize(@ready : Bool)
        end
      end
      CRYSTAL
    parser = Adamas::Compiler::Frontend::Parser.new(Adamas::Compiler::Frontend::Lexer.new(source))
    program = parser.parse_program
    parser.diagnostics.should be_empty
    arena = program.arena
    converter = Adamas::HIR::AstToHir.new(arena, sources_by_arena: {arena.object_id.to_u64 => source})
    converter.no_prelude = true
    program.roots.each do |root|
      case node = arena[root]
      when Adamas::Compiler::Frontend::ModuleNode
        converter.register_module(node)
      when Adamas::Compiler::Frontend::ClassNode
        converter.register_class(node)
      end
    end

    converter.spec_module_dispatch_result_depth_refusal?("DispatchResult#ready?").should be_false
    converter.spec_module_dispatch_result_depth_refusal?("ConcreteDispatchResult#ready?").should be_true
  end
end
