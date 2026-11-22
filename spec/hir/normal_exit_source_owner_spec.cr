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

  def __test_suspended_array_each_normal_exit(definition : Adamas::Compiler::Frontend::DefNode, stale : Bool) : Bool
    register_function(definition)
    name = @function_defs.find { |_, candidate| candidate.same?(definition) }.not_nil![0]
    arena = @function_def_arenas[name].not_nil!
    array_type = type_ref_for_name("Array(Int32)")
    site = CallsiteArgs.new([array_type], [false], nil)
    source = ForceLowerExactSourceBinding.new(definition, arena, name)
    replay = ForceLowerReplayCallsite.new(definition, arena, site, {} of String => String, nil, name,
      exact_source_binding: source)
    function = @module.create_function(name, TypeRef::VOID)
    ctx = LoweringContext.new(function, @module, arena)
    param = function.add_param("values", array_type)
    ctx.register_local(param.name, param.id)
    ctx.register_type(param.id, param.type)

    capture = ForceLowerReplayCapture.new(name, nil)
    capture.binding = replay
    capture.normal_exit_body = function
    @force_lower_current_replay_capture = capture
    @force_lower_active_replay_captures[name] = capture
    set_function_state(name, FunctionLoweringState::InProgress)

    error = expect_raises(LoweringError) do
      lower_method_body_sequence_reentrant_safe(ctx, definition.body.not_nil!, arena)
    end
    error.message.to_s.should contain("MISSING_EXIT_VALUE")
    function.blocks.any? { |block| block.terminator.is_a?(Branch) }.should be_true
    function.blocks.any? { |block| block.terminator.is_a?(Return) }.should be_false
    @function_def_arenas[name] = Adamas::Compiler::Frontend::AstArena.new if stale
    force_lower_normal_exit_current?(capture, replay, [] of ForceLowerProvisionalCall, active: true)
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

private def suspended_array_each_normal_exit(body : String, stale : Bool = false) : Bool
  source = "def exit_loop(values : Array(Int32))\n#{body}\nend"
  program = Adamas::Compiler::Frontend::Parser.new(Adamas::Compiler::Frontend::Lexer.new(source)).parse_program
  arena = program.arena
  converter = Adamas::HIR::AstToHir.new(arena, sources_by_arena: {arena.object_id.to_u64 => source})
  converter.no_prelude = true
  definition = arena[program.roots.first].as(Adamas::Compiler::Frontend::DefNode)
  converter.__test_suspended_array_each_normal_exit(definition, stale)
end

describe "checked normal exits while lowering a terminal Array iteration" do
  it "retains the checked zero-iteration exit before the whole callback is available" do
    suspended_array_each_normal_exit("values.each { |value| MISSING_EXIT_VALUE }").should be_true
  end

  it "requires the same source arena" do
    suspended_array_each_normal_exit("values.each { |value| MISSING_EXIT_VALUE }", stale: true).should be_false
  end

  it "requires the iteration's continuation to end the method" do
    suspended_array_each_normal_exit("values.each { |value| MISSING_EXIT_VALUE }\nraise \"terminal\"").should be_false
    suspended_array_each_normal_exit("begin\nvalues.each { |value| MISSING_EXIT_VALUE }\nensure\nraise \"terminal\"\nend").should be_false
  end
end
