require "../spec_helper"
require "../../src/compiler/hir/ast_to_hir"
require "../../src/compiler/frontend/parser"
require "../../src/compiler/frontend/lexer"

class Adamas::HIR::AstToHir
  def spec_first_module_overload_line(base_name : String) : Int32
    first = function_def_overloads(base_name).first? || return 0
    @function_defs[first]?.try(&.span.start_line) || 0
  end

  def spec_cold_module_source_matches?(base_name : String, arg_types : Array(TypeRef), expected_line : Int32) : Bool
    target = nil.as(String?)
    target = mangle_function_name(base_name, arg_types)
    @pending_arg_types[target] = CallsiteArgs.new(arg_types, nil, nil, selected_target: target)
    capture = ForceLowerReplayCapture.new(target, nil)
    lower_function_if_needed_impl(target, __LINE__, capture)

    replay = capture.binding || return false
    source_name = replay.source_registry_name || return false
    source_def = @function_defs[source_name]?
    source_arena = @function_def_arenas[source_name]?
    exact = replay.exact_source_binding || return false
    return false unless source_def && source_arena

    replay.source_def.span.start_line == expected_line &&
      source_def.same?(replay.source_def) &&
      source_arena.same?(replay.source_arena) &&
      exact.source_registry_name == source_name &&
      exact.source_def.same?(replay.source_def) &&
      exact.source_arena.same?(replay.source_arena)
  ensure
    @pending_arg_types.delete(target.not_nil!) if target
  end

  def spec_cold_module_source_rejects?(base_name : String, arg_types : Array(TypeRef)) : Bool
    target = nil.as(String?)
    target = mangle_function_name(base_name, arg_types)
    @pending_arg_types[target] = CallsiteArgs.new(arg_types, nil, nil, selected_target: target)
    capture = ForceLowerReplayCapture.new(target, nil)
    lower_function_if_needed_impl(target, __LINE__, capture)

    capture.binding.nil? && !@module.has_function_with_body?(target)
  ensure
    @pending_arg_types.delete(target.not_nil!) if target
  end

  def spec_standard_module_dispatch_has_marker?(caller_name : String, callee_prefix : String, marker : Int64) : Bool
    lower_function_if_needed(caller_name)
    flush_pending_functions
    caller = @module.function_by_name(caller_name) || return false
    calls = caller.blocks.flat_map(&.instructions).compact_map(&.as?(Call))
      .select { |call| call.method_name.starts_with?(callee_prefix) }
    return false if calls.empty?

    calls.any? do |call|
      target = @module.function_by_name(call.method_name)
      target && target.blocks.flat_map(&.instructions).compact_map(&.as?(Literal))
        .any? { |literal| literal.int_value == marker }
    end
  end
end

private def module_overload_replay_fixture : Adamas::HIR::AstToHir
  source_path = File.join(__DIR__, "test_data/module_overload_source_replay.cr")
  source = File.read(source_path)
  parser = Adamas::Compiler::Frontend::Parser.new(Adamas::Compiler::Frontend::Lexer.new(source))
  program = parser.parse_program
  parser.diagnostics.should be_empty
  arena = program.arena
  converter = Adamas::HIR::AstToHir.new(
    arena,
    sources_by_arena: {arena.object_id.to_u64 => source},
    paths_by_arena: {arena.object_id.to_u64 => source_path},
  )
  converter.no_prelude = true
  program.roots.each do |root|
    node = arena[root]
    converter.register_module(node) if node.is_a?(Adamas::Compiler::Frontend::ModuleNode)
  end
  converter
end

private def module_overload_replay_line(source_fragment : String) : Int32
  source_path = File.join(__DIR__, "test_data/module_overload_source_replay.cr")
  source = File.read(source_path)
  source.lines.index(&.includes?(source_fragment)).not_nil! + 1
end

describe "exact namespaced module overload source replay" do
  it "selects the Int32 | Nil source over the first Char sibling on a cold exact request" do
    converter = module_overload_replay_fixture
    converter.spec_first_module_overload_line("ModuleOverloadReplay::System.fixed")
      .should eq(module_overload_replay_line("def self.fixed(value : Char"))
    converter.spec_cold_module_source_matches?(
      "ModuleOverloadReplay::System.fixed",
      [Adamas::HIR::TypeRef::INT32, Adamas::HIR::TypeRef::BOOL],
      module_overload_replay_line("def self.fixed(value : Int32 | Nil"),
    ).should be_true
  end

  it "rejects an unrelated same-arity source instead of borrowing the first sibling" do
    converter = module_overload_replay_fixture
    converter.spec_cold_module_source_rejects?(
      "ModuleOverloadReplay::System.fixed",
      [Adamas::HIR::TypeRef::STRING, Adamas::HIR::TypeRef::BOOL],
    ).should be_true
  end

  it "keeps standard dispatch on the union source for fixed and packed-rest calls" do
    converter = module_overload_replay_fixture
    converter.spec_standard_module_dispatch_has_marker?(
      "ModuleOverloadReplay::System.standard_fixed",
      "ModuleOverloadReplay::System.fixed$",
      202_i64,
    ).should be_true
    converter.spec_standard_module_dispatch_has_marker?(
      "ModuleOverloadReplay::System.standard_packed",
      "ModuleOverloadReplay::System.packed$",
      302_i64,
    ).should be_true
  end

  it "selects the union splat source on a cold packed-rest request" do
    converter = module_overload_replay_fixture
    converter.spec_cold_module_source_matches?(
      "ModuleOverloadReplay::System.packed",
      [Adamas::HIR::TypeRef::INT32, Adamas::HIR::TypeRef::INT32],
      module_overload_replay_line("def self.packed(*values : Int32 | Nil"),
    ).should be_true
  end
end
