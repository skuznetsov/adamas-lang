require "../spec_helper"
require "../../src/compiler/hir/ast_to_hir"
require "../../src/compiler/frontend/parser"
require "../../src/compiler/frontend/lexer"

class Adamas::HIR::AstToHir
  def __test_normal_exit_source_owner(variant : Symbol) : Bool
    source_name = @function_defs.keys.find(&.includes?("exit_owner_source")) || raise "source definition missing"
    other_name = @function_defs.keys.find(&.includes?("exit_owner_other")) || raise "other definition missing"
    definition = @function_defs[source_name].not_nil!
    arena = @function_def_arenas[source_name].not_nil!
    target_name = case variant
                  when :same_key    then source_name
                  when :wrong_owner then "#{strip_type_suffix(other_name)}$Int32"
                  else                   "#{strip_type_suffix(source_name)}$Int32"
                  end
    if target_name != source_name
      bind_exact_source_call_target(target_name, source_name, definition, arena)
      raise "fixture did not bind the emitted target" unless @function_defs[target_name]?.try(&.same?(definition))
    end

    callsite = CallsiteArgs.new([TypeRef::INT32], [false], nil)
    observed_source = ForceLowerExactSourceBinding.new(definition, arena, source_name)
    observed = ForceLowerReplayCallsite.new(
      definition, arena, callsite, {} of String => String, nil, source_name,
      exact_source_binding: observed_source,
    )
    bound_source = observed_source.copy_with(source_registry_name: target_name)
    bound = observed.copy_with(source_registry_name: target_name, exact_source_binding: bound_source)
    case variant
    when :different_argument
      bound = bound.copy_with(callsite: CallsiteArgs.new([TypeRef::INT64], [false], nil))
    when :different_literal
      bound = bound.copy_with(callsite: CallsiteArgs.new([TypeRef::INT32], [true], nil))
    when :different_environment
      bound = bound.copy_with(entry_type_param_map: {"T" => "UInt32"})
    when :different_namespace
      bound = bound.copy_with(entry_namespace_override: "AnotherScope")
    when :stale_declaration
      @function_defs[source_name] = @function_defs[other_name].not_nil!
    when :stale_target_arena
      @function_def_arenas[target_name] = Adamas::Compiler::Frontend::AstArena.new
    end

    body = Function.new(0_u32, target_name, TypeRef::INT32)
    entry = body.get_block(body.entry_block)
    if variant == :terminal_body
      entry.terminator = Unreachable.new
    else
      value = Literal.new(body.next_value_id, TypeRef::INT32, 1_i64)
      entry.add(value)
      entry.terminator = Return.new(value.id)
    end
    capture = ForceLowerReplayCapture.new(target_name, nil)
    capture.binding = bound
    capture.normal_exit_body = body
    force_lower_normal_exit_current?(capture, observed, [] of ForceLowerProvisionalCall, active: false)
  end

  def __test_normal_exit_after_positional_default(variant : Symbol) : Bool
    source_name = @function_defs.keys.find(&.includes?("exit_owner_optional")) || raise "optional definition missing"
    definition = @function_defs[source_name].not_nil!
    arena = @function_def_arenas[source_name].not_nil!
    target_name = "#{strip_type_suffix(source_name)}$Int32_Int32"
    bind_exact_source_call_target(target_name, source_name, definition, arena)
    raise "fixture did not bind a concrete specialization" if target_name == source_name

    caller = Function.new(0_u32, "caller", TypeRef::INT32)
    ctx = LoweringContext.new(caller, @module, arena)
    args = [emit_multiple_assign_int32_literal(ctx, 4)]
    args << emit_multiple_assign_int32_literal(ctx, 2) if variant == :fully_supplied
    bindings = [] of SourceCallBinding
    values, _, _ = apply_default_args(ctx, args, source_name, source_name, false, false,
      source_binding_out: bindings)
    binding = bindings.first
    binding = binding.copy_with(declaration_arena: Adamas::Compiler::Frontend::AstArena.new) if variant == :foreign_arena
    binding = binding.copy_with(supplied_types: binding.supplied_types.map { nil.as(SourceCallArgument?) }) if variant == :missing_argument
    types = values.map { |value| ctx.type_of(value) }
    callsite = CallsiteArgs.new(types, [false, false], nil)
    bound_source = ForceLowerExactSourceBinding.new(definition, arena, target_name)
    bound = ForceLowerReplayCallsite.new(definition, arena, callsite, {} of String => String, nil,
      target_name, exact_source_binding: bound_source)
    caller_capture = ForceLowerReplayCapture.new(caller.name, nil)
    caller_capture.binding = bound
    @force_lower_current_replay_capture = caller_capture
    observed = observed_force_lower_source_call(ctx, target_name, callsite, definition, arena, source_name,
      default_binding: binding, materialized_arguments: values).try(&.[1]) || return false
    observed.callsite.source_binding.should be_nil

    body = Function.new(0_u32, target_name, TypeRef::INT32)
    entry = body.get_block(body.entry_block)
    if variant == :terminal_body
      entry.terminator = Unreachable.new
    else
      value = Literal.new(body.next_value_id, TypeRef::INT32, 1_i64)
      entry.add(value)
      entry.terminator = Return.new(value.id)
    end
    producer_capture = ForceLowerReplayCapture.new(target_name, nil)
    producer_capture.binding = bound
    producer_capture.normal_exit_body = body
    force_lower_normal_exit_current?(producer_capture, observed, [] of ForceLowerProvisionalCall, active: false)
  ensure
    @force_lower_current_replay_capture = nil
  end
end

private def normal_exit_source_owner_converter : Adamas::HIR::AstToHir
  source = <<-CRYSTAL
    def exit_owner_source(value : Int32?)
      value
    end

    def exit_owner_other(value : Int32?)
      value
    end

    def exit_owner_optional(value : Int32?, other : Int32 = 1)
      other
    end
    CRYSTAL
  program = Adamas::Compiler::Frontend::Parser.new(Adamas::Compiler::Frontend::Lexer.new(source)).parse_program
  arena = program.arena
  converter = Adamas::HIR::AstToHir.new(arena, sources_by_arena: {arena.object_id.to_u64 => source})
  converter.no_prelude = true
  program.roots.each do |root|
    converter.register_function(arena[root].as(Adamas::Compiler::Frontend::DefNode))
  end
  converter
end

describe "checked normal exits across source registry spellings" do
  it "recognizes an ordinary specialization with the same declaration and invocation" do
    normal_exit_source_owner_converter.__test_normal_exit_source_owner(:same_key).should be_true
    normal_exit_source_owner_converter.__test_normal_exit_source_owner(:distinct_keys).should be_true
  end

  {
    :different_argument, :different_literal, :different_environment,
    :different_namespace, :stale_declaration, :stale_target_arena,
    :wrong_owner, :terminal_body,
  }.each do |variant|
    it "rejects #{variant.to_s.gsub('_', ' ')}" do
      normal_exit_source_owner_converter.__test_normal_exit_source_owner(variant).should be_false
    end
  end

  it "recognizes a checked invocation with materialized optional formals" do
    normal_exit_source_owner_converter.__test_normal_exit_after_positional_default(:defaulted).should be_true
    normal_exit_source_owner_converter.__test_normal_exit_after_positional_default(:fully_supplied).should be_true
  end

  it "rejects an optional invocation without its source binding or a checked normal exit" do
    [:foreign_arena, :missing_argument, :terminal_body].each do |variant|
      normal_exit_source_owner_converter.__test_normal_exit_after_positional_default(variant).should be_false
    end
  end
end
