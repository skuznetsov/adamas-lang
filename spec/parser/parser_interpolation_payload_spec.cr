require "spec"

require "../../src/compiler/frontend/parser"

describe Adamas::Compiler::Frontend::Parser do
  it "parses interpolation assignments instead of dropping their write" do
    source = %q(value = 0
message = "#{value = 7}")
    parser = Adamas::Compiler::Frontend::Parser.new(Adamas::Compiler::Frontend::Lexer.new(source))
    program = parser.parse_program

    parser.diagnostics.should be_empty
    program.roots.size.should eq(2)

    message = program.arena[program.roots[1]].as(Adamas::Compiler::Frontend::AssignNode)
    interpolation = program.arena[message.value].as(Adamas::Compiler::Frontend::StringInterpolationNode)
    expression = interpolation.pieces.first.expr.not_nil!
    program.arena[expression].should be_a(Adamas::Compiler::Frontend::AssignNode)
  end

  it "rejects an unconsumed statement suffix in interpolation" do
    source = %q(message = "#{1; 2}")
    parser = Adamas::Compiler::Frontend::Parser.new(Adamas::Compiler::Frontend::Lexer.new(source))
    parser.parse_program

    parser.diagnostics.should_not be_empty
  end

  it "rejects empty payloads and semicolons at either edge" do
    [
      %q(message = "#{}"),
      %q(message = "#{; 1}"),
      %q(message = "#{1;}"),
    ].each do |source|
      parser = Adamas::Compiler::Frontend::Parser.new(Adamas::Compiler::Frontend::Lexer.new(source))
      parser.parse_program

      parser.diagnostics.should_not be_empty
    end
  end

  it "accepts complete multiline, nested, arithmetic, and postfix expressions" do
    source = %q(
value = 1
enabled = true
arithmetic = "#{value + 2}"
postfix = "#{value if enabled}"
postfix_unless = "#{value unless false}"
multiline = "#{
  value + 3
}"
nested = "#{"inner #{value}"}"
ternary = "#{enabled ? value : 0}"
percent_brace = "#{%q(})}"
)
    parser = Adamas::Compiler::Frontend::Parser.new(Adamas::Compiler::Frontend::Lexer.new(source))
    program = parser.parse_program
    arena = program.arena

    parser.diagnostics.should be_empty
    program.roots.size.should eq(9)

    arithmetic = arena[program.roots[2]].as(Adamas::Compiler::Frontend::AssignNode)
    arithmetic_value = arena[arithmetic.value].as(Adamas::Compiler::Frontend::StringInterpolationNode)
    arithmetic_expr = arithmetic_value.pieces.first.expr.not_nil!
    arena[arithmetic_expr].should be_a(Adamas::Compiler::Frontend::BinaryNode)

    postfix = arena[program.roots[3]].as(Adamas::Compiler::Frontend::AssignNode)
    postfix_value = arena[postfix.value].as(Adamas::Compiler::Frontend::StringInterpolationNode)
    postfix_expr = postfix_value.pieces.first.expr.not_nil!
    arena[postfix_expr].should be_a(Adamas::Compiler::Frontend::IfNode)

    postfix_unless = arena[program.roots[4]].as(Adamas::Compiler::Frontend::AssignNode)
    postfix_unless_value = arena[postfix_unless.value].as(Adamas::Compiler::Frontend::StringInterpolationNode)
    postfix_unless_expr = postfix_unless_value.pieces.first.expr.not_nil!
    arena[postfix_unless_expr].should be_a(Adamas::Compiler::Frontend::UnlessNode)

    nested = arena[program.roots[6]].as(Adamas::Compiler::Frontend::AssignNode)
    nested_value = arena[nested.value].as(Adamas::Compiler::Frontend::StringInterpolationNode)
    nested_expr = nested_value.pieces.first.expr.not_nil!
    arena[nested_expr].should be_a(Adamas::Compiler::Frontend::StringInterpolationNode)

    ternary = arena[program.roots[7]].as(Adamas::Compiler::Frontend::AssignNode)
    ternary_value = arena[ternary.value].as(Adamas::Compiler::Frontend::StringInterpolationNode)
    ternary_expr = ternary_value.pieces.first.expr.not_nil!
    arena[ternary_expr].should be_a(Adamas::Compiler::Frontend::TernaryNode)

    percent_brace = arena[program.roots[8]].as(Adamas::Compiler::Frontend::AssignNode)
    percent_brace_value = arena[percent_brace.value].as(Adamas::Compiler::Frontend::StringInterpolationNode)
    percent_brace_expr = percent_brace_value.pieces.first.expr.not_nil!
    percent_brace_literal = arena[percent_brace_expr].as(Adamas::Compiler::Frontend::StringNode)
    String.new(percent_brace_literal.value).should eq("}")
  end

  it "parses complete macro interpolation payloads in nested source" do
    source = %q(module MacroPayload
  {% begin %}
    TEXT = "before {{ (1 + 2) * 3 }} after"
  {% end %}
end)
    parser = Adamas::Compiler::Frontend::Parser.new(Adamas::Compiler::Frontend::Lexer.new(source))
    parser.parse_program

    parser.diagnostics.should be_empty
  end

  it "does not treat a brace inside a quoted interpolation literal as the closing brace" do
    source = %q(message = "#{"}"}")
    parser = Adamas::Compiler::Frontend::Parser.new(Adamas::Compiler::Frontend::Lexer.new(source))
    program = parser.parse_program

    parser.diagnostics.should be_empty
    assignment = program.arena[program.roots.first].as(Adamas::Compiler::Frontend::AssignNode)
    interpolation = program.arena[assignment.value].as(Adamas::Compiler::Frontend::StringInterpolationNode)
    expression = interpolation.pieces.first.expr.not_nil!
    literal = program.arena[expression].as(Adamas::Compiler::Frontend::StringNode)
    String.new(literal.value).should eq("}")
  end

  it "accepts a comment newline and a complete begin expression before the close" do
    source = %q(
commented = "#{
  29 # } inside a comment is not the interpolation close
}"
begun = "#{begin 23 end}"
)
    parser = Adamas::Compiler::Frontend::Parser.new(Adamas::Compiler::Frontend::Lexer.new(source))
    program = parser.parse_program

    parser.diagnostics.should be_empty
    program.roots.size.should eq(2)

    commented = program.arena[program.roots[0]].as(Adamas::Compiler::Frontend::AssignNode)
    commented_interpolation = program.arena[commented.value].as(Adamas::Compiler::Frontend::StringInterpolationNode)
    program.arena[commented_interpolation.pieces.first.expr.not_nil!].should be_a(Adamas::Compiler::Frontend::NumberNode)

    begun = program.arena[program.roots[1]].as(Adamas::Compiler::Frontend::AssignNode)
    begun_interpolation = program.arena[begun.value].as(Adamas::Compiler::Frontend::StringInterpolationNode)
    program.arena[begun_interpolation.pieces.first.expr.not_nil!].should be_a(Adamas::Compiler::Frontend::BeginNode)
  end

  it "parses postfix ensure and rescue with Crystal suffix ordering" do
    source = %q(
message = "#{target = 7 ensure cleanup = 9}"
rescued = "#{1 rescue 11 ensure cleanup = 13}"
raised_rescue = "#{raise("boom") rescue 23 ensure cleanup = 19}"
ensured_then_rescued = "#{1 ensure cleanup = 17 rescue 19}"
repeated_ensure = "#{1 ensure cleanup = 21 ensure cleanup = 23}"
)
    parser = Adamas::Compiler::Frontend::Parser.new(Adamas::Compiler::Frontend::Lexer.new(source))
    program = parser.parse_program
    arena = program.arena

    parser.diagnostics.should be_empty
    program.roots.size.should eq(5)

    assigned = arena[program.roots[0]].as(Adamas::Compiler::Frontend::AssignNode)
    assigned_value = arena[assigned.value].as(Adamas::Compiler::Frontend::StringInterpolationNode)
    assigned_expression = assigned_value.pieces.first.expr.not_nil!
    assignment = arena[assigned_expression].as(Adamas::Compiler::Frontend::AssignNode)
    ensure_handler = arena[assignment.value].as(Adamas::Compiler::Frontend::BeginNode)
    ensure_handler.body.size.should eq(1)
    ensure_handler.ensure_body.not_nil!.size.should eq(1)

    rescued = arena[program.roots[1]].as(Adamas::Compiler::Frontend::AssignNode)
    rescued_value = arena[rescued.value].as(Adamas::Compiler::Frontend::StringInterpolationNode)
    rescued_expression = rescued_value.pieces.first.expr.not_nil!
    rescue_then_ensure = arena[rescued_expression].as(Adamas::Compiler::Frontend::BeginNode)
    rescue_then_ensure.ensure_body.not_nil!.size.should eq(1)
    rescue_then_ensure.rescue_clauses.not_nil!.size.should eq(1)

    raised_rescue = arena[program.roots[2]].as(Adamas::Compiler::Frontend::AssignNode)
    raised_rescue_value = arena[raised_rescue.value].as(Adamas::Compiler::Frontend::StringInterpolationNode)
    raised_rescue_expression = raised_rescue_value.pieces.first.expr.not_nil!
    raised_rescue_handler = arena[raised_rescue_expression].as(Adamas::Compiler::Frontend::BeginNode)
    raised_rescue_handler.rescue_clauses.not_nil!.size.should eq(1)
    raised_rescue_handler.ensure_body.not_nil!.size.should eq(1)

    ensured_then_rescued = arena[program.roots[3]].as(Adamas::Compiler::Frontend::AssignNode)
    ensured_then_rescued_value = arena[ensured_then_rescued.value].as(Adamas::Compiler::Frontend::StringInterpolationNode)
    ensured_then_rescued_expression = ensured_then_rescued_value.pieces.first.expr.not_nil!
    outer_rescue = arena[ensured_then_rescued_expression].as(Adamas::Compiler::Frontend::BeginNode)
    outer_rescue.rescue_clauses.not_nil!.size.should eq(1)
    inner_ensure = arena[outer_rescue.body.first].as(Adamas::Compiler::Frontend::BeginNode)
    inner_ensure.ensure_body.not_nil!.size.should eq(1)

    repeated_ensure = arena[program.roots[4]].as(Adamas::Compiler::Frontend::AssignNode)
    repeated_ensure_value = arena[repeated_ensure.value].as(Adamas::Compiler::Frontend::StringInterpolationNode)
    repeated_ensure_expression = repeated_ensure_value.pieces.first.expr.not_nil!
    repeated_handler = arena[repeated_ensure_expression].as(Adamas::Compiler::Frontend::BeginNode)
    repeated_handler.ensure_body.not_nil!.size.should eq(1)
    arena[repeated_handler.body.first].should be_a(Adamas::Compiler::Frontend::NumberNode)
  end

  it "parses a grouped interpolation's handlers before the enclosing suffix" do
    source = %q(message = "#{(target = 23 rescue 29 ensure cleanup = 37) if true}")
    parser = Adamas::Compiler::Frontend::Parser.new(Adamas::Compiler::Frontend::Lexer.new(source))
    program = parser.parse_program
    arena = program.arena

    parser.diagnostics.should be_empty
    message = arena[program.roots.first].as(Adamas::Compiler::Frontend::AssignNode)
    interpolation = arena[message.value].as(Adamas::Compiler::Frontend::StringInterpolationNode)
    branch = arena[interpolation.pieces.first.expr.not_nil!].as(Adamas::Compiler::Frontend::IfNode)
    assignment = arena[branch.then_body.first].as(Adamas::Compiler::Frontend::AssignNode)
    handler = arena[assignment.value].as(Adamas::Compiler::Frontend::BeginNode)
    handler.rescue_clauses.not_nil!.size.should eq(1)
    handler.ensure_body.not_nil!.size.should eq(1)
  end

  it "rejects postfix loops while preserving if/unless suffixes" do
    [
      %q(message = "#{value while enabled}"),
      %q(message = "#{value until enabled}"),
    ].each do |source|
      parser = Adamas::Compiler::Frontend::Parser.new(Adamas::Compiler::Frontend::Lexer.new(source))
      parser.parse_program

      parser.diagnostics.should_not be_empty
    end
  end

end
