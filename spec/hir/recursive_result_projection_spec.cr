require "../spec_helper"
require "../../src/compiler/hir/ast_to_hir"
require "../../src/compiler/frontend/parser"
require "../../src/compiler/frontend/lexer"

class Adamas::HIR::LoweringContext
  def __test_register_existing_hir_body : Nil
    @function.params.each { |parameter| register_type(parameter.id, parameter.type) }
    @function.blocks.each do |block|
      block.instructions.each do |instruction|
        @value_types[instruction.id] = instruction.type
        @values[instruction.id] = instruction
        @value_blocks[instruction.id] = block.id
      end
    end
  end
end

class Adamas::HIR::AstToHir
  def __test_ordinary_callback_body_retry?(change : Symbol = :current) : Bool
    name = __test_projection_method_name("fixed_retry_callback")
    source = __test_projection_source(name)
    callsite_types = change == :wrong_positionals ? [TypeRef::BOOL] : [TypeRef::INT32]
    callsite = CallsiteArgs.new(callsite_types, [false], nil, has_block: true)
    replay = ForceLowerReplayCallsite.new(source.source_def, source.source_arena, callsite,
      @type_param_map.dup, @current_namespace_override, name, exact_source_binding: source)
    function = @module.function_by_name(name) || raise "missing lowered body for #{name}"
    block = function.params.last? || raise "missing fixed callback parameter for #{name}"
    block_type = block.type
    original_def = @function_defs[name]?
    original_arena = @function_def_arenas[name]?
    pushed_inline_frame = false

    begin
      case change
      when :wrong_proc
        other = @module.function_by_name(__test_projection_method_name("fixed_retry_callback_other")) ||
                raise "missing lowered body for fixed_retry_callback_other"
        other_block = other.params.last? || raise "missing alternate fixed callback parameter"
        function.set_block_param_type(block.id, other_block.type)
      when :stale_definition
        @function_defs[name] = @function_defs[__test_projection_method_name("fixed_retry_callback_other")]
      when :stale_arena
        @function_def_arenas[name] = Adamas::Compiler::Frontend::AstArena.new
      when :active_inline_frame
        @inline_yield_name_stack << name
        pushed_inline_frame = true
      end

      request = ForceLowerRetryRequest.new(name, [] of String, false, replay, source, true)
      ordinary_callback_body_retry?(request)
    ensure
      function.set_block_param_type(block.id, block_type) if change == :wrong_proc
      @function_defs[name] = original_def if original_def && change == :stale_definition
      @function_def_arenas[name] = original_arena if original_arena && change == :stale_arena
      @inline_yield_name_stack.pop? if pushed_inline_frame
    end
  end

  def __test_completed_provisional_projection(
    change : Symbol = :current, *, rebuild : Bool = false, suspended : Bool = false,
  ) : Bool
    previous_capture = @force_lower_current_replay_capture
    consumer = __test_projection_method_name("consumer_for")
    producer = __test_projection_method_name("value_for")
    consumer_source = __test_projection_source(consumer)
    producer_source = __test_projection_source(producer)
    consumer_callsite = __test_projection_bool_callsite(consumer, false)
    producer_callsite = __test_ordinary_projection_callsite
    consumer_replay = __test_projection_replay(consumer, consumer_callsite)
    function = @module.function_by_name(consumer) || return false
    block = function.blocks.find do |candidate|
      candidate.instructions.any? do |instruction|
        instruction.is_a?(Call) && instruction.method_name == producer
      end
    end || return false
    call = block.instructions.compact_map(&.as?(Call)).find { |candidate| candidate.method_name == producer } || return false
    ctx = LoweringContext.new(function, @module, consumer_source.source_arena)
    ctx.__test_register_existing_hir_body

    @force_lower_retry_work.clear
    @force_lower_provisional_dependencies[consumer] = Set{producer}
    @force_lower_provisional_dependencies[producer] = Set{consumer}
    @force_lower_replay_source_bindings[consumer] = consumer_source
    @force_lower_replay_source_bindings[producer] = producer_source
    @pending_arg_types[consumer] = consumer_callsite

    capture = ForceLowerReplayCapture.new(consumer, nil)
    capture.binding = consumer_replay
    @force_lower_current_replay_capture = capture
    observed = observed_force_lower_source_call(ctx, producer, producer_callsite,
      producer_source.source_def, producer_source.source_arena, producer_source.source_registry_name) || return false
    if change != :missing_observation
      retain_force_lower_provisional_call(ctx, call, observed)
      capture.provisional_calls.try(&.size).should eq(1)
    end
    producer_replay = observed[1]
    provisional_calls = if change == :missing_observation
                          nil.as(Array(ForceLowerProvisionalCall)?)
                        else
                          capture.provisional_calls
                        end
    consumer_request = if suspended
      leaf = __test_projection_method_name("sibling_value")
      leaf_source = __test_projection_source(leaf)
      @force_lower_provisional_dependencies[consumer] << leaf
      @force_lower_active_replay_captures[consumer] = capture
      capture.source = consumer_source
      set_function_state(consumer, FunctionLoweringState::InProgress)
      refused_mark = @force_lower_depth_refused.size
      begin
        @force_lower_depth_refused << leaf
        suspend_depth_refused_source_result(ctx, leaf, function.return_type, leaf_source.source_def,
          leaf_source.source_def, leaf_source.source_arena, refused_mark, leaf_source.source_registry_name, leaf_source)
        raise "expected source-result suspension"
      rescue pending : ExactResultPending
        pending.consumer_capture = capture
        remove_hir_function(consumer) unless change == :replacement_body
        clear_function_state(consumer)
        if change == :unsettled_leaf
          @force_lower_provisional_dependencies[leaf] = Set{"RecFactory.inferred"}
        end
        ForceLowerSuspendedRequest.new(pending, consumer_replay, false)
      ensure
        @force_lower_depth_refused.pop
        @force_lower_active_replay_captures.delete(consumer)
      end
    else
      ForceLowerRetryRequest.new(consumer, [producer], false,
        consumer_replay, consumer_source, true, provisional_calls: provisional_calls)
    end
    @force_lower_current_replay_capture = previous_capture
    producer_request = ForceLowerRetryRequest.new(producer, [consumer], false,
      producer_replay, producer_source, true)
    @force_lower_retry_work << consumer_request
    @force_lower_retry_work << producer_request

    original_def = @function_defs[producer]
    original_arena = @function_def_arenas[producer]
    case change
    when :mutated_arguments
      call.configure_without_receiver(producer, [] of ValueId)
    when :replaced_call
      replacement = Call.new(call.id, call.type, "")
      replacement.configure_without_receiver(producer, call.args.dup)
      index = block.instructions.index! { |instruction| instruction.same?(call) }
      block.replace(index, replacement)
    when :changed_generation
      function.create_block(block.scope)
    when :removed_inverse
      @force_lower_provisional_dependencies[producer] = Set{"RecFactory.inferred"}
    when :removed_inverse_request
      @force_lower_retry_work.delete_at(1)
    when :stale_definition
      sibling = __test_projection_method_name("sibling_value")
      @function_defs[producer] = @function_defs[sibling]
    when :stale_arena
      @function_def_arenas[producer] = Adamas::Compiler::Frontend::AstArena.new
    end

    index = open_recursive_struct_result
    if change == :current
      index.should eq(0)
      use = @deferred_struct_result_uses[{consumer, producer}].not_nil!
      recursive_struct_result_available?(use.request).should be_true
      if consumer_request.is_a?(ForceLowerSuspendedRequest)
        owner = consumer_request.pending
        other = ExactResultPending.new(consumer, owner.producer, owner.producer_source,
          owner.producer_replay, suspended_calls: owner.suspended_calls)
        other.consumer_capture = owner.consumer_capture
        other_request = ForceLowerSuspendedRequest.new(other, consumer_replay, false)
        queued_dependency_has_checked_result?(other_request, producer).should be_false
        suspended_provisional_projection_current?(other_request, @force_lower_provisional_dependencies[consumer]).should be_false
      end
      return true unless rebuild

      retry_request = @force_lower_retry_work.delete_at(index.not_nil!)
      rebuilt_request = case retry_request
                        when ForceLowerSuspendedRequest
                          resume_suspended_exact_result(retry_request)
                        when ForceLowerRetryRequest
                          with_force_lower_exact_source(consumer, consumer_source) do
                            retry_force_lower_depth_request(retry_request)
                          end
                        else
                          false
      end
      rebuilt_request.should be_true
      rebuilt = @module.function_by_name(consumer) || return false
      rebuilt.same?(function).should be_false
      settled_force_lower_result?(consumer).should be_true
      rebuilt.source_return_result_receipt.should_not be_nil
      rebuilt.blocks.flat_map(&.instructions).compact_map(&.as?(Call))
        .count { |emitted| emitted.method_name == producer && emitted.type == use.expected }.should eq(1)
      use.emission_obligations_complete?.should be_true
      true
    else
      index.should be_nil
      @deferred_struct_result_uses.has_key?({consumer, producer}).should be_false
      false
    end
  ensure
    @force_lower_current_replay_capture = previous_capture
    @function_defs[producer] = original_def if producer && original_def && change == :stale_definition
    @function_def_arenas[producer] = original_arena if producer && original_arena && change == :stale_arena
  end

  def __test_queue_projection(*, close_cycle : Bool = true, need_result : Bool = true, change_source : Bool = false)
    consumer = "RecFactory.consumer"
    producer = "RecFactory.value"
    source = __test_projection_source(producer)
    source = __test_projection_source("RecFactory.reference") if change_source
    pending = ExactResultPending.new(consumer, producer, source, producer_requires_result: need_result)
    selected = ForceLowerSuspendedRequest.new(pending, __test_projection_replay(consumer), false)
    dep = close_cycle ? consumer : "RecFactory.inferred"
    @force_lower_provisional_dependencies[consumer] = Set{producer}
    @force_lower_provisional_dependencies[producer] = Set{dep}
    @force_lower_retry_work << selected
    @force_lower_retry_work << ForceLowerRetryRequest.new(producer, [dep], false,
      __test_projection_replay(producer), __test_projection_source(producer), true)
    force_lower_retry_waits_for_queued_producer?(selected).should be_true if close_cycle && !change_source
    index = open_recursive_struct_result
    if index
      index.should eq(0)
      settled_force_lower_result?(producer).should be_false
      @force_lower_provisional_dependencies[consumer].should eq(Set{producer})
      recursive_struct_result_available?(selected).should be_true
      force_lower_retry_waits_for_queued_producer?(selected).should be_false
      @module.function_by_name(producer).not_nil!.source_return_result_receipt = nil
      recursive_struct_result_available?(selected).should be_false
      force_lower_retry_waits_for_queued_producer?(selected).should be_true
    end
    !index.nil?
  end

  def __test_retry_checked_self_result(
    change : Symbol, method : String = "recursive_value", dependency : String = "value",
  ) : Bool
    name = __test_projection_method_name(method)
    producer = __test_projection_method_name(dependency)
    settled_force_lower_result?(producer).should be_true
    original = @module.function_by_name(name).not_nil!
    source = __test_projection_source(name)
    callsite = __test_ordinary_projection_callsite
    replay = __test_projection_replay(name, callsite)
    @pending_arg_types[name] = callsite
    dependencies = change == :only_self ? [name] : [name, producer]
    @force_lower_provisional_dependencies[name] = dependencies.to_set
    if change == :missing_receipt
      original.source_return_result_receipt = nil
    elsif change == :unsettled_producer
      @force_lower_provisional_dependencies[producer] = Set{name}
    elsif change == :unknown_argument_kind
      replay = __test_projection_replay(name, CallsiteArgs.new([TypeRef::BOOL], nil, nil))
    elsif change == :changed_result_kind
      original.source_return_value_facts = original.source_return_value_facts.not_nil!.map { |(type, _)| {type, true} }
    elsif change == :replaced_return
      block = original.blocks.find { |candidate| candidate.terminator.is_a?(Return) }.not_nil!
      block.terminator = Return.new(block.terminator.as(Return).value)
    end

    request = ForceLowerRetryRequest.new(name, dependencies, false, replay, source, true)
    result = with_force_lower_exact_source(name, source) { retry_force_lower_depth_request(request) }
    if result
      @module.function_by_name(name).not_nil!.same?(original).should be_false
      settled_force_lower_result?(name).should be_true
    else
      @module.function_by_name(name).not_nil!.same?(original).should be_true
      @force_lower_provisional_dependencies[name].should eq(dependencies.to_set)
    end
    result
  end

  def __test_retry_independent_keyword_invocations(change : Symbol = :current) : Bool
    name = __test_projection_method_name("keyword_retry", "RecClass")
    producer = __test_projection_method_name("gate")
    source = __test_projection_source(name)
    original = @module.function_by_name(name).not_nil!
    fact = SourceCallArgument.new(TypeRef::BOOL, false)
    facts = Array(SourceCallArgument?).new(3, fact)
    omitted = facts.dup
    omitted[2] = nil
    defaults = [nil, nil, fact] of SourceCallArgument?
    defaults[2] = nil if change == :missing_default
    first = SourceCallBinding.new(name, source.source_def, source.source_arena, omitted,
      defaulted_types: defaults)
    other_arena = change == :foreign_arena ? Adamas::Compiler::Frontend::AstArena.new : source.source_arena
    incoming_facts = facts.dup
    incoming_facts[2] = SourceCallArgument.new(TypeRef::BOOL, true) if change == :class_value
    incoming_kind = [false, false, change == :class_value]
    second = SourceCallBinding.new(name, source.source_def, other_arena, incoming_facts)
    types = [TypeRef::BOOL, TypeRef::BOOL, TypeRef::BOOL]
    original_call = CallsiteArgs.new(types, [false, false, false], nil, false, true, ["enabled"],
      source_argument_facts: facts, source_binding: first)
    labels = change == :wrong_label ? ["enabled", "unknown"] : ["enabled", "fallback"]
    pending = CallsiteArgs.new(types, incoming_kind, nil, false, true, labels,
      source_argument_facts: incoming_facts, source_binding: second)
    @pending_arg_types[name] = pending
    @force_lower_provisional_dependencies[name] = Set{producer}
    request = ForceLowerRetryRequest.new(name, [producer], false,
      __test_projection_replay(name, original_call), source, true)
    result = with_force_lower_exact_source(name, source) { retry_force_lower_depth_request(request) }
    @pending_arg_types[name]?.should eq(pending)
    @module.function_by_name(name).not_nil!.same?(original).should eq(!result)
    settled_force_lower_result?(name).should eq(result)
    result
  end

  def __test_advance_projected_consumer(change : Symbol) : Bool
    consumer = "RecFactory.consumer"
    first = "RecFactory.value"
    second = "RecFactory.reference"
    replay = __test_projection_replay(consumer)
    previous = ForceLowerSuspendedRequest.new(
      ExactResultPending.new(consumer, first, __test_projection_source(first)), replay, false,
    )
    @force_lower_provisional_dependencies[consumer] = Set{first}
    @force_lower_provisional_dependencies[first] = Set{consumer}
    enqueue_force_lower_retry_work(previous)
    first_work = ForceLowerRetryRequest.new(first, [consumer], false, __test_projection_replay(first),
      __test_projection_source(first), true)
    enqueue_force_lower_retry_work(first_work)
    @force_lower_retry_driver_active = true
    open_recursive_struct_result.should eq(0)
    recursive_struct_result_available?(previous).should be_true
    @force_lower_retry_work.delete_at(0)

    # The replay consumed the checked projection before finding another wait.
    @force_lower_provisional_dependencies[consumer] = Set{second}
    @force_lower_provisional_dependencies[second] = Set{first}
    body_only_work = change.in?(:body_demand, :result_demand_with_body_work)
    second_work = ForceLowerRetryRequest.new(second, [first], false, __test_projection_replay(second),
      __test_projection_source(second), !body_only_work)
    enqueue_force_lower_retry_work(second_work)
    pending = ExactResultPending.new(consumer, second, __test_projection_source(second),
      producer_requires_result: change != :body_demand)
    capture = ForceLowerReplayCapture.new(consumer, nil)
    capture.binding = replay
    pending.consumer_capture = capture

    case change
    when :unowned
      @force_lower_retry_work.delete_at(0)
    when :invalidated
      @module.function_by_name(first).not_nil!.source_return_result_receipt = nil
    end

    return false unless advance_suspended_consumer(previous, pending)
    has_equivalent_queued_force_lower_work?(previous).should be_true
    has_queued_force_lower_edge_continuation?(consumer, second).should be_true
    queued_exact_force_lower_demand?(first, previous.pending.producer_source).should be_true
    force_lower_retry_waits_for_queued_producer?(previous).should be_true
    settled_force_lower_result?(first).should be_false
    queued = @force_lower_retry_work.dup
    advance_suspended_consumer(previous, pending).should be_false
    @force_lower_retry_work.should eq(queued)
    expect_raises(ExactResultPending) { validate_recursive_struct_results }
    true
  ensure
    @force_lower_retry_driver_active = false
  end

  def __test_retain_nested_body_demand(change : Symbol) : Bool
    consumer = "RecFactory.consumer"
    producer = "RecFactory.value"
    leaf = "RecFactory.reference"
    producer_replay = __test_projection_replay(producer)
    leaf_source = __test_projection_source(leaf)
    pending = ExactResultPending.new(consumer, producer, __test_projection_source(producer), producer_replay)
    request = ForceLowerSuspendedRequest.new(pending, __test_projection_replay(consumer), false)
    child = ExactResultPending.new(producer, leaf, leaf_source, producer_requires_result: change == :needs_result)
    capture = ForceLowerReplayCapture.new(producer, nil)
    capture.binding = producer_replay
    child.consumer_capture = capture
    @force_lower_provisional_dependencies[producer] = Set{leaf}
    @force_lower_provisional_dependencies[leaf] = Set{consumer}
    @force_lower_retry_driver_active = true
    queued_source = change == :foreign_source ? __test_projection_source(producer) : leaf_source
    enqueue_force_lower_retry_work(ForceLowerRetryRequest.new(leaf, [consumer], false,
      __test_projection_replay(leaf), queued_source, false))

    return false unless retain_nested_producer_retry(request, child, producer_replay, false)
    has_equivalent_queued_force_lower_work?(request).should be_true
    has_queued_force_lower_edge_continuation?(producer, leaf).should be_true
    settled_force_lower_result?(leaf).should be_false
    true
  ensure
    @force_lower_retry_driver_active = false
  end

  private def __test_nested_projection_pending(change : Symbol)
    producer = "RecFactory.value"
    middle = "RecFactory.reference"
    leaf = "RecFactory.inferred"
    producer_replay = __test_projection_replay(producer)
    middle_replay = __test_projection_replay(middle)
    leaf_source = __test_projection_source(change == :foreign_leaf ? "RecFactory.object_type" : leaf)
    inner = ExactResultPending.new(middle, leaf, leaf_source,
      producer_requires_result: change != :body_leaf)
    middle_capture = ForceLowerReplayCapture.new(middle, nil)
    middle_capture.binding = change == :foreign_relay ? producer_replay : middle_replay
    inner.consumer_capture = middle_capture
    outer = ExactResultPending.new(producer, middle, __test_projection_source(middle),
      middle_replay, producer_pending: inner)
    producer_capture = ForceLowerReplayCapture.new(producer, nil)
    producer_capture.binding = producer_replay
    outer.consumer_capture = producer_capture
    if change == :pending_leaf
      @force_lower_provisional_dependencies[leaf] = Set{producer}
    elsif change == :pending_middle
      @force_lower_provisional_dependencies[middle] = Set{producer}
    end
    ExactResultPending.new("RecFactory.consumer", producer, __test_projection_source(producer),
      producer_replay, producer_requires_result: change != :outer_body_only, producer_pending: outer)
  end

  def __test_nested_published_projection(change : Symbol) : String?
    pending = __test_nested_projection_pending(change)
    if change == :missing_return
      @module.function_by_name(pending.producer).not_nil!.source_return_result_receipt = nil
    end
    exact_final_struct_result(pending).try { |type| get_type_name_from_ref(type) }
  end

  private def __test_projection_source(name : String)
    ForceLowerExactSourceBinding.new(@function_defs[name], @function_def_arenas[name], name)
  end

  private def __test_projection_replay(name : String, callsite : CallsiteArgs? = nil)
    source = __test_projection_source(name)
    call = callsite || CallsiteArgs.new([] of TypeRef, nil, nil, selected_target: name)
    ForceLowerReplayCallsite.new(source.source_def, source.source_arena, call,
      @type_param_map.dup, @current_namespace_override, name, exact_source_binding: source)
  end

  def __test_projection_fact(method : String, stale : Bool = false) : String?
    name = "RecFactory.#{method}"
    definition = @function_defs[name]
    arena = @function_def_arenas[name]
    source = ForceLowerExactSourceBinding.new(definition, arena, name)
    pending = ExactResultPending.new("RecFactory.consumer", name, source, producer_requires_result: true)
    function = @module.function_by_name(name) || raise "missing function #{name}"
    @force_lower_provisional_dependencies[name] = Set{"RecFactory.consumer"}
    function.source_return_result_receipt = nil if stale
    exact_final_struct_result(pending).try { |type| get_type_name_from_ref(type) }
  end

  def __test_projection_input_admitted?(literal : Bool = false, sibling_source : Bool = false) : Bool
    producer, _consumer, _request, ctx, producer_source, _consumer_source = __test_open_projection_use
    source = sibling_source ? __test_projection_source(__test_projection_method_name("sibling_value")) : producer_source
    value = Literal.new(ctx.next_id, TypeRef::BOOL, false)
    ctx.emit(value)
    ctx.mark_type_literal(value.id) if literal
    facts = call_resolution_source_argument_facts(ctx, [value.id], [TypeRef::BOOL])
    result = @module.function_by_name(producer).not_nil!.return_type
    !!recursive_struct_result_type_at_source_call(ctx, producer, result, [TypeRef::BOOL], facts, nil,
      source.source_def, source.source_def, source.source_arena, producer)
  end

  def __test_completed_reference_replay_type(change : Symbol = :current) : String?
    producer = __test_projection_method_name("reference_result_for")
    consumer = __test_projection_method_name("reference_result_consumer")
    producer_source = __test_projection_source(producer)
    consumer_source = __test_projection_source(consumer)
    producer_replay = __test_projection_replay(producer, __test_projection_bool_callsite(producer, false))
    consumer_replay = __test_projection_replay(consumer, __test_projection_bool_callsite(consumer, false))
    pending = ExactResultPending.new(consumer, producer, producer_source, producer_replay)
    request = ForceLowerSuspendedRequest.new(pending, consumer_replay, false)
    result = checked_completed_recursive_result(pending) || raise "missing checked reference result"
    result.facts.should contain({TypeRef::NIL, false})
    @deferred_struct_result_uses[{consumer, producer}] =
      DeferredStructResultUse.new(request, result.type, producer_replay, completed_result: result)
    @force_lower_replay_source_bindings[consumer] = consumer_source

    function = @module.function_by_name(consumer).not_nil!
    ctx = LoweringContext.new(function, @module, consumer_source.source_arena)
    value = Literal.new(ctx.next_id, TypeRef::BOOL, false)
    ctx.emit(value)
    ctx.mark_type_literal(value.id) if change == :wrong_kind
    facts = call_resolution_source_argument_facts(ctx, [value.id], [TypeRef::BOOL])
    hint = @module.function_by_name("RecFactory.reference").not_nil!.return_type
    selected_source = change == :wrong_source ? __test_projection_source("RecFactory.reference") : producer_source
    if change == :stale_receipt
      @module.function_by_name(producer).not_nil!.source_return_result_receipt = nil
    end

    recursive_struct_result_type_at_source_call(ctx, producer, hint, [TypeRef::BOOL], facts, nil,
      selected_source.source_def, selected_source.source_def, selected_source.source_arena,
      selected_source.source_registry_name, pinned_result: change == :pinned).try { |type| get_type_name_from_ref(type) }
  end

  def __test_projection_emission_current?(
    literal : Bool = false,
    wrong_target : Bool = false,
    wrong_result : Bool = false,
    replace_call : Bool = false,
    replace_argument : Bool = false,
    change_argument_kind : Bool = false,
    change_producer_block_slot : Bool = false,
  ) : Bool
    producer, consumer, _request, ctx, producer_source, _consumer_source = __test_open_projection_use
    value = Literal.new(ctx.next_id, TypeRef::BOOL, false)
    ctx.emit(value)
    ctx.mark_type_literal(value.id) if literal
    facts = call_resolution_source_argument_facts(ctx, [value.id], [TypeRef::BOOL])
    result = @module.function_by_name(producer).not_nil!.return_type
    admitted = recursive_struct_result_type_at_source_call(ctx, producer, result, [TypeRef::BOOL], facts, nil,
      producer_source.source_def, producer_source.source_def, producer_source.source_arena, producer)
    return false unless admitted

    use = @deferred_struct_result_uses[{consumer, producer}].not_nil!
    ticket = use.begin_emission_ticket(ctx.function)
    emitted_target = wrong_target ? __test_projection_method_name("sibling_value") : producer
    emitted_result = wrong_result ? TypeRef::INT32 : result
    call = Call.new(ctx.next_id, emitted_result, "")
    call.configure_without_receiver(emitted_target, [value.id])
    ctx.emit(call)
    ctx.register_source_value_facts(call.id, [{emitted_result, false}])
    witness = recursive_struct_result_emission_witness(ctx, producer, call, [TypeRef::BOOL], nil)
    return false unless witness
    return false unless use.discharge_emission_ticket(ticket, witness)
    use.discharge_emission_ticket(ticket, witness).should be_false

    if replace_call
      replacement = Call.new(call.id, emitted_result, "")
      replacement.configure_without_receiver(emitted_target, [value.id])
      block = ctx.function.get_block(ctx.current_block_id)
      index = block.instructions.index! { |instruction| instruction.same?(call) }
      block.replace(index, replacement)
    end
    if replace_argument
      replacement = Literal.new(value.id, TypeRef::BOOL, false)
      block = ctx.function.get_block(ctx.current_block_id)
      index = block.instructions.index! { |instruction| instruction.same?(value) }
      block.replace(index, replacement)
    end
    ctx.mark_type_literal(value.id) if change_argument_kind
    if change_producer_block_slot
      target = @module.function_by_name(producer).not_nil!
      parameter = target.params.last
      target.set_block_param_type(parameter.id, parameter.type)
    end
    recursive_struct_result_emission_witness_current?(use, witness)
  end

  def __test_projection_two_emission_tickets?(omit_second : Bool = false) : Bool
    producer, consumer, _request, ctx, _producer_source, _consumer_source = __test_open_projection_use
    use = @deferred_struct_result_uses[{consumer, producer}].not_nil!
    2.times do |index|
      ticket = use.begin_emission_ticket(ctx.function)
      next if omit_second && index == 1

      value = Literal.new(ctx.next_id, TypeRef::BOOL, false)
      ctx.emit(value)
      call = Call.new(ctx.next_id, @module.function_by_name(producer).not_nil!.return_type, "")
      call.configure_without_receiver(producer, [value.id])
      ctx.emit(call)
      ctx.register_source_value_facts(call.id, [{call.type, false}])
      witness = recursive_struct_result_emission_witness(ctx, producer, call, [TypeRef::BOOL], nil) || return false
      return false unless use.discharge_emission_ticket(ticket, witness)
    end
    use.emission_obligations_complete?
  end

  def __test_projection_ticket_reset? : Bool
    producer, consumer, _request, ctx, _producer_source, _consumer_source = __test_open_projection_use
    use = @deferred_struct_result_uses[{consumer, producer}].not_nil!
    obsolete_ticket = use.begin_emission_ticket(ctx.function)
    use.retire_function_body(ctx.function)
    current_ticket = use.begin_emission_ticket(ctx.function)
    value = Literal.new(ctx.next_id, TypeRef::BOOL, false)
    ctx.emit(value)
    call = Call.new(ctx.next_id, @module.function_by_name(producer).not_nil!.return_type, "")
    call.configure_without_receiver(producer, [value.id])
    ctx.emit(call)
    ctx.register_source_value_facts(call.id, [{call.type, false}])
    witness = recursive_struct_result_emission_witness(ctx, producer, call, [TypeRef::BOOL], nil) || return false
    use.discharge_emission_ticket(obsolete_ticket, witness).should be_false
    use.discharge_emission_ticket(current_ticket, witness) && use.emission_obligations_complete?
  end

  def __test_retired_physical_ticket_rejects_replacement? : Bool
    producer, consumer, _request, old_ctx, _producer_source, _consumer_source = __test_open_projection_use
    use = @deferred_struct_result_uses[{consumer, producer}].not_nil!
    old_function = old_ctx.function
    old_ticket = use.begin_emission_ticket(old_function)
    foreign_ticket = use.begin_emission_ticket(old_function)

    old_value = Literal.new(old_ctx.next_id, TypeRef::BOOL, false)
    old_ctx.emit(old_value)
    old_call = Call.new(old_ctx.next_id, use.expected, "")
    old_call.configure_without_receiver(producer, [old_value.id])
    old_ctx.emit(old_call)
    old_ctx.register_source_value_facts(old_call.id, [{use.expected, false}])
    old_witness = recursive_struct_result_emission_witness(old_ctx, producer, old_call, [TypeRef::BOOL], nil) || return false

    foreign = Function.new(old_function.id + 1_u32, consumer, old_function.return_type)
    old_function.params.each do |parameter|
      foreign.add_param(parameter.name, parameter.type, parameter.is_block)
    end
    foreign_ctx = LoweringContext.new(foreign, @module, @arena)
    foreign_value_id = foreign_ctx.next_id
    while foreign_value_id < old_value.id
      foreign_value_id = foreign_ctx.next_id
    end
    return false unless foreign_value_id == old_value.id
    foreign_value = Literal.new(foreign_value_id, TypeRef::BOOL, false)
    foreign_ctx.emit(foreign_value)
    foreign_call = Call.new(foreign_ctx.next_id, use.expected, "")
    foreign_call.configure_without_receiver(producer, [foreign_value.id])
    foreign_ctx.emit(foreign_call)
    foreign_ctx.register_source_value_facts(foreign_call.id, [{use.expected, false}])
    foreign_witness = recursive_struct_result_emission_witness(foreign_ctx, producer, foreign_call, [TypeRef::BOOL], nil) || return false

    old_function.same?(foreign).should be_false
    old_call.id.should eq(foreign_call.id)
    old_value.id.should eq(foreign_value.id)
    old_witness.function.same?(old_function).should be_true
    foreign_witness.function.same?(foreign).should be_true
    use.discharge_emission_ticket(foreign_ticket, foreign_witness).should be_false
    use.discharge_emission_ticket(old_ticket, old_witness).should be_true

    return false unless remove_hir_function(consumer)
    use.emissions.empty?.should be_true
    replacement = @module.create_function(consumer, old_function.return_type)
    old_function.params.each do |parameter|
      replacement.add_param(parameter.name, parameter.type, parameter.is_block)
    end
    new_ctx = LoweringContext.new(replacement, @module, @arena)
    new_value_id = new_ctx.next_id
    while new_value_id < old_value.id
      new_value_id = new_ctx.next_id
    end
    return false unless new_value_id == old_value.id
    new_value = Literal.new(new_value_id, TypeRef::BOOL, false)
    new_ctx.emit(new_value)
    new_call = Call.new(new_ctx.next_id, use.expected, "")
    new_call.configure_without_receiver(producer, [new_value.id])
    new_ctx.emit(new_call)
    new_ctx.register_source_value_facts(new_call.id, [{use.expected, false}])
    new_witness = recursive_struct_result_emission_witness(new_ctx, producer, new_call, [TypeRef::BOOL], nil) || return false

    old_function.same?(replacement).should be_false
    old_call.id.should eq(new_call.id)
    old_value.id.should eq(new_value.id)
    new_witness.function.same?(replacement).should be_true
    use.discharge_emission_ticket(old_ticket, new_witness).should be_false

    new_ticket = use.begin_emission_ticket(replacement)
    return false unless use.discharge_emission_ticket(new_ticket, new_witness)
    use.emission_obligations_complete? && recursive_struct_result_emission_witness_current?(use, new_witness)
  end

  def __test_unrelated_retirement_preserves_physical_ticket? : Bool
    producer, consumer, _request, ctx, _producer_source, _consumer_source = __test_open_projection_use
    use = @deferred_struct_result_uses[{consumer, producer}].not_nil!
    ticket = use.begin_emission_ticket(ctx.function)
    unrelated_name = "RecFactory.unrelated_retirement_probe"
    unrelated = @module.create_function(unrelated_name, TypeRef::VOID)
    return false unless remove_hir_function(unrelated_name)
    return false unless use.emissions.size == 1

    value = Literal.new(ctx.next_id, TypeRef::BOOL, false)
    ctx.emit(value)
    call = Call.new(ctx.next_id, use.expected, "")
    call.configure_without_receiver(producer, [value.id])
    ctx.emit(call)
    ctx.register_source_value_facts(call.id, [{use.expected, false}])
    witness = recursive_struct_result_emission_witness(ctx, producer, call, [TypeRef::BOOL], nil) || return false
    unrelated.same?(ctx.function).should be_false
    use.discharge_emission_ticket(ticket, witness) && use.emission_obligations_complete?
  end

  def __test_nested_generated_proc_projection?(change : Symbol = :current) : Bool
    producer, consumer, request, parent_ctx, producer_source, consumer_source = __test_open_projection_use
    previous_current = @force_lower_current_replay_capture
    previous_active = @force_lower_active_replay_captures[consumer]?
    capture = ForceLowerReplayCapture.new(consumer, nil)
    capture.binding = request.replay_callsite
    capture.source = consumer_source
    request.pending.consumer_capture = capture
    @force_lower_active_replay_captures[consumer] = capture
    @force_lower_current_replay_capture = capture

    child_name = "__crystal_block_proc_projection_owner_probe"
    child = @module.create_function(child_name, TypeRef::VOID)
    child_ctx = if change == :unregistered
                  LoweringContext.new(child, @module, consumer_source.source_arena,
                    source_result_replay_parent: parent_ctx)
                else
                  owned_source_result_proc_context(parent_ctx, child, consumer_source.source_arena)
                end
    value = Literal.new(child_ctx.next_id, TypeRef::BOOL, false)
    child_ctx.emit(value)
    facts = call_resolution_source_argument_facts(child_ctx, [value.id], [TypeRef::BOOL])
    result = @module.function_by_name(producer).not_nil!.return_type
    admitted = recursive_struct_result_type_at_source_call(child_ctx, producer, result, [TypeRef::BOOL], facts, nil,
      producer_source.source_def, producer_source.source_def, producer_source.source_arena,
      producer_source.source_registry_name)

    if change == :unregistered
      return live_source_result_replay_owner(child_ctx).nil? && !admitted
    end

    if change == :replaced
      return false unless admitted && remove_hir_function(child_name)
      replacement = @module.create_function(child_name, TypeRef::VOID)
      return !replacement.same?(child) && live_source_result_replay_owner(child_ctx).nil? &&
             !recursive_struct_result_type_at_source_call(child_ctx, producer, result, [TypeRef::BOOL], facts, nil,
               producer_source.source_def, producer_source.source_def, producer_source.source_arena,
               producer_source.source_registry_name)
    end

    return false unless admitted &&
                        live_source_result_replay_owner(child_ctx).try { |owner| owner.same?(parent_ctx.function) }
    sibling_source = __test_projection_source(__test_projection_method_name("sibling_value"))
    foreign_source_admitted = recursive_struct_result_type_at_source_call(child_ctx, producer, result,
      [TypeRef::BOOL], facts, nil, sibling_source.source_def, producer_source.source_def,
      sibling_source.source_arena, sibling_source.source_registry_name)
    return false if foreign_source_admitted

    use = @deferred_struct_result_uses[{consumer, producer}].not_nil!
    ticket = begin_recursive_struct_result_emission!(child_ctx, producer, true).not_nil!
    return false unless ticket.owner.same?(child)
    call = Call.new(child_ctx.next_id, result, "")
    call.configure_without_receiver(producer, [value.id])
    child_ctx.emit(call)
    child_ctx.register_source_value_facts(call.id, [{result, false}])
    witness = recursive_struct_result_emission_witness(child_ctx, producer, call, [TypeRef::BOOL], nil) || return false
    return false unless use.discharge_emission_ticket(ticket, witness) &&
                        recursive_struct_result_emission_witness_current?(use, witness)

    if change == :mutated_operand
      block = child.get_block(child_ctx.current_block_id)
      index = block.instructions.index! { |instruction| instruction.same?(value) }
      block.replace(index, Literal.new(value.id, TypeRef::BOOL, false))
      return !recursive_struct_result_emission_witness_current?(use, witness)
    end
    true
  ensure
    @force_lower_current_replay_capture = previous_current
    if consumer
      if previous_active
        @force_lower_active_replay_captures[consumer] = previous_active
      else
        @force_lower_active_replay_captures.delete(consumer)
      end
    end
  end

  def __test_parent_abort_retires_nested_proc_bodies? : Bool
    producer, consumer, request, parent_ctx, producer_source, consumer_source = __test_open_projection_use
    previous_current = @force_lower_current_replay_capture
    previous_active = @force_lower_active_replay_captures[consumer]?
    capture = ForceLowerReplayCapture.new(consumer, nil)
    capture.binding = request.replay_callsite
    capture.source = consumer_source
    request.pending.consumer_capture = capture
    @force_lower_active_replay_captures[consumer] = capture
    @force_lower_current_replay_capture = capture

    first_name = "__crystal_block_proc_projection_parent_abort"
    nested_name = "__crystal_block_proc_projection_nested_abort"
    first = @module.create_function(first_name, TypeRef::VOID)
    first_ctx = owned_source_result_proc_context(parent_ctx, first, consumer_source.source_arena)
    nested = @module.create_function(nested_name, TypeRef::VOID)
    nested_ctx = owned_source_result_proc_context(first_ctx, nested, consumer_source.source_arena)
    nested_value = Literal.new(nested_ctx.next_id, TypeRef::BOOL, false)
    nested_ctx.emit(nested_value)
    nested_facts = call_resolution_source_argument_facts(nested_ctx, [nested_value.id], [TypeRef::BOOL])
    use = @deferred_struct_result_uses[{consumer, producer}].not_nil!
    first_ticket = begin_recursive_struct_result_emission!(first_ctx, producer, true).not_nil!
    nested_ticket = begin_recursive_struct_result_emission!(nested_ctx, producer, true).not_nil!
    return false unless first_ticket.owner.same?(first) && nested_ticket.owner.same?(nested) &&
                        use.emissions.size == 2

    unrelated_name = "RecFactory.unrelated_proc_abort_probe"
    unrelated = @module.create_function(unrelated_name, TypeRef::BOOL)
    unrelated_ctx = LoweringContext.new(unrelated, @module, @arena)
    value = Literal.new(unrelated_ctx.next_id, TypeRef::BOOL, false)
    unrelated_ctx.emit(value)
    unrelated_ctx.terminate(Return.new(value.id))

    return false unless remove_hir_function(consumer)
    return false unless @module.function_by_name(first_name).nil? && @module.function_by_name(nested_name).nil? &&
                        use.emissions.empty?

    replacement_parent = @module.create_function(consumer, parent_ctx.function.return_type)
    stale_child_name = "__crystal_block_proc_after_parent_abort"
    stale_child = @module.create_function(stale_child_name, TypeRef::VOID)
    stale_ctx = owned_source_result_proc_context(parent_ctx, stale_child, consumer_source.source_arena)
    stale_admitted = recursive_struct_result_type_at_source_call(stale_ctx, producer,
      @module.function_by_name(producer).not_nil!.return_type, [TypeRef::BOOL], nested_facts, nil,
      producer_source.source_def, producer_source.source_def, producer_source.source_arena,
      producer_source.source_registry_name)
    !replacement_parent.same?(parent_ctx.function) &&
      live_source_result_replay_owner(nested_ctx).nil? && live_source_result_replay_owner(stale_ctx).nil? &&
      !stale_admitted && @module.function_by_name(consumer).try(&.same?(replacement_parent)) == true &&
      @module.function_by_name(unrelated_name).try(&.same?(unrelated)) == true &&
      @module.has_function_with_body?(unrelated_name) && use.emissions.empty?
  ensure
    @force_lower_current_replay_capture = previous_current
    if consumer
      if previous_active
        @force_lower_active_replay_captures[consumer] = previous_active
      else
        @force_lower_active_replay_captures.delete(consumer)
      end
    end
  end

  def __test_instance_projection_emission_current?(
    replace_receiver : Bool = false,
    change_receiver_kind : Bool = false,
  ) : Bool
    producer, consumer, _request, ctx, _producer_source, _consumer_source = __test_open_projection_use("RecClass")
    self_param = ctx.function.params.first? || return false
    return false unless self_param.name == "self"
    ctx.register_type(self_param.id, self_param.type)
    receiver = Copy.new(ctx.next_id, self_param.type, self_param.id)
    ctx.emit(receiver)
    value = Literal.new(ctx.next_id, TypeRef::BOOL, false)
    ctx.emit(value)
    result = @module.function_by_name(producer).not_nil!.return_type
    use = @deferred_struct_result_uses[{consumer, producer}].not_nil!
    ticket = use.begin_emission_ticket(ctx.function)
    call = Call.with_receiver(ctx.next_id, result, receiver.id, producer, [value.id])
    call.args.should eq([value.id])
    call.args.includes?(receiver.id).should be_false
    ctx.emit(call)
    ctx.register_source_value_facts(call.id, [{result, false}])
    witness = recursive_struct_result_emission_witness(ctx, producer, call, [TypeRef::BOOL], receiver.id) || return false
    return false unless use.discharge_emission_ticket(ticket, witness)

    if replace_receiver
      replacement = Copy.new(receiver.id, self_param.type, self_param.id)
      block = ctx.function.get_block(ctx.current_block_id)
      index = block.instructions.index! { |instruction| instruction.same?(receiver) }
      block.replace(index, replacement)
    end
    ctx.mark_type_literal(receiver.id) if change_receiver_kind
    recursive_struct_result_emission_witness_current?(use, witness)
  end

  def __test_nilary_projection_emission? : Bool
    producer, consumer, _request, ctx, _producer_source, _consumer_source = __test_open_projection_use(nilary: true)
    result = @module.function_by_name(producer).not_nil!.return_type
    use = @deferred_struct_result_uses[{consumer, producer}]
    call = Call.without_receiver(ctx.next_id, result, producer, [] of ValueId)
    ctx.emit(call)
    ctx.register_source_value_facts(call.id, [{result, false}])
    witness = recursive_struct_result_emission_witness(ctx, producer, call, [] of TypeRef, nil) || return false
    recursive_struct_result_emission_witness_current?(use, witness)
  end

  def __test_nilary_projection_accepts_extra_fact? : Bool
    callsite = CallsiteArgs.new([] of TypeRef, nil, nil)
    facts = [SourceCallArgument.new(TypeRef::BOOL, false).as(SourceCallArgument?)]
    recursive_struct_result_argument_facts_match?(callsite, [] of TypeRef, facts)
  end

  def __test_queued_struct_input?(change : Symbol) : Bool
    name = __test_projection_method_name("value_for")
    source = __test_projection_source(name)
    replay = __test_projection_replay(name, __test_projection_bool_callsite(name, false))
    @force_lower_retry_work.clear
    unless change == :missing
      @force_lower_retry_work << ForceLowerRetryRequest.new(name, [] of String, false, replay, source, true)
    end
    if change == :conflicting_argument
      first_class = __test_projection_replay(name, __test_projection_bool_callsite(name, true))
      @force_lower_retry_work << ForceLowerRetryRequest.new(name, [] of String, false, first_class, source, true)
    end
    if change == :entry_namespace
      return with_namespace_override_or_clear("RecClass") { !live_force_lower_callsite_for(name, source).nil? }
    end
    if change == :source
      source = __test_projection_source(__test_projection_method_name("sibling_value"))
    end
    !live_force_lower_callsite_for(name, source).nil?
  end

  def __test_ordinary_queued_owner_recovery?(change : Symbol = :unchanged, *, fixed_callback : Bool = false) : Bool
    prior_driver = @force_lower_retry_driver_active
    method = fixed_callback ? "fixed_retry_callback" : "value_for"
    name = __test_projection_method_name(method)
    source = __test_projection_source(name)
    callsite = if fixed_callback
                 input = change == :incompatible_callback_input ? TypeRef::BOOL : TypeRef::INT32
                 kind = change == :callback_class_object
                 CallsiteArgs.new([input], [kind], nil, has_block: true)
               else
                 __test_ordinary_projection_callsite
               end
    replay = ForceLowerReplayCallsite.new(
      source.source_def,
      source.source_arena,
      callsite,
      @type_param_map.dup,
      @current_namespace_override,
      source.source_registry_name,
      exact_source_binding: source,
    )
    @force_lower_retry_work.clear
    @force_lower_retry_work << ForceLowerRetryRequest.new(name, [] of String, false, replay, source, true)

    case change
    when :registered_definition
      original = @function_defs[name]
      replacement = @function_defs.values.find { |candidate| !candidate.same?(original) } || return false
      @function_defs[name] = replacement
      begin
        return live_force_lower_callsite_for(name, source).nil?
      ensure
        @function_defs[name] = original
      end
    when :registered_arena
      original = @function_def_arenas[name]
      replacement = Adamas::Compiler::Frontend::AstArena.new
      @function_def_arenas[name] = replacement
      begin
        return live_force_lower_callsite_for(name, source).nil?
      ensure
        @function_def_arenas[name] = original
      end
    when :entry_namespace
      return with_namespace_override_or_clear("RecClass") do
        live_force_lower_callsite_for(name, source).nil?
      end
    when :entry_type_param_map
      prior = @type_param_map.dup
      @type_param_map.clear
      @type_param_map["OwnerProbe"] = "RecToken"
      begin
        return live_force_lower_callsite_for(name, source).nil?
      ensure
        @type_param_map.clear
        prior.each { |key, value| @type_param_map[key] = value }
      end
    when :incompatible_callback_input, :callback_class_object
      live_force_lower_callsite_for(name, source).nil?
    when :foreign_yield_frame
      @inline_yield_name_stack << "foreign_yield"
      begin
        live_force_lower_callsite_for(name, source).nil?
      ensure
        @inline_yield_name_stack.pop
      end
    else
      retained = live_force_lower_callsite_for(name, source) || return false
      return false unless same_force_lower_replay_callsite?(retained, replay)
      return true unless fixed_callback

      callback_type = ordinary_fixed_callback_type(name, source, callsite) || return false
      remove_hir_function(name).should be_true
      clear_function_state(name)
      @pending_arg_types.clear
      @force_lower_retry_driver_active = true
      capture = ForceLowerReplayCapture.new(name, nil)
      lower_function_if_needed_profiled(name, __LINE__, capture)
      block_param = @module.function_by_name(name).try(&.params.last?) || return false
      block_param.is_block.should be_true
      block_param.type.should eq(callback_type)
      same_force_lower_replay_callsite?(capture.binding, replay)
    end
  ensure
    @force_lower_retry_work.clear
    @force_lower_retry_driver_active = prior_driver || false
  end

  def __test_source_replay_callback_scope : Nil
    name = __test_projection_method_name("value_for", "RecClass")
    source = __test_projection_source(name)
    ordinary = __test_ordinary_projection_callsite
    entries = {
      "T" => "RecToken",
      "__block_return__" => "String",
      "__yield_call_abi__" => "Proc(String)",
    }
    force_lower_replay_entry_type_params(name, source, ordinary, entries).should eq({"T" => "RecToken"})
    entries.size.should eq(3)

    callback = CallsiteArgs.new([TypeRef::BOOL], [false], nil, has_block: true)
    force_lower_replay_entry_type_params(name, source, callback, entries).should eq(entries)
    static_name = __test_projection_method_name("value_for")
    static_source = __test_projection_source(static_name)
    force_lower_replay_entry_type_params(static_name, static_source, ordinary, entries).should eq(entries)
  end

  def __test_ordinary_recovery_callsite_kinds : Tuple(Bool, Bool, Bool, Bool)
    name = __test_projection_method_name("value_for")
    source = __test_projection_source(name)
    type = TypeRef::BOOL
    instance_fact = SourceCallArgument.new(type, false)
    class_fact = SourceCallArgument.new(type, true)
    instance = CallsiteArgs.new(
      [type], [false], nil,
      source_argument_facts: [instance_fact.as(SourceCallArgument?)],
    )
    class_object = CallsiteArgs.new(
      [type], [true], nil,
      source_argument_facts: [class_fact.as(SourceCallArgument?)],
    )
    unknown_kind = CallsiteArgs.new([type], nil, nil)
    callback = CallsiteArgs.new(
      [type], [false], nil, has_block: true,
      source_argument_facts: [instance_fact.as(SourceCallArgument?)],
    )
    {
      ordinary_recursive_source_callsite?(name, source, instance),
      ordinary_recursive_source_callsite?(name, source, class_object),
      ordinary_recursive_source_callsite?(name, source, unknown_kind),
      ordinary_recursive_source_callsite?(name, source, callback),
    }
  end

  def __test_fixed_callback_replay(change : Symbol = :valid) : Tuple(Bool, Bool, Bool)
    producer = ""
    previous_capture = @force_lower_current_replay_capture
    old_definition = nil.as(Adamas::Compiler::Frontend::DefNode?)
    old_arena = nil.as(Adamas::Compiler::Frontend::ArenaLike?)
    consumer = __test_projection_method_name("consumer_for")
    producer = __test_projection_method_name(change == :open_callback ? "open_callback" : "fixed_callback")
    old_definition = @function_defs[producer]?
    old_arena = @function_def_arenas[producer]?
    source = __test_projection_source(producer)
    type = change == :incompatible_input ? TypeRef::INT32 : TypeRef::BOOL
    fact_type = change == :mismatched_fact ? TypeRef::INT32 : type
    fact = SourceCallArgument.new(fact_type, false)
    callsite = case change
               when :unknown_operand
                 CallsiteArgs.new([type], nil, nil, has_block: true)
               when :mismatched_fact
                 CallsiteArgs.new([type], [false], nil, has_block: true,
                   source_argument_facts: [fact.as(SourceCallArgument?)])
               when :no_block
                 CallsiteArgs.new([type], [false], nil,
                   source_argument_facts: [fact.as(SourceCallArgument?)])
               when :named_arguments
                 CallsiteArgs.new([type], [false], nil, has_block: true, has_named_args: true,
                   source_argument_facts: [fact.as(SourceCallArgument?)])
               else
                 CallsiteArgs.new([type], [false], nil, has_block: true,
                   source_argument_facts: [fact.as(SourceCallArgument?)])
               end
    function = @module.function_by_name(consumer) || return {false, false, false}
    ctx = LoweringContext.new(function, @module, source.source_arena)
    ctx.__test_register_existing_hir_body
    replay = __test_projection_replay(consumer, __test_ordinary_projection_callsite)
    capture = ForceLowerReplayCapture.new(consumer, nil)
    capture.binding = replay
    capture.source = __test_projection_source(consumer)

    case change
    when :stale_definition
      replacement = @function_defs.values.find { |candidate| !candidate.same?(source.source_def) } || return {false, false, false}
      @function_defs[producer] = replacement
    when :stale_arena
      @function_def_arenas[producer] = Adamas::Compiler::Frontend::AstArena.new
    end

    value = if type == TypeRef::BOOL
              Literal.new(ctx.next_id, type, false)
            else
              Literal.new(ctx.next_id, type, 1_i64)
            end
    ctx.emit(value)
    @force_lower_current_replay_capture = capture
    observed = observed_force_lower_source_call(ctx, producer, callsite,
      source.source_def, source.source_arena, source.source_registry_name,
      materialized_arguments: [value.id],
      positional_argument_facts: call_resolution_source_argument_facts(ctx, [value.id], [type]),
      retain_fixed_callback: true)
    return {false, false, false} unless observed

    observed_name, observed_replay = observed
    exact = observed_name == producer && observed_replay.source_def.same?(source.source_def) &&
            observed_replay.source_arena.same?(source.source_arena) &&
            observed_replay.source_registry_name == source.source_registry_name &&
            observed_replay.exact_source_binding.try do |binding|
              same_force_lower_exact_source_binding?(binding, source)
            end == true && observed_replay.callsite == callsite

    # A callback-bearing source call can carry replay evidence, but its actual
    # block operand must never become a recursive struct-result projection.
    projection_blocked = recursive_struct_result_callsite_argument_facts(observed_replay.callsite).nil?
    {true, exact, projection_blocked}
  ensure
    @force_lower_current_replay_capture = previous_capture
    @function_defs[producer] = old_definition if producer && old_definition
    @function_def_arenas[producer] = old_arena if producer && old_arena
  end

  def __test_recursive_producer_callsite_consensus(change : Symbol = :unchanged) : Bool
    name = __test_projection_method_name("value_for")
    source = __test_projection_source(name)
    flags = change == :absent_kind ? nil : [false]
    plain = CallsiteArgs.new([TypeRef::BOOL], flags, nil)
    kind = change == :class_object
    evidence_type = change == :other_type ? TypeRef::INT32 : TypeRef::BOOL
    fact = SourceCallArgument.new(evidence_type, kind)
    rich = CallsiteArgs.new([TypeRef::BOOL], [kind], nil,
      source_argument_facts: [fact.as(SourceCallArgument?)])
    first = __test_projection_replay(name, plain)
    second = if change == :other_namespace
               with_namespace_override_or_clear("RecClass") { __test_projection_replay(name, rich) }
             else
               __test_projection_replay(name, rich)
             end
    first, second = second, first if change == :reverse
    pending = ExactResultPending.new("RecFactory.consumer", name, source, first)
    @force_lower_retry_work.clear
    @force_lower_retry_work << ForceLowerRetryRequest.new(name, [] of String, false, second, source, true)
    chosen = recursive_struct_result_producer_replay(pending)
    if change == :unchanged || change == :reverse
      chosen.try(&.callsite.source_argument_facts) == rich.source_argument_facts
    else
      chosen.nil?
    end
  ensure
    @force_lower_retry_work.clear
  end

  def __test_suspended_constant_return?(change : Symbol, *, nested : Bool = false) : Bool
    name = "RecFactory.value"
    source = __test_projection_source(name)
    replay = __test_projection_replay(name)
    original = @module.function_by_name(name).not_nil!
    type = original.return_type
    partial = Function.new(original.id, name, type)
    ctx = LoweringContext.new(partial, @module, source.source_arena)
    block = ctx.get_block(ctx.current_block_id)
    if change == :unreachable
      ctx.switch_to_block(ctx.create_block)
      block = ctx.get_block(ctx.current_block_id)
    end
    read = ClassVarGet.new(ctx.next_id, type, "RecFactory", "BASE")
    ctx.emit(read)
    facts = [{type, false}]
    ctx.register_source_value_facts(read.id, facts)
    @constant_types["RecFactory::BASE"] = type
    @constant_source_value_facts["RecFactory::BASE"] = facts
    returned = Return.new(read.id)
    ctx.terminate(returned)
    body = ForceLowerActiveBody.new(partial, source.source_def, source.source_arena,
      [] of TypeRef, [] of String, type)
    anchor = PartialRecursiveReturn.new(replay, ctx, body, PartialExactInstanceReturn.new(block, returned, read))
    pending = nested ? __test_nested_projection_pending(change) : ExactResultPending.new("RecFactory.consumer", name, source)

    case change
    when :replaced_read
      block.replace(0, ClassVarGet.new(read.id, type, read.class_name, read.var_name))
    when :replaced_return
      ctx.terminate(Return.new(read.id))
    when :missing_constant
      @constant_types.delete("RecFactory::BASE")
    when :changed_kind
      @constant_source_value_facts["RecFactory::BASE"] = [{type, true}]
    when :changed_operand
      ctx.register_source_value_facts(read.id, [{type, true}])
    when :changed_replay_source
      other = __test_projection_replay("RecFactory.reference")
      anchor = PartialRecursiveReturn.new(other, ctx, body, PartialExactInstanceReturn.new(block, returned, read))
    when :materialize_producer
      consumer = pending.consumer
      pending = ExactResultPending.new(consumer, name, source, replay)
      request = ForceLowerSuspendedRequest.new(pending, __test_projection_replay(consumer), false)
      @deferred_struct_result_uses[{consumer, name}] = DeferredStructResultUse.new(request, type, replay, anchor)
      remove_hir_function(name).should be_true
      clear_function_state(name)
      @pending_arg_types.delete(name)
      recursive_struct_result_available?(request).should be_true
      ready_suspended_source_producer?(request).should be_true
      resume_suspended_exact_result(request, producer_only: true).should be_true
      return settled_force_lower_result?(name)
    end
    !checked_partial_struct_result(pending, anchor).nil?
  end

  def __test_suspended_checked_call_return?(change : Symbol) : Bool
    name = "RecFactory.value"
    producer = __test_projection_method_name("value_for")
    source = __test_projection_source(name)
    replay = __test_projection_replay(name)
    original = @module.function_by_name(name).not_nil!
    type = original.return_type
    partial = Function.new(original.id, name, type)
    ctx = LoweringContext.new(partial, @module, source.source_arena)
    ctx.switch_to_block(ctx.create_block) if change == :unreachable
    block = ctx.get_block(ctx.current_block_id)

    operand = Literal.new(ctx.next_id, TypeRef::BOOL, false)
    ctx.emit(operand)
    other = Literal.new(ctx.next_id, TypeRef::BOOL, true)
    ctx.emit(other)
    call = Call.new(ctx.next_id, type, "")
    call.configure_without_receiver(producer, [operand.id], change == :virtual)
    ctx.emit(call)
    ctx.register_source_value_facts(call.id, [{type, false}])
    returned = Return.new(call.id)
    ctx.terminate(returned)
    result = suspended_return_call_result(ctx, call) || return false
    body = ForceLowerActiveBody.new(partial, source.source_def, source.source_arena,
      [] of TypeRef, [] of String, type)
    anchor = PartialRecursiveReturn.new(replay, ctx, body, PartialExactInstanceReturn.new(block, returned, call, result))

    case change
    when :different_operand
      call.configure_without_receiver(producer, [other.id])
    when :replaced_operand
      block.replace(0, Literal.new(operand.id, TypeRef::BOOL, false))
    when :stale_receipt
      @module.function_by_name(producer).not_nil!.source_return_result_receipt = nil
    when :provisional
      @force_lower_provisional_dependencies[producer] = Set{"RecFactory.consumer"}
    when :changed_kind
      ctx.register_source_value_facts(call.id, [{type, true}])
    when :different_target
      call.configure_without_receiver(__test_projection_method_name("sibling_value"), [operand.id])
    end
    pending = ExactResultPending.new("RecFactory.consumer", name, source)
    !checked_partial_struct_result(pending, anchor).nil?
  end

  def __test_suspended_tagged_struct_return?(change : Symbol) : Bool
    name = __test_projection_method_name("nullable_wide")
    source = __test_projection_source(name)
    replay = __test_projection_replay(name, __test_projection_bool_callsite(name, false))
    original = @module.function_by_name(name).not_nil!
    type = original.return_type
    function = Function.new(original.id, name, type)
    function.add_param("flag", TypeRef::BOOL)
    ctx = LoweringContext.new(function, @module, source.source_arena)
    ctx.source_declared_return_contract = recursive_declared_result_contract(name, source, "WideRecToken?")
    present = ctx.create_block
    absent = ctx.create_block
    ctx.terminate(Branch.new(function.params.first.id, present, absent))
    body = ForceLowerActiveBody.new(function, source.source_def, source.source_arena,
      [TypeRef::BOOL], ["flag"], type)

    ctx.switch_to_block(absent)
    null = Literal.new(ctx.next_id, TypeRef::NIL, nil)
    ctx.emit(null)
    nil_tag = strict_union_member_variant_id(type, null.type)
    wrapped_nil = UnionWrap.new(ctx.next_id, type, null.id, nil_tag)
    ctx.emit(wrapped_nil)
    ctx.terminate(Return.new(wrapped_nil.id)) unless change == :one_arm

    ctx.switch_to_block(present)
    leaf = @module.function_by_name("RecFactory.wide_return").not_nil!
    call = Call.new(ctx.next_id, leaf.return_type, "")
    call.configure_without_receiver(leaf.name, [] of ValueId)
    ctx.emit(call)
    ctx.register_source_value_facts(call.id, [{call.type, false}])
    payload_tag = strict_union_member_variant_id(type, call.type)
    payload_tag.should_not eq(nil_tag)
    wrap = UnionWrap.new(ctx.next_id, type, call.id, change == :wrong_tag ? nil_tag : payload_tag)
    ctx.emit(wrap)
    ctx.terminate(Return.new(wrap.id))
    contract = recursive_nullable_struct_result_contract(ctx, type).not_nil!
    contract.descriptor.total_size.should be > 8
    recursive_nullable_struct_return_tags_current?(function, contract).should eq(change != :wrong_tag)
    anchor = suspended_nullable_struct_return(ctx, replay, body) || return false

    case change
    when :stale_receipt
      leaf.source_return_result_receipt = nil
    when :changed_kind
      ctx.register_source_value_facts(call.id, [{call.type, true}])
    when :replaced_wrap
      ctx.get_block(present).replace(1, UnionWrap.new(wrap.id, type, call.id, payload_tag))
    when :replaced_return
      ctx.terminate(Return.new(wrap.id))
    end
    pending = ExactResultPending.new("RecFactory.consumer", name, source)
    !checked_partial_struct_result(pending, anchor).nil?
  end

  def __test_final_tagged_struct_call?(change : Symbol) : Bool
    name = __test_projection_method_name("nullable_wide")
    target = @module.function_by_name(name).not_nil!
    type = target.return_type
    source = __test_projection_source(name)
    function = Function.new(target.id, "tagged_caller", type)
    ctx = LoweringContext.new(function, @module, source.source_arena)
    ctx.source_declared_return_contract = recursive_declared_result_contract(name, source, "WideRecToken?")
    contract = recursive_nullable_struct_result_contract(ctx, type).not_nil!
    arg = Literal.new(ctx.next_id, change == :wrong_argument ? TypeRef::INT32 : TypeRef::BOOL, false)
    ctx.emit(arg)
    call = Call.new(ctx.next_id, type, "")
    call.configure_without_receiver(change == :foreign_call ? "foreign_nullable_wide" : name, [arg.id])
    ctx.emit(call)
    ctx.terminate(Return.new(call.id))
    target.source_return_result_receipt = nil if change == :stale_body
    recursive_nullable_struct_return_tags_current?(function, contract)
  end

  def __test_inferred_formal_partial_projection(change : Symbol = :current) : Tuple(Bool, Bool, Bool)
    name = __test_projection_method_name(
      change == :missing_restriction ? "inferred_formal_unrestricted" : "inferred_formal_value",
    )
    source = __test_projection_source(name)
    original = @module.function_by_name(name).not_nil!
    remove_hir_function(name).should be_true
    function = @module.create_function(name, original.return_type)
    function.add_param("flag", TypeRef::BOOL)

    callsite = case change
               when :unknown_kind
                 CallsiteArgs.new([TypeRef::BOOL], nil, nil)
               when :class_object
                 fact = SourceCallArgument.new(TypeRef::BOOL, true)
                 CallsiteArgs.new([TypeRef::BOOL], [true], nil,
                   source_argument_facts: [fact.as(SourceCallArgument?)])
               else
                 __test_ordinary_projection_callsite
               end
    callsite.types.should eq([TypeRef::BOOL])
    replay = __test_projection_replay(name, callsite)
    capture = ForceLowerReplayCapture.new(name, nil)
    capture.binding = replay
    @force_lower_active_replay_captures[name] = capture
    @force_lower_replay_source_bindings[name] = source
    set_function_state(name, FunctionLoweringState::InProgress)

    ctx = LoweringContext.new(function, @module, source.source_arena)
    if change != :missing_restriction
      ctx.source_declared_return_contract = recursive_declared_result_contract(name, source, "RecToken")
    else
      ctx.source_declared_return_contract.should be_nil
    end
    parameter = function.params.first
    parameter_type = change == :different_actual ? TypeRef::INT32 : TypeRef::BOOL
    ctx.register_type(parameter.id, parameter_type)
    ctx.register_source_value_facts(parameter.id, [{parameter_type, false}])
    if change == :current
      inferred_force_lower_formals_current?(ctx, callsite).should be_true
    elsif change == :different_actual
      inferred_force_lower_formals_current?(ctx, callsite).should be_false
    elsif change == :unknown_kind || change == :class_object
      ordinary_active_body_callsite?(callsite).should be_false
    end
    retain_active_force_lower_body(function, source.source_def, source.source_arena, ctx)
    retained = !capture.active_body.nil?
    coalesces = active_force_lower_body_owns_callsite?(name, callsite)

    type = function.return_type
    read = ClassVarGet.new(ctx.next_id, type, "RecFactory", "INFERRED_BASE")
    ctx.emit(read)
    facts = [{type, false}]
    ctx.register_source_value_facts(read.id, facts)
    @constant_types["RecFactory::INFERRED_BASE"] = type
    @constant_source_value_facts["RecFactory::INFERRED_BASE"] = facts
    ctx.terminate(Return.new(read.id))
    if change == :stale_param_kind
      ctx.mark_type_literal(parameter.id)
      inferred_force_lower_formals_current?(ctx, callsite).should be_false
    end

    anchor = suspended_struct_return(ctx)
    pending = ExactResultPending.new("RecFactory.consumer", name, source)
    projected = anchor ? !checked_partial_struct_result(pending, anchor).nil? : false
    {retained, projected, coalesces}
  end

  def __test_suspended_return_with_default?(change : Symbol) : Bool
    name = __test_projection_method_name("value_with_default")
    source = __test_projection_source(name)
    original = @module.function_by_name(name).not_nil!
    remove_hir_function(name).should be_true
    function = @module.create_function(name, original.return_type)
    function.add_param("flag", TypeRef::BOOL)
    function.set_param_default_literal(0, "false")
    callsite = case change
               when :missing_argument
                 CallsiteArgs.new([] of TypeRef, nil, nil)
               when :different_type
                 CallsiteArgs.new([TypeRef::INT32], [false], nil)
               when :unknown_kind
                 CallsiteArgs.new([TypeRef::BOOL], nil, nil)
               when :class_object
                 CallsiteArgs.new([TypeRef::BOOL], [true], nil)
               when :named_argument
                 CallsiteArgs.new([TypeRef::BOOL], [false], nil, has_named_args: true)
               else
                 __test_ordinary_projection_callsite
               end
    capture = ForceLowerReplayCapture.new(name, nil)
    capture.binding = __test_projection_replay(name, callsite)
    @force_lower_active_replay_captures[name] = capture
    set_function_state(name, FunctionLoweringState::InProgress)
    retain_active_force_lower_body(function, source.source_def, source.source_arena)
    active_force_lower_body_owns_callsite?(name, callsite).should be_false

    ctx = LoweringContext.new(function, @module, source.source_arena)
    type = function.return_type
    read = ClassVarGet.new(ctx.next_id, type, "RecFactory", "BASE")
    ctx.emit(read)
    facts = [{type, false}]
    ctx.register_source_value_facts(read.id, facts)
    @constant_types["RecFactory::BASE"] = type
    @constant_source_value_facts["RecFactory::BASE"] = facts
    ctx.terminate(Return.new(read.id)) unless change == :missing_return
    anchor = suspended_struct_return(ctx) || return false

    function.set_param_default_literal(0, "true") if change == :changed_default
    pending = ExactResultPending.new("RecFactory.consumer", name, source)
    !checked_partial_struct_result(pending, anchor).nil?
  end

  def __test_suspended_tuple_return?(change : Symbol = :current) : Bool
    name = __test_projection_method_name("tuple_value")
    source = __test_projection_source(name)
    function = @module.function_by_name(name) || return false
    ctx = LoweringContext.new(function, @module, source.source_arena)
    ctx.__test_register_existing_hir_body
    ctx.source_declared_return_contract = recursive_declared_result_contract(
      name, source, "Tuple(Bool, RecTupleContext)",
    )

    block = function.blocks.find do |candidate|
      if returned = candidate.terminator.as?(Return)
        returned.value.try { |id| ctx.value_for(id).is_a?(Allocate) } == true
      else
        false
      end
    end || return false
    returned = block.terminator.as?(Return) || return false
    value = ctx.value_for(returned.value || return false).as?(Allocate) || return false
    slots = recursive_tuple_result_slots(ctx, value.type) || return false
    return false unless slots.size == 2 && value.constructor_args.size == 2
    context_copy = ctx.value_for(value.constructor_args[1]).as?(Copy) || return false
    return false unless function.params.any? { |param| param.id == context_copy.source }

    value.constructor_args.each do |id|
      ctx.register_source_value_facts(id, [{ctx.type_of(id), false}])
    end

    case change
    when :class_fact
      ctx.mark_type_literal(context_copy.id)
      ctx.register_source_value_facts(context_copy.id, [{slots[1], true}])
    when :source_class_fact
      ctx.register_source_value_facts(context_copy.source, [{slots[1], true}])
    when :changed_inner_type
      index = block.instructions.index { |instruction| instruction.same?(context_copy) } || return false
      inner = Copy.new(function.next_value_id, TypeRef::INT32, context_copy.source)
      block.replace(index, Copy.new(context_copy.id, slots[1], inner.id))
      block.insert(index, inner)
      ctx.__test_register_existing_hir_body
      ctx.register_type(inner.id, slots[1])
    when :reordered
      value.constructor_args.reverse!
    end

    evidence = suspended_tuple_return(ctx, block, returned, value) || return false
    case change
    when :changed_operand
      flag = function.params.find { |parameter| parameter.type == slots[0] } || return false
      ctx.register_source_value_facts(flag.id, [{slots[0], false}])
      value.constructor_args[0] = flag.id
    when :replaced_operand
      literal = ctx.value_for(value.constructor_args[0]).as?(Literal) || return false
      index = block.instructions.index { |instruction| instruction.same?(literal) } || return false
      block.replace(index, Literal.new(literal.id, literal.type, literal.value))
    when :replaced_copy
      index = block.instructions.index { |instruction| instruction.same?(context_copy) } || return false
      block.replace(index, Copy.new(context_copy.id, context_copy.type, context_copy.source))
    when :late_copy
      copy_index = block.instructions.index { |instruction| instruction.same?(context_copy) } || return false
      allocation_index = block.instructions.index { |instruction| instruction.same?(value) } || return false
      block.replace(copy_index, value)
      block.replace(allocation_index, context_copy)
    end
    suspended_tuple_return_current?(ctx, value.type, evidence)
  end

  def __test_computed_tuple_return?(change : Symbol = :current) : Bool
    name = __test_projection_method_name("computed_tuple")
    source = __test_projection_source(name)
    function = @module.function_by_name(name).not_nil!
    ctx = LoweringContext.new(function, @module, source.source_arena)
    ctx.__test_register_existing_hir_body
    ctx.source_declared_return_contract = recursive_declared_result_contract(name, source, "Tuple(String, Int32)")

    return_block = function.blocks.find do |block|
      block.terminator.is_a?(Return) && block.instructions.any?(&.is_a?(BinaryOperation))
    end.not_nil!
    returned = return_block.terminator.as(Return)
    tuple = ctx.value_for(returned.value.not_nil!).as(Allocate)
    addition = ctx.value_for(tuple.constructor_args[1]).as(BinaryOperation)
    call_block = function.blocks.find { |block| block.instructions.any?(&.is_a?(Call)) }.not_nil!
    call = call_block.instructions.find(&.is_a?(Call)).as(Call)
    ctx.register_source_value_facts(call.id, [{TypeRef::INT32, false}])

    evidence = suspended_tuple_return(ctx, return_block, returned, tuple) || return false
    evidence.should_not be_nil
    case change
    when :bypass_definition
      condition = function.params.first.id
      function.blocks.first.terminator = Branch.new(condition, call_block.id, return_block.id)
    when :stale_receipt
      @module.function_by_name(call.method_name).not_nil!.source_return_result_receipt = nil
    when :stale_transitive_receipt
      leaf = @module.function_by_name(__test_projection_method_name("backing_integer")).not_nil!
      wrapper = @module.function_by_name(call.method_name).not_nil!
      wrapper.blocks.any? { |block| block.instructions.any? { |value| value.is_a?(Call) && value.method_name == leaf.name } }.should be_true
      leaf.source_return_result_receipt = nil
    when :provisional_call
      @force_lower_provisional_dependencies[call.method_name] = Set{name}
    when :changed_kind
      ctx.register_source_value_facts(addition.right, [{TypeRef::INT32, true}])
    when :late_operand
      literal = ctx.value_for(addition.right).as(Literal)
      literal_index = return_block.instructions.index { |value| value.same?(literal) }.not_nil!
      addition_index = return_block.instructions.index { |value| value.same?(addition) }.not_nil!
      return_block.replace(literal_index, addition)
      return_block.replace(addition_index, literal)
    end
    suspended_tuple_return_current?(ctx, tuple.type, evidence)
  end

  private def __test_open_projection_use(owner : String = "RecFactory", *, nilary : Bool = false)
    producer = nilary ? "RecFactory.value" : __test_projection_method_name("value_for", owner)
    consumer = nilary ? "RecFactory.consumer" : __test_projection_method_name("consumer_for", owner)
    producer_source = __test_projection_source(producer)
    consumer_source = __test_projection_source(consumer)
    producer_callsite = nilary ? nil : __test_projection_bool_callsite(producer, false)
    consumer_callsite = nilary ? nil : __test_projection_bool_callsite(consumer, false)
    producer_replay = __test_projection_replay(producer, producer_callsite)
    consumer_replay = __test_projection_replay(consumer, consumer_callsite)
    pending = ExactResultPending.new(consumer, producer, producer_source)
    request = ForceLowerSuspendedRequest.new(pending, consumer_replay, false)
    @force_lower_provisional_dependencies[consumer] = Set{producer}
    @force_lower_provisional_dependencies[producer] = Set{consumer}
    @force_lower_retry_work << request
    @force_lower_retry_work << ForceLowerRetryRequest.new(producer, [consumer], false,
      producer_replay, producer_source, true)
    candidate = recursive_struct_result_producer_replay(pending) || raise "missing current test producer replay"
    result_type = exact_final_struct_result(pending) || raise "missing final test producer result"
    recursive_struct_result_callsite_argument_facts(candidate.callsite) || raise "missing test producer input kind facts"
    @deferred_struct_result_uses[{consumer, producer}] = DeferredStructResultUse.new(request, result_type, candidate)
    @force_lower_replay_source_bindings[consumer] = consumer_source
    function = @module.function_by_name(consumer).not_nil!
    ctx = LoweringContext.new(function, @module, @arena)
    {producer, consumer, request, ctx, producer_source, consumer_source}
  end

  private def __test_projection_method_name(method : String, owner : String = "RecFactory") : String
    prefix = owner == "RecFactory" ? "#{owner}.#{method}" : "#{owner}##{method}"
    @module.functions.find do |function|
      function.name.starts_with?(prefix) && @module.has_function_with_body?(function.name)
    end.try(&.name) || raise "missing materialized projection test method #{method}"
  end

  private def __test_projection_bool_callsite(name : String, literal : Bool) : CallsiteArgs
    fact = SourceCallArgument.new(TypeRef::BOOL, literal)
    CallsiteArgs.new([TypeRef::BOOL], [literal], nil, selected_target: name,
      source_argument_facts: [fact.as(SourceCallArgument?)])
  end

  private def __test_ordinary_projection_callsite : CallsiteArgs
    fact = SourceCallArgument.new(TypeRef::BOOL, false)
    CallsiteArgs.new([TypeRef::BOOL], [false], nil,
      source_argument_facts: [fact.as(SourceCallArgument?)])
  end
