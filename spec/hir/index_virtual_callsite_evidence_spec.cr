require "../spec_helper"
require "../../src/compiler/hir/ast_to_hir"
require "../../src/compiler/frontend/parser"

class Adamas::HIR::AstToHir
  def __test_index_virtual_callsite_evidence(owner : String) : Nil
    type = type_ref_for_name("IndexReplayKey")
    signature = call_signature_for_call("#{owner}#[]", 1, false).not_nil!
    queued = @recorded_arg_types_by_signature[signature]
    queued.size.should eq(1)
    callsite = queued.first
    callsite.types.should eq([type])
    callsite.literals.should eq([false])
    callsite.source_argument_facts.should eq([SourceCallArgument.new(type, false)])

    same_abi_type_object = CallsiteArgs.new([type], [true], nil,
      source_argument_facts: [SourceCallArgument.new(type, true)] of SourceCallArgument?)
    reconciled_force_lower_callsite(callsite, same_abi_type_object).should be_nil
  end
end

describe "virtual indexed source callsites" do
  it "queues the original instance argument for every receiver implementation" do
    source = <<-CRYSTAL
      struct IndexReplayKey
      end

      class IndexReplayLeft
        def [](key : IndexReplayKey) : Int32
          17
        end
      end

      class IndexReplayRight
        def [](key : IndexReplayKey) : Int32
          23
        end
      end

      def pick_index_receiver(flag : Bool) : IndexReplayLeft | IndexReplayRight
        if flag
          IndexReplayLeft.new
        else
          IndexReplayRight.new
        end
      end

      pick_index_receiver(true)[IndexReplayKey.new]
      CRYSTAL
    parser = Adamas::Compiler::Frontend::Parser.new(Adamas::Compiler::Frontend::Lexer.new(source))
    program = parser.parse_program
    parser.diagnostics.should be_empty
    arena = program.arena
    converter = Adamas::HIR::AstToHir.new(arena, sources_by_arena: {arena.object_id.to_u64 => source})
    converter.no_prelude = true
    main = [] of UInt64
    program.roots.each do |id|
      case node = arena[id]
      when Adamas::Compiler::Frontend::ClassNode
        converter.register_class(node)
      when Adamas::Compiler::Frontend::DefNode
        converter.register_function(node)
      else
        main << id.index.to_u64
      end
    end
    converter.lower_main(main)
    converter.__test_index_virtual_callsite_evidence("IndexReplayLeft")
    converter.__test_index_virtual_callsite_evidence("IndexReplayRight")
  end
end
