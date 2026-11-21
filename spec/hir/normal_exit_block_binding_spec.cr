require "../spec_helper"
require "../../src/compiler/hir/ast_to_hir"
require "../../src/compiler/frontend/parser"
require "../../src/compiler/frontend/lexer"

class Adamas::HIR::AstToHir
  def __test_materialize_normal_exit_target(definition : Adamas::Compiler::Frontend::DefNode) : Function
    register_function(definition)
    registered = @function_defs.find { |_, candidate| candidate.same?(definition) } ||
                 raise "normal-exit target was not registered"
    name = registered[0]
    lower_function_if_needed(name)
    raise "normal-exit target was not completed" unless settled_force_lower_result?(name)
    @module.function_by_name(name) || raise "normal-exit target body was not published"
  end

  def __test_source_checked_normal_exit?(function : Function) : Bool
    source_checked_normal_exit?(function)
  end
end

private enum NormalExitCallbackOperand
  Direct
  Forwarded
  UnknownBody
  StaleBody
  WrongFormal
end

private def normal_exit_block_fixture : {Adamas::HIR::AstToHir, Adamas::HIR::Function, Adamas::HIR::TypeRef}
  source = <<-CRYSTAL
    def normal_exit_block_target(value : Int32, &block : Int32 -> Int32) : Int32
      yield value
    end
  CRYSTAL
  lexer = Adamas::Compiler::Frontend::Lexer.new(source)
  parser = Adamas::Compiler::Frontend::Parser.new(lexer)
  result = parser.parse_program
  arena = result.arena
  converter = Adamas::HIR::AstToHir.new(arena, sources_by_arena: {arena.object_id.to_u64 => source})
  converter.no_prelude = true
  def_expr = result.roots.find { |expr_id| arena[expr_id].is_a?(Adamas::Compiler::Frontend::DefNode) } ||
             raise "normal-exit block target definition was not parsed"
  target = converter.__test_materialize_normal_exit_target(arena[def_expr].as(Adamas::Compiler::Frontend::DefNode))
  block_param = target.params.last? || raise "normal-exit target has no trailing block formal"
  raise "normal-exit target's final formal is not a block" unless block_param.is_block
  raise "yield-only source block unexpectedly requires a heap Proc" if target.heap_block_param
  {converter, target, block_param.type}
end

private def normal_exit_callback(
  converter : Adamas::HIR::AstToHir,
  callback_type : Adamas::HIR::TypeRef,
  label : String,
  terminal : Bool,
) : Adamas::HIR::Function
  descriptor = converter.module.get_type_descriptor(callback_type) || raise "callback formal has no type descriptor"
  raise "callback formal is not a Proc type" unless descriptor.kind == Adamas::HIR::TypeKind::Proc
  raise "fixture Proc ABI changed" unless descriptor.type_params == [Adamas::HIR::TypeRef::INT32, Adamas::HIR::TypeRef::INT32]

  body = converter.module.create_generated_function("normal_exit_callback_#{label}", Adamas::HIR::TypeRef::INT32)
  body.add_param("value", Adamas::HIR::TypeRef::INT32)
  entry = body.get_block(body.entry_block)
  if terminal
    entry.add(Adamas::HIR::Raise.new(body.next_value_id, message: "terminal callback"))
    entry.terminator = Adamas::HIR::Unreachable.new
  else
    result = Adamas::HIR::Literal.new(body.next_value_id, Adamas::HIR::TypeRef::INT32, 9_i64)
    entry.add(result)
    entry.terminator = Adamas::HIR::Return.new(result.id)
  end
  body
end