end

private def recursive_projection_converter
  source = <<-CRYSTAL
    struct RecToken
    end

    struct MacroValue
    end

    struct OtherMacroValue
    end

    struct WideRecToken
      def initialize(@code : Int32, @wide : Int64)
      end
    end

    class RecClass
      def value_for(flag : Bool) : RecToken
        RecToken.new
      end

      def consumer_for(flag : Bool)
        value_for(flag)
      end

      def keyword_retry(flag : Bool, *, enabled : Bool, fallback = false) : Bool
        flag
      end
    end

    class RecTupleContext
    end

    module RecFactory
      def self.wide_return : WideRecToken
        WideRecToken.new(65, 123_i64)
      end

      def self.nullable_wide(flag : Bool) : WideRecToken?
        return nil if flag
        wide_return
      end

      def self.tuple_value(flag : Bool, context : RecTupleContext) : Tuple(Bool, RecTupleContext)
        return {false, context} if flag
        {true, context}
      end

      def self.backing_integer(value : Int32) : Int32
        value &+ 1
      end

      def self.integer_leaf(value : Int32) : Int32
        backing_integer(value)
      end

      def self.computed_tuple(visit : Bool, early : Bool) : {String, Int32}
        if visit
          index = integer_leaf(2)
          return {"", index &+ 1} if early
        end
        {"", 5}
      end

      def self.value : RecToken
        RecToken.new
      end

      def self.fixed_retry_callback(seed : Int32, & : -> MacroValue) : MacroValue
        return yield if seed == 0
        yield
      end

      def self.fixed_retry_callback_other(seed : Int32, & : -> OtherMacroValue) : OtherMacroValue
        return yield if seed == 0
        yield
      end

      def self.value_for(flag : Bool) : RecToken
        if flag
          RecToken.new
        else
          RecToken.new
        end
      end

      def self.sibling_value(flag : Bool) : RecToken
        if flag
          RecToken.new
        else
          RecToken.new
        end
      end

      def self.recursive_value(flag : Bool) : RecToken
        return recursive_value(false) if flag
        value
      end

      def self.recursive_reference(flag : Bool) : RecClass?
        return recursive_reference(false) if flag
        return nil unless gate(flag)
        reference
      end

      def self.gate(flag : Bool) : Bool
        !flag
      end

      def self.recursive_tagged(flag : Bool) : Int32?
        return recursive_tagged(false) if flag
        return nil unless gate(flag)
        42
      end

      def self.value_with_default(flag : Bool = false) : RecToken
        RecToken.new
      end

      def self.fixed_callback(flag : Bool, &block : Bool -> RecToken) : RecToken
        block.call(flag)
      end

      def self.open_callback(flag : Bool, &block : Bool ->) : RecToken
        RecToken.new
      end

      def self.consumer
        value
      end

      def self.consumer_for(flag : Bool)
        value_for(flag)
      end

      def self.reference : RecClass
        RecClass.new
      end

      def self.reference_result_for(flag : Bool)
        return nil if flag
        reference
      end

      def self.reference_result_consumer(flag : Bool)
        reference_result_for(flag)
      end

      def self.object_type : RecToken.class
        RecToken
      end

      def self.inferred
        RecToken.new
      end

      def self.inferred_formal_value(flag) : RecToken
        RecToken.new
      end

      def self.inferred_formal_unrestricted(flag)
        RecToken.new
      end
    end

    RecFactory.value
    RecFactory.fixed_retry_callback(1) { MacroValue.new }
    RecFactory.fixed_retry_callback_other(1) { OtherMacroValue.new }
    RecFactory.consumer
    RecFactory.reference
    RecFactory.reference_result_consumer(false)
    RecFactory.object_type
    RecFactory.inferred
    RecFactory.inferred_formal_value(false)
    RecFactory.inferred_formal_unrestricted(false)
    RecClass.new.consumer_for(false)
    RecClass.new.keyword_retry(false, enabled: true)
    RecFactory.value_for(false)
    RecFactory.value_with_default(false)
    RecFactory.fixed_callback(false) { |flag| RecToken.new }
    RecFactory.open_callback(false) { |flag| RecToken.new }
    RecFactory.recursive_value(true)
    RecFactory.recursive_reference(true)
    RecFactory.recursive_tagged(true)
    RecFactory.sibling_value(false)
    RecFactory.consumer_for(false)
    RecFactory.nullable_wide(false)
    RecFactory.tuple_value(false, RecTupleContext.new)
    RecFactory.computed_tuple(true, true)
    CRYSTAL
  parser = Adamas::Compiler::Frontend::Parser.new(Adamas::Compiler::Frontend::Lexer.new(source))
  program = parser.parse_program
  parser.diagnostics.should be_empty
  arena = program.arena
  converter = Adamas::HIR::AstToHir.new(arena,
    sources_by_arena: {arena.object_id.to_u64 => source},
    paths_by_arena: {arena.object_id.to_u64 => "/tmp/recursive_result_projection_spec.cr"})
  converter.no_prelude = true
  main = [] of UInt64
  program.roots.each do |id|
    case node = arena[id]
    when Adamas::Compiler::Frontend::ModuleNode
      converter.register_module(node)
    when Adamas::Compiler::Frontend::ClassNode
      converter.register_class(node)
    else
      main << id.index.to_u64
    end
  end
  converter.lower_main(main)
  converter.flush_pending_functions
  converter
