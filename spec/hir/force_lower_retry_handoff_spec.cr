require "../spec_helper"
require "../../src/compiler/hir/ast_to_hir"
require "../../src/compiler/frontend/parser"
require "../../src/compiler/frontend/lexer"

class Adamas::HIR::AstToHir
  def __test_retry_handoff_work(name : String) : ForceLowerWorkRequest
    source = __test_retry_handoff_source(name)
    replay = __test_retry_handoff_replay(name)
    ForceLowerRetryRequest.new(name, ["handoff_dependency"], false, replay, source, true)
  end

  def __test_retry_handoff_pending(
    consumer : String = "handoff_consumer",
    producer : String = "handoff_leaf",
  ) : ForceLowerSuspendedRequest
    source = __test_retry_handoff_source(producer)
    producer_replay = __test_retry_handoff_replay(producer)
    pending = ExactResultPending.new(
      consumer,
      producer,
      source,
      producer_replay,
      producer_requires_result: false,
      producer_bypass_inline_yield: false,
    )
    ForceLowerSuspendedRequest.new(pending, __test_retry_handoff_replay(consumer), false)
  end

  def __test_retry_handoff_round_trip?(work_name : String = "handoff_leaf") : Bool
    request = __test_retry_handoff_pending
    work = __test_retry_handoff_work(work_name)
    @force_lower_retry_work.clear
    @force_lower_return_type_depth = 1
    enqueue_force_lower_retry_work(work).should be_true
    handoff = ForceLowerRetryWorkHandoff.new
    preserve_force_lower_retry_work_for_pending(request.pending, handoff)
    @force_lower_retry_work.clear

    request.pending.retry_work_handoff.should be(handoff)
    handoff.pending_requests.size.should eq(1)
    @force_lower_return_type_depth = 0
    restore_force_lower_retry_work_from_handoff(handoff)
    @force_lower_retry_work.size.should eq(1)
    same_force_lower_work_request?(@force_lower_retry_work.first, work)
  ensure
    @force_lower_retry_work.clear
  end

  def __test_retry_handoff_is_scoped_to_exact_pending? : Bool
    owner = __test_retry_handoff_pending
    work = __test_retry_handoff_work("handoff_leaf")
    @force_lower_retry_work.clear
    enqueue_force_lower_retry_work(work)
    handoff = ForceLowerRetryWorkHandoff.new
    preserve_force_lower_retry_work_for_pending(owner.pending, handoff)
    @force_lower_retry_work.clear

    sibling = __test_retry_handoff_pending("handoff_sibling", "handoff_leaf")
    force_lower_retry_handoff_for_pending(sibling.pending).should be_nil
    @force_lower_retry_work.empty?
  ensure
    @force_lower_retry_work.clear
  end

  def __test_retry_handoff_drops_stale_work? : Bool
    request = __test_retry_handoff_pending
    work = __test_retry_handoff_work("handoff_leaf")
    @force_lower_retry_work.clear
    enqueue_force_lower_retry_work(work)
    handoff = ForceLowerRetryWorkHandoff.new
    preserve_force_lower_retry_work_for_pending(request.pending, handoff)
    @force_lower_retry_work.clear

    old_def = @function_defs["handoff_leaf"]
    old_arena = @function_def_arenas["handoff_leaf"]
    foreign_arena, foreign_def = __test_retry_handoff_foreign_source
    @function_defs["handoff_leaf"] = foreign_def
    set_function_def_arena("handoff_leaf", foreign_arena)
    begin
      restore_force_lower_retry_work_from_handoff(handoff)
      @force_lower_retry_work.empty? && handoff.pending_requests.empty?
    ensure
      @function_defs["handoff_leaf"] = old_def
      set_function_def_arena("handoff_leaf", old_arena)
    end
  ensure
    @force_lower_retry_work.clear
  end

  def __test_retry_handoff_waits_for_shallower_driver? : Bool
    owner = __test_retry_handoff_pending
    work = __test_retry_handoff_work("handoff_leaf")
    handoff = ForceLowerRetryWorkHandoff.new
    @force_lower_return_type_depth = 2
    record_force_lower_retry_attempt(handoff, work, @force_lower_return_type_depth)
    enqueue_force_lower_retry_work(work)
    preserve_force_lower_retry_work_for_pending(owner.pending, handoff)
    @force_lower_retry_work.clear

    [2, 3].each do |depth|
      @force_lower_return_type_depth = depth
      restore_force_lower_retry_work_from_handoff(handoff)
      @force_lower_retry_work.should be_empty
      handoff.pending_requests.size.should eq(1)
    end
    @force_lower_return_type_depth = 1
    restore_force_lower_retry_work_from_handoff(handoff)
    restore_force_lower_retry_work_from_handoff(handoff)
    @force_lower_retry_work.size == 1 && handoff.pending_requests.empty?
  ensure
    @force_lower_return_type_depth = 0
    @force_lower_retry_work.clear
  end

  def __test_unattempted_sibling_survives_second_unwind? : Bool
    owner = __test_retry_handoff_pending
    first = __test_retry_handoff_work("handoff_leaf")
    second = __test_retry_handoff_work("handoff_sibling")
    handoff = ForceLowerRetryWorkHandoff.new
    @force_lower_return_type_depth = 2
    enqueue_force_lower_retry_work(first)
    enqueue_force_lower_retry_work(second)
    preserve_force_lower_retry_work_for_pending(owner.pending, handoff)
    @force_lower_retry_work.clear

    # Queued work can move to a sibling driver at the same native depth.
    @force_lower_return_type_depth = 2
    restore_force_lower_retry_work_from_handoff(handoff)
    attempted = @force_lower_retry_work.pop
    same_force_lower_work_request?(attempted, second).should be_true
    record_force_lower_retry_attempt(handoff, attempted, @force_lower_return_type_depth)
    preserve_force_lower_retry_work_for_pending(owner.pending, handoff)
    @force_lower_retry_work.clear

    @force_lower_return_type_depth = 0
    restore_force_lower_retry_work_from_handoff(handoff)
    @force_lower_retry_work.size == 1 && same_force_lower_work_request?(@force_lower_retry_work.first, first)
  ensure
    @force_lower_return_type_depth = 0
    @force_lower_retry_work.clear
  end

  def __test_provisional_body_retry_survives_dispatch : Nil
    owner = __test_retry_handoff_pending
    body = "handoff_leaf"
    dependency = "handoff_waiting"
    replay = __test_retry_handoff_replay(body)
    source = __test_retry_handoff_source(body)
    replay_force_lower_callsite(body, replay, false, requires_result: false).should be_true
    @force_lower_provisional_dependencies[body] = Set{dependency}
    work = ForceLowerRetryRequest.new(body, [dependency], false, replay, source, true)
    handoff = ForceLowerRetryWorkHandoff.new
    retain_force_lower_retry_work(handoff, work)
    owner.pending.retry_work_handoff = handoff

    @force_lower_return_type_depth = 2
    set_function_state(dependency, FunctionLoweringState::InProgress)
    expect_raises(ExactResultPending) { run_force_lower_retry_driver(owner) }.should be(owner.pending)
    handoff = owner.pending.retry_work_handoff.not_nil!
    handoff.pending_requests.any? { |request| same_force_lower_work_request?(request, work) }.should be_true
    restore_force_lower_retry_work_from_handoff(handoff)
    @force_lower_retry_work.none? { |request| same_force_lower_work_request?(request, work) }.should be_true
    @force_lower_retry_work.clear

    clear_function_state(dependency)
    @force_lower_return_type_depth = 1
    run_force_lower_retry_driver(owner).should be_true
    settled_force_lower_demand?(owner.name, false).should be_true
    settled_force_lower_demand?(body, false).should be_true
  end

  # A settled root may leave an exact sibling retry in its handoff. The next
  # child drive can consume it only while it resumes under the same active
  # native parent capture. This exercises the boundary with two real retry
  # driver calls instead of inspecting the capture's storage implementation.
  def __test_settled_owner_handoff_dispatch?(
    stale_work : Bool = false,
    replaced_owner : Bool = false,
  ) : Bool
    parent_name = "handoff_parent"
    root_name = "handoff_root"
    next_name = "handoff_next"
    work_name = "handoff_work"
    dependency = "handoff_dependency"
    old_work_def = @function_defs[work_name]?
    old_work_arena = @function_def_arenas[work_name]?

    replay_force_lower_callsite(dependency, __test_retry_handoff_replay(dependency), false,
      requires_result: true).should be_true
    replay_force_lower_callsite(work_name, __test_retry_handoff_replay(work_name), false,
      requires_result: false).should be_true
    @force_lower_provisional_dependencies[work_name] = Set{dependency}

    parent = ForceLowerReplayCapture.new(parent_name, nil)
    parent.binding = __test_retry_handoff_replay(parent_name)
    parent.source = __test_retry_handoff_source(parent_name)
    @force_lower_active_replay_captures[parent_name] = parent
    @force_lower_current_replay_capture = parent

    work = ForceLowerRetryRequest.new(work_name, [dependency], false,
      __test_retry_handoff_replay(work_name), __test_retry_handoff_source(work_name), true)
    handoff = ForceLowerRetryWorkHandoff.new
    retain_force_lower_retry_work(handoff, work)
    @force_lower_return_type_depth = 1
    record_force_lower_retry_attempt(handoff, work, @force_lower_return_type_depth)

    root = __test_captured_retry_handoff_pending(root_name, dependency, parent)
    root.pending.retry_work_handoff = handoff
    run_force_lower_retry_driver(root).should be_true
    settled_force_lower_demand?(root_name, true).should be_true
    settled_force_lower_demand?(work_name, true).should be_false
    @force_lower_provisional_dependencies[work_name]?.should eq(Set{dependency})

    if stale_work
      foreign_arena, foreign_def = __test_retry_handoff_foreign_source(work_name)
      @function_defs[work_name] = foreign_def
      set_function_def_arena(work_name, foreign_arena)
    end

    next_parent = if replaced_owner
                    replacement = ForceLowerReplayCapture.new(parent_name, nil)
                    replacement.binding = __test_retry_handoff_replay(parent_name)
                    replacement.source = __test_retry_handoff_source(parent_name)
                    @force_lower_active_replay_captures[parent_name] = replacement
                    @force_lower_current_replay_capture = replacement
                    replacement
                  else
                    parent
                  end
    next_request = __test_captured_retry_handoff_pending(next_name, dependency, next_parent)
    run_force_lower_retry_driver(next_request).should be_true

    settled_force_lower_demand?(work_name, true) &&
      !@force_lower_provisional_dependencies.has_key?(work_name)
  ensure
    if stale_work && work_name && old_work_def && old_work_arena
      @function_defs[work_name] = old_work_def
      set_function_def_arena(work_name, old_work_arena)
    end
    @force_lower_return_type_depth = 0
    @force_lower_current_replay_capture = nil
    @force_lower_active_replay_captures.clear
    @force_lower_retry_work.clear
    @force_lower_provisional_dependencies.delete("handoff_work")
  end

  private def __test_captured_retry_handoff_pending(
    consumer : String,
    producer : String,
    parent : ForceLowerReplayCapture,
  ) : ForceLowerSuspendedRequest
    request = __test_retry_handoff_pending(consumer, producer)
    capture = ForceLowerReplayCapture.new(consumer, parent)
    capture.binding = __test_retry_handoff_replay(consumer)
    capture.source = __test_retry_handoff_source(consumer)
    request.pending.consumer_capture = capture
    request.pending.consumer_requires_result = true
    request.pending.consumer_force_depth = @force_lower_return_type_depth
    request
  end

  def __test_retry_handoff_link?(transplant : Bool) : Bool
    middle = "handoff_consumer"
    child_name = transplant ? "handoff_sibling" : middle
    leaf = __test_retry_handoff_pending(child_name, "handoff_leaf").pending
    capture = ForceLowerReplayCapture.new(child_name, nil)
    capture.binding = __test_retry_handoff_replay(child_name)
    leaf.consumer_capture = capture
    leaf.retry_work_handoff = ForceLowerRetryWorkHandoff.new
    parent = ExactResultPending.new("handoff_sibling", middle, __test_retry_handoff_source(middle),
      __test_retry_handoff_replay(middle), false, false, leaf)
    !!force_lower_retry_handoff_for_pending(parent)
  end

  def __test_schedule_settled_retry_sibling(independent : Bool) : Nil
    blocked = __test_retry_handoff_pending("handoff_consumer", "handoff_waiting")
    dependent = __test_retry_handoff_pending("handoff_sibling", "handoff_leaf")
    ready = __test_retry_handoff_pending("handoff_ready", "handoff_leaf")
    replay_force_lower_callsite("handoff_leaf", __test_retry_handoff_replay("handoff_leaf"),
      false, requires_result: false)
    settled_force_lower_producer?(dependent.pending).should be_true
    settled_force_lower_producer?(blocked.pending).should be_false

    # The blocked consumer has left the queue during dispatch. Its dependent
    # sibling's own immediate producer is ready, but the sibling cannot run
    # after the scheduler restores the blocked consumer.
    @force_lower_provisional_dependencies[dependent.name] = Set{blocked.name}
    enqueue_force_lower_retry_work(ready) if independent
    enqueue_force_lower_retry_work(dependent)
    force_lower_retry_waits_for_queued_producer?(dependent).should be_false

    handoff = ForceLowerRetryWorkHandoff.new
    record_force_lower_retry_attempt(handoff, blocked, @force_lower_return_type_depth)
    schedule_settled_retry_sibling(blocked, handoff).should eq(independent)
    if independent
      @force_lower_retry_work.should eq([blocked, dependent, ready])
      force_lower_retry_waits_for_queued_producer?(dependent).should be_true
      force_lower_retry_waits_for_queued_producer?(ready).should be_false
    else
      @force_lower_retry_work.should eq([dependent])
    end
  ensure
    @force_lower_retry_work.clear
    @force_lower_provisional_dependencies.delete("handoff_sibling")
  end

  private def __test_retry_handoff_source(name : String) : ForceLowerExactSourceBinding
    source_def = @function_defs[name]? || raise "missing retry handoff Def: #{name}"
    source_arena = @function_def_arenas[name]? || raise "missing retry handoff arena: #{name}"
    ForceLowerExactSourceBinding.new(source_def, source_arena, name)
  end

  private def __test_retry_handoff_replay(name : String) : ForceLowerReplayCallsite
    source = __test_retry_handoff_source(name)
    callsite = CallsiteArgs.new([] of TypeRef, nil, nil, selected_target: name)
    ForceLowerReplayCallsite.new(
      source.source_def,
      source.source_arena,
      callsite,
      @type_param_map.dup,
      @current_namespace_override,
      name,
      nil,
      nil,
      source,
    )
  end

  private def __test_retry_handoff_foreign_source(
    name : String = "handoff_leaf",
  ) : {Adamas::Compiler::Frontend::ArenaLike, Adamas::Compiler::Frontend::DefNode}
    source = "def #{name}\n  99\nend"
    parser = Adamas::Compiler::Frontend::Parser.new(Adamas::Compiler::Frontend::Lexer.new(source))
    program = parser.parse_program
    parser.diagnostics.should be_empty
    arena = program.arena
    {arena, arena[program.roots.first].as(Adamas::Compiler::Frontend::DefNode)}
  end