private def normal_exit_root(
  converter : Adamas::HIR::AstToHir,
  target : Adamas::HIR::Function,
  callbacks : Array({Adamas::HIR::Function, NormalExitCallbackOperand}),
  label : String,
) : {Adamas::HIR::Function, Array(Adamas::HIR::Call), Array(Adamas::HIR::FuncPointer)}
  params = target.params
  block_formal = params.last? || raise "target has no block formal"
  raise "target's last formal is not a block" unless block_formal.is_block

  has_receiver = params.first?.try { |param| param.name == "self" && !param.is_block } || false
  explicit_count = params.size - (has_receiver ? 1 : 0) - 1
  raise "fixture target must have one explicit argument" unless explicit_count == 1
  value_formal = params[has_receiver ? 1 : 0]
  raise "fixture value formal must precede the block" if value_formal.is_block

  root = converter.module.create_generated_function("normal_exit_root_#{label}", Adamas::HIR::TypeRef::INT32)
  receiver_id = if has_receiver
                  root.add_param("receiver", params.first.type).id
                else
                  nil
                end
  entry = root.get_block(root.entry_block)
  calls = [] of Adamas::HIR::Call
  pointers = [] of Adamas::HIR::FuncPointer

  callbacks.each do |(body, operand_shape)|
    value = Adamas::HIR::Literal.new(root.next_value_id, value_formal.type, 1_i64)
    entry.add(value)

    pointer = Adamas::HIR::FuncPointer.new(
      root.next_value_id,
      block_formal.type,
      body.name,
      block_body: body,
    )
    entry.add(pointer)
    pointers << pointer

    block_operand = case operand_shape
                    when NormalExitCallbackOperand::Direct
                      pointer.id
                    when NormalExitCallbackOperand::UnknownBody
                      # Preserve the exact symbol and ABI while omitting the body binding.
                      unknown = Adamas::HIR::FuncPointer.new(root.next_value_id, block_formal.type, body.name)
                      entry.add(unknown)
                      pointers << unknown
                      unknown.id
                    when NormalExitCallbackOperand::StaleBody
                      stale = normal_exit_callback(converter, block_formal.type, "stale", terminal: false)
                      mismatch = Adamas::HIR::FuncPointer.new(
                        root.next_value_id, block_formal.type, body.name, block_body: stale)
                      entry.add(mismatch)
                      mismatch.id
                    when NormalExitCallbackOperand::Forwarded
                      forwarded = Adamas::HIR::Copy.new(root.next_value_id, block_formal.type, pointer.id)
                      entry.add(forwarded)
                      forwarded.id
                    when NormalExitCallbackOperand::WrongFormal
                      # The pointer occupies the ordinary value slot; the trailing slot is not a callback.
                      value.id
                    else
                      raise "unknown callback operand shape"
                    end

    args = if operand_shape == NormalExitCallbackOperand::WrongFormal
             [pointer.id, value.id]
           else
             [value.id, block_operand]
           end
    call = if has_receiver
             Adamas::HIR::Call.with_receiver(root.next_value_id, target.return_type, receiver_id.not_nil!, target.name, args)
           else
             Adamas::HIR::Call.without_receiver(root.next_value_id, target.return_type, target.name, args)
           end
    entry.add(call)
    calls << call
  end

  entry.terminator = Adamas::HIR::Return.new(calls.last.id)
  {root, calls, pointers}
end

describe "HIR normal-exit callback binding" do
  it "proves the exact direct callback body selected by a source call" do
    converter, target, callback_type = normal_exit_block_fixture
    returning = normal_exit_callback(converter, callback_type, "returning", terminal: false)
    root, calls, pointers = normal_exit_root(
      converter,
      target,
      [{returning, NormalExitCallbackOperand::Direct}],
      "positive",
    )

    calls.size.should eq(1)
    calls.first.method_name.should eq(target.name)
    pointers.size.should eq(1)
    pointers.first.type.should eq(target.params.last.type)
    pointers.first.block_body.not_nil!.same?(returning).should be_true
    converter.__test_source_checked_normal_exit?(root).should be_true
  end

  it "does not reuse a returning callback result for a terminal callback at the same source callee in one visit" do
    converter, target, callback_type = normal_exit_block_fixture
    returning = normal_exit_callback(converter, callback_type, "returning", terminal: false)
    terminal = normal_exit_callback(converter, callback_type, "terminal", terminal: true)
    root, calls, pointers = normal_exit_root(
      converter,
      target,
      [
        {returning, NormalExitCallbackOperand::Direct},
        {terminal, NormalExitCallbackOperand::Direct},
      ],
      "same_visit",
    )

    calls.size.should eq(2)
    calls.map(&.method_name).uniq.should eq([target.name])
    calls.map(&.args.size).uniq.should eq([2])
    pointers.map(&.type).uniq.should eq([target.params.last.type])
    pointers.compact_map(&.block_body).map(&.name).should eq([returning.name, terminal.name])
    converter.__test_source_checked_normal_exit?(root).should be_false
  end

  it "requires a current callback body and the exact source block operand" do
    [
      NormalExitCallbackOperand::UnknownBody,
      NormalExitCallbackOperand::StaleBody,
      NormalExitCallbackOperand::Forwarded,
      NormalExitCallbackOperand::WrongFormal,
    ].each_with_index do |shape, index|
      converter, target, callback_type = normal_exit_block_fixture
      returning = normal_exit_callback(converter, callback_type, "guard_#{index}", terminal: false)
      root, _, _ = normal_exit_root(
        converter,
        target,
        [{returning, shape}],
        "guard_#{index}",
      )
      converter.__test_source_checked_normal_exit?(root).should be_false
    end
  end

  it "rejects a terminal callback even without a prior returning callback" do
    converter, target, callback_type = normal_exit_block_fixture
    terminal = normal_exit_callback(converter, callback_type, "terminal_only", terminal: true)
    root, _, _ = normal_exit_root(
      converter,
      target,
      [{terminal, NormalExitCallbackOperand::Direct}],
      "terminal_only",
    )
    converter.__test_source_checked_normal_exit?(root).should be_false
  end
end