end

describe "source result projection inside a recursive specialization" do
  it "admits the published instance of an explicitly declared final struct" do
    recursive_projection_converter.__test_projection_fact("value").should eq("RecToken")
  end

  it "retries a materialized anonymous fixed callback body only with its live Proc contract" do
    converter = recursive_projection_converter
    converter.__test_ordinary_callback_body_retry?.should be_true
    [:wrong_proc, :wrong_positionals, :stale_definition, :stale_arena, :active_inline_frame].each do |change|
      converter.__test_ordinary_callback_body_retry?(change).should be_false
    end
  end

  it "opens a result-only edge of a live cycle while keeping its body obligations" do
    recursive_projection_converter.__test_queue_projection.should be_true
    recursive_projection_converter.__test_queue_projection(close_cycle: false).should be_false
    recursive_projection_converter.__test_queue_projection(need_result: false).should be_false
    recursive_projection_converter.__test_queue_projection(change_source: true).should be_false
  end

  it "projects a completed provisional body's exact inverse call without a surviving suspension" do
    recursive_projection_converter.__test_completed_provisional_projection.should be_true
    [:missing_observation, :mutated_arguments, :replaced_call, :removed_inverse,
     :removed_inverse_request, :stale_definition, :stale_arena].each do |change|
      recursive_projection_converter.__test_completed_provisional_projection(change).should be_false
    end
  end

  it "rebuilds a completed provisional consumer and discharges its physical call" do
    recursive_projection_converter.__test_completed_provisional_projection(:current, rebuild: true).should be_true
  end

  it "replays the earlier inverse call of a body suspended on a settled independent producer" do
    recursive_projection_converter.__test_completed_provisional_projection(
      :current, rebuild: true, suspended: true,
    ).should be_true
  end

  it "rejects changed inverse calls and unready independent producers from a suspended body" do
    [:missing_observation, :mutated_arguments, :replaced_call, :changed_generation, :removed_inverse,
     :removed_inverse_request, :stale_definition, :stale_arena, :replacement_body,
     :unsettled_leaf].each do |change|
      recursive_projection_converter.__test_completed_provisional_projection(
        change, suspended: true,
      ).should be_false
    end
  end

  it "retains an inferred formal partial result only for its bound instance ABI" do
    retained, projected, coalesces = recursive_projection_converter.__test_inferred_formal_partial_projection
    retained.should be_true
    projected.should be_true
    coalesces.should be_false

    [:unknown_kind, :class_object, :different_actual, :stale_param_kind, :missing_restriction].each do |change|
      converter = recursive_projection_converter
      retained, projected, coalesces = converter.__test_inferred_formal_partial_projection(change)
      if change == :stale_param_kind
        retained.should be_true
      else
        retained.should be_false
      end
      projected.should be_false
      coalesces.should be_false
    end
  end

  it "retries a body with its own checked keyword defaults while retaining a sibling invocation" do
    recursive_projection_converter.__test_retry_independent_keyword_invocations.should be_true
    [:missing_default, :foreign_arena, :class_value, :wrong_label].each do |change|
      recursive_projection_converter.__test_retry_independent_keyword_invocations(change).should be_false
    end
  end

  it "rebuilds a completed recursive body after its independent producer settles" do
    recursive_projection_converter.__test_retry_checked_self_result(:current).should be_true
  end

  it "rebuilds a completed recursive nullable reference result after its producer settles" do
    recursive_projection_converter.__test_retry_checked_self_result(
      :current, "recursive_reference", "gate",
    ).should be_true
  end

  it "rechecks the exact result body and operands through a direct nullable call" do
    recursive_projection_converter.__test_final_tagged_struct_call?(:current).should be_true
    [:foreign_call, :wrong_argument, :stale_body].each do |change|
      recursive_projection_converter.__test_final_tagged_struct_call?(change).should be_false
    end
  end

  it "retains the wait for a nullable result without independent current evidence" do
    [:missing_receipt, :unsettled_producer, :unknown_argument_kind, :only_self, :changed_result_kind, :replaced_return].each do |change|
      recursive_projection_converter.__test_retry_checked_self_result(
        change, "recursive_reference", "gate",
      ).should be_false
    end
    recursive_projection_converter.__test_retry_checked_self_result(
      :current, "recursive_tagged", "gate",
    ).should be_false
  end

  it "retains a recursive wait without current result and argument evidence" do
    [:missing_receipt, :unsettled_producer, :unknown_argument_kind].each do |change|
      recursive_projection_converter.__test_retry_checked_self_result(change).should be_false
    end
  end

  it "keeps both continuations after a checked projection exposes a new pending result" do
    recursive_projection_converter.__test_advance_projected_consumer(:current).should be_true
    recursive_projection_converter.__test_advance_projected_consumer(:unowned).should be_false
    recursive_projection_converter.__test_advance_projected_consumer(:invalidated).should be_false
  end

  it "retains a continuation that only needs an exact source body" do
    recursive_projection_converter.__test_advance_projected_consumer(:body_demand).should be_true
    recursive_projection_converter.__test_advance_projected_consumer(:result_demand_with_body_work).should be_false
  end

  it "retains a nested source-body demand behind its own queued work" do
    recursive_projection_converter.__test_retain_nested_body_demand(:body_only).should be_true
    recursive_projection_converter.__test_retain_nested_body_demand(:needs_result).should be_false
    recursive_projection_converter.__test_retain_nested_body_demand(:foreign_source).should be_false
  end

  it "consumes a published result only after each relayed source demand is current and settled" do
    recursive_projection_converter.__test_nested_published_projection(:valid).should eq("RecToken")
    recursive_projection_converter.__test_nested_published_projection(:body_leaf).should eq("RecToken")
    [:pending_leaf, :pending_middle, :foreign_relay, :foreign_leaf, :missing_return, :outer_body_only].each do |change|
      recursive_projection_converter.__test_nested_published_projection(change).should be_nil
    end
  end

  it "checks every descendant before reusing a suspended physical return" do
    recursive_projection_converter.__test_suspended_constant_return?(:valid, nested: true).should be_true
    recursive_projection_converter.__test_suspended_constant_return?(:body_leaf, nested: true).should be_true
    [:pending_leaf, :pending_middle, :foreign_relay, :foreign_leaf, :replaced_return, :outer_body_only].each do |change|
      recursive_projection_converter.__test_suspended_constant_return?(change, nested: true).should be_false
    end
  end

  it "requires both the exact body receipt and a final instance restriction" do
    converter = recursive_projection_converter
    converter.__test_projection_fact("value", stale: true).should be_nil
    converter.__test_projection_fact("reference").should be_nil
    converter.__test_projection_fact("object_type").should be_nil
    converter.__test_projection_fact("inferred").should be_nil
  end

  it "binds the projected argument to the queued producer's value kind and source" do
    converter = recursive_projection_converter
    converter.__test_projection_input_admitted?.should be_true
    converter.__test_projection_input_admitted?(literal: true).should be_false
    converter.__test_projection_input_admitted?(sibling_source: true).should be_false
  end

  it "replays a checked nilable result despite a narrower unpinned syntax hint" do
    recursive_projection_converter.__test_completed_reference_replay_type.should eq("Nil | RecClass")
    [:pinned, :wrong_kind, :wrong_source, :stale_receipt].each do |change|
      recursive_projection_converter.__test_completed_reference_replay_type(change).should be_nil
    end
  end

  it "requires the same direct call object, target, and instance result at HIR emission" do
    converter = recursive_projection_converter
    converter.__test_projection_emission_current?.should be_true
    converter.__test_projection_emission_current?(literal: true).should be_false
    converter.__test_projection_emission_current?(wrong_target: true).should be_false
    converter.__test_projection_emission_current?(wrong_result: true).should be_false
    converter.__test_projection_emission_current?(replace_call: true).should be_false
    converter.__test_projection_emission_current?(replace_argument: true).should be_false
    converter.__test_projection_emission_current?(change_argument_kind: true).should be_false
  end

  it "rejects a producer rebuilt with a block slot where the call supplies an ordinary argument" do
    recursive_projection_converter.__test_projection_emission_current?(change_producer_block_slot: true).should be_false
  end

  it "rechecks the live instance receiver definition and kind at emission" do
    converter = recursive_projection_converter
    converter.__test_instance_projection_emission_current?.should be_true
    converter.__test_instance_projection_emission_current?(replace_receiver: true).should be_false
    converter.__test_instance_projection_emission_current?(change_receiver_kind: true).should be_false
  end

  it "requires agreement on the source, stored argument kinds and entry environment of a queued replay" do
    converter = recursive_projection_converter
    converter.__test_queued_struct_input?(:unchanged).should be_true
    [:missing, :conflicting_argument, :source, :entry_namespace].each do |change|
      converter.__test_queued_struct_input?(change).should be_false
    end
  end

  it "restores ordinary queued work only for the same live owner and entry context" do
    converter = recursive_projection_converter
    converter.__test_ordinary_queued_owner_recovery?.should be_true
    [:registered_definition, :registered_arena, :entry_namespace, :entry_type_param_map].each do |change|
      converter.__test_ordinary_queued_owner_recovery?(change).should be_true
    end
  end

  it "restores queued fixed callback inputs within the exact ordinary body environment" do
    converter = recursive_projection_converter
    converter.__test_ordinary_queued_owner_recovery?(fixed_callback: true).should be_true
    [:registered_definition, :registered_arena, :entry_namespace, :entry_type_param_map,
     :incompatible_callback_input, :callback_class_object, :foreign_yield_frame].each do |change|
      converter.__test_ordinary_queued_owner_recovery?(change, fixed_callback: true).should be_true
    end
  end

  it "keeps real generic bindings and leaves callback and static replay contexts intact" do
    recursive_projection_converter.__test_source_replay_callback_scope
  end

  it "admits a nonempty instance recipe but rejects a class object, unknown kind, or callback" do
    instance, class_object, unknown_kind, callback = recursive_projection_converter.__test_ordinary_recovery_callsite_kinds
    instance.should be_true
    class_object.should be_false
    unknown_kind.should be_false
    callback.should be_false
  end

  it "retains exact fixed-callback evidence without projecting a block-bearing producer" do
    converter = recursive_projection_converter
    admitted, exact, projection_blocked = converter.__test_fixed_callback_replay
    admitted.should be_true
    exact.should be_true
    projection_blocked.should be_true

    [:unknown_operand, :mismatched_fact, :no_block, :named_arguments,
     :incompatible_input, :open_callback, :stale_definition, :stale_arena].each do |change|
      converter.__test_fixed_callback_replay(change).should eq({false, false, false})
    end
  end

  it "keeps the richer equivalent instance recipe and rejects missing or crossed evidence" do
    converter = recursive_projection_converter
    [:unchanged, :reverse, :absent_kind, :class_object, :other_type, :other_namespace].each do |change|
      converter.__test_recursive_producer_callsite_consensus(change).should be_true
    end
  end

  it "permits a provisional struct result only while its reachable source return and operand are current" do
    converter = recursive_projection_converter
    converter.__test_suspended_constant_return?(:unchanged).should be_true
    [:replaced_read, :replaced_return, :unreachable, :missing_constant, :changed_kind,
     :changed_operand, :changed_replay_source].each do |change|
      converter.__test_suspended_constant_return?(change).should be_false
    end
  end

  it "counts producer-only work as progress only after replaying its complete body" do
    recursive_projection_converter.__test_suspended_constant_return?(:materialize_producer).should be_true
  end

  it "keeps a direct call result only with its active checked body and exact emitted operands" do
    recursive_projection_converter.__test_suspended_checked_call_return?(:unchanged).should be_true
    [:different_operand, :replaced_operand, :stale_receipt, :provisional, :unreachable,
     :changed_kind, :different_target, :virtual].each do |change|
      recursive_projection_converter.__test_suspended_checked_call_return?(change).should be_false
    end
  end

  it "keeps a checked return after the exact body has bound every default-capable parameter" do
    recursive_projection_converter.__test_suspended_return_with_default?(:unchanged).should be_true
    [:missing_argument, :different_type, :unknown_kind, :class_object,
     :named_argument, :missing_return, :changed_default].each do |change|
      recursive_projection_converter.__test_suspended_return_with_default?(change).should be_false
    end
  end

  it "admits a suspended tagged struct only with both live and independently checked returns" do
    recursive_projection_converter.__test_suspended_tagged_struct_return?(:unchanged).should be_true
    [:one_arm, :wrong_tag, :stale_receipt, :changed_kind, :replaced_wrap, :replaced_return].each do |change|
      recursive_projection_converter.__test_suspended_tagged_struct_return?(change).should be_false
    end
  end

  it "admits a suspended tuple return with current ordinary instance operands" do
    recursive_projection_converter.__test_suspended_tuple_return?.should be_true
  end

  it "rejects changed tuple slots, stale copies, and disagreements on source type or kind" do
    [:class_fact, :source_class_fact, :changed_inner_type, :reordered, :changed_operand,
     :replaced_operand, :replaced_copy, :late_copy].each do |change|
      recursive_projection_converter.__test_suspended_tuple_return?(change).should be_false
    end
  end

  it "retains a computed tuple slot with a settled call in a dominating block" do
    recursive_projection_converter.__test_computed_tuple_return?.should be_true
  end

  it "rejects non-dominating operands, stale source receipts and incorrect integer facts" do
    [:bypass_definition, :stale_receipt, :stale_transitive_receipt, :provisional_call, :changed_kind, :late_operand].each do |change|
      recursive_projection_converter.__test_computed_tuple_return?(change).should be_false
    end
  end

  it "recognizes the recorded argument evidence of a real zero-argument call" do
    recursive_projection_converter.__test_nilary_projection_emission?.should be_true
  end

  it "rejects an argument fact supplied to a zero-argument projection" do
    recursive_projection_converter.__test_nilary_projection_accepts_extra_fact?.should be_false
  end

  it "requires one emitted HIR call for every admitted invocation" do
    converter = recursive_projection_converter
    converter.__test_projection_two_emission_tickets?.should be_true
    converter.__test_projection_two_emission_tickets?(omit_second: true).should be_false
  end

  it "retires tickets with an obsolete consumer body" do
    recursive_projection_converter.__test_projection_ticket_reset?.should be_true
  end

  it "rejects a delayed ticket from a retired same-named physical consumer" do
    recursive_projection_converter.__test_retired_physical_ticket_rejects_replacement?.should be_true
  end

  it "preserves a ticket when an unrelated physical function is retired" do
    recursive_projection_converter.__test_unrelated_retirement_preserves_physical_ticket?.should be_true
  end

  it "projects a source result through a tracked generated proc with its own live call operands" do
    converter = recursive_projection_converter
    converter.__test_nested_generated_proc_projection?.should be_true
    converter.__test_nested_generated_proc_projection?(:mutated_operand).should be_true
  end

  it "rejects an unregistered generated proc and a replaced physical proc" do
    converter = recursive_projection_converter
    converter.__test_nested_generated_proc_projection?(:unregistered).should be_true
    converter.__test_nested_generated_proc_projection?(:replaced).should be_true
  end

  it "recursively retires nested proc tickets when their parent body aborts" do
    recursive_projection_converter.__test_parent_abort_retires_nested_proc_bodies?.should be_true
  end
end