end

private def retry_handoff_fixture
  source = <<-CRYSTAL
    def handoff_leaf
      7
    end

    def handoff_consumer
      handoff_leaf
    end

    def handoff_sibling
      handoff_leaf
    end

    def handoff_waiting
      9
    end

    def handoff_ready
      handoff_leaf
    end

    def handoff_parent
      1
    end

    def handoff_dependency
      3
    end

    def handoff_root
      handoff_dependency
    end

    def handoff_next
      handoff_dependency
    end

    def handoff_work
      handoff_dependency
    end
    CRYSTAL
  parser = Adamas::Compiler::Frontend::Parser.new(Adamas::Compiler::Frontend::Lexer.new(source))
  program = parser.parse_program
  parser.diagnostics.should be_empty
  arena = program.arena
  converter = Adamas::HIR::AstToHir.new(
    arena,
    sources_by_arena: {arena.object_id.to_u64 => source},
    paths_by_arena: {arena.object_id.to_u64 => "/tmp/force_lower_retry_handoff_spec.cr"},
  )
  converter.no_prelude = true
  program.roots.each do |id|
    node = arena[id]
    converter.register_function(node) if node.is_a?(Adamas::Compiler::Frontend::DefNode)
  end
  converter
end

describe "exact pending retry work handoff" do
  it "does not reschedule a sibling that waits for the restored request" do
    retry_handoff_fixture.__test_schedule_settled_retry_sibling(independent: false)
  end

  it "schedules an independent ready sibling even when a dependent sibling appears ready" do
    retry_handoff_fixture.__test_schedule_settled_retry_sibling(independent: true)
  end

  it "restores only current retry work from the pending that owns it" do
    retry_handoff_fixture.__test_retry_handoff_round_trip?.should be_true
  end

  it "does not expose an owner's work to an unrelated sibling pending" do
    retry_handoff_fixture.__test_retry_handoff_is_scoped_to_exact_pending?.should be_true
  end

  it "requires an unbroken source replay chain before importing a descendant's work" do
    converter = retry_handoff_fixture
    converter.__test_retry_handoff_link?(transplant: false).should be_true
    converter.__test_retry_handoff_link?(transplant: true).should be_false
  end

  it "drops work after its exact Def and arena receipt becomes stale" do
    retry_handoff_fixture.__test_retry_handoff_drops_stale_work?.should be_true
  end

  it "retries an already attempted obligation once at a shallower boundary" do
    retry_handoff_fixture.__test_retry_handoff_waits_for_shallower_driver?.should be_true
  end

  it "retains an unattempted sibling when an imported request unwinds again" do
    retry_handoff_fixture.__test_unattempted_sibling_survives_second_unwind?.should be_true
  end

  it "keeps a dispatched provisional body retry until its dependency can be lowered" do
    retry_handoff_fixture.__test_provisional_body_retry_survives_dispatch
  end

  it "dispatches settled-root sibling work in the next drive of the exact active parent" do
    retry_handoff_fixture.__test_settled_owner_handoff_dispatch?.should be_true
  end

  it "drops settled-root sibling work after its exact source becomes stale" do
    retry_handoff_fixture.__test_settled_owner_handoff_dispatch?(stale_work: true).should be_false
  end

  it "does not carry settled-root work into a replacement parent generation" do
    retry_handoff_fixture.__test_settled_owner_handoff_dispatch?(replaced_owner: true).should be_false
  end
end
